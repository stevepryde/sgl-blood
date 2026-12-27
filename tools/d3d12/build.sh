#!/bin/bash
# SPDX-License-Identifier: MIT OR Apache-2.0
# Build direct D3D12 backend for Windows (MSYS2/MinGW/clang or Zig cross-compile).
set -euo pipefail
cd "$(dirname "$0")/../.."

out="${SGL_D3D12_OUT:-$PWD/out/sgl-d3d12}"
mkdir -p "$out"
export CARGO_TARGET_DIR="${CARGO_TARGET_DIR:-$PWD/out/cargo}"

cc="${CC:-clang}"
cxx="${CXX:-clang++}"
ar="${AR:-ar}"
slang="${SGL_SLANG_ROOT:-$PWD/.local/slang}"

if [[ -z "${SGL_WGSL_LIB:-}" && "${SGL_SKIP_CARGO:-0}" != "1" ]]; then
    cargo build --manifest-path tools/wgsl/Cargo.toml --release --locked
fi

cflags=(-O2 -std=c11 -Wall -Wextra -Werror)
cxxflags=(-O2 -std=c++17 -Wall -Wextra -Werror)

tmp=$(mktemp -d "$out/build.XXXXXXXX")
trap 'rm -rf "$tmp"' EXIT

objects=()
for src in tools/d3d12/d3d12_host.cpp tools/d3d12/d3d12_resources.cpp tools/d3d12/d3d12_pipelines.cpp \
           tools/d3d12/d3d12_passes.cpp tools/d3d12/d3d12_accel.cpp tools/d3d12/dxc_bridge.cpp; do
    obj="$tmp/$(basename "$src" .cpp).o"
    "$cxx" "${cxxflags[@]}" -c "$src" -o "$obj"
    objects+=("$obj")
done

"$cc" "${cflags[@]}" -c pkg/host/window_win32.c -o "$tmp/window_win32.o"
objects+=("$tmp/window_win32.o")

slang_flags=()
if [[ -f "$slang/include/slang.h" ]]; then
    slang_flags+=("-I$slang/include")
fi
"$cxx" "${cxxflags[@]}" "${slang_flags[@]}" -c tools/d3d12/slang_bridge.cpp -o "$tmp/slang_bridge.o"
objects+=("$tmp/slang_bridge.o")

"$ar" rcs "$tmp/libsgl_d3d12.a" "${objects[@]}"
mv -f "$tmp/libsgl_d3d12.a" "$out/libsgl_d3d12.a"

if [[ ${1:-} == --lib-only ]]; then exit 0; fi

wgsl_lib="${SGL_WGSL_LIB:-$CARGO_TARGET_DIR/release/libsgl_wgsl.a}"
for test in d3d12_core_test d3d12_accel_test; do
    "$cxx" "${cxxflags[@]}" "tools/d3d12/$test.cpp" "$out/libsgl_d3d12.a" "$wgsl_lib" \
        -ld3d12 -ldxgi -luser32 -lgdi32 -lkernel32 -lole32 -lws2_32 -luserenv -lntdll -lbcrypt -lsynchronization \
        -o "$out/$test.exe"
done
