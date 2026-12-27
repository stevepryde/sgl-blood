#!/bin/bash
# SPDX-License-Identifier: MIT OR Apache-2.0
# Build direct D3D12 backend for Windows (MSYS2/MinGW/clang or Zig cross-compile).
set -euo pipefail
cd "$(dirname "$0")/../.."

out="${SGL_D3D12_OUT:-$PWD/out/sgl-d3d12}"
mkdir -p "$out"

cc="${CC:-clang}"
cxx="${CXX:-clang++}"
ar="${AR:-ar}"
if [[ "$cxx" == */* && "$cxx" != /* && "$cxx" != ?:/* ]]; then cxx="$PWD/$cxx"; fi
slang=$(cd "${SGL_SLANG_ROOT:-.local/slang}" && pwd)
cross=$(cd "${SGL_SPIRV_CROSS_ROOT:-.local/spirv-cross}" && pwd)

cxxflags=(-O2 -std=c++17 -Wall -Wextra -Werror -isystem "$slang/include" -isystem "$cross")
if command -v cygpath >/dev/null; then
    dll=$(cygpath -am "$slang/bin/slang-compiler.dll")
    cxxflags+=("-DSGL_SLANG_DEFAULT_LIB=\"$dll\"")
fi

tmp=$(mktemp -d "$out/build.XXXXXXXX")
trap 'rm -rf "$tmp"' EXIT

tools/shaders/build.sh spirv "$tmp" "$cc"

# Use the backend's compiler for SPIRV-Cross, keeping strict warnings on SGL sources.
sources=("$PWD"/tools/d3d12/{d3d12_host,d3d12_resources,d3d12_pipelines,d3d12_passes,d3d12_accel}.cpp
         "$PWD"/tools/d3d12/{dxc_bridge,slang_bridge}.cpp "$PWD/tools/slang/spirv.cpp")
(
    cd "$tmp"
    printf '%s\0' "$cross"/spirv_{glsl,hlsl,cross,cfg,parser,cross_parsed_ir}.cpp |
        xargs -0 -P 4 -n 1 "$cxx" -O2 -std=c++17 -c
    printf '%s\0' "${sources[@]}" | xargs -0 -P 4 -n 1 "$cxx" "${cxxflags[@]}" -c
)
"$cc" -O2 -std=c11 -Wall -Wextra -Werror -c pkg/host/window_win32.c -o "$tmp/window_win32.o"

# Clang writes .o on MinGW, while Zig's Windows target writes .obj.
shopt -s nullglob
"$ar" rcs "$tmp/libsgl_d3d12.a" "$tmp"/*.o "$tmp"/*.obj
mv -f "$tmp/libsgl_d3d12.a" "$out/libsgl_d3d12.a"

if [[ ${1:-} == --lib-only ]]; then exit 0; fi

for test in d3d12_core_test d3d12_accel_test; do
    "$cxx" "${cxxflags[@]}" "tools/d3d12/$test.cpp" "$out/libsgl_d3d12.a" \
        -ld3d12 -ldxgi -luser32 -lgdi32 -lkernel32 -lole32 -o "$out/$test.exe"
done
