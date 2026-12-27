# SPDX-License-Identifier: MIT OR Apache-2.0
"""Author one SGL retained renderer shader from a Slang module."""
from dataclasses import dataclass
import json
from pathlib import Path
import re
import subprocess
import tempfile

from .r3d_web_shader import CALLBACKS, web_callbacks
from .slang_checks import check_shader, check_uniform_layout, ir_functions


ROOT = Path(__file__).resolve().parents[1]
SLANG = ROOT / "pkg/r3d/shaders/slang"
INPUTS = {
    "texture2d": ("Texture2D", "uint2 p"),
    "texture2d-array": ("Texture2DArray", "uint3 p"),
    "texture3d": ("Texture3D", "uint3 p"),
    "buffer": ("Buffer", "uint p"),
    "ocean": ("Ocean", "float3 p, float spacing"),
}
GROUPS = {"material": 1, "glow": 3, "hdr": 1}
DEPTH = {"scene_depth_available", "scene_depth", "scene_depth_behind", "scene_volume_path"}


def _include(name):
    return (SLANG / f"{name}.slang").read_text(encoding="utf-8").replace("#pragma once", "")


def prelude(kind):
    """Only contract declarations go into the isolated compiler invocation."""
    if kind in ("material", "displacement"):
        depth = _include("ShaderSceneDepth").split("#ifndef SGL_SCENE_DEPTH")[1].split("#else")[0]
        return _include("ShaderTypes") + _include("ViewDepth") + _include("ShaderFilter") + depth
    context = _include(CALLBACKS[kind][0][3])
    if kind == "hdr":
        context += _include("ViewDepth") + """
float3 effect_color(float2 uv) { return 0.; }
float effect_view_depth(float2 uv) { return 0.; }
float effect_distance(float2 uv) { return 0.; }
float3 effect_normal(float2 uv) { return 0.; }
uint effect_mask(float2 uv) { return 0u; }
"""
    return context


@dataclass(frozen=True)
class Input:
    kind: str
    binding: int
    stages: int
    shades: bool


def _signature(slot, kind, vertex):
    result = "OceanSample" if kind == "ocean" else "float4"
    args = INPUTS[kind][1]
    if vertex:
        return f"{result} shader_vertex_{slot}(VertexContext ctx, {args})"
    return f"{result} shader_input_{slot}({args})"


def _common(kinds):
    text = ""
    if "ocean" in kinds:
        text += ("struct OceanSample { float3 displacement; float3 normal; "
                 "float2 slope; float folding; float foam; };\n")
    if "buffer" in kinds:
        # Use the identical shoreline transition in game surfaces and the waterline pass.
        basin = _include("BasinGrid")
        start = basin.index("float4 sgl_water_wave(")
        text += basin[start:basin.index("\n}", start) + 2] + "\n"
    return text


def _stubs(kind, kinds):
    text = _common(kinds)
    for slot, resource in enumerate(kinds):
        for vertex in ([False, True] if kind == "material" else [False]):
            signature = _signature(slot, resource, vertex)
            text += f"{signature} {{ return ({signature.split()[0]})0; }}\n"
    return text


def _reader(kind, index, group):
    resource, args = INPUTS[kind]
    field = f"sgl_field_{index}"
    storage = kind in ("buffer", "ocean")
    ty = "StructuredBuffer" if storage else resource
    decl = f"[[vk::binding({index}, {group})]] {ty}<float4> {field};\n"
    if kind == "ocean":
        return decl
    if kind == "buffer":
        return decl + f"""float4 {field}_read(uint p) {{
    uint count;
    __target_switch {{
        case metal: count = sgl_input_sizes[{index}] / 16u;
        default:
            uint stride;
            {field}.GetDimensions(count, stride);
    }}
    return {field}[min(p, count - 1u)];
}}
"""
    dims = "w, h" if kind == "texture2d" else "w, h, d"
    return decl + f"""float4 {field}_read({args}) {{
    uint {dims};
    {field}.GetDimensions({dims});
    return {field}[min(p, {args.split()[0]}({dims}) - 1u)];
}}
"""


def resource_source(kind, inputs):
    """Bind only reachable stages. A previous value is visible only to the vertex shader."""
    if not inputs:
        return ""
    kinds = [i.kind for i in inputs]
    text = _common(kinds)
    group = GROUPS[kind]
    if "ocean" in kinds:
        text += Path(__file__).with_name("r3d_ocean.slang").read_text(encoding="utf-8")
    if "buffer" in kinds:
        # Group 7 is virtual. Metal supplies storage lengths in bytes, indexed
        # by actual binding within a group. Other backends use GetDimensions.
        text += f"[[vk::binding({1 + group}, 7)]] StructuredBuffer<uint> sgl_input_sizes;\n"
    for slot, resource in enumerate(inputs):
        index = resource.binding
        ty = resource.kind
        text += _reader(ty, index, group)

        def read(binding):
            if ty == "ocean":
                return f"sgl_ocean_sample(sgl_field_{binding}, p, spacing)"
            return f"sgl_field_{binding}_read(p)"

        if resource.stages & 1:
            text += _reader(ty, index + 1, group)
            text += (f"{_signature(slot, ty, True)} {{\n"
                     f"    if (ctx.previous) return {read(index + 1)};\n"
                     f"    return {read(index)};\n}}\n")
        if resource.stages & 2:
            text += f"{_signature(slot, ty, False)} {{ return {read(index)}; }}\n"
    return text


def _fields(ir):
    """Map unique field keys back to their owning type, including repeated field names."""
    names = {key: name for name, key in re.findall(
        r'\[nameHint\("(\w+)"\)\]\nlet\s+(%\w+)\s+: _\s+= key', ir)}
    return {key: (owner, names[key])
            for owner, body in re.findall(
                r'\[nameHint\("(\w+)"\)\]\nstruct %\w+[^\n]*\n\{\n(.*?)^}', ir, re.M | re.S)
            for key in re.findall(r'\bfield\((%\w+),', body) if key in names}


def _reads(fields, body, functions):
    # Slang emits get_field for values and an address for mutable copies.
    # A plain assignment to the latter does not observe the previous value.
    reads = set(re.findall(r'\bget_field\(%\w+, (%\w+)\)', body))
    loaded = set(re.findall(r"\bload\((%\w+)\)", body))
    for callee, args in re.findall(r"\bcall (%\w+)\((.*)\)", body):
        if callee in functions:
            params = re.findall(r"\bparam %\w+\s+: (%?\w+)", functions[callee][2])
            loaded.update(arg for arg, ty in zip(args.split(", "), params) if ty != "OutParam")
    for element, ptr in reversed(re.findall(
            r"let\s+(%\w+).*?= getElementPtr\((%\w+),", body)):
        if element in loaded:
            loaded.add(ptr)
    reads.update(key for ptr, key in re.findall(
        r'let\s+(%\w+).*?= get_field_addr\(%\w+, (%\w+)\)', body) if ptr in loaded)
    return {fields[key] for key in reads if key in fields}


def _changes(body, fields, relevant):
    # Recognize pass-through, direct parameter edits and copy-and-edit. A
    # reconstructed struct or a result escaping through a helper can change
    # any field. Keep the conservative answer in those cases.
    arg = re.search(r"\bparam (%\w+)", body)[1]
    loads = dict(re.findall(r"\blet\s+(%\w+).*?= load\((%\w+)\)", body))
    for result in re.findall(r"\breturn_val\(([^)]+)\)", body):
        if result == arg:
            continue
        ptr = loads.get(result)
        if not ptr or re.findall(rf"\bstore\({ptr}, ([^)]+)\)", body) != [arg]:
            return True
        if re.search(rf"\bcall .*?[(, ]{ptr}\b", body):
            return True
        for field_ptr, key in re.findall(
                rf"\blet\s+(%\w+).*?= get_field_addr\({ptr}, (%\w+)\)", body):
            if relevant(fields[key][1]) and re.search(
                    rf"\b(?:store|swizzledStore|getElementPtr)\({field_ptr},|\bcall .*?[(, ]{field_ptr}\b", body):
                return True
    return False


def _analyze(kind, kinds, ir, derivatives):
    # Slang preserves column-major storage in native buffers but drops it
    # from the WGSL library. Even square matrices would read as transposed.
    # Check the resolved MatrixLayoutMode (SLANG_MATRIX_LAYOUT_COLUMN_MAJOR)
    # so this covers both column_major and the fourth matrix type argument.
    if re.search(r"\bMat\(\w+, \d+ : Int, \d+ : Int, 2 : Enum\(Int\)\)", ir):
        raise ValueError("column_major matrices are unsupported in R3D game shaders, use row_major")
    functions = {symbol: (name, signature, body)
                 for name, symbol, signature, body in ir_functions(ir)}
    fields = _fields(ir)
    if kind == "sky" and derivatives:
        raise ValueError("sky layers cannot take derivatives")
    aliases = {"glow": "glow_surface", "emission": "emission_surface", "displacement": "displace_vertex"}
    wrappers = ""
    calls = {1: set(), 2: set()}
    reads = {1: set(), 2: set()}
    outputs = {}

    def ir_type(ty):
        return f"Vec(Float, {ty[-1]} : Int)" if ty.startswith("float") else f"%{ty}"

    for callback in CALLBACKS[kind]:
        name, result, arg, context, params = callback
        entry = name
        if kind in aliases and not any(fn[0] == name for fn in functions.values()):
            entry = aliases[kind]
            wrappers += _wrapper(callback, entry)
        candidates = [symbol for symbol, fn in functions.items() if fn[0] == entry]
        signature = ", ".join(map(ir_type, callback[1:]))
        if len(candidates) != 1 or functions[candidates[0]][1] != signature:
            raise ValueError(f"expected {result} {name}({arg}, {context}, {params})")
        stage = 1 if name == "material_vertex" else 2
        outputs[stage] = functions[candidates[0]][2]
        seen = set()
        while candidates:
            symbol = candidates.pop()
            if symbol in seen or symbol not in functions:
                continue
            seen.add(symbol)
            callee, _, body = functions[symbol]
            calls[stage].add(callee)
            reads[stage].update(_reads(fields, body, functions))
            candidates.extend(re.findall(r"\bcall (%\w+)", body))
        if stage == 1 and calls[1] & DEPTH:
            raise ValueError("scene depth functions are unavailable in material_vertex")
        if (stage == 1 or kind == "emission") and seen & derivatives:
            raise ValueError(f"{entry} cannot take derivatives")

    material = kind == "material"
    surface = {field for owner, field in reads[2] if owner == "SurfaceContext"}
    contexts = {callback[3] for callback in CALLBACKS[kind]}
    animated = {stage: any(owner in contexts and field in ("time", "phase")
                           for owner, field in members)
                for stage, members in reads.items()}
    flags = {
        "may_coat": material and _changes(outputs[2], fields, lambda field: field == "clearcoat"),
        "reads_volume_path": "scene_volume_path" in calls[2],
        "reads_time": animated[1] or animated[2],
        "vertex_reads_time": animated[1],
        "reads_sun": bool(surface & {"sun_dir", "sun_color"}),
    }
    vertex_shades = material and (
        _changes(outputs[1], fields, lambda field: field != "position")
        or bool(surface & {"position", "view_depth", "position_dx", "position_dy", "world_pixel_size"}))
    inputs = []
    binding = 4 if material else 0
    for slot, resource in enumerate(kinds):
        current, vertex = f"shader_input_{slot}", f"shader_vertex_{slot}"
        if current in calls[1] or vertex in calls[2]:
            raise ValueError(f"input {slot}: use {vertex} in vertices and {current} in surfaces")
        stages = (1 if vertex in calls[1] else 0) | (2 if current in calls[2] else 0)
        if not stages:
            raise ValueError(f"input {slot}: no callback reads this resource")
        inputs.append(Input(resource, binding, stages, bool(stages & 2) or vertex_shades))
        binding += 1 + (stages & 1)
    if binding > 64:
        raise ValueError(f"input bindings require {binding} slots, limit 64")
    return inputs, flags, wrappers


def _wrapper(callback, target):
    name, result, arg, context, params = callback
    return (f"{result} {name}({arg} v, {context} c, {params} p) {{\n"
            f"    return {target}(v, c, p);\n}}\n")


def _native(kind, source):
    # Keep author helper names separate from globals in every renderer variant.
    callbacks = CALLBACKS[kind]
    params = callbacks[0][-1]
    wrappers = "".join(_wrapper(cb, f"sgl_game::{cb[0]}") for cb in callbacks)
    return (f"namespace sgl_game {{\n{source.rstrip()}\n}}\n"
            f"typedef sgl_game::{params} {params};\n{wrappers}")


def _entry_points(kind):
    if kind == "material":
        return """
[shader("vertex")]
float4 probe_vs(float4 x : POSITION) : SV_Position {
    MaterialVertex v = (MaterialVertex)0;
    VertexContext c = (VertexContext)0;
    v.position = x.xyz;
    c.previous = x.w > 0.;
    return float4(material_vertex(v, c, probe_params).position, 1.);
}
[shader("fragment")]
float4 probe_fs(float4 x : SV_Position) : SV_Target {
    MaterialSurface s = (MaterialSurface)0;
    SurfaceContext c = (SurfaceContext)0;
    c.pixel = x.xy;
    s.base_color = x;
    s = material_surface(s, c, probe_params);
    return s.base_color + float4(s.emission, s.clearcoat);
}
"""
    name, result, arg, context, _ = CALLBACKS[kind][0]
    expression = f"{name}(({arg})0, ({context})0, probe_params)"
    if kind in ("glow", "hdr"):
        return f'[shader("fragment")] {result} probe_fs() : SV_Target {{ return {expression}; }}'
    return f"""
[[vk::binding(2, 0)]] RWStructuredBuffer<{result}> probe_output;
[shader("compute")][numthreads(1, 1, 1)]
void probe_cs() {{ probe_output[0] = {expression}; }}
"""


@dataclass(frozen=True)
class Layout:
    size: int
    alignment: int
    fields: list


def _layout(kind, native, contract, slangc, directory):
    params = CALLBACKS[kind][0][-1]
    probe = f"""
[[vk::binding(0, 0)]] ConstantBuffer<{params}> probe_params;
[[vk::binding(1, 0)]] StructuredBuffer<{params}> probe_natural;
"""
    (directory / "native.slang").write_text(
        contract + native + probe + _entry_points(kind), encoding="utf-8")
    for target in ("spirv", "metal"):
        reflection = ["-reflection-json", "spirv.json"] if target == "spirv" else []
        process = subprocess.run(
            [slangc.resolve(), "native.slang", "-target", target, "-matrix-layout-row-major",
             "-o", f"native.{target}", *reflection],
            cwd=directory, capture_output=True, text=True)
        if process.returncode:
            raise ValueError(process.stderr.strip() or f"slangc exited with {process.returncode}")
    data = json.loads((directory / "spirv.json").read_text(encoding="utf-8"))
    resources = {p["name"]: p["type"] for p in data["parameters"]}
    uniform = resources["probe_params"]["elementType"]
    natural = resources["probe_natural"]["resultType"]
    check_uniform_layout(natural, uniform, params)
    size = natural["sizes"][0]
    maximum = {"sky": 96, "hdr": 256}.get(kind, 4096)
    if size["value"] > maximum:
        raise ValueError(f"{params} requires {size['value']} bytes, limit {maximum}")
    return Layout(size["value"], size["alignment"],
                  [(f["name"], f["binding"]["offset"], f["binding"]["size"])
                   for f in natural["fields"]])


@dataclass(frozen=True)
class Asset:
    kind: str
    slang: str
    web: str
    layout: Layout
    inputs: list
    flags: dict


def compile_shader(kind, source, kinds=(), *, slangc=ROOT / ".local/slang/bin/slangc"):
    if len(source.encode("utf-8")) > 1 << 20:
        raise ValueError("game shader exceeds 1 MiB")
    if kinds and kind not in GROUPS:
        raise ValueError(f"{kind} shaders do not accept resource inputs")
    if len(kinds) > 64:
        raise ValueError("at most 64 shader input bindings are available")
    scratch = ROOT / "out/r3d-author"
    scratch.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=scratch) as tmp:
        directory = Path(tmp)
        contract = prelude(kind)
        ir, derives = check_shader(source, contract + _stubs(kind, kinds),
                                   slangc=slangc, directory=directory)
        inputs, flags, aliases = _analyze(kind, kinds, ir, derives)
        module = resource_source(kind, inputs) + source + "\n" + aliases
        native = _native(kind, module)
        layout = _layout(kind, native, contract, slangc, directory)
        web = web_callbacks(kind, module, contract, slangc=slangc, directory=directory)
        return Asset(kind, native, web, layout, inputs, flags)
