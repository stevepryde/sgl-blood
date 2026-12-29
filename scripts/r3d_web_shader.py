# SPDX-License-Identifier: MIT OR Apache-2.0
"""WebGPU interface lowering for R3D renderer and game modules."""
from pathlib import Path
import re
import subprocess

from .slang_checks import check_webgpu


# Name, return type, and three argument types in the renderer's contract.
_VERTEX = ("material_vertex", "MaterialVertex", "MaterialVertex", "VertexContext", "ShaderParams")
CALLBACKS = {
    "material": (_VERTEX,
                 ("material_surface", "MaterialSurface", "MaterialSurface", "SurfaceContext", "ShaderParams")),
    "displacement": (_VERTEX,),
    "glow": (("glow_fragment", "float4", "float4", "GlowContext", "GlowParams"),),
    "hdr": (("hdr_effect", "float3", "float3", "EffectContext", "EffectParams"),),
    "sky": (("sky_layer", "float3", "float3", "SkyLayerContext", "SkyLayerParams"),),
    "emission": (("ray_emission", "float3", "float2", "RayEmissionContext", "RayEmissionParams"),),
}


def strip_non_io_attributes(wgsl):
    # Slang only assigns distinct locations to records crossing a stage
    # boundary. In subsets such as pulled shadows, Fragment is a local
    # value, but still carries a placeholder @location(0) on every field.
    interfaces = set()
    for signature in re.findall(r"@(?:vertex|fragment)\s+fn\s+\w+\s*\(([^{}]*)\{", wgsl):
        interfaces.update(re.findall(r"(?::|->)\s*(?:@\w+(?:\([^)]*\))?\s*)*(\w+)", signature))

    def clean(record):
        if record[1] in interfaces:
            return record[0]
        return re.sub(r"@(?:invariant\b|(?:builtin|location|interpolate)\([^)]*\))[ \t]*", "", record[0])

    return re.sub(r"\bstruct\s+(\w+)\s*\{[^}]*\}", clean, wgsl)


def _imports(prelude):
    # The composer supplies these types, fields and functions. Slang intrinsics
    # preserve their exact spellings and keep the type-checking stubs out of WGSL.
    # Only the renderer's plain declarations pass through this substitution.
    prelude = re.sub(r"//[^\n]*|/\*[\s\S]*?\*/", " ", prelude)
    return re.sub(r"\b(?:struct|float[234]?(?:x[234])?|uint|bool|VolumePath)\s+(\w+)(?=\s*[;({])",
                  r'__target_intrinsic(wgsl, "\1") \g<0>', prelude)


def web_callbacks(kind: str, source: str, prelude: str, *, slangc: Path, directory: Path) -> str:
    """Keep both material stages and all reachable game resources in one WGSL library."""
    # Export typed forwarders so Slang links only the requested callbacks, including
    # when the same authoring file also provides the displacement-only variant.
    callbacks = CALLBACKS[kind]
    prefix = "sgl_export_"
    while prefix in source:
        prefix += "x"
    exports = "\n".join(
        f"export {result} {prefix}{name}({arg} v, {context} c, {params} p) "
        f"{{ return {name}(v, c, p); }}"
        for name, result, arg, context, params in callbacks
    )
    (directory / "callbacks.slang").write_text(
        f"{_imports(prelude)}\n{source}\n{exports}\n", encoding="utf-8")
    process = subprocess.run(
        [slangc.resolve(), "callbacks.slang", "-target", "wgsl", "-no-mangle", "-O0",
         "-matrix-layout-row-major", "-line-directive-mode", "none", "-o", "callbacks.wgsl"],
        cwd=directory, text=True, capture_output=True)
    if process.returncode:
        raise ValueError(process.stderr.strip() or f"slangc exited with {process.returncode}")
    wgsl = (directory / "callbacks.wgsl").read_text(encoding="utf-8")
    check_webgpu(wgsl)

    # Even with -no-mangle Slang disambiguates every local symbol with a number.
    # Restore only the public names consumed by the surrounding renderer.
    for name, *_ in callbacks:
        wgsl = re.sub(rf"\bfn {prefix}{name}_\d+\b", f"fn {name}", wgsl)
    params = callbacks[0][-1]
    symbol = re.search(rf"\bstruct ({params}_\d+)\b", wgsl)
    if not symbol:
        raise ValueError(f"Slang did not emit a WebGPU parameter block for {params}")
    return re.sub(rf"\b{symbol[1]}\b", params, wgsl)
