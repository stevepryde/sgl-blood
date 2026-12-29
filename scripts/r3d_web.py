# SPDX-License-Identifier: MIT OR Apache-2.0
"""Lower the R3D renderer side of the WebGPU callback ABI."""
from itertools import product
from pathlib import Path
import re
from tempfile import TemporaryDirectory

from .r3d_shaders import ray_targets, replace, source, web_overrides
from .shader_compiler import SHADERS
from .r3d_game import CALLBACKS, prelude
from .r3d_web_shader import strip_non_io_attributes


def game_slot(kind):
    # Mirror web_callbacks' imported declarations. The concrete uniform
    # record is owned by the game, so only a typed opaque value crosses here.
    callbacks = CALLBACKS[kind]
    params = callbacks[0][-1]
    slot = [f'__target_intrinsic(wgsl, "{params}") struct {params} {{ float4 sgl_placeholder; }};']
    for name, result, arg, context, _ in callbacks:
        slot.append(f'__target_intrinsic(wgsl, "{name}") {result} {name}({arg} v, {context} c, {params} p);')

    # Keep helpers reachable even when only the game calls them. Displacement
    # can receive the same two-callback library as a raster material.
    contract = re.sub(r"//[^\n]*", "", prelude(kind))
    for ty in re.findall(r"struct (\w+)\s*\{", contract):
        slot.append(f"export {ty} sgl_keep_{ty}({ty} v) {{ return v; }}")
    for result, name, args in re.findall(r"^(\w+) (\w+)\(([^)]*)\)\s*\{", contract, re.M):
        values = ", ".join(arg.split()[-1] for arg in args.split(",") if arg)
        slot.append(f"export {result} sgl_export_{name}({args}) {{ return {name}({values}); }}")
    return "\n".join(slot)


def callback_abi(wgsl, kind):
    params = CALLBACKS[kind][0][-1]
    # Undo Slang's std140 unpack of the stand-in. Game uniform layout was
    # checked against natural WGSL offsets by compile-r3d-shader.py.
    wgsl = replace(wgsl, rf"struct {params}_std140_\d+\s*\{{[^}}]+\}};", "")
    wgsl = re.sub(rf"\b{params}_std140_\d+\b", params, wgsl)
    wgsl = replace(wgsl, rf"{params}\( (\w+)\.sgl_placeholder_\d+ \)", r"\1",
                   2 if kind == "material" else 0)
    if kind == "emission":
        # The two-float clock is passed directly to the game function.
        wgsl = replace(wgsl, r"struct RayEmissionContext_std140_\d+\s*\{[^}]+\};", "")
        wgsl = replace(wgsl, r"sgl_bake_context : RayEmissionContext_std140_\d+", "sgl_bake_context : RayEmissionContext")
    # The renderer and the game are compiled separately, then linked in
    # one WGSL namespace. Give private declarations (including synthesized
    # constructors) a nonnumeric suffix that Slang's game names cannot have.
    # Leave entry points and specialization constants under their host names.
    names = {name: name + "_r3d" for name in re.findall(
        r"^(?:@\w+\([^)]*\) )*(?:fn|struct|const|alias|var(?:<[^>]+>)?) (\w+_\d+)\b", wgsl, re.M)}
    for entry in re.findall(r"@(?:vertex|fragment|compute)\s+(?:@workgroup_size\([^)]+\)\s+)?fn (\w+)", wgsl):
        names.pop(entry, None)
    # Restore public type, field and helper names shared with the game.
    for ty in re.findall(r"fn sgl_keep_(\w+)_\d+\(", wgsl):
        record = re.search(rf"struct ({ty}_\d+)\s*\{{([^}}]+)\}};", wgsl)
        names[record[1]] = ty
        for member in re.findall(r"(\w+_\d+) :", record[2]):
            names[member] = member.rsplit("_", 1)[0]
    wgsl = re.sub(r"fn sgl_keep_\w+\([^}]+\}\n", "", wgsl)
    for helper, public in re.findall(r"fn (sgl_export_(\w+)_\d+)\(", wgsl):
        names[helper] = public
    return re.sub(r"\b\w+_\d+\b", lambda m: names.get(m[0], m[0]), wgsl)


def compile_module(pack, module, kind, flags):
    args = ["-matrix-layout-row-major", "-no-mangle", "-line-directive-mode", "none", "-DSGL_WGSL"]
    args.extend("-DSGL_" + flag for flag in flags)
    with TemporaryDirectory(dir=SHADERS) as temp:
        if kind:
            Path(temp, "Game.slang").write_text(game_slot(kind), encoding="utf-8")
            args.extend(["-DSGL_GAME", "-I", temp])
        wgsl = pack.compile(source / (module + ".slang"), "wgsl", *args)
    if module == "SkyEnvironment":
        wgsl, _ = ray_targets(wgsl, None, (), "sky_environment_capture")
    if module == "DisplaceVertex":
        wgsl = replace(wgsl, r"@builtin\(local_invocation_id\) (grid_\d+)", r"@builtin(num_workgroups) \1")
    if module == "Raster":
        wgsl = strip_non_io_attributes(wgsl)
        # Only output positions carry invariant. Slang flattens fragment
        # positions into parameters, including when a struct is shared.
        wgsl = re.sub(r"(?m)^    @builtin\(position\)", "    @invariant @builtin(position)", wgsl)
        wgsl = re.sub(r"-> @builtin\(position\)", "-> @invariant @builtin(position)", wgsl)
        wgsl = re.sub(r"struct vertexInput_\d+\s*\{[^}]+\}",
                      lambda m: m[0].replace("@interpolate(flat) ", ""), wgsl)
    wgsl = wgsl.replace("rg32float, read_write", "rg32float, read")
    if "blended_bounce" in wgsl:
        wgsl = replace(wgsl, "blended_bounce : texture_storage_2d<rgba32float, read_write>",
                       "blended_bounce : texture_storage_2d<rgba16float, read>")
    wgsl = web_overrides(wgsl, module)
    return callback_abi(wgsl, kind) if kind else wgsl


def add(pack, key, pieces, game):
    if game:
        # WGSL declaration order is free. Split at the first function to
        # keep directives first and avoid duplicating the callback library.
        text = pieces[0]
        split = text.index("\nfn ")
        pack.add(key + "_before", text[:split])
        pack.add(key + "_after", [text[split:], *pieces[1:]])
    else:
        pack.add(key, pieces)


def raster(pack, scatter, extended, game, pull, depth):
    flags = [name for condition, name in ((scatter, "SCATTER"), (extended, "EXTENDED"),
             (pull, "PULL"), (depth, "SCENE_DEPTH")) if condition]
    base = "r3d_Raster" + "".join("_" + flag.lower() for flag in flags)
    wgsl = compile_module(pack, "Raster", "material" if game else None, flags)

    # Overrides alone cannot hide a statically used binding from WebGPU.
    # Each optional provider starts with its Slang fallback. Retain just
    # that branch for absent bindings, interning all intervening code once.
    guards = ("SGL_DETAIL", "MATERIAL_WET", "SGL_SHADOW_MASK", "SGL_CONTACT", "SGL_CAUSTICS", "SGL_WATER_FOG")
    pattern = r"(?ms)^    if\(!(" + "|".join(guards) + r")\)\n    \{\n(.*?)^    \}\n.*?(?=^\})"
    pieces = []
    start = 0
    for match in re.finditer(pattern, wgsl):
        pieces.extend([wgsl[start:match.start()], (match[1], match[0], match[2])])
        start = match.end()
    pieces.append(wgsl[start:])
    if not pull and {item[0] for item in pieces[1::2]} != set(guards):
        raise ValueError(f"missing optional provider in {base}")

    modes = [("", ())]
    if not pull and not depth:
        modes.extend([("_mask", ("SGL_SHADOW_MASK",)), ("_contact", ("SGL_CONTACT",))])
        modes += [(key + "_caustics", (*active, "SGL_CAUSTICS")) for key, active in modes]
    if not pull and (depth or not (extended and game)):
        modes.append(("_fog", ("SGL_WATER_FOG",)))
    for suffix, active in modes:
        for modifier, extra in (("", ()), ("_wet", ("MATERIAL_WET",)), ("_detail", ("SGL_DETAIL", "MATERIAL_WET"))):
            enabled = active + extra
            chunks = pieces.copy()
            chunks[1::2] = [on if name in enabled else off for name, on, off in pieces[1::2]]
            add(pack, base + suffix + modifier, chunks, game)


def build(pack):
    for scatter, extended, game, pull in product((False, True), repeat=4):
        if pull and extended and not game:
            continue
        raster(pack, scatter, extended, game, pull, False)
        if extended and game and not pull:
            raster(pack, scatter, extended, game, pull, True)
    for module, kind in (("Glow", "glow"), ("Backdrop", "sky"), ("SkyEnvironment", "sky"),
                         ("HdrEffectPass", "hdr"), ("BakeEmission", "emission"), ("DisplaceVertex", "displacement")):
        add(pack, "r3d_" + module, [compile_module(pack, module, kind, ())], True)
    add(pack, "r3d_GlowWet", [compile_module(pack, "Glow", "glow", ("WET",))], True)
