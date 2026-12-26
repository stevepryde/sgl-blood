#!/bin/bash
# SPDX-License-Identifier: MIT OR Apache-2.0
# Regenerate the embedded post-processing passes with Slang 2026.24.2.
set -euo pipefail
cd "$(dirname "$0")/.."
dir=pkg/post_fx/shaders
tmp=$(mktemp -d "$dir/.slang.XXXXXXXX")
trap 'rm -rf "$tmp"' EXIT
export CARGO_TARGET_DIR="${CARGO_TARGET_DIR:-$PWD/out/cargo}"
cargo build --manifest-path tools/wgsl/Cargo.toml --release --locked
python3 scripts/embed-post-fx.py "$tmp" "$CARGO_TARGET_DIR/release"
mv "$tmp"/*.blood "$dir/"
