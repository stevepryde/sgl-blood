# SPDX-License-Identifier: MIT OR Apache-2.0
"""Build R2D, FidelityFX and Post FX assets for the selected host."""
import itertools
import re
from pathlib import Path

from .slang_source import native_parts


PKG = Path(__file__).resolve().parents[1] / "pkg"
FIDELITY = {
    "PrepareInputs": "prepare_inputs_pass",
    "LumaPyramid": "luma_pyramid_pass",
    "LumaTail": "luma_pyramid_pass",
    "ShadingChangePyramid": "shading_change_pyramid_pass",
    "ShadingChange": "shading_change_pass",
    "PrepareReactivity": "prepare_reactivity_pass",
    "LumaInstability": "luma_instability_pass",
    "Accumulate": "accumulate_pass",
    "AccumulateSharpen": "accumulate_pass",
    "Rcas": "rcas_pass",
    "DebugView": "debug_view_pass",
    "GenerateReactive": "autogen_reactive_pass",
    "Transfer": "depth",
    "ClearDepth": "depth",
}

DEPTH = "SSR_OPTION_INVERTED_DEPTH"
HALF = "SSR_OPTION_HALF_RESOLUTION"
COMPACT = "SSR_OPTION_COMPACT_FORMATS"
PREVIOUS = "SSR_OPTION_PREVIOUS_FRAME"
LISTS = "SSR_LISTS_HALF_RESOLUTION"
MASK = "SSR_ComputeStencilMaskAndExtractRoughness"

# Each entry specifies layout axes, then behavior constants. Only changes to
# resources, formats and entry points require another Slang compilation.
POST_FX = {
    "ComputeBlueNoiseTexture": (["BLUE_NOISE_COMPUTE"], []),
    "FullScreenTriangleVS": ([], []),
    "PostFXContext_ScreenTriangleVS": ([], []),
    "PostFXContext_CopyTexturePS": ([], []),
    "TemporalAA": (["MASKS"], []),
    "SSR_ComputeHierarchicalDepthBuffer": (["SSR_HIERARCHY_FIRST"], [DEPTH]),
    MASK: ([HALF, COMPACT], [DEPTH]),
    "SSR_ComputeIntersection": ([COMPACT], [DEPTH, HALF, PREVIOUS]),
    "SSR_ComputeDenoiserTiles": ([], [HALF]),
    "SSR_ComputeSpatialReconstruction": ([DEPTH], [HALF]),
    "SSR_ComputeTemporalAccumulation": ([COMPACT], [DEPTH]),
    "SSR_ComputeBilateralCleanup": ([], [DEPTH]),
}


def variants(axes):
    for values in itertools.product(*(range(3 if axis == "MASKS" else 2) for axis in axes)):
        yield dict(zip(axes, values))


def vertex(match):
    # Slang includes the entire module's argument table on both stages.
    # The fullscreen vertex stage has no visible resources.
    signature, body = match.groups()
    signature = re.sub(r", [^()\[]+? \[\[(?:buffer|texture|sampler)\(\d+\)\]\]", "", signature)
    body = re.sub(r"^ +\(&kernelContext_\d+\)->(\w+) = \1;\n", "", body, flags=re.M)
    return signature + body


def web_shader(pack, path, args, key, optional_formats):
    # Slang 2026.24.2 substitutes rgba32float for optional storage formats.
    if optional_formats:
        args.append("-Wno-31105")
    w = pack.compile(path, "wgsl", *args)
    # WebGPU identifies overrides by name only when @id is absent.
    w = re.sub(r"^@id\(\d+\) override ", "override ", w, flags=re.M)
    if key == "fidelity_LumaTail":
        # Slang lacks a read-only storage texture type. The split reduction
        # only reads mip 5 here. Restore the host view on both targets.
        old = "rw_spd_mip5 : texture_storage_2d<rgba32float, read_write>"
        if old not in w:
            raise ValueError("LumaTail WGSL rewrite did not match rw_spd_mip5 declaration")
        w = w.replace(old, "rw_spd_mip5 : texture_storage_2d<rgba16float, read>")
    if path.stem == "PostFXContext_ScreenTriangleVS":
        w = w.replace("fn screen(", "fn main(")
    if path.stem == "PostFXContext_CopyTexturePS":
        w = w.replace("fn copyColor(", "fn main(")
    if optional_formats:
        for var, fmt in [("g_OutputMask", "rg8unorm"), ("g_OutputSourceMotionDisagreement", "r8unorm"),
                         ("g_OutputVariance", "r16float"), ("g_NoiseXY", "rg8unorm"), ("g_NoiseZW", "rg8unorm")]:
            w = re.sub(rf"(var {var} : texture_storage_2d<)\w+,", rf"\g<1>{fmt},", w)
    return w


def metal_shader(pack, path, args, key):
    m = pack.compile(path, "metal", *args, "-capability", "metallib_3_1")
    if key == "fidelity_LumaTail":
        m, matched = re.subn(r"access::read_write>(?= (?:\w+ = \w+->)?rw_spd_mip5\b)", "access::read>", m)
        if not matched:
            raise ValueError("LumaTail MSL rewrite did not match rw_spd_mip5 declaration")
    if key.startswith("post_fx_"):
        m = re.sub(r"^(\[\[vertex\]\] .*?)(\)\n\{[\s\S]*?^\})", vertex, m, flags=re.M)
        # Depth gathers take only sampler, UV and offset in MSL 3.1.
        m = re.sub(r"(->\w*depth\)\.gather\(.*?), metal::component\(\(int\(0\)\)\)", r"\1", m)
    header = "//sgl:msl\n"
    for entry in re.findall(r"\[\[kernel\]\] void (\w+)\(", m):
        size = re.search(r"\[numthreads\(([^)]+)\)\]", path.read_text(encoding="utf-8"))[1]
        size = " ".join(size.replace("SSR_TILE_SIZE", "8").replace(",", " ").split())
        header += f"//sgl:workgroup {entry} {size}\n"
    return header + m


def module(pack, key, path, layout, constants=(), *, column_major=False):
    # Post FX also exposes complete shader strings to consumers. Each choice
    # of defaults only adds a preset referencing the same compiled module.
    defines = [f"{name}={value}" for name, value in layout.items()]
    args = ["-matrix-layout-column-major" if column_major else "-matrix-layout-row-major",
            "-no-mangle", "-line-directive-mode", "none", *("-D" + flag for flag in defines)]
    if pack.target == "metal":
        pack.metal(key, metal_shader(pack, path, args, key))
    elif pack.target == "web":
        optional = layout.get(COMPACT) or layout.get("BLUE_NOISE_COMPUTE")
        wgsl = web_shader(pack, path, args, key, optional)
        # Intern the complete body separately from the preset's WGSL defaults.
        for name in constants:
            wgsl, count = re.subn(rf"^override {name} : bool = false;\n", "", wgsl, flags=re.M)
            if count != 1:
                raise ValueError(f"{path}: missing WGSL override {name}")
    for flags in variants(constants):
        preset = key + "".join(f"_{k}" for k, v in flags.items() if v)
        if pack.target == "spirv":
            options = defines + [f"{k}={str(bool(v)).lower()}" for k, v in flags.items()]
            pack.add(preset, native_parts(path, options, column_major=column_major))
        elif pack.target == "metal":
            if preset != key:
                values = "".join(f"//sgl:constant {k}=1\n" for k, v in flags.items() if v)
                pack.add(preset, f"//sgl:library {key}\n{values}")
        else:
            defaults = "".join(f"override {k} : bool = {str(bool(v)).lower()};\n" for k, v in flags.items())
            parts = (defaults, wgsl) if defaults else (wgsl,)
            pack.add(preset, parts)
            if key.startswith("post_fx_"):
                pack.add("wgsl_" + preset, parts)


def snippets(source):
    # Some upstream .fxh files expect the including pass to supply definitions.
    # Resolve these dependencies as well as the actual #include directives.
    dependencies = {
        "PostFX_Common": ["HLSLDefinitions"],
        "ShaderUtilities": ["HLSLDefinitions"],
        "SSR_Common": ["HLSLDefinitions"],
        "SSR_Reprojection": ["ScreenSpaceReflectionStructures", "SSR_Common"],
    }
    for path in sorted(source.glob("*.slang")):
        if path.stem in POST_FX:
            continue
        parts = []
        for stem in [*dependencies.get(path.stem, ()), path.stem]:
            body = native_parts(source / f"{stem}.slang")
            next(body)  # Omit the native driver tag and target macros.
            parts.extend(body)
        yield "post_fx_snippet_" + path.stem, parts


def build(pack):
    for name in ("blit", "composite", "light", "sprite"):
        path = PKG / "r2d/shaders/slang" / f"{name}.slang"
        module(pack, "r2d_" + name, path, {}, column_major=True)
    for name, stem in FIDELITY.items():
        path = PKG / "fidelity/shaders/slang" / f"{stem}.slang"
        module(pack, "fidelity_" + name, path, {
            "APPLY_SHARPENING": int(name == "AccumulateSharpen"),
            "SPD_PHASE": 2 if name == "LumaTail" else 1,
            "CLEAR_DEPTH": int(name == "ClearDepth"),
        })
    source = PKG / "post_fx/shaders/slang"
    for key, parts in snippets(source):
        pack.add(key, parts)
    for name, (axes, constants) in POST_FX.items():
        path = source / f"{name}.slang"
        key = "post_fx_" + name
        shared = {"SUPPORTED_SHADER_SRV": 1, "SSR_TILE_SIZE": 8}
        if name == MASK:
            # Listing reads only the mask. No depth or output format options.
            module(pack, key + "_list", path, {**shared, LISTS: 1, HALF: 1})
            shared[LISTS] = 0
        for layout in variants(axes):
            suffix = "".join(f"_{value}" for value in layout.values())
            module(pack, key + suffix, path, {**shared, **layout}, constants)
