// SPDX-License-Identifier: MIT OR Apache-2.0
#include "shader_bridge.h"
#include <slang.h>
#include <slang-com-ptr.h>

#include <cmath>
#include <cstdlib>
#include <cstring>
#include <dlfcn.h>
#include <mutex>
#include <string>
#include <vector>

namespace {
using Slang::ComPtr;

// The SDK's inline reflection helpers call exported functions directly. Resolve
// those through the same handle as the session factory to avoid a load command.
struct Compiler {
    std::mutex mutex;
    ComPtr<slang::IGlobalSession> global;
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
bool reflectBindings(Compiler &api, slang::IComponentType *linked, SlangReflection *metal,
                     uint8_t stage, SglMslResult *out) {
    auto unified = reinterpret_cast<SlangReflection *>(linked->getLayout(1));
    ComPtr<slang::IMetadata> metadata;
    if (!unified || SLANG_FAILED(linked->getEntryPointMetadata(0, 0, metadata.writeRef()))) return false;
    std::vector<SglMslBinding> bindings;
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
            if (size != 1 || api.typeSize(api.typeLayout(u), descriptor) != 1 ||
                binding > UINT32_MAX || group > UINT32_MAX) return false;
            uint8_t kind = k + 1;
            if (api.shape(api.type(type)) == SLANG_ACCELERATION_STRUCTURE) kind = 4;
            bindings.push_back({uint32_t(group), uint32_t(binding), stage, kind, 0, 0, uint32_t(index), 0});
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
    if (!bindings.empty()) {
        size_t bytes = bindings.size() * sizeof(SglMslBinding);
        out->bindings = static_cast<SglMslBinding *>(std::malloc(bytes));
        if (!out->bindings) return false;
        std::memcpy(out->bindings, bindings.data(), bytes);
        out->bindings_len = bindings.size();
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
} // namespace

extern "C" uint32_t sgl_slang_available() {
    return compiler().global.get() != nullptr;
}

extern "C" uint32_t sgl_slang_to_msl(const uint8_t *src, size_t len, uint32_t stage,
                                     const char *entry, const char *overrides, SglMslResult *out) {
    if (!out) return 0;
    *out = {};
    out->sizes_buffer_slot = -1;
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
        std::string lines(overrides ? overrides : "");
        std::vector<slang::PreprocessorMacroDesc> defs;
        if (!macros(lines, defs)) return fail(out, "invalid Slang overrides");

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
        desc.targets = targets;
        desc.targetCount = 2;
        desc.preprocessorMacros = defs.data();
        desc.preprocessorMacroCount = defs.size();
        ComPtr<slang::ISession> session;
        if (SLANG_FAILED(api.global->createSession(desc, session.writeRef())))
            return fail(out, "cannot create Slang session");

        ComPtr<slang::IBlob> diag, code;
        auto module = session->loadModuleFromSourceString("sgl", "sgl.slang", source.c_str(), diag.writeRef());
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
        if (!reflectBindings(api, linked, layout, stage, out))
            return fail(out, "unsupported Slang resource layout");
        if (stage == 4) {
            SlangUInt size[3] = {};
            api.groupSize(reflected, 3, size);
            for (int i = 0; i < 3; ++i) out->workgroup_size[i] = static_cast<uint32_t>(size[i]);
        }
        out->msl_source = strndup(static_cast<const char *>(code->getBufferPointer()), code->getBufferSize());
        out->entry_name = strdup(name);
        if (!out->msl_source || !out->entry_name) return fail(out, "allocation failed");
        out->msl_len = std::strlen(out->msl_source);
        return 1;
    } catch (...) {
        return fail(out, "Slang translation failed");
    }
}
