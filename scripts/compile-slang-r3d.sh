#!/bin/bash
# SPDX-License-Identifier: MIT OR Apache-2.0
# Regenerate all built-in Wave 5a–5c variants on a Metal host with Slang 2026.24.2.
set -euo pipefail
cd "$(dirname "$0")/.."
dir=pkg/r3d/shaders
mkdir -p out
tmp=$(mktemp -d "out/slang-r3d.XXXXXXXX")
trap 'rm -rf "$tmp"' EXIT
export CARGO_TARGET_DIR="${CARGO_TARGET_DIR:-$PWD/out/cargo}"
cargo build --manifest-path tools/wgsl/Cargo.toml --release --locked
clang -fobjc-arc -framework Foundation -framework Metal scripts/compile-r3d-metal.m -o "$tmp/compile"
python3 scripts/embed-r3d.py "$tmp" "$CARGO_TARGET_DIR/release"
mkdir -p "$dir/generated"
mv "$tmp"/*.blood "$dir/generated/"
