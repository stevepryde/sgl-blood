#!/bin/bash
# SPDX-License-Identifier: MIT OR Apache-2.0
# Regenerate the embedded post-processing passes with Slang 2026.24.2.
set -euo pipefail
cd "$(dirname "$0")/.."
dir=pkg/post_fx/shaders
tmp=$(mktemp -d "$dir/.slang.XXXXXXXX")
trap 'rm -rf "$tmp"' EXIT
python3 scripts/embed-post-fx.py "$tmp"
mv "$tmp"/*.blood "$dir/"
