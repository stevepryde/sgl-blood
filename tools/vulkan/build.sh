#!/bin/bash
# SPDX-License-Identifier: MIT OR Apache-2.0
# Build direct Vulkan 1.3 backend (Linux + Windows via MinGW/Zig or native gcc/clang).
set -euo pipefail
cd "$(dirname "$0")/../.."

out="${SGL_VULKAN_OUT:-$PWD/out/sgl-vulkan}"
mkdir -p "$out"
export CARGO_TARGET_DIR="${CARGO_TARGET_DIR:-$PWD/out/cargo}"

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

if [[ -z "${SGL_WGSL_LIB:-}" && "${SGL_SKIP_CARGO:-0}" != "1" ]]; then
    cargo build --manifest-path tools/wgsl/Cargo.toml --release --locked
fi

cflags=(-O2 -std=c11 -Wall -Wextra -Werror "${inc_flags[@]}")
cxxflags=(-O2 -std=c++17 -Wall -Wextra -Werror "${inc_flags[@]}")

if [[ "$target_os" == Linux ]]; then
    cflags+=(-D_GNU_SOURCE)
    win_src="pkg/host/window_linux.c"
    link_libs=(-ldl -lpthread -lm -lstdc++)
    slang_default="$slang/lib/libslang.so"
else
    win_src="pkg/host/window_win32.c"
    link_libs=(-luser32 -lgdi32 -lkernel32 -lws2_32 -luserenv -lntdll -lbcrypt -lsynchronization -lstdc++)
    slang_default="$slang/bin/slang.dll"
fi

tmp=$(mktemp -d "$out/build.XXXXXXXX")
trap 'rm -rf "$tmp"' EXIT

objects=()
for src in tools/vulkan/vk_host.c tools/vulkan/vk_resources.c tools/vulkan/vk_pipelines.c \
           tools/vulkan/vk_passes.c tools/vulkan/vk_accel.c "$win_src"; do
    obj="$tmp/$(basename "$src" .c).o"
    "$cc" "${cflags[@]}" -c "$src" -o "$obj"
    objects+=("$obj")
done

slang_flags=()
if [[ -f "$slang/include/slang.h" ]]; then
    slang_flags+=("-I$slang/include")
    if [[ -f "$slang_default" ]]; then
        slang_flags+=("-DSGL_SLANG_DEFAULT_LIB=\"$(cd "$(dirname "$slang_default")" && pwd -P)/$(basename "$slang_default")\"")
    fi
fi
"$cxx" "${cxxflags[@]}" "${slang_flags[@]}" \
    -c tools/vulkan/slang_bridge.cpp -o "$tmp/slang_bridge.o"
objects+=("$tmp/slang_bridge.o")

"$ar" rcs "$tmp/libsgl_vulkan.a" "${objects[@]}"
mv -f "$tmp/libsgl_vulkan.a" "$out/libsgl_vulkan.a"

if [[ ${1:-} == --lib-only ]]; then exit 0; fi

wgsl_lib="${SGL_WGSL_LIB:-$CARGO_TARGET_DIR/release/libsgl_wgsl.a}"
for test in vulkan_core_test vulkan_accel_test; do
    "$cc" "${cflags[@]}" "tools/vulkan/$test.c" "$out/libsgl_vulkan.a" "$wgsl_lib" "${link_libs[@]}" \
        -o "$out/$test"
done
