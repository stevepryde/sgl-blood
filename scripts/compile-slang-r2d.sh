#!/bin/bash
# SPDX-License-Identifier: MIT OR Apache-2.0
# Regenerate the embedded shaders with Slang 2026.24.2.
set -euo pipefail
cd "$(dirname "$0")/.."
dir=pkg/r2d/shaders
tmp=$(mktemp -d "$dir/.slang.XXXXXXXX")
trap 'rm -rf "$tmp"' EXIT
# matrix_rows uploads the four columns of each view-projection matrix.
slangc=(.local/slang/bin/slangc -matrix-layout-column-major -no-mangle -line-directive-mode none)

for name in blit composite light sprite; do
    src=$dir/slang/$name.slang
    "${slangc[@]}" "$src" -target wgsl -o "$tmp/$name.wgsl"
    "${slangc[@]}" "$src" -target metal -capability metallib_3_1 -o "$tmp/$name.metal"
    key=$(echo "$name" | LC_ALL=C tr '[:lower:]' '[:upper:]')
    {
        echo "// Generated from slang/$name.slang by scripts/compile-slang-r2d.sh."
        echo 'namespace sgl.r2d'
        echo
        echo "priv fn source_$name(device: u64) -> str needs { sgl.gpu.Driver } {"
        echo "    match sgl.gpu.Driver.limit(device, 30) { 0 => WGSL_$key, 1 => MSL_$key, _ => SLANG_$key }"
        echo '}'
        echo
        printf 'priv const WGSL_%s: str = r#"' "$key"
        # WebGPU identifies overrides by name only when @id is absent.
        sed -E 's/^@id\([0-9]+\) override /override /; s/[[:blank:]]+$//' "$tmp/$name.wgsl"
        echo '"#'
        echo
        printf 'priv const MSL_%s: str = r#"//sgl:msl\n' "$key"
        # Raw MSL uses preprocessorMacros. Keep Slang's defaults for stages
        # compiled without overrides, including the sprite scene pipeline.
        awk '
            /^constant bool .*\[\[function_constant/ { next }
            /^constant bool .* = is_function_constant_defined/ {
                sub(/;$/, "")
                print "#ifndef " $3 "\n#define " $3 " " $NF "\n#endif"
                next
            }
            { sub(/[[:blank:]]+$/, ""); print }
        ' "$tmp/$name.metal"
        echo '"#'
        echo
        printf 'priv const SLANG_%s: str = r#"' "$key"
        python3 - "$src" <<'PY'
from pathlib import Path
import sys
from scripts.slang_source import native_source

print(native_source(Path(sys.argv[1]), column_major=True), end="")
PY
        echo '"#'
    } > "$tmp/$name.blood"
done
mv "$tmp"/*.blood "$dir/"
