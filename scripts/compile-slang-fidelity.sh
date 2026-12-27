#!/bin/bash
# SPDX-License-Identifier: MIT OR Apache-2.0
# Regenerate the embedded FidelityFX passes with Slang 2026.24.2.
set -euo pipefail
cd "$(dirname "$0")/.."
dir=pkg/fidelity/shaders
tmp=$(mktemp -d "$dir/.slang.XXXXXXXX")
trap 'rm -rf "$tmp"' EXIT
python3 scripts/embed-fidelity.py "$tmp"
mv "$tmp"/*.blood "$dir/"
