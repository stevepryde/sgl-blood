#!/usr/bin/env python3
# SPDX-License-Identifier: MIT OR Apache-2.0
"""Compile one Slang callback module to a Blood ShaderAsset factory for SGL R3D."""
import argparse
from pathlib import Path
import re
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from scripts.r3d_game import CALLBACKS, INPUTS, ROOT, compile_shader


def literal(text):
    if '"#' in text:
        raise ValueError('game source contains the Blood raw string terminator "#')
    return 'r#"' + re.sub(r"[ \t]+$", "", text, flags=re.M) + '"#'


def blood(asset, name, namespace, filename):
    prefix = "" if namespace == "sgl.r3d" else "sgl.r3d."
    layout = asset.layout
    lines = [
        "// SPDX-License-Identifier: MIT OR Apache-2.0",
        f"// Generated from {filename} by scripts/compile-r3d-shader.py.",
        f"namespace {namespace}", "",
        f"pub fn {name}() -> {prefix}ShaderAsset {{",
        f"    {prefix}ShaderAsset {{",
        f"        kind: .{asset.kind.capitalize()},",
        f"        slang: {literal(asset.slang)},",
        f"        web: {literal(asset.web)},",
        f"        layout: {prefix}ShaderParamsLayout {{",
        f"            size: {layout.size}, alignment: {layout.alignment},",
        "            fields: [",
    ]
    for field, offset, size in layout.fields:
        lines.append(f'                {prefix}ShaderParamField {{ name: "{field}", '
                     f'offset: {offset}, size: {size} }},')
    lines += ["            ]", "        },"]
    if asset.inputs:
        lines.append("        inputs: [")
        for item in asset.inputs:
            lines.append(f"            {prefix}ShaderInput {{ kind: .{INPUTS[item.kind][0]}, "
                         f"binding: {item.binding}, stages: {item.stages}, "
                         f"shades: {str(item.shades).lower()} }},")
        lines.append("        ],")
    for key, enabled in asset.flags.items():
        if enabled:
            lines.append(f"        {key}: true,")
    lines += ["    }", "}", ""]
    return "\n".join(lines)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("shader", type=Path)
    parser.add_argument("--kind", choices=CALLBACKS, required=True)
    parser.add_argument("--input", action="append", choices=INPUTS, default=[],
                        help="repeat once per shader resource, in slot order")
    parser.add_argument("--namespace", required=True)
    parser.add_argument("--name", required=True, help="public Blood function name")
    parser.add_argument("-o", "--output", type=Path, required=True)
    parser.add_argument("--slangc", type=Path, default=ROOT / ".local/slang/bin/slangc")
    args = parser.parse_args()
    for identifier in [args.name, *args.namespace.split(".")]:
        if not re.fullmatch(r"[A-Za-z_][A-Za-z_0-9]*", identifier):
            parser.error(f"invalid Blood identifier {identifier!r}")
    try:
        source = args.shader.read_text(encoding="utf-8")
        asset = compile_shader(args.kind, source, args.input, slangc=args.slangc)
        result = blood(asset, args.name, args.namespace, args.shader.name)
        args.output.write_text(result, encoding="utf-8")
    except (ValueError, OSError) as error:
        raise SystemExit(f"{args.shader}: {error}") from error


if __name__ == "__main__":
    main()
