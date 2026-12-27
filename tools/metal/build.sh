#!/bin/bash
# SPDX-License-Identifier: MIT OR Apache-2.0
set -euo pipefail
cd "$(dirname "$0")/../.."
out="${SGL_METAL_OUT:-$PWD/out/sgl-metal}"
mkdir -p "$out"
export CARGO_TARGET_DIR="${CARGO_TARGET_DIR:-$PWD/out/cargo}"
if [[ -z "${SGL_WGSL_LIB:-}" && "${SGL_SKIP_CARGO:-0}" != "1" ]]; then
    cargo build --manifest-path tools/wgsl/Cargo.toml --release --locked
fi
flags=(-O2 -Wall -Wextra -Werror -mmacosx-version-min=15.0)
objc=(clang -std=c11 -fobjc-arc "${flags[@]}")
tmp=$(mktemp -d "$out/build.XXXXXXXX")
trap 'rm -rf "$tmp"' EXIT
objects=()
for source in tools/metal/metal_{host,resources,pipelines,passes,accel_fx}.m pkg/host/window_macos.m; do
    object="$tmp/$(basename "$source" .m).o"
    "${objc[@]}" -c "$source" -o "$object"
    objects+=("$object")
done
slang=${SGL_SLANG_ROOT:-"$PWD/.local/slang"}
if [[ -f "$slang/lib/libslang.dylib" ]]; then
    lib="$(cd "$slang/lib" && pwd -P)/libslang.dylib"
    flags+=("-DSGL_SLANG_DEFAULT_LIB=\"$lib\"")
fi
clang++ -std=c++17 "${flags[@]}" -I"$slang/include" \
    -c tools/metal/slang_bridge.cpp -o "$tmp/slang_bridge.o"
xcrun libtool -static -no_warning_for_no_symbols -o "$tmp/libsgl_metal.a" \
    "${objects[@]}" "$tmp/slang_bridge.o"
mv -f "$tmp/libsgl_metal.a" "$out/libsgl_metal.a"
if [[ ${1:-} == --lib-only ]]; then exit 0; fi
wgsl_lib="${SGL_WGSL_LIB:-$CARGO_TARGET_DIR/release/libsgl_wgsl.a}"
clang++ -std=c++17 -fobjc-arc "${flags[@]}" tools/metal/shader_bridge_test.mm \
    "$out/libsgl_metal.a" "$wgsl_lib" \
    -framework Metal -framework Foundation -o "$out/shader_bridge_test"
for test in metal_core_test metal_accel_test; do
    "${objc[@]}" "tools/metal/$test.m" "$out/libsgl_metal.a" "$wgsl_lib" -lc++ \
        -framework Metal -framework MetalFX -framework QuartzCore -framework Foundation -framework AppKit \
        -o "$out/$test"
done
