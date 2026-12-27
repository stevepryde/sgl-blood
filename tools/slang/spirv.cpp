// SPDX-License-Identifier: MIT OR Apache-2.0
// Shared Slang -> SPIR-V 1.5 runtime compiler for Vulkan and Direct3D 12.
#include "spirv.h"
#include <slang.h>
#include <slang-com-ptr.h>

#include <cmath>
#include <cstdlib>
#include <cstring>
#include <iterator>
#include <mutex>
#include <string>
#include <string_view>
#include <vector>

#ifdef _WIN32
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#else
#include <dlfcn.h>
#endif

namespace {
using Slang::ComPtr;

char *c_strndup(const char *s, size_t n) {
    char *p = static_cast<char *>(std::malloc(n + 1));
    if (!p) return nullptr;
    std::memcpy(p, s, n);
    p[n] = '\0';
    return p;
}

char *c_strdup(const char *s) { return c_strndup(s, std::strlen(s)); }

struct Compiler {
    std::mutex mutex;
    ComPtr<slang::IGlobalSession> global;
    SlangProfileID profile = SLANG_PROFILE_UNKNOWN;

    // The inline reflection helpers would require linking the Slang library.
    decltype(&spReflection_getEntryPointByIndex) entryAt = nullptr;
    decltype(&spReflectionEntryPoint_getStage) entryStage = nullptr;
    decltype(&spReflectionEntryPoint_getComputeThreadGroupSize) groupSize = nullptr;

    Compiler() {
        if (const char *path = std::getenv("SGL_SLANG_LIB")) {
            if (*path) load(path);
            return;
        }
#ifdef SGL_SLANG_DEFAULT_LIB
        if (load(SGL_SLANG_DEFAULT_LIB)) return;
#endif
#ifdef _WIN32
        if (load("slang-compiler.dll")) return;
        load("slang.dll");
#elif defined(__APPLE__)
        if (load("@rpath/libslang-compiler.dylib") || load("@rpath/libslang.dylib")) return;
        if (load("libslang-compiler.dylib")) return;
        load("libslang.dylib");
#else
        if (load("libslang-compiler.so")) return;
        load("libslang.so");
#endif
    }

    bool load(const char *path) {
#ifdef _WIN32
        HMODULE lib = LoadLibraryA(path);
        if (!lib) return false;
        auto sym = [lib](const char *name) -> void * {
            return reinterpret_cast<void *>(GetProcAddress(lib, name));
        };
        auto close = [lib]() { FreeLibrary(lib); };
#else
        void *lib = dlopen(path, RTLD_LOCAL | RTLD_NOW);
        if (!lib) return false;
        auto sym = [lib](const char *name) -> void * { return dlsym(lib, name); };
        auto close = [lib]() { dlclose(lib); };
#endif
        auto create = reinterpret_cast<decltype(&slang_createGlobalSession)>(sym("slang_createGlobalSession"));
        entryAt = reinterpret_cast<decltype(entryAt)>(sym("spReflection_getEntryPointByIndex"));
        entryStage = reinterpret_cast<decltype(entryStage)>(sym("spReflectionEntryPoint_getStage"));
        groupSize = reinterpret_cast<decltype(groupSize)>(sym("spReflectionEntryPoint_getComputeThreadGroupSize"));
        if (create && entryAt && entryStage && groupSize &&
            SLANG_SUCCEEDED(create(SLANG_API_VERSION, global.writeRef()))) {
            profile = global->findProfile("spirv_1_5");
            // Keep the library loaded for the lifetime of the global session.
            if (profile != SLANG_PROFILE_UNKNOWN) return true;
        }
        global.setNull();
        close();
        return false;
    }
};

Compiler &compiler() {
    static Compiler instance;
    return instance;
}

uint32_t fail(SglSpvResult *out, const char *msg, slang::IBlob *diag = nullptr) {
    if (diag && diag->getBufferSize())
        out->error = c_strndup(static_cast<const char *>(diag->getBufferPointer()), diag->getBufferSize());
    else
        out->error = c_strdup(msg);
    return 0;
}

bool parseMacros(std::string &lines, std::vector<slang::PreprocessorMacroDesc> &defs) {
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
        char *tail = nullptr;
        if (!*value || std::strlen(value) >= 64 || value[std::strspn(value, "+-.0123456789eE")] ||
            !std::isfinite(std::strtod(value, &tail)) || *tail)
            return false;
        for (auto &d : defs)
            if (!std::strcmp(d.name, line)) return false;
        defs.push_back({line, value});
        if (!end) break;
        line = end + 1;
    }
    return true;
}
} // namespace

extern "C" uint32_t sgl_slang_spirv_available(void) {
    return compiler().global.get() != nullptr;
}

extern "C" void sgl_spv_free(SglSpvResult *result) {
    if (!result) return;
    std::free(result->spv_words);
    std::free(result->entry_name);
    std::free(result->error);
    *result = {};
}

extern "C" uint32_t sgl_slang_to_spv(const uint8_t *src, size_t len, uint32_t stage,
                                     const char *entry, const char *overrides, SglSpvResult *out) {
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
        if (!sgl_slang_spirv_available())
            return fail(out, "Slang compiler unavailable (set SGL_SLANG_LIB)");

        std::string source(reinterpret_cast<const char *>(src), len);
        auto header = std::string_view(source).substr(0, source.find_first_of("\r\n"));
        bool columnMajor = header == "//sgl:slang column-major";
        if (!columnMajor && header != "//sgl:slang") return fail(out, "invalid Slang source header");
        std::string lines(overrides ? overrides : "");
        std::vector<slang::PreprocessorMacroDesc> defs;
        if (!parseMacros(lines, defs)) return fail(out, "invalid Slang overrides");

        auto &api = compiler();
        std::lock_guard<std::mutex> lock(api.mutex);

        // Keep the Vulkan entry name, but strip internal identifiers before
        // SPIRV-Cross generates HLSL for Direct3D.
        using Option = slang::CompilerOptionName;
        constexpr auto integer = slang::CompilerOptionValueKind::Int;
        constexpr slang::CompilerOptionEntry options[] = {
            {Option::EmitSpirvDirectly, {integer, 1}},
            {Option::VulkanUseEntryPointName, {integer, 1}},
            // A sampled Texture2D<uint4> can read R32_UINT or RG32_UINT.
            // Keep its format generic and honor explicit storage formats.
            {Option::DefaultImageFormatUnknown, {integer, 1}},
            {Option::Optimization, {integer, SLANG_OPTIMIZATION_LEVEL_NONE}},
            {Option::Obfuscate, {integer, 1}},
        };

        slang::TargetDesc target{};
        target.format = SLANG_SPIRV;
        target.profile = api.profile;

        slang::SessionDesc desc{};
        desc.targets = &target;
        desc.targetCount = 1;
        desc.compilerOptionEntries = options;
        desc.compilerOptionEntryCount = std::size(options);
        desc.defaultMatrixLayoutMode = columnMajor ? SLANG_MATRIX_LAYOUT_COLUMN_MAJOR : SLANG_MATRIX_LAYOUT_ROW_MAJOR;
        desc.preprocessorMacros = defs.data();
        desc.preprocessorMacroCount = static_cast<SlangInt>(defs.size());

        ComPtr<slang::ISession> session;
        if (SLANG_FAILED(api.global->createSession(desc, session.writeRef())))
            return fail(out, "cannot create Slang session");

        ComPtr<slang::IBlob> diag, code;
        auto module = session->loadModuleFromSourceString("sgl", "sgl.slang", source.c_str(), diag.writeRef());
        if (!module) return fail(out, "cannot load Slang module", diag);

        ComPtr<slang::IEntryPoint> ep;
        if (SLANG_FAILED(module->findAndCheckEntryPoint(entry, kind, ep.writeRef(), diag.writeRef())))
            return fail(out, "invalid Slang entry point", diag);

        ComPtr<slang::IComponentType> linked;
        if (SLANG_FAILED(ep->link(linked.writeRef(), diag.writeRef())))
            return fail(out, "cannot link Slang entry point", diag);

        auto layout = reinterpret_cast<SlangReflection *>(linked->getLayout(0, diag.writeRef()));
        auto reflected = layout ? api.entryAt(layout, 0) : nullptr;
        if (!reflected) return fail(out, "missing Slang entry layout", diag);
        if (api.entryStage(reflected) != kind)
            return fail(out, "Slang entry point stage mismatch");

        if (SLANG_FAILED(linked->getEntryPointCode(0, 0, code.writeRef(), diag.writeRef())))
            return fail(out, "cannot generate SPIR-V", diag);
        size_t bytes = code->getBufferSize();
        if (!bytes || (bytes % 4) != 0)
            return fail(out, "invalid SPIR-V output size");

        if (stage == 4) {
            SlangUInt size[3] = {};
            api.groupSize(reflected, 3, size);
            for (int i = 0; i < 3; ++i) out->workgroup_size[i] = static_cast<uint32_t>(size[i]);
        }
        out->spv_words = static_cast<uint32_t *>(std::malloc(bytes));
        out->entry_name = c_strdup(entry);
        if (!out->spv_words || !out->entry_name) {
            sgl_spv_free(out);
            return fail(out, "allocation failed");
        }
        std::memcpy(out->spv_words, code->getBufferPointer(), bytes);
        out->spv_len = bytes / 4;
        return 1;
    } catch (...) {
        return fail(out, "Slang SPIR-V translation failed");
    }
}
