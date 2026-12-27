# SPDX-License-Identifier: MIT OR Apache-2.0
"""Compile a Velox Slang style into a Blood module for all GPU backends."""
import argparse
import json
from pathlib import Path
import re
import subprocess
import tempfile

from slang_checks import check_shader, check_webgpu
from slang_source import native_source


ROOT = Path(__file__).resolve().parents[1]
SOURCE = ROOT / "pkg/velox/shaders/slang"

# metal_pipelines.m assigns consecutive indices per resource kind and stage,
# in pass_layout order followed by the material group. Slang emits the union
# of all resources on every entry. Keep only that pass's arguments and stores.
material = "mat albedo repeat_map bump orm"
view = "cam linear_sampler shadow_map cmp lamps probes"
layouts = {
    "screen": "", "sky": "cam", "caster": "cam mat", "vs": "cam mat",
    "shadow": "cam " + material,
    "irradiance": "cam shadow_map flux emitters",
    "reflected": view + " " + material,
    "forward": view + " planar secondary " + material,
    "ocean": "cam", "water": "cam linear_sampler shadow_map cmp planar scene coast",
    "billboard": "cam sprites", "particle": "cam",
    "gtao": "cam scene", "compose": "cam linear_sampler scene mist",
    "meter": "src_tex lin_sampler", "reduce_meter": "src_tex lin_sampler",
    "upsample": "src_tex lin_sampler", "display": "src_tex bloom_tex lin_sampler",
}


def metal_entry(match):
    signature, entry, stores = match.groups()
    resource = r", ([^()]+? (\w+) \[\[(buffer|texture|sampler)\()\d+\)\]\]"
    args = {name: (prefix, kind) for prefix, name, kind in re.findall(resource, signature)}
    signature = re.sub(resource, "", signature)
    slots = {"buffer": 0, "texture": 0, "sampler": 0}
    names = layouts[entry].split()
    for name in names:
        prefix, kind = args[name]
        signature += f", {prefix}{slots[kind]})]]"
        slots[kind] += 1
    stores = re.sub(r"^ +\(&kernelContext_\d+\)->(\w+) = \1;\n",
                    lambda m: m[0] if m[1] in names else "", stores, flags=re.M)
    return signature + stores


def compile_style(path, slangc, tmp):
    body = path.read_text(encoding="utf-8")
    prelude = (SOURCE / "style_api.slang").read_text(encoding="utf-8")
    # Count calls into weather helpers against the same work budget. Put them
    # last so diagnostics retain the line numbers of the authored style.
    weather = (SOURCE / "weather.slang").read_text(encoding="utf-8")
    check_shader(body + "\n" + weather, prelude, slangc=slangc, directory=tmp)

    # The temporary frame includes the chosen style beside it. All remaining
    # includes come from the shared renderer sources.
    frame = SOURCE / "frame.slang"
    (tmp / "frame.slang").write_bytes(frame.read_bytes())
    (tmp / "style.slang").write_text(body, encoding="utf-8")
    command = [slangc.resolve(), "frame.slang", "-I", SOURCE, "-matrix-layout-column-major",
               "-no-mangle", "-line-directive-mode", "none"]

    def compile_target(target, *options):
        output = tmp / f"velox.{target}"
        subprocess.run([*command, "-target", target, *options, "-o", output], cwd=tmp, check=True)
        return output.read_text(encoding="utf-8")

    # Whole-module reflection omits usage information. Ask Slang to resolve
    # each entry separately so indirect reads cannot escape its pass layout.
    for entry, resources in layouts.items():
        compile_target("wgsl", "-entry", entry, "-reflection-json", "pass.json")
        info = json.loads((tmp / "pass.json").read_text(encoding="utf-8"))
        for item in info["entryPoints"][0]["bindings"]:
            binding = item["binding"]
            if (binding["kind"] == "descriptorTableSlot" and binding["used"]
                    and item["name"] not in resources.split()):
                raise ValueError(f"{entry} cannot access {item['name']} in this pass")

    # The driver sets overrides by name. Metal uses preprocessor constants.
    wgsl = re.sub(r"@id\(\d+\) override ", "override ", compile_target("wgsl"))
    check_webgpu(wgsl)
    metal = compile_target("metal", "-capability", "metallib_3_1")
    metal = re.sub(r"^(\[\[(?:vertex|fragment)\]\] \w+ (\w+)\(.*)(\)\n\{[\s\S]*?^\})",
                   metal_entry, metal, flags=re.M)
    metal = re.sub(r"^constant bool .*\[\[function_constant.*\nconstant bool (\w+) = .* : (\w+);",
                   r"#ifndef \1\n#define \1 \2\n#endif", metal, flags=re.M)
    native = native_source(frame, column_major=True, includes={"style.slang": body})
    return {"wgsl": wgsl, "msl": metal, "slang": native}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("style", type=Path)
    parser.add_argument("--namespace", required=True)
    parser.add_argument("--name", required=True)
    parser.add_argument("--public", action="store_true")
    parser.add_argument("-o", "--output", type=Path, required=True)
    parser.add_argument("--slangc", type=Path, default=ROOT / ".local/slang/bin/slangc")
    args = parser.parse_args()
    scratch = ROOT / "out/velox-slang"
    scratch.mkdir(parents=True, exist_ok=True)
    try:
        with tempfile.TemporaryDirectory(dir=scratch) as tmp:
            parts = compile_style(args.style, args.slangc, Path(tmp))
    except (ValueError, OSError, subprocess.CalledProcessError) as error:
        raise SystemExit(f"{args.style}: {error}") from error

    access = "pub" if args.public else "priv"
    style = "Style" if args.namespace == "sgl.velox" else "sgl.velox.Style"
    with args.output.open("w", encoding="utf-8") as out:
        print(f"// Generated from {args.style.name} by scripts/embed-velox.py.", file=out)
        print(f"namespace {args.namespace}\n", file=out)
        print(f"{access} const {args.name}: {style} = {style} {{", file=out)
        for key, text in parts.items():
            text = re.sub(r"[ \t]+$", "", text, flags=re.M)
            print(f'    {key}: r#"{text}"#', file=out)
        print("}", file=out)


if __name__ == "__main__":
    main()
