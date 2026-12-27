#!/bin/bash
# SPDX-License-Identifier: MIT OR Apache-2.0
# Run from the engine root. The backend archives both objects with its driver.
set -euo pipefail
target=$1
tmp=$2
cc=$3
shift 3
python3 scripts/shaders.py "$target" --output "$tmp"
"$cc" -std=c11 -O2 -Wall -Wextra -Werror "$@" -I"$tmp" -c tools/shaders/assets.c -o "$tmp/shader_index.o"
"$cc" "$@" -I"$tmp" -c tools/shaders/assets.S -o "$tmp/shader_data.o"
