# SPDX-License-Identifier: MIT OR Apache-2.0
"""Compile the structural R3D raster stages. Metal specializes their layouts."""
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import re

from .r3d_passes import blend, geometry, lit, pairs, refs, shade
from .r3d_shaders import metal_layout, replace


RASTER = Path(__file__).resolve().parents[1] / "pkg/r3d/shaders/slang/Raster.slang"


# A false predicate removes both the argument and its place in Metal's
# per-stage, per-resource-kind slot numbering.
optional = {
    (0, 31): "SGL_WATER_FOG", (0, 32): "SGL_WATER_FOG",
    (2, 25): "sgl_modifiers", (2, 26): "SGL_DETAIL", (2, 27): "SGL_DETAIL",
    (3, 8): "SGL_SHADOW_MASK", (3, 9): "SGL_SHADOW_MASK",
    (3, 12): "SGL_CONTACT", (3, 13): "SGL_CAUSTICS", (3, 14): "SGL_CAUSTICS",
}


def layout(entry, extended):
    vertex = entry.endswith("_vs")
    caster = entry.startswith(("shadow_", "scatter_local"))
    frame = "b0 b1" if vertex or caster else lit + " t27 s28"
    if entry == "source_vs":
        frame += " b31"
    if entry in blend:
        frame += " b31 t32"
    scene = "b0 b1 b3" if vertex else "b0 b1 b2"
    material = "b20 b21" if vertex else "b0 t1 t2 s3 t4 t5 b7 b20 b21 b25 t26 s27"
    if not vertex and extended:
        material += " t8 t9 t10 t11 t12 t13 t14 t15 t16 t17 t18 t19 t22 t23 t24"
    extra = ""
    if entry == "depth_vs" or entry.startswith(("shadow_pulled", "shadow_paired")):
        extra = "b0"
    if entry.startswith("ink_"):
        extra = "b20 b21" if vertex else "b21"
    if entry in blend or entry == "volume_second_exit_fs":
        extra = "t0 t1 b2" + (" t3 t4 t5 t6 t7 t10" if extended else "")
    if entry in shade:
        extra += " t8 b9 t12 b13 t14"

    slots = {}
    base = dict(b=0, t=0, s=0)
    offsets = dict(b=[], t=[], s=[])
    for group, row in enumerate([frame, scene, material, extra]):
        for slot in sorted(row.split(), key=lambda s: int(s[1:])):
            key = group, int(slot[1:])
            kind = slot[0]
            index = str(base[kind]) + "".join(f" + uint({flag})" for flag in offsets[kind])
            slots[key] = kind, index
            if key in optional:
                offsets[kind].append(optional[key])
            else:
                base[kind] += 1
    if entry in refs:
        # The driver binds the size table by explicit slot. Reserve one
        # after the largest possible layout so its metadata is invariant.
        slots[7, 0] = "b", str(base["b"] + len(offsets["b"]))
    return slots


def compact(msl, wgsl, entry, extended):
    bindings = {name: (int(g), int(b)) for b, g, name in re.findall(
        r"@binding\((\d+)\) @group\((\d+)\) var(?:<[^>]+>)? (\w+) :", wgsl)}
    slots = layout(entry, extended)
    header = "//sgl:msl\n"
    if entry in refs:
        bindings["sgl_sizes"] = 7, 0
        header += f"//sgl:sizes {entry} {slots[7, 0][1]} {refs[entry]}\n"

    conditional = {}

    def argument(match):
        name, kind = match.groups()
        key = bindings.pop(name)
        tag, index = slots[key]
        if tag != kind[0]:
            raise ValueError(f"wrong resource type for {name} in {entry}")
        attributes = f"{kind}({index})"
        if key in optional:
            conditional[name] = optional[key]
            attributes += f", function_constant({optional[key]})"
        return f"{name} [[{attributes}]]"

    stage = "vertex" if entry.endswith("_vs") else "fragment"
    signature = re.search(rf"\[\[{stage}\]\][^{{]+", msl)[0]
    pattern = r"(\w+) \[\[(buffer|texture|sampler)\(\d+\)\]\]"
    rewritten, count = re.subn(pattern, argument, signature)
    if bindings or count != len(re.findall(r"\[\[(?:buffer|texture|sampler)\(", msl)):
        raise ValueError(f"stage resource mismatch {entry}: {bindings.keys()}")

    # Slang omits flags unused by shader logic. The source vertex stage
    # still needs the water offset, and ink follows the modifier buffer.
    if "sgl_modifiers" in rewritten:
        rewritten = "constant bool sgl_modifiers = SGL_DETAIL || MATERIAL_WET;\n" + rewritten
    declarations = ""
    last = max(map(int, re.findall(r"function_constant\((\d+)\)", msl)), default=-1)
    for flag in ("SGL_WATER_FOG", "SGL_DETAIL", "MATERIAL_WET"):
        if flag in rewritten and f"fc_{flag} [[" not in msl:
            last += 1
            declarations += f"constant bool {flag} [[function_constant({last})]];\n"
    msl = msl.replace(signature, declarations + rewritten)
    for name, guard in conditional.items():
        msl = replace(msl, rf"    (\(&kernelContext_\d+\)->{name} = {name};)", rf"    if ({guard}) \1")
    return header + msl


def compile_stage(pack, job):
    entry, scatter, extended = job
    args = ["-matrix-layout-row-major", "-no-mangle", "-line-directive-mode", "none", "-entry", entry]
    if scatter:
        args.append("-DSGL_SCATTER")
    if extended:
        args.append("-DSGL_EXTENDED")
    if entry.startswith(("shadow_", "scatter_local", "depth_vs")):
        args.append("-DSGL_PULL")
    wgsl = pack.compile(RASTER, "wgsl", *args)
    msl = metal_layout(pack.compile(RASTER, "metal", *args, "-capability", "metallib_3_1"))
    if entry in blend:
        msl = replace(msl, r"texture2d<float, access::read_write> water_span",
                      "texture2d<float, access::read> water_span", expected=2 if "KernelContext_" in msl else 1)
    if entry.endswith("_vs"):
        msl = replace(msl, r"\[\[position\]\];", "[[position, invariant]];")
        # Indexed casters need DrawInstance locations before Slang's Metal
        # offset for the preceding float3 position.
        inputs = re.search(r"struct vertexInput_\d+\s*\{[^}]*\}", wgsl)[0]
        for loc, name in re.findall(r"@location\((\d+)\) (\w+) :", inputs):
            field = name.rsplit("_", 1)[0]
            msl = replace(msl, rf"({field}_\d+ )\[\[attribute\(\d+\)\]\]", rf"\1[[attribute({loc})]]")
    key = "r3d_Raster_" + entry + ("_scatter" if scatter else "") + ("_extended" if extended else "")
    return key, compact(msl, wgsl, entry, extended)


def build(pack):
    entries = sorted({entry for pair in pairs for entry in pair if entry})
    jobs = [(entry, scatter, extended) for entry in entries
            for scatter in range(int(entry.startswith("scatter_local")), 2)
            for extended in range(1 + int(entry in geometry))]
    with ThreadPoolExecutor(6) as pool:
        for key, msl in pool.map(lambda job: compile_stage(pack, job), jobs):
            pack.metal(key, msl, descriptor=False)
