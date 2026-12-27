// SPDX-License-Identifier: MIT OR Apache-2.0
// Dynamic dxcompiler.dll loader + disk-cached HLSL SM 6.6 -> signed DXIL compiler.
#define WIN32_LEAN_AND_MEAN
#define NOMINMAX
#include <windows.h>
#include <unknwn.h>
#include "shader_bridge.h"

#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <cwchar>
#include <direct.h>
#include <mutex>
#include <string>
#include <vector>

namespace {

// Minimal COM interface declarations for dxcompiler.dll (MIT/NCSA DirectXShaderCompiler ABI).
struct SglDxcBuffer {
    const void *Ptr;
    SIZE_T Size;
    UINT Encoding;
};

struct SglIDxcBlob : public IUnknown {
    virtual LPVOID STDMETHODCALLTYPE GetBufferPointer() = 0;
    virtual SIZE_T STDMETHODCALLTYPE GetBufferSize() = 0;
};

struct SglIDxcBlobUtf8 : public SglIDxcBlob {
    virtual LPCSTR STDMETHODCALLTYPE GetStringPointer() = 0;
    virtual SIZE_T STDMETHODCALLTYPE GetStringLength() = 0;
};

struct SglIDxcResult : public IUnknown {
    virtual HRESULT STDMETHODCALLTYPE GetStatus(HRESULT *pStatus) = 0;
    virtual HRESULT STDMETHODCALLTYPE GetResult(SglIDxcBlob **ppResult) = 0;
    virtual HRESULT STDMETHODCALLTYPE GetErrorBuffer(SglIDxcBlob **ppErrors) = 0;
    virtual BOOL STDMETHODCALLTYPE HasOutput(UINT32 dxcOutKind) = 0;
    virtual HRESULT STDMETHODCALLTYPE GetOutput(UINT32 dxcOutKind, REFIID iid, void **ppvObject, SglIDxcBlob **ppOutputName) = 0;
};

struct SglIDxcCompiler3 : public IUnknown {
    virtual HRESULT STDMETHODCALLTYPE Compile(
        const SglDxcBuffer *pSource, LPCWSTR *pArguments, UINT32 argCount,
        IUnknown *pIncludeHandler, REFIID riid, LPVOID *ppResult) = 0;
};

static const CLSID CLSID_SglDxcCompiler = {
    0x73e22d93, 0xe6ce, 0x47f3, {0xb5, 0xbf, 0xf0, 0x66, 0x4f, 0x39, 0xc1, 0xb0}};
static const IID IID_SglIDxcCompiler3 = {
    0x228b4687, 0x5a6a, 0x4730, {0x90, 0x0c, 0x97, 0x02, 0xb2, 0x20, 0x3f, 0x54}};
static const IID IID_SglIDxcResult = {
    0x58346cda, 0xdde7, 0x4497, {0x94, 0x61, 0x6f, 0x87, 0xaf, 0x5e, 0x06, 0x59}};
static const IID IID_SglIDxcBlob = {
    0x8ba5fb08, 0x5195, 0x40e2, {0xac, 0x58, 0x0d, 0x98, 0x9c, 0x3a, 0x01, 0x02}};

typedef HRESULT (WINAPI *DxcCreateInstanceFn)(REFCLSID rclsid, REFIID riid, LPVOID *ppv);

struct DxcLoader {
    std::mutex mutex;
    HMODULE dll = nullptr;
    HMODULE dxil_dll = nullptr;
    DxcCreateInstanceFn create_instance = nullptr;
    bool tried = false;

    bool ensure_loaded() {
        if (tried) return create_instance != nullptr;
        tried = true;
        // Load dxil.dll first if present so dxcompiler signs DXIL bytecode automatically.
        dxil_dll = LoadLibraryA("dxil.dll");
        if (const char *env = std::getenv("SGL_DXC_DLL")) {
            if (*env) dll = LoadLibraryA(env);
        }
        if (!dll) dll = LoadLibraryA("dxcompiler.dll");
        if (!dll) return false;
        create_instance = reinterpret_cast<DxcCreateInstanceFn>(
            reinterpret_cast<void *>(GetProcAddress(dll, "DxcCreateInstance")));
        return create_instance != nullptr;
    }
};

DxcLoader &dxc_loader() {
    static DxcLoader inst;
    return inst;
}

uint64_t fnv1a_64(const void *data, size_t len, uint64_t h = 14695981039346656037ULL) {
    const auto *p = static_cast<const uint8_t *>(data);
    for (size_t i = 0; i < len; ++i) {
        h ^= p[i];
        h *= 1099511628211ULL;
    }
    return h;
}

std::string dxil_cache_path(uint64_t key) {
    const char *env = std::getenv("SGL_PIPELINE_CACHE");
    if (env && (!*env || !std::strcmp(env, "0") || !std::strcmp(env, "off"))) return {};
    const char *base = std::getenv("LOCALAPPDATA");
    if (!base || !*base) base = std::getenv("TEMP");
    if (!base || !*base) return {};
    char dir[512];
    std::snprintf(dir, sizeof(dir), "%s\\sgl-blood", base);
    _mkdir(dir);
    std::snprintf(dir, sizeof(dir), "%s\\sgl-blood\\dxil", base);
    _mkdir(dir);
    char file[560];
    std::snprintf(file, sizeof(file), "%s\\%016llx.dxil", dir, static_cast<unsigned long long>(key));
    return file;
}

std::wstring widen(const char *s) {
    if (!s || !*s) return L"";
    int n = MultiByteToWideChar(CP_UTF8, 0, s, -1, nullptr, 0);
    if (n <= 1) return L"";
    std::wstring w(static_cast<size_t>(n - 1), L'\0');
    MultiByteToWideChar(CP_UTF8, 0, s, -1, w.data(), n);
    return w;
}

char *c_strdup(const char *s, size_t len) {
    char *p = static_cast<char *>(std::malloc(len + 1));
    if (!p) return nullptr;
    std::memcpy(p, s, len);
    p[len] = '\0';
    return p;
}
} // namespace

extern "C" void sgl_dxil_free(SglDxilResult *r) {
    if (!r) return;
    std::free(r->dxil_bytes);
    std::free(r->error);
    *r = {};
}

extern "C" uint32_t sgl_hlsl_to_dxil(const char *hlsl_source, size_t hlsl_len, uint32_t stage,
                                     const char *entry, const char *overrides, SglDxilResult *out) {
    return sgl_hlsl_to_dxil(hlsl_source, hlsl_len, stage, entry, overrides, out, false);
}

uint32_t sgl_hlsl_to_dxil(const char *hlsl_source, size_t hlsl_len, uint32_t stage,
                          const char *entry, const char *overrides, SglDxilResult *out, bool from_naga) {
    if (!out) return 0;
    *out = {};
    if (!hlsl_source || !hlsl_len || !entry || !*entry) {
        out->error = c_strdup("invalid HLSL input", 18);
        return 0;
    }

    const wchar_t *profile = stage == 1 ? L"vs_6_6" : stage == 2 ? L"ps_6_6" : stage == 4 ? L"cs_6_6" : nullptr;
    if (!profile) {
        out->error = c_strdup("invalid shader stage", 20);
        return 0;
    }

    // Naga 30 emits vector conditionals for WGSL select and integer division.
    // HLSL 2021 requires scalar conditions. Preserve it for native and Slang sources.
    const wchar_t *language = from_naga ? L"2018" : L"2021";
    uint64_t key = fnv1a_64(hlsl_source, hlsl_len);
    key = fnv1a_64(language, std::wcslen(language) * sizeof(wchar_t), key);
    key = fnv1a_64(&stage, sizeof(stage), key);
    key = fnv1a_64(entry, std::strlen(entry), key);
    if (overrides && *overrides) key = fnv1a_64(overrides, std::strlen(overrides), key);
    std::string cpath = dxil_cache_path(key);
    if (!cpath.empty()) {
        if (FILE *f = std::fopen(cpath.c_str(), "rb")) {
            if (std::fseek(f, 0, SEEK_END) == 0) {
                long sz = std::ftell(f);
                if (sz > 16 && sz < 32 * 1024 * 1024 && std::fseek(f, 0, SEEK_SET) == 0) {
                    uint8_t *buf = static_cast<uint8_t *>(std::malloc(static_cast<size_t>(sz)));
                    if (buf && std::fread(buf, 1, static_cast<size_t>(sz), f) == static_cast<size_t>(sz)) {
                        std::fclose(f);
                        out->dxil_bytes = buf;
                        out->dxil_len = static_cast<size_t>(sz);
                        return 1;
                    }
                    std::free(buf);
                }
            }
            std::fclose(f);
        }
    }

    auto &loader = dxc_loader();
    std::lock_guard<std::mutex> g(loader.mutex);
    if (!loader.ensure_loaded()) {
        out->error = c_strdup("dxcompiler.dll unavailable", 26);
        return 0;
    }

    SglIDxcCompiler3 *compiler = nullptr;
    if (FAILED(loader.create_instance(CLSID_SglDxcCompiler, IID_SglIDxcCompiler3, reinterpret_cast<void **>(&compiler))) ||
        !compiler) {
        out->error = c_strdup("failed to create IDxcCompiler3", 30);
        return 0;
    }

    std::wstring wentry = widen(entry);
    std::vector<std::wstring> owned_args;
    owned_args.push_back(L"-E");
    owned_args.push_back(wentry);
    owned_args.push_back(L"-T");
    owned_args.push_back(profile);
    owned_args.push_back(L"-O3");
    owned_args.push_back(L"-HV");
    owned_args.push_back(language);

    if (overrides && *overrides) {
        const char *p = overrides;
        while (*p) {
            const char *nl = std::strchr(p, '\n');
            std::string line = nl ? std::string(p, static_cast<size_t>(nl - p)) : std::string(p);
            if (!line.empty()) {
                owned_args.push_back(L"-D");
                owned_args.push_back(widen(line.c_str()));
            }
            if (!nl) break;
            p = nl + 1;
        }
    }

    std::vector<LPCWSTR> args;
    args.reserve(owned_args.size());
    for (const auto &a : owned_args) args.push_back(a.c_str());

    SglDxcBuffer src_buf{hlsl_source, hlsl_len, 65001 /* DXC_CP_UTF8 */};
    SglIDxcResult *res = nullptr;
    HRESULT hr = compiler->Compile(&src_buf, args.data(), static_cast<UINT32>(args.size()),
                                   nullptr, IID_SglIDxcResult, reinterpret_cast<void **>(&res));
    compiler->Release();
    if (FAILED(hr) || !res) {
        out->error = c_strdup("DXC Compile call failed", 23);
        return 0;
    }

    HRESULT status = E_FAIL;
    res->GetStatus(&status);
    if (FAILED(status)) {
        SglIDxcBlob *errs = nullptr;
        if (SUCCEEDED(res->GetErrorBuffer(&errs)) && errs && errs->GetBufferSize()) {
            out->error = c_strdup(static_cast<const char *>(errs->GetBufferPointer()), errs->GetBufferSize());
            errs->Release();
        } else {
            out->error = c_strdup("HLSL compilation failed", 23);
        }
        res->Release();
        return 0;
    }

    SglIDxcBlob *obj = nullptr;
    // DXC_OUT_OBJECT = 1
    hr = res->GetOutput(1, IID_SglIDxcBlob, reinterpret_cast<void **>(&obj), nullptr);
    if (FAILED(hr) || !obj) hr = res->GetResult(&obj);
    res->Release();
    if (FAILED(hr) || !obj || !obj->GetBufferSize()) {
        if (obj) obj->Release();
        out->error = c_strdup("empty DXIL object", 17);
        return 0;
    }

    size_t sz = obj->GetBufferSize();
    out->dxil_bytes = static_cast<uint8_t *>(std::malloc(sz));
    if (!out->dxil_bytes) {
        obj->Release();
        out->error = c_strdup("out of memory", 13);
        return 0;
    }
    std::memcpy(out->dxil_bytes, obj->GetBufferPointer(), sz);
    out->dxil_len = sz;
    obj->Release();

    if (!cpath.empty()) {
        std::string tmp = cpath + ".tmp";
        if (FILE *f = std::fopen(tmp.c_str(), "wb")) {
            bool ok = std::fwrite(out->dxil_bytes, 1, sz, f) == sz;
            std::fclose(f);
            if (ok) { std::remove(cpath.c_str()); std::rename(tmp.c_str(), cpath.c_str()); }
            else std::remove(tmp.c_str());
        }
    }
    return 1;
}
