#!/bin/bash
# SPDX-License-Identifier: MIT OR Apache-2.0
# Regenerate all built-in Wave 5a–5e variants on a Metal host with Slang 2026.24.2.
set -euo pipefail
cd "$(dirname "$0")/.."
dir=pkg/r3d/shaders
mkdir -p out
tmp=$(mktemp -d "out/slang-r3d.XXXXXXXX")
trap 'rm -rf "$tmp"' EXIT
clang -fobjc-arc -framework Foundation -framework Metal scripts/compile-r3d-metal.m -o "$tmp/compile"
python3 scripts/embed-r3d.py "$tmp"
python3 scripts/embed-r3d-native.py "$tmp"
mkdir -p "$dir/generated"
mv "$tmp"/*.blood "$dir/generated/"
