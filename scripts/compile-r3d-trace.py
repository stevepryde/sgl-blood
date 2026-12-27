#!/usr/bin/env python3
# SPDX-License-Identifier: MIT OR Apache-2.0
"""Compile a trusted Slang compute module to a Blood TraceStage factory."""
import argparse
import json
from pathlib import Path
import re
import subprocess
import tempfile

from slang_checks import check_uniform_layout, check_webgpu
from slang_source import native_parts

ROOT = Path(__file__).resolve().parents[1]
SLANG = ROOT / "pkg/r3d/shaders/slang"


def compile_stage(shader, slangc, directory):
    # Link all compute entries at once. The normal and observed pipelines
    # share one WebGPU module, with no hardware queries or bindless tables.
    (directory / "stage.slang").write_text(
        '#include "TraceStage.slang"\n#line 1 "authored.slang"\n' +
        shader.read_text(encoding="utf-8"), encoding="utf-8")

    def reflect(target, *options):
        process = subprocess.run(
            [slangc.resolve(), "stage.slang", "-I", SLANG, "-I", shader.resolve().parent,
             "-target", target, "-matrix-layout-row-major", "-no-mangle", "-line-directive-mode",
             "none", "-reflection-json", "stage.json", *options],
            cwd=directory, capture_output=True, text=True)
        if process.returncode:
            message = process.stderr.strip() or f"slangc exited with {process.returncode}"
            if "E00004" in message:
                message += '\nCheck that the module declares a [shader("compute")] entry point.'
            raise ValueError(message)
        return json.loads((directory / "stage.json").read_text(encoding="utf-8"))

    info = reflect("wgsl", "-DSGL_WGSL", "-o", "stage.wgsl")
    entries = info.get("entryPoints")
    if not entries or any(e["stage"] != "compute" for e in entries):
        raise ValueError('expected one or more [shader("compute")] entry points')
    sizes = "".join(f"//sgl:sizes {entry['name']} 1:2\n" for entry in entries)

    # The WebGPU driver passes named pipeline constants. @id would require
    # supplying numeric keys instead. Native Slang uses the same overrides
    # as preprocessor definitions, just like the renderer's built-in passes.
    web = (directory / "stage.wgsl").read_text(encoding="utf-8")
    check_webgpu(web)
    web = re.sub(r"@id\(\d+\) override ", "override ", web)

    uniforms = {p["name"]: p["type"]["elementType"] for p in info["parameters"]
                if p.get("binding", {}).get("space") == 3 and p["type"]["kind"] == "constantBuffer"}
    if uniforms:
        metal = reflect("metal", "-DSGL_NATIVE_METAL", "-capability", "metallib_3_1", "-no-codegen")
        for p in metal["parameters"]:
            name = p["name"]
            if name in uniforms:
                if p["type"]["kind"] != "constantBuffer":
                    raise ValueError(f"{name}: expected a uniform buffer on Metal")
                check_uniform_layout(p["type"]["elementType"], uniforms[name], name, metal=True)

    parts = native_parts(shader)
    next(parts)  # TracePaths chooses a native header for each device.
    return "".join(parts), web, sizes


def literal(text):
    if '"#' in text:
        raise ValueError('game source contains the Blood raw string terminator "#')
    return 'r#"' + re.sub(r"[ \t]+$", "", text, flags=re.M) + '"#'


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("shader", type=Path)
    parser.add_argument("--namespace", required=True)
    parser.add_argument("--name", required=True, help="public Blood function name")
    parser.add_argument("-o", "--output", type=Path, required=True)
    parser.add_argument("--slangc", type=Path, default=ROOT / ".local/slang/bin/slangc")
    args = parser.parse_args()
    for identifier in [args.name, *args.namespace.split(".")]:
        if not re.fullmatch(r"[A-Za-z_][A-Za-z_0-9]*", identifier):
            parser.error(f"invalid Blood identifier {identifier!r}")
    try:
        scratch = ROOT / "out/r3d-trace"
        scratch.mkdir(parents=True, exist_ok=True)
        with tempfile.TemporaryDirectory(dir=scratch) as tmp:
            slang, web, sizes = compile_stage(args.shader, args.slangc, Path(tmp))
        stage = "TraceStage" if args.namespace == "sgl.r3d" else "sgl.r3d.TraceStage"
        args.output.write_text(f"""// SPDX-License-Identifier: MIT OR Apache-2.0
// Generated from {args.shader.name} by scripts/compile-r3d-trace.py.
namespace {args.namespace}

pub fn {args.name}() -> {stage} {{
    {stage} {{
        slang: {literal(slang)},
        web: {literal(web)},
        metal_sizes: {literal(sizes)}
    }}
}}
""", encoding="utf-8")
    except (ValueError, OSError) as error:
        raise SystemExit(f"{args.shader}: {error}") from error


if __name__ == "__main__":
    main()
