# SPDX-License-Identifier: MIT OR Apache-2.0
"""Shared Slang checks, layouts and target lowering for Velox styles."""
import json
from pathlib import Path
import re
import subprocess
import tempfile

from .slang_checks import check_shader, check_webgpu
from .slang_source import native_parts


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


def metal_scene(prelude):
    """Expose the Slang scene getters as scalar Metal function constants."""
    lines = ["//sgl:msl", "#include <metal_stdlib>", "using namespace metal;"]
    # forward.slang reserves function constant 0 for the alpha_blend override.
    index = 1
    for kind, name in re.findall(r"^SCENE\((\w+), (\w+)\)", prelude, re.M):
        if kind in ("float2", "float3"):
            parts = [f"{name}_{i}" for i in range(int(kind[-1]))]
            for part in parts:
                lines.append(f"constant float {part} [[function_constant({index})]];")
                index += 1
            lines.append(f"constant {kind} {name} = {kind}({', '.join(parts)});")
        else:
            lines.append(f"constant {kind} {name} [[function_constant({index})]];")
            index += 1
    return "\n".join(lines) + "\n"


def compile_style(path, slangc, tmp, pack=None):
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
    args = ["-I", SOURCE, "-matrix-layout-column-major", "-no-mangle", "-line-directive-mode", "none"]

    def compile_target(target, *options):
        if pack:
            return pack.compile(tmp / "frame.slang", target, *args, *options)
        output = tmp / f"velox.{target}"
        subprocess.run([slangc.resolve(), "frame.slang", *args, "-target", target, *options,
                        "-o", output], cwd=tmp, check=True)
        return output.read_text(encoding="utf-8")

    # Whole-module reflection omits usage information. Ask Slang to resolve
    # each entry separately so indirect reads cannot escape its pass layout.
    for entry, resources in layouts.items():
        if pack:
            info = json.loads(compile_target("reflection", "-entry", entry))
        else:
            compile_target("wgsl", "-entry", entry, "-reflection-json", "pass.json")
            info = json.loads((tmp / "pass.json").read_text(encoding="utf-8"))
        for item in info["entryPoints"][0]["bindings"]:
            binding = item["binding"]
            if (binding["kind"] == "descriptorTableSlot" and binding["used"]
                    and item["name"] not in resources.split()):
                raise ValueError(f"{entry} cannot access {item['name']} in this pass")

    # The game CLI emits complete modules. Packs only need the selected target.
    parts = {}
    if not pack or pack.target == "web":
        wgsl = re.sub(r"@id\(\d+\) override ", "override ", compile_target("wgsl"))
        check_webgpu(wgsl)
        parts["wgsl"] = wgsl
    if not pack or pack.target == "metal":
        metal = compile_target("metal", "-capability", "metallib_3_1")
        metal = re.sub(r"^(\[\[(?:vertex|fragment)\]\] \w+ (\w+)\(.*)(\)\n\{[\s\S]*?^\})",
                       metal_entry, metal, flags=re.M)
        if pack:
            parts["msl"] = metal_scene(prelude) + metal
        else:
            # Custom styles still use the driver's MSL source and preprocessor overrides.
            parts["msl"] = re.sub(
                r"^constant bool .*\[\[function_constant.*\nconstant bool (\w+) = .* : (\w+);",
                r"#ifndef \1\n#define \1 \2\n#endif", metal, flags=re.M)
    if not pack or pack.target == "spirv":
        native = native_parts(frame, column_major=True, includes={"style.slang": body})
        parts["slang"] = native if pack else "".join(native)
    return parts


def build(pack):
    styles = {"velox_default": SOURCE / "style.slang"}
    if pack.examples:
        styles["velox_thalassa"] = ROOT / "examples/velox/thalassa.slang"
        if pack.target != "web":
            styles["scenario_velox_displace"] = ROOT / "examples/gpu_scenarios/velox/velox_displace.slang"
    scratch = ROOT / "out/velox-slang"
    scratch.mkdir(parents=True, exist_ok=True)
    for key, path in styles.items():
        with tempfile.TemporaryDirectory(dir=scratch) as tmp:
            parts = compile_style(path, pack.slangc, Path(tmp), pack)
            if pack.target == "metal":
                pack.metal(key, parts["msl"])
            else:
                pack.add(key, parts["wgsl" if pack.target == "web" else "slang"])
