// SPDX-License-Identifier: MIT OR Apache-2.0
#include "shader_bridge.h"
#include <slang.h>
#include <slang-com-ptr.h>

#include <algorithm>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <dlfcn.h>
#include <list>
#include <mutex>
#include <regex>
#include <string>
#include <string_view>
#include <sys/stat.h>
#include <unistd.h>
#include <unordered_set>
#include <vector>

namespace {
using Slang::ComPtr;

// Retain serialized IR, not the session and all of its linked specializations.
struct Module {
    std::string source, overrides;
    ComPtr<slang::IBlob> ir;
};

// The SDK's inline reflection helpers call exported functions directly. Resolve
// those through the same handle as the session factory to avoid a load command.
struct Compiler {
    std::mutex mutex;
    ComPtr<slang::IGlobalSession> global;
    std::string buildTag;
    std::list<Module> modules;

    slang::IModule *loadModule(slang::ISession *session, const std::string &source,
                               const char *overrides, slang::IBlob **diag) {
        for (auto m = modules.begin(); m != modules.end(); ++m) {
            if (m->overrides != overrides || m->source != source) continue;
            modules.splice(modules.begin(), modules, m);
            return session->loadModuleFromIRBlob("sgl", "sgl.slang-module", m->ir, diag);
        }
        auto module = session->loadModuleFromSourceString("sgl", "sgl.slang", source.c_str(), diag);
        ComPtr<slang::IBlob> ir;
        if (module && SLANG_SUCCEEDED(module->serialize(ir.writeRef()))) {
            modules.push_front({source, overrides, ir});
            // Match the SPIR-V compiler's limits on search cost and retained data.
            if (modules.size() > 64) modules.pop_back();
            size_t bytes = 0;
            for (auto m = modules.begin(); m != modules.end(); ++m) {
                bytes += m->source.size() + m->overrides.size() + m->ir->getBufferSize();
                if (bytes > 64 * 1024 * 1024) {
                    modules.erase(m, modules.end());
                    break;
                }
            }
        }
        return module;
    }

    SlangCapabilityID metal31 = SLANG_CAPABILITY_UNKNOWN;

#define REFLECTION_API(X) \
    X(entryAt, spReflection_getEntryPointByIndex) \
    X(entryStage, spReflectionEntryPoint_getStage) \
    X(groupSize, spReflectionEntryPoint_getComputeThreadGroupSize) \
    X(globalCount, spReflection_GetParameterCount) \
    X(globalParam, spReflection_GetParameterByIndex) \
    X(entryCount, spReflectionEntryPoint_getParameterCount) \
    X(entryParam, spReflectionEntryPoint_getParameterByIndex) \
    X(typeLayout, spReflectionVariableLayout_GetTypeLayout) \
    X(typeSize, spReflectionTypeLayout_GetSize) \
    X(type, spReflectionTypeLayout_GetType) \
    X(shape, spReflectionType_GetResourceShape) \
    X(offset, spReflectionVariableLayout_GetOffset) \
    X(space, spReflectionVariableLayout_GetSpace)
#define DECLARE(field, symbol) decltype(&symbol) field = nullptr;
    REFLECTION_API(DECLARE)
#undef DECLARE

    Compiler() {
        // An explicit override is authoritative, including a load failure.
        if (const char *path = std::getenv("SGL_SLANG_LIB")) {
            if (path[0] == '/') load(path);
            return;
        }
#ifdef SGL_SLANG_DEFAULT_LIB
        if (SGL_SLANG_DEFAULT_LIB[0] == '/' && load(SGL_SLANG_DEFAULT_LIB)) return;
#endif
        load("@rpath/libslang.dylib");
    }

    bool load(const char *path) {
        void *lib = dlopen(path, RTLD_LOCAL | RTLD_NOW);
        if (!lib) return false;
        auto create = reinterpret_cast<decltype(&slang_createGlobalSession)>(
            dlsym(lib, "slang_createGlobalSession"));
#define LOAD(field, symbol) (field = reinterpret_cast<decltype(field)>(dlsym(lib, #symbol))) &&
        if (create && REFLECTION_API(LOAD)
            SLANG_SUCCEEDED(create(SLANG_API_VERSION, global.writeRef()))) {
#undef LOAD
#undef REFLECTION_API
            buildTag = global->getBuildTagString();
            metal31 = global->findCapability("metallib_3_1");
            // Leave the successful library loaded for the lifetime of Slang.
            if (metal31 != SLANG_CAPABILITY_UNKNOWN) return true;
        }
        global.setNull();
        dlclose(lib);
        return false;
    }
};

Compiler &compiler() {
    static Compiler instance;
    return instance;
}

uint32_t fail(SglMslResult *out, const char *message, slang::IBlob *diag = nullptr) {
    if (diag && diag->getBufferSize())
        out->error = strndup(static_cast<const char *>(diag->getBufferPointer()), diag->getBufferSize());
    else
        out->error = strdup(message);
    return 0;
}

// Slang lays out the same linked parameters in declaration order per target.
// The SPIR-V layout gives us descriptor sets and unified bindings (including
// vk::binding); no SPIR-V code is generated. Metal has three independent tables.
bool reflectBindings(Compiler &api, slang::IComponentType *linked, SlangReflection *metal, bool rayTables,
                     std::vector<SglMslBinding> &bindings) {
    auto unified = reinterpret_cast<SlangReflection *>(linked->getLayout(1));
    ComPtr<slang::IMetadata> metadata;
    if (!unified || SLANG_FAILED(linked->getEntryPointMetadata(0, 0, metadata.writeRef()))) return false;
    auto reflect = [&](SlangReflectionParameter *m, SlangReflectionParameter *u) {
        if (!m || !u) return false;
        auto type = api.typeLayout(m);
        // Loose uniforms require packing into a synthesized buffer, which
        // has no explicit SGL binding. Require a ConstantBuffer instead.
        if (api.typeSize(type, SLANG_PARAMETER_CATEGORY_UNIFORM)) return false;
        constexpr SlangParameterCategory categories[] = {SLANG_PARAMETER_CATEGORY_METAL_BUFFER,
            SLANG_PARAMETER_CATEGORY_METAL_TEXTURE, SLANG_PARAMETER_CATEGORY_METAL_SAMPLER};
        for (uint8_t k = 0; k < 3; ++k) {
            auto category = categories[k];
            auto size = api.typeSize(type, category);
            if (!size) continue;
            auto index = api.offset(m, category), space = api.space(m, category);
            bool used = false;
            if (index > UINT32_MAX || space > UINT32_MAX ||
                SLANG_FAILED(metadata->isParameterLocationUsed(category, space, index, used))) return false;
            if (!used) continue;
            constexpr auto descriptor = SLANG_PARAMETER_CATEGORY_DESCRIPTOR_TABLE_SLOT;
            auto binding = api.offset(u, descriptor), group = api.space(u, descriptor);
            if (api.typeSize(api.typeLayout(u), descriptor) != 1 ||
                binding > UINT32_MAX || group > UINT32_MAX) return false;
            uint8_t kind = k + 1;
            if (api.shape(api.type(type)) == SLANG_ACCELERATION_STRUCTURE) kind = 4;
            if (size != 1) {
                if (!rayTables || size != SLANG_UNBOUNDED_SIZE || (kind != 2 && kind != 3)) return false;
                kind += 3;
            }
            bindings.push_back({uint32_t(group), uint32_t(binding), kind, uint32_t(index)});
        }
        return true;
    };
    auto me = api.entryAt(metal, 0), ue = api.entryAt(unified, 0);
    if (!ue || api.globalCount(metal) != api.globalCount(unified) ||
        api.entryCount(me) != api.entryCount(ue)) return false;
    for (unsigned i = 0; i < api.globalCount(metal); ++i)
        if (!reflect(api.globalParam(metal, i), api.globalParam(unified, i))) return false;
    for (unsigned i = 0; i < api.entryCount(me); ++i)
        if (!reflect(api.entryParam(me, i), api.entryParam(ue, i))) return false;
    return true;
}

// Slang emits unbounded texture and sampler arrays with no Metal attribute.
// Tier 2 ray maps use a pointer to one resource ID per element. Convert the
// context and kernel arguments and unwrap each load, as for offline MSL.
bool rayTable(std::string &msl, const SglMslBinding &b) {
    std::string type = b.resource_kind == 5 ? "texture2d<float, access::sample>" : "sampler";
    std::string name = b.resource_kind == 5 ? "ray_maps" : "ray_samplers";
    std::string declaration = type + "  " + name + "_";
    bool found = false;
    for (auto at = msl.find(declaration); at != std::string::npos; at = msl.find(declaration, at)) {
        auto end = msl.find_first_not_of("0123456789", at + declaration.size());
        if (end == std::string::npos || msl.compare(end, 2, "[]")) return false;
        auto start = at + type.size() + 2;
        std::string pointer = "constant SglRayEntry<" + type + ">* " + msl.substr(start, end - start);
        if (msl[end + 2] != ';') {
            if (found) return false;
            pointer += " [[buffer(" + std::to_string(b.metal_index) + ")]]";
            found = true;
        }
        msl.replace(at, end + 2 - at, pointer);
    }
    if (!found) return false;
    std::regex index("\\b(" + name + R"(_\d+\[[^\]\n]+\]))");
    msl = std::regex_replace(msl, index, "$1.inner");
    return true;
}

// Match the offline metal_layout ABI. Walk the definitions backwards:
// a nested record precedes its parent in MSL. Temporary vectors must
// stay native for matrix construction and arithmetic overloads.
bool alignBufferRecords(std::string &msl, size_t begin, const std::string &signature) {
    static const std::regex pointer(R"(\b(\w+) (?:constant|device)\*)");
    static const std::regex field(R"(\n    (?:array<)*(\w+))");
    static const std::regex triple(R"(\n    (?:packed_)?((?:float|uint|int)3 \w+;))");
    static const std::regex pair(R"(\n    (packed_(?:float|uint|int)2 \w+;))");
    static const std::regex quad(R"(\n    (packed_(?:float|uint|int)4 \w+;))");
    std::unordered_set<std::string> records;
    for (std::sregex_iterator i(signature.begin(), signature.end(), pointer); i != std::sregex_iterator(); ++i)
        records.insert((*i)[1]);
    constexpr std::string_view declaration = "\nstruct ";
    for (auto at = begin; at && (at = msl.rfind(declaration, at - 1)) != std::string::npos;) {
        auto name = at + declaration.size();
        if (!records.count(msl.substr(name, msl.find_first_of(" \t\r\n{", name) - name))) continue;
        auto last = msl.find("};", name);
        if (last == std::string::npos) return false;
        std::string body = msl.substr(name, last - name);
        for (std::sregex_iterator i(body.begin(), body.end(), field); i != std::sregex_iterator(); ++i)
            records.insert((*i)[1]);
        body = std::regex_replace(body, triple, "\n    alignas(16) packed_$1");
        body = std::regex_replace(body, pair, "\n    alignas(8) $1");
        body = std::regex_replace(body, quad, "\n    alignas(16) $1");
        msl.replace(name, last - name, body);
    }
    // A triple followed by a scalar shares one 16-byte slot, but a triple
    // in a storage array needs the entire slot. Use native element types in
    // array/matrix wrappers and their temporaries, as well as in both the
    // kernel signature and context. Keep Slang's explicit value conversions.
    static const std::regex array(R"(\barray<packed_((?:float|half|uint|int)[234]),)");
    static const std::regex buffer(R"(\bpacked_((?:float|half|uint|int)3 device\*))");
    if (msl.find("array<packed_") != std::string::npos)
        msl = std::regex_replace(msl, array, "array<$1,");
    if (std::regex_search(signature, buffer))
        msl = std::regex_replace(msl, buffer, "$1");
    return true;
}

// Slang 2026.24.2 assigns Metal slots across the entire module, including
// globals unused by this stage. Move only the reflected arguments down to
// consecutive slots so e.g. a vertex uniform never aliases a vertex stream.
bool engineLayout(std::string &msl, SlangStage stage, bool gridCount, std::vector<SglMslBinding> &bindings) {
    auto begin = msl.find(stage == SLANG_STAGE_VERTEX ? "[[vertex]]" :
                          stage == SLANG_STAGE_FRAGMENT ? "[[fragment]]" : "[[kernel]]");
    auto end = msl.find('{', begin);
    if (end == std::string::npos) return false;
    std::string signature = msl.substr(begin, end - begin);
    std::sort(bindings.begin(), bindings.end(), [](const auto &a, const auto &b) {
        return a.metal_index < b.metal_index;
    });
    uint32_t next[3] = {};
    for (auto &b : bindings) {
        if (b.resource_kind >= 5) continue;
        unsigned table = b.resource_kind == 2 ? 1 : b.resource_kind == 3 ? 2 : 0;
        const char *prefix = table == 1 ? "[[texture(" : table == 2 ? "[[sampler(" : "[[buffer(";
        std::string attribute = prefix + std::to_string(b.metal_index) + ")]]";
        auto at = signature.find(attribute);
        if (at == std::string::npos || next[table] > b.metal_index) return false;
        b.metal_index = next[table]++;
        signature.replace(at, attribute.size(), prefix + std::to_string(b.metal_index) + ")]]");
    }
    // Slang lacks a workgroup count semantic. Only opt-in engine modules
    // reserve the local ID named grid. Game stages keep their local IDs.
    if (stage == SLANG_STAGE_COMPUTE && gridCount) {
        static const std::regex grid(R"((uint3 grid_\d+ )\[\[thread_position_in_threadgroup\]\])");
        signature = std::regex_replace(signature, grid, "$1[[threadgroups_per_grid]]");
    }
    msl.replace(begin, end - begin, signature);

    if (!alignBufferRecords(msl, begin, signature)) return false;
    if (stage == SLANG_STAGE_VERTEX) {
        constexpr std::string_view position = "[[position]];";
        auto at = msl.find(position);
        if (at == std::string::npos) return false;
        msl.replace(at, position.size(), "[[position, invariant]];");
    }
    if (stage == SLANG_STAGE_COMPUTE) {
        bool tables = false;
        for (auto &b : bindings) {
            if (b.resource_kind < 5) continue;
            b.metal_index = next[0]++;
            if (!rayTable(msl, b)) return false;
            tables = true;
        }
        if (tables) msl.insert(0, "template<typename T> struct SglRayEntry { T inner; };\n");
        // Slang's helper maps the opacity flags but omits ACCEPT_FIRST_HIT.
        constexpr std::string_view params = "raytracing::intersection_params params;";
        constexpr std::string_view accept = "\n                params.accept_any_intersection((flags & 4u) != 0u);";
        for (size_t at = 0; (at = msl.find(params, at)) != std::string::npos; at += accept.size()) {
            at += params.size();
            msl.insert(at, accept);
        }
    }
    return true;
}

// Store definitions in one mutable string so their pointers stay valid through createSession.
bool macros(std::string &lines, std::vector<slang::PreprocessorMacroDesc> &defs) {
    for (char *line = lines.data(); *line;) {
        char *end = std::strchr(line, '\n');
        if (end) *end = 0;
        char *value = std::strchr(line, '=');
        if (!value || value == line || defs.size() == 32) return false;
        *value++ = 0;
        for (char *p = line; *p; ++p) {
            if (!((*p >= 'a' && *p <= 'z') || (*p >= 'A' && *p <= 'Z') ||
                  *p == '_' || (p != line && *p >= '0' && *p <= '9'))) return false;
        }
        char *tail;
        if (!*value || std::strlen(value) >= 64 || !std::isfinite(std::strtod(value, &tail)) || *tail)
            return false;
        for (auto &def : defs)
            if (!std::strcmp(def.name, line)) return false;
        defs.push_back({line, value});
        if (!end) break;
        line = end + 1;
    }
    return true;
}

struct MslHash {
    uint64_t a = 14695981039346656037ULL;
    uint64_t b = 1099511628211ULL ^ 0x9e3779b97f4a7c15ULL;
    void feed(const void *data, size_t n) {
        const auto *p = static_cast<const uint8_t *>(data);
        for (size_t i = 0; i < n; ++i) {
            a = (a ^ p[i]) * 1099511628211ULL;
            b = (b ^ static_cast<uint64_t>(p[i] + (i & 255u))) * 0x100000001b3ULL;
            b ^= b >> 33;
        }
    }
    void feedStr(const char *s) {
        size_t n = s ? std::strlen(s) : 0;
        feed(&n, sizeof(n));
        if (n) feed(s, n);
    }
};

std::string mslCacheDir() {
    const char *env = std::getenv("SGL_PIPELINE_CACHE");
    if (env && (!*env || !std::strcmp(env, "0") || !std::strcmp(env, "off"))) return {};
    if (env) {
        // The override names the binary archive file. Keep MSL beside it.
        std::string file(env);
        auto slash = file.find_last_of('/');
        return slash == std::string::npos ? "msl" : file.substr(0, slash + 1) + "msl";
    }
    const char *home = std::getenv("HOME");
    if (!home || !*home) return {};
    return std::string(home) + "/.cache/sgl-blood/msl";
}

void ensureDir(const std::string &path) {
    for (size_t i = 1; i < path.size(); ++i) {
        if (path[i] == '/') ::mkdir(path.substr(0, i).c_str(), 0755);
    }
    ::mkdir(path.c_str(), 0755);
}

struct MslCacheHeader {
    uint32_t magic;
    uint32_t version;
    uint32_t engine_layout;
    uint32_t workgroup_size[3];
    uint32_t bindings_len;
    uint32_t msl_len;
};
constexpr uint32_t MSL_CACHE_MAGIC = 0x4D534C43u; // "MSLC"
constexpr uint32_t MSL_CACHE_VERSION = 2u;

std::string mslCacheFile(const uint8_t *src, size_t len, uint32_t stage, const char *entry, const char *overrides) {
    std::string dir = mslCacheDir();
    if (dir.empty()) return {};
    MslHash h;
    uint32_t v = MSL_CACHE_VERSION;
    h.feed(&v, sizeof(v));
    h.feedStr(compiler().buildTag.c_str());
    h.feed(&stage, sizeof(stage));
    h.feedStr(entry);
    h.feedStr(overrides ? overrides : "");
    h.feed(&len, sizeof(len));
    h.feed(src, len);
    char name[48];
    std::snprintf(name, sizeof(name), "/%016llx%016llx.sglmsl",
                  static_cast<unsigned long long>(h.a), static_cast<unsigned long long>(h.b));
    return dir + name;
}

bool loadMslCache(const std::string &path, SglMslResult *out) {
    if (path.empty()) return false;
    FILE *f = std::fopen(path.c_str(), "rb");
    if (!f) return false;
    MslCacheHeader hdr{};
    bool ok = std::fread(&hdr, sizeof(hdr), 1, f) == 1 &&
              hdr.magic == MSL_CACHE_MAGIC && hdr.version == MSL_CACHE_VERSION &&
              hdr.bindings_len <= 1024 && hdr.msl_len > 0 && hdr.msl_len <= (16u << 20);
    if (ok) {
        if (hdr.bindings_len) {
            out->bindings = static_cast<SglMslBinding *>(std::malloc(hdr.bindings_len * sizeof(SglMslBinding)));
            ok = out->bindings && std::fread(out->bindings, sizeof(SglMslBinding), hdr.bindings_len, f) == hdr.bindings_len;
        }
        if (ok) {
            out->msl_source = static_cast<char *>(std::malloc(hdr.msl_len + 1));
            ok = out->msl_source && std::fread(out->msl_source, 1, hdr.msl_len, f) == hdr.msl_len;
            if (ok) out->msl_source[hdr.msl_len] = 0;
        }
        if (ok) {
            out->entry_name = strdup("sglMain");
            ok = out->entry_name != nullptr;
        }
    }
    std::fclose(f);
    if (!ok) {
        sgl_msl_free(out);
        return false;
    }
    out->engine_layout = hdr.engine_layout;
    for (int i = 0; i < 3; ++i) out->workgroup_size[i] = hdr.workgroup_size[i];
    out->bindings_len = hdr.bindings_len;
    out->msl_len = hdr.msl_len;
    return true;
}

void saveMslCache(const std::string &path, const SglMslResult *res) {
    if (path.empty() || !res || !res->msl_source || !res->msl_len) return;
    auto slash = path.find_last_of('/');
    if (slash != std::string::npos) ensureDir(path.substr(0, slash));
    std::string tmp = path + ".tmp." + std::to_string(::getpid());
    FILE *f = std::fopen(tmp.c_str(), "wb");
    if (!f) return;
    MslCacheHeader hdr{};
    hdr.magic = MSL_CACHE_MAGIC;
    hdr.version = MSL_CACHE_VERSION;
    hdr.engine_layout = res->engine_layout;
    for (int i = 0; i < 3; ++i) hdr.workgroup_size[i] = res->workgroup_size[i];
    hdr.bindings_len = static_cast<uint32_t>(res->bindings_len);
    hdr.msl_len = static_cast<uint32_t>(res->msl_len);
    bool ok = std::fwrite(&hdr, sizeof(hdr), 1, f) == 1 &&
              (!hdr.bindings_len || std::fwrite(res->bindings, sizeof(SglMslBinding), hdr.bindings_len, f) == hdr.bindings_len) &&
              std::fwrite(res->msl_source, 1, hdr.msl_len, f) == hdr.msl_len;
    if (std::fclose(f) != 0) ok = false;
    if (!ok || ::rename(tmp.c_str(), path.c_str()) != 0) ::unlink(tmp.c_str());
}
} // namespace

extern "C" void sgl_msl_free(SglMslResult *result) {
    if (!result) return;
    std::free(result->msl_source);
    std::free(result->entry_name);
    std::free(result->error);
    std::free(result->bindings);
    *result = {};
}

extern "C" uint32_t sgl_slang_available() {
    return compiler().global.get() != nullptr;
}

extern "C" uint32_t sgl_slang_to_msl(const uint8_t *src, size_t len, uint32_t stage,
                                     const char *entry, const char *overrides, SglMslResult *out) {
    if (!out) return 0;
    *out = {};
    try {
        if (!src || !len || !entry || !*entry || std::memchr(src, 0, len))
            return fail(out, "invalid Slang source or entry point");
        SlangStage kind;
        switch (stage) {
            case 1: kind = SLANG_STAGE_VERTEX; break;
            case 2: kind = SLANG_STAGE_FRAGMENT; break;
            case 4: kind = SLANG_STAGE_COMPUTE; break;
            default: return fail(out, "invalid Slang stage");
        }
        if (!sgl_slang_available()) return fail(out, "Slang compiler unavailable (set SGL_SLANG_LIB)");
        std::string source(reinterpret_cast<const char *>(src), len);
        auto header = std::string_view(source).substr(0, source.find_first_of("\r\n"));
        bool columnMajor = header == "//sgl:slang column-major" || header == "//sgl:slang metal column-major";
        bool gridCount = header == "//sgl:slang metal grid";
        bool engine = gridCount || header == "//sgl:slang metal" || header == "//sgl:slang metal column-major";
        if (!columnMajor && header != "//sgl:slang" && !engine)
            return fail(out, "invalid Slang source header");
        std::string lines(overrides ? overrides : "");
        std::vector<slang::PreprocessorMacroDesc> defs;
        if (!macros(lines, defs)) return fail(out, "invalid Slang overrides");

        std::string cachePath = mslCacheFile(src, len, stage, entry, overrides);
        if (loadMslCache(cachePath, out)) return 1;
        out->engine_layout = engine;

        auto &api = compiler();
        // Slang global sessions and their children require external synchronization.
        std::lock_guard<std::mutex> lock(api.mutex);
        slang::CompilerOptionEntry option{};
        option.name = slang::CompilerOptionName::Capability;
        option.value.intValue0 = api.metal31;
        slang::TargetDesc targets[2]{};
        targets[0].format = SLANG_METAL;
        targets[0].compilerOptionEntries = &option;
        targets[0].compilerOptionEntryCount = 1;
        targets[1].format = SLANG_SPIRV;
        slang::SessionDesc desc{};
        if (columnMajor) desc.defaultMatrixLayoutMode = SLANG_MATRIX_LAYOUT_COLUMN_MAJOR;
        desc.targets = targets;
        desc.targetCount = 2;
        desc.preprocessorMacros = defs.data();
        desc.preprocessorMacroCount = defs.size();
        ComPtr<slang::ISession> session;
        if (SLANG_FAILED(api.global->createSession(desc, session.writeRef())))
            return fail(out, "cannot create Slang session");

        ComPtr<slang::IBlob> diag, code;
        auto module = api.loadModule(session, source, overrides ? overrides : "", diag.writeRef());
        if (!module) return fail(out, "cannot load Slang module", diag);
        ComPtr<slang::IEntryPoint> ep;
        if (SLANG_FAILED(module->findAndCheckEntryPoint(entry, kind, ep.writeRef(), diag.writeRef())))
            return fail(out, "invalid Slang entry point", diag);

        // One function per library. Explicitly rename it because Metal reserves
        // names such as "main" and Slang otherwise chooses a target-specific suffix.
        constexpr auto name = "sglMain";
        ComPtr<slang::IComponentType> renamed, linked;
        if (SLANG_FAILED(ep->renameEntryPoint(name, renamed.writeRef())) ||
            SLANG_FAILED(renamed->link(linked.writeRef(), diag.writeRef())))
            return fail(out, "cannot link Slang entry point", diag);
        // An explicit [shader] attribute can take precedence over the requested
        // stage in findAndCheckEntryPoint. Check the actual linked function.
        auto layout = reinterpret_cast<SlangReflection *>(linked->getLayout(0, diag.writeRef()));
        auto reflected = layout ? api.entryAt(layout, 0) : nullptr;
        if (!reflected) return fail(out, "missing Slang entry layout", diag);
        if (api.entryStage(reflected) != kind) return fail(out, "Slang entry point stage mismatch");
        if (SLANG_FAILED(linked->getEntryPointCode(0, 0, code.writeRef(), diag.writeRef())))
            return fail(out, "cannot generate Metal source", diag);
        std::vector<SglMslBinding> bindings;
        if (!reflectBindings(api, linked, layout, out->engine_layout && stage == 4, bindings))
            return fail(out, "unsupported Slang resource layout");
        std::string msl(static_cast<const char *>(code->getBufferPointer()), code->getBufferSize());
        if (out->engine_layout && !engineLayout(msl, kind, gridCount, bindings))
            return fail(out, "unsupported engine Metal layout");
        if (!bindings.empty()) {
            size_t bytes = bindings.size() * sizeof(SglMslBinding);
            out->bindings = static_cast<SglMslBinding *>(std::malloc(bytes));
            if (!out->bindings) return fail(out, "allocation failed");
            std::memcpy(out->bindings, bindings.data(), bytes);
            out->bindings_len = bindings.size();
        }
        if (stage == 4) {
            SlangUInt size[3] = {};
            api.groupSize(reflected, 3, size);
            for (int i = 0; i < 3; ++i) out->workgroup_size[i] = static_cast<uint32_t>(size[i]);
        }
        out->msl_source = strdup(msl.c_str());
        out->entry_name = strdup(name);
        if (!out->msl_source || !out->entry_name) return fail(out, "allocation failed");
        out->msl_len = std::strlen(out->msl_source);
        saveMslCache(cachePath, out);
        return 1;
    } catch (...) {
        return fail(out, "Slang translation failed");
    }
}
