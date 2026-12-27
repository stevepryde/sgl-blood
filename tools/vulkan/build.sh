#!/bin/bash
# SPDX-License-Identifier: MIT OR Apache-2.0
# Build direct Vulkan 1.3 backend (Linux + Windows via MinGW/Zig or native gcc/clang).
set -euo pipefail
cd "$(dirname "$0")/../.."

out="${SGL_VULKAN_OUT:-$PWD/out/sgl-vulkan}"
mkdir -p "$out"

cc="${CC:-clang}"
cxx="${CXX:-clang++}"
ar="${AR:-ar}"
slang="${SGL_SLANG_ROOT:-$PWD/.local/slang}"
vk_inc="${SGL_VULKAN_INC:-}"
target_os="${SGL_TARGET_OS:-$(uname -s)}"

inc_flags=()
if [[ -n "$vk_inc" ]]; then
    inc_flags+=("-I$vk_inc")
fi

cflags=(-O2 -std=c11 -Wall -Wextra -Werror "${inc_flags[@]}")
cxxflags=(-O2 -std=c++17 -Wall -Wextra -Werror -isystem "$slang/include")

if [[ "$target_os" == Linux ]]; then
    cflags+=(-D_GNU_SOURCE)
    win_src="pkg/host/window_linux.c"
    link_libs=(-ldl -lpthread -lm -lstdc++)
    slang_default="$slang/lib/libslang-compiler.so"
    if [[ ! -f "$slang_default" ]]; then slang_default="$slang/lib/libslang.so"; fi
else
    win_src="pkg/host/window_win32.c"
    link_libs=(-luser32 -lgdi32 -lkernel32 -lstdc++)
    slang_default="$slang/bin/slang-compiler.dll"
    if [[ ! -f "$slang_default" ]]; then slang_default="$slang/bin/slang.dll"; fi
fi

if [[ -f "$slang_default" ]]; then
    if [[ "$target_os" == Linux ]]; then
        slang_default="$(cd "$(dirname "$slang_default")" && pwd -P)/$(basename "$slang_default")"
    elif command -v cygpath >/dev/null; then
        slang_default="$(cygpath -am "$slang_default")"
    fi
    cxxflags+=("-DSGL_SLANG_DEFAULT_LIB=\"$slang_default\"")
fi

tmp=$(mktemp -d "$out/build.XXXXXXXX")
trap 'rm -rf "$tmp"' EXIT

tools/shaders/build.sh spirv "$tmp" "$cc"
objects=("$tmp/shader_index.o" "$tmp/shader_data.o")
for src in tools/vulkan/vk_host.c tools/vulkan/vk_resources.c tools/vulkan/vk_pipelines.c \
           tools/vulkan/vk_passes.c tools/vulkan/vk_accel.c "$win_src"; do
    obj="$tmp/$(basename "$src" .c).o"
    "$cc" "${cflags[@]}" -c "$src" -o "$obj"
    objects+=("$obj")
done

"$cxx" "${cxxflags[@]}" -c tools/slang/spirv.cpp -o "$tmp/spirv.o"
objects+=("$tmp/spirv.o")

"$ar" rcs "$tmp/libsgl_vulkan.a" "${objects[@]}"
mv -f "$tmp/libsgl_vulkan.a" "$out/libsgl_vulkan.a"

if [[ ${1:-} == --lib-only ]]; then exit 0; fi

for test in vulkan_core_test vulkan_accel_test; do
    "$cc" "${cflags[@]}" "tools/vulkan/$test.c" "$out/libsgl_vulkan.a" "${link_libs[@]}" \
        -o "$out/$test"
done
