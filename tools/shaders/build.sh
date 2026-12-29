#!/bin/bash
# SPDX-License-Identifier: MIT OR Apache-2.0
# Run from the engine root. The backend archives both objects with its driver.
set -euo pipefail
target=$1
tmp=$(cd "$2" && pwd)
cc=$3
shift 3
(unset BLOOD_CC BLOOD_DB; export SGL_BUILD_ROOT="$PWD"
 cd tools/shader_tool && blood run shaders.main --release -- pack "$target" --output "$tmp")
"$cc" -std=c11 -O2 -Wall -Wextra -Werror "$@" -I"$tmp" -c tools/shaders/assets.c -o "$tmp/shader_index.o"
"$cc" "$@" -I"$tmp" -c tools/shaders/assets.S -o "$tmp/shader_data.o"
