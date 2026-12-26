// SPDX-License-Identifier: MIT OR Apache-2.0
// Windows Slang -> HLSL SM 6.6 runtime bridge for tools/d3d12.
#include "shader_bridge.h"
#include <cstdlib>
#include <cstring>

#if __has_include(<slang.h>)
#include <slang.h>
#include <slang-com-ptr.h>

#include <cmath>
#include <mutex>
#include <string>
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
        if (load("slang.dll")) return;
        load("slang-compiler.dll");
#else
        if (load("libslang.so")) return;
        load("libslang.dylib");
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
            profile = global->findProfile("sm_6_6");
            return true;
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

uint32_t fail(SglHlslResult *out, const char *msg, slang::IBlob *diag = nullptr) {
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
        if (!*value || std::strlen(value) >= 64 || !std::isfinite(std::strtod(value, &tail)) || *tail)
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

extern "C" uint32_t sgl_slang_d3d12_available(void) {
    return compiler().global.get() != nullptr;
}

extern "C" uint32_t sgl_slang_to_hlsl(const uint8_t *src, size_t len, uint32_t stage,
                                      const char *entry, const char *overrides, SglHlslResult *out) {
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
        if (!sgl_slang_d3d12_available())
            return fail(out, "Slang compiler unavailable (set SGL_SLANG_LIB)");

        std::string source(reinterpret_cast<const char *>(src), len);
        std::string lines(overrides ? overrides : "");
        std::vector<slang::PreprocessorMacroDesc> defs;
        if (!parseMacros(lines, defs)) return fail(out, "invalid Slang overrides");

        auto &api = compiler();
        std::lock_guard<std::mutex> lock(api.mutex);

        slang::TargetDesc target{};
        target.format = SLANG_HLSL;
        target.profile = api.profile;

        slang::SessionDesc desc{};
        desc.targets = &target;
        desc.targetCount = 1;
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
        if (!reflected || api.entryStage(reflected) != kind)
            return fail(out, "Slang entry point stage mismatch");

        if (SLANG_FAILED(linked->getEntryPointCode(0, 0, code.writeRef(), diag.writeRef())))
            return fail(out, "cannot generate HLSL", diag);

        if (stage == 4) {
            SlangUInt size[3] = {};
            api.groupSize(reflected, 3, size);
            for (int i = 0; i < 3; ++i) out->workgroup_size[i] = static_cast<uint32_t>(size[i]);
        }
        out->hlsl_len = code->getBufferSize();
        out->hlsl_source = c_strndup(static_cast<const char *>(code->getBufferPointer()), out->hlsl_len);
        out->entry_name = c_strdup(entry);
        if (!out->hlsl_source || !out->entry_name) {
            sgl_hlsl_free(out);
            return fail(out, "allocation failed");
        }
        return 1;
    } catch (...) {
        return fail(out, "Slang HLSL translation failed");
    }
}
#else
extern "C" uint32_t sgl_slang_d3d12_available(void) { return 0; }
extern "C" uint32_t sgl_slang_to_hlsl(const uint8_t *src, size_t len, uint32_t stage,
                                      const char *entry, const char *overrides, SglHlslResult *out) {
    (void)src; (void)len; (void)stage; (void)entry; (void)overrides;
    if (out) {
        *out = {};
        const char *msg = "Slang SDK headers not present at build time";
        out->error = static_cast<char *>(std::malloc(std::strlen(msg) + 1));
        if (out->error) std::strcpy(out->error, msg);
    }
    return 0;
}
#endif
