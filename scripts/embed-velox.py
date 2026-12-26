# SPDX-License-Identifier: MIT OR Apache-2.0
"""Adapt Slang's whole-module output to Velox's pass layouts and WGSL style ABI."""
import ctypes
import re
import sys
from pathlib import Path

tmp, libs = map(Path, sys.argv[1:])
source = tmp.parent / "slang"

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


metal = (tmp / "velox.metal").read_text()
metal = re.sub(r"^(\[\[(?:vertex|fragment)\]\] \w+ (\w+)\(.*)(\)\n\{[\s\S]*?^\})",
               metal_entry, metal, flags=re.M)
metal = re.sub(r"^constant bool .*\[\[function_constant.*\nconstant bool (\w+) = .* : (\w+);",
               r"#ifndef \1\n#define \1 \2\n#endif", metal, flags=re.M)

# Slang numbers even public fields and helper functions under -no-mangle.
# Restore their source names without changing local temporaries or entry IO.
wgsl = (tmp / "velox.wgsl").read_text()
wgsl = re.sub(r"@id\(\d+\) override ", "override ", wgsl)
wgsl = wgsl.replace("linear_sampler", "linear").replace("weather_noise", "noise")
names = {}
for name, original in re.findall(r"^(?:fn|struct) ((\w+?)(?:_std\d+)?_\d+)\b", wgsl, re.M):
    if original not in ("vertexInput", "pixelInput", "pixelOutput"):
        names[name] = original
for body in re.findall(r"^struct \w+\n\{([^}]+)", wgsl, re.M):
    for field in re.findall(r"(\w+_\d+) :", body):
        names[field] = field.rsplit("_", 1)[0]
wgsl = re.sub(r"\b\w+_\d+\b", lambda m: names.get(m[0], m[0]), wgsl)
# Slang passes the storage-layout emitter copy by address. Styles take a value.
wgsl = wgsl.replace("ptr<function, Emitter>", "Emitter").replace("pulse(&(", "pulse((")

# Slang materializes the scene's light bounds in locals. Keep them constant
# so the validator can fold min(MAX_LIGHTS, LIGHT_COUNT) in lighting().
wgsl = re.sub(r"var (\w+ : u32 = \(\( (?:MAX_LIGHTS|LIGHT_COUNT)\)\);)", r"const \1", wgsl)


# The style budget includes loops inside called helpers. Slang emits the step
# before each continue and at the end of the body, sometimes via a temporary.
# Put it back in WGSL's continuing block so Naga sees a single counted step.
def counted_steps(match):
    body = match[0]
    body = re.sub(r"^( +)var (\w+) : ([iu]32) = (\w+) \+ \3\(1\);\n"
                  r"((?:\1\w+ = \w+;\n)*)\1\4 = \2;\n",
                  r"\5\1\4 = \4 + \3(1);\n", body, flags=re.M)
    body = re.sub(r"^( +)    (\w+) = \2 \+ [iu]32\(1\);\n((?:\1    \w+ = \w+;\n)*)\1\}",
                  r"\3\1    continuing { \2++; }\n\1}", body, flags=re.M)
    for counter in re.findall(r"continuing \{ (\w+)\+\+;", body):
        body = re.sub(rf"^ +{counter} = {counter} \+ [iu]32\(1\);\n(?= +continue;)",
                      "", body, flags=re.M)
    return body


wgsl = re.sub(r"^fn (?:visibility|wave|ripples|clouds|horizons|lighting)\(.*?^\}",
              counted_steps, wgsl, flags=re.M | re.S)

# Extract the generated callback definitions to append after the style boundary.
callbacks = re.findall(r"^\w+ (\w+)\(", (source / "style.slang").read_text(), re.M)
style = []
for name in callbacks:
    fn = re.search(rf"^fn {name}\(.*?^\}}\n", wgsl, re.M | re.S)
    style.append(fn[0])
    wgsl = wgsl[:fn.start()] + wgsl[fn.end():]
style = "\n".join(style)
wgsl = re.sub(r"\n{3,}", "\n\n", wgsl)

# Static constants are folded by Slang but are also available to custom styles.
constants = []
for path in sorted(source.glob("*.slang")):
    for value in re.findall(r"^static const \w+ (.*;)", path.read_text(), re.M):
        constants.append("const " + value.replace("float3(", "vec3f("))
wgsl = "\n".join(constants) + "\n" + wgsl

# Validate the assembled module, including game calls into built-in helpers.
header = """diagnostic(off, derivative_uniformity);
const GRID_WIDTH=840u; const SHADOW_SIZE=2048u;
const MAX_LIGHTS=64u; const MAX_EMITTERS=1024u;
const LIGHT_COUNT=1u; const EMITTER_COUNT=1u;
const HAS_WATER=true; const HAS_SPOT=true; const OUTPUT_SRGB=true;
const water_origin=vec2f(0); const sun=vec3f(0,1,0); const solar=vec3f(1);
const sx=vec3f(0,0,1); const sy=vec3f(1,0,0); const spot=vec3f(0);
const axis=vec3f(0,0,-1); const side=sy; const vertical=sun;
const spot_color=solar; const spot_power=1.f; const spot_range=10.f;
"""
library = "libsgl_wgsl.dylib" if sys.platform == "darwin" else "libsgl_wgsl.so"
validate = ctypes.CDLL(str(libs.resolve() / library)).sgl_validate
validate.argtypes = [ctypes.c_char_p, ctypes.c_size_t, ctypes.c_uint32]
validate.restype = ctypes.c_uint32
prefix = (header + wgsl).encode()
tour = Path("examples/velox/thalassa.blood").read_text().split('r#"')[1].split('"#')[0]
for name, body in [("default", style), ("Thalassa", tour)]:
    module = prefix + body.encode()
    result = validate(module, len(module), len(prefix))
    if result:
        raise SystemExit(f"Naga rejected Velox {name} style (sgl_validate: {result})")


def embed(file, *parts):
    with (tmp / file).open("w") as out:
        print("// Generated from slang/ by scripts/compile-slang-velox.sh.", file=out)
        print("namespace sgl.velox", file=out)
        for key, text in parts:
            text = re.sub(r"[ \t]+$", "", text, flags=re.M)
            print(f'\n{key}: str = r#"{text}"#', file=out)


embed("frame.blood", ("priv const WGSL_FRAME", wgsl), ("priv const MSL_FRAME", metal))
embed("style.blood", ("pub const DEFAULT_STYLE", style))
