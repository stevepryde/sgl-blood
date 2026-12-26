#!/bin/bash
# SPDX-License-Identifier: MIT OR Apache-2.0
# Regenerate the embedded Velox module with Slang 2026.24.2.
set -euo pipefail
cd "$(dirname "$0")/.."
dir=pkg/velox/shaders
tmp=$(mktemp -d "$dir/.slang.XXXXXXXX")
trap 'rm -rf "$tmp"' EXIT
slangc=(.local/slang/bin/slangc -matrix-layout-column-major -no-mangle -line-directive-mode none)
"${slangc[@]}" "$dir/slang/frame.slang" -target wgsl -o "$tmp/velox.wgsl"
"${slangc[@]}" "$dir/slang/frame.slang" -target metal -capability metallib_3_1 -o "$tmp/velox.metal"

export CARGO_TARGET_DIR="${CARGO_TARGET_DIR:-$PWD/out/cargo}"
cargo build --manifest-path tools/wgsl/Cargo.toml --release --locked
python3 scripts/embed-velox.py "$tmp" "$CARGO_TARGET_DIR/release"
mv "$tmp"/*.blood "$dir/"
