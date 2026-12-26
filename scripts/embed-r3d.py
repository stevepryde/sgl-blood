# SPDX-License-Identifier: MIT OR Apache-2.0
"""Compile one module per r3d pipeline. No shader compilation at game build time."""
import ctypes
import re
import subprocess
import sys
from pathlib import Path

tmp, libs = map(Path, sys.argv[1:])
source = Path("pkg/r3d/shaders/slang")
validate = ctypes.CDLL(str(libs.resolve() / "libsgl_wgsl.dylib")).sgl_validate
validate.argtypes = [ctypes.c_char_p, ctypes.c_size_t, ctypes.c_uint32]
validate.restype = ctypes.c_uint32

# Actual pipeline layouts in binding order, including unused slots. A slash
# begins group 1. Buffer, texture and sampler indices advance independently.
post = "b3 t0 t1 s2"
exposure = {"compute_histogram": "b0 b3 b4 t1 t2 t5", "compute_average": "b0 b3 b4 t1 t2 t5"}
dof = {
    "dof_tiles": "b0 t1 t2 t4",
    "dof_neighborhood": "t3 t4",
    "dof_prepass": "b0 t1 t2 t3 t4 t5 s10",
    "dof_main": "b0 t3 t4 t6 t7 s10",
    "dof_postfilter": "t3 t4 t8",
    "dof_upsample": "b0 t1 t2 t3 t4 t9 s10",
}
passes = {
    "Bloom": {"vs downsample_first": post + "/t0", "vs downsample": post, "vs upsample": post},
    "Fsr1": {"vs fsr1_easu": post},
    "LocalExposurePasses": {
        "local_exposure_build": "t0 t1 t2 t3 s8 t9 b10",
        "local_exposure_blur_grid": "t4 t5",
        "local_exposure_gaussian": "t6 t7",
        "local_exposure_upsample": "t6 t7 s8",
    },
    "ToneMap": {"vs " + fs: post + extra for names, extra in [
        ("present present_direct present_encoded", "/t0 b1 t3 t4 b5"),
        ("copy_pixel resample resample_direct upscale upscale_direct", ""),
        ("sharpen sharpen_direct sharpen_encoded sharpen_encoded_direct "
         "sharpen_resampled_linear sharpen_resampled_direct", "/b2"),
    ] for fs in names.split()},
    "Smaa": {
        "detect_vertex detect": "t0 s1 b7",
        "calculate_vertex calculate": "s1 t2 t3 t4 s5 b7",
        "blend_vertex blend": "t0 s1 t6 b7",
        "blend_vertex blend_direct": "t0 s1 t6 b7",
    },
    "Exposure": exposure,
    "ExposureSubgroups": exposure,
    "DepthOfField": dof,
    "DepthOfFieldSubgroups": dof,
    "MotionTiles": {"motionblur_tileMaxVelocity": "b0 t1 t3 t5",
                    "motionblur_neighborhoodMaxVelocity": "t4 t5"},
    "MotionBlur": {"motionblur": "b0 t1 t2 t3 t4 t5 b6 s7"},
    "Accumulate": {"sample_vertex accumulate": "t0 t1", "sample_vertex resolve": "t0 t1"},
    "ScreenOutline": {"fullscreen_vs outline_rows": "b0 t1 t2", "fullscreen_vs outline_composite": "b0 t3"},
    "FrameProbe": {"main": "t0 t1 b2 b3"},
    "FrameProbeCoverage": {"main": "t0 t1 b2"},
    "SkyTransmittance": {"transmittance_lut_main": "b0 t4"},
    "SkyMultiscattering": {"multiscattering_lut_main": "b0 t1 s3 t4"},
    "SkyView": {"sky_view_lut_main": "b0 t1 t2 s3 t4"},
    "SkyAerialView": {"aerial_view_lut_main": "b0 t1 t2 s3 b9 t10"},
    "Backdrop": {"backdrop_vs " + fs: "b0 b1 t3 t5 s7 t27 s28"
                 for fs in ("backdrop_fs", "backdrop_lighting_fs", "backdrop_fused_fs")},
    "WaterSimulation": {"advance": "b0 b1 b2 b3", "publish": "b0 b1 b2 b3"},
    "WaterShore": {"shore_rows": "b0 b1 t2 b3", "shore_columns": "b0 b1 t2 b3"},
    "OceanSynthesis": {"horizontal": "b0 b1 b2", "vertical": "b0 b1 b2"},
}


def replace(text, pattern, replacement, expected=1):
    result, count = re.subn(pattern, replacement, text)
    if count != expected:
        raise ValueError(f"{pattern}: expected {expected} matches, got {count}")
    return result


def compact(msl, wgsl, layout, entries):
    indices = {}
    counts = dict(b=0, t=0, s=0)
    for group, slots in enumerate(layout.split("/")):
        for slot in slots.split():
            kind = slot[0]
            indices[group, int(slot[1:])] = (kind, counts[kind])
            counts[kind] += 1
    # Slang keeps unused resources out of WGSL, but assigns Metal slots
    # across the entire source. Match emitted globals per stage signature so
    # an unmatched binding in one stage cannot be masked by another stage.
    resources = {name: indices[int(g), int(b)] for b, g, name in re.findall(
        r"@binding\((\d+)\) @group\((\d+)\) var(?:<[^>]+>)? (\w+) :", wgsl)}
    if not resources:
        raise ValueError("no WGSL resources found")
    total_attrs = len(re.findall(r"\[\[(?:texture|buffer|sampler)\(\d+\)\]\]", msl))
    matched_attrs = 0
    stages = []

    def rewrite_stage(stage_match):
        nonlocal matched_attrs
        stage_kind, sig = stage_match.group(1), stage_match.group(2)
        stages.append(stage_kind)
        stage_attrs = len(re.findall(r"\[\[(?:texture|buffer|sampler)\(\d+\)\]\]", sig))
        stage_found = set()

        def slot(match):
            nonlocal matched_attrs
            name, kind = match.groups()
            if name not in resources:
                raise ValueError(f"unexpected Metal resource {name} in {stage_kind}")
            tag, index = resources[name]
            if tag != kind[0]:
                raise ValueError(f"{name} requires {kind}")
            if name in stage_found:
                raise ValueError(f"duplicate Metal resource {name} in {stage_kind}")
            stage_found.add(name)
            matched_attrs += 1
            return f"{name} [[{kind}({index})]]"

        rewritten = re.sub(r"(\w+) \[\[(texture|buffer|sampler)\(\d+\)\]\]", slot, sig)
        if len(stage_found) != stage_attrs:
            raise ValueError(f"{stage_kind} had {stage_attrs} resource attributes, matched {len(stage_found)}")
        if stage_found != resources.keys():
            raise ValueError(f"{stage_kind} unmatched Metal resources: {resources.keys() - stage_found}")
        return f"[[{stage_kind}]]{rewritten}{{"

    result = re.sub(r"\[\[(kernel|vertex|fragment)\]\]([^{]+)\{", rewrite_stage, msl)
    expected_stages = ["kernel"] if len(entries) == 1 else ["vertex", "fragment"]
    if sorted(stages) != sorted(expected_stages):
        raise ValueError(f"expected Metal stages {expected_stages}, got {stages}")
    if matched_attrs != total_attrs:
        raise ValueError(f"stray Metal resource attributes outside stage signatures: {total_attrs - matched_attrs}")
    return result


def vertex_visibility(msl):
    # When compiling a pair, Slang copies fragment resources into the vertex
    # context too. screen_layout and frame_layout expose only buffers there.
    def strip(match):
        vertex = match[0]
        names = re.findall(r"(\w+) \[\[(?:texture|sampler)\(\d+\)\]\]", vertex)
        if not names:
            raise ValueError("expected Slang's shared resource arguments")
        for name in names:
            vertex = replace(vertex, rf", (?:\w+<[^>]+>|sampler) {name} \[\[\w+\(\d+\)\]\]", "")
            if "thread KernelContext_" in vertex:
                vertex = replace(vertex, rf"    \(&kernelContext_\d+\)->{name} = {name};\n", "")
        return vertex

    return replace(msl, r"(?s)\[\[vertex\]\].*?\n\}", strip)


def small_uniforms(wgsl):
    # Slang's std140 member annotations round these top-level buffers up
    # to 16-byte multiples. Their native WGSL alignment gives the caller's
    # 4 / 8 / 24 bytes without shifting a field. Leave nested structs alone.
    for name, fields in (("BloomSettings", 1), ("LocalExposureBloom", 1),
                         ("MotionBlur", 2), ("DepthOfField", 5)):
        if re.search(rf"\b{name}_\w+", wgsl):
            wgsl = replace(wgsl, rf"struct {name}_std140_\d+\s*\{{[^}}]+\}}",
                           lambda m: replace(m[0], r"@align\(\d+\) ", "", fields))
    return wgsl


def compile_pass(root, pair, layout, overrides):
    entries = pair.split()
    stem = tmp / (root + "_" + entries[-1])
    args = [".local/slang/bin/slangc", source / (root + ".slang"), "-matrix-layout-row-major",
            "-no-mangle", "-line-directive-mode", "none"]
    for entry in entries:
        args.extend(["-entry", entry])
    w, m = stem.with_suffix(".wgsl"), stem.with_suffix(".metal")
    subprocess.run([*args, "-target", "wgsl", "-o", w], check=True)
    subprocess.run([*args, "-target", "metal", "-capability", "metallib_3_1", "-o", m], check=True)
    wgsl, msl = small_uniforms(w.read_text()), m.read_text()
    msl = compact(msl, wgsl, layout, entries)
    header = "//sgl:msl\n"
    if len(entries) == 1:
        size = re.search(r"@workgroup_size\((\d+), (\d+), (\d+)\)", wgsl).groups()
        header += f"//sgl:workgroup {pair} {' '.join(size)}\n"
    else:
        msl = vertex_visibility(msl)
    if pair == "main":
        # Metal reserves main. Export the caller's name via the host ABI.
        msl = replace(msl, r"\[\[kernel\]\] void main_0\(", '[[kernel, host_name("main")]] void main_0(')

    # WebGPU addresses @id constants by number. Remove the id so that
    # the original string keys work. Keep keys even when DCE eliminated
    # their uses, since callers supply whole presets to individual passes.
    for key, (kind, default) in overrides.items():
        if f"override {key} :" in wgsl:
            wgsl = replace(wgsl, rf"@id\(\d+\) override {key} :", f"override {key} :")
            msl = replace(msl, rf"constant {kind} fc_{key} \[\[function_constant\(\d+\)\]\];\n"
                          rf"constant {kind} {key} = is_function_constant_defined\(fc_{key}\) [^;]+;",
                          "")
            msl, count = re.subn(rf"\b{key}\b", f"{kind}({key})", msl)
            if not count:
                raise ValueError(f"no Metal uses of {key}")
        else:
            wt = dict(bool="bool", uint="u32", int="i32", float="f32")[kind]
            wgsl += f"override {key}: {wt} = {default};\n"
        header += f"#ifndef {key}\n#define {key} {default}\n#endif\n"
    if "@id(" in wgsl or "function_constant(" in msl:
        raise ValueError("unhandled override")
    wgsl = "".join(line.rstrip() + "\n" for line in wgsl.splitlines())
    msl = header + "".join(line.rstrip() + "\n" for line in msl.splitlines())
    data = wgsl.encode()
    m.write_text(msl)
    if validate(data, len(data), len(data)):
        raise ValueError("Naga rejected WGSL")
    macro_sets = [""]
    if overrides:
        alt = []
        for key, (kind, default) in overrides.items():
            if kind == "bool":
                alt.append(f"{key}={'0' if default == 'true' else '1'}")
            elif kind == "uint":
                alt.append(f"{key}={'1' if default in ('0u', '0') else '16'}")
            elif kind == "int":
                alt.append(f"{key}=16")
            else:
                alt.append(f"{key}=0.1")
        macro_sets.append(",".join(alt))
    return wgsl, msl, [":".join([str(m), macros, *entries]) for macros in macro_sets]


def dependencies(root):
    modules = {}

    def visit(name):
        if name not in modules:
            text = (source / name).read_text()
            modules[name] = text
            for dep in re.findall(r'#include "([^"]+)"', text):
                visit(dep)

    visit(root + ".slang")
    return modules


checks = []
for root, variants in passes.items():
    modules = dependencies(root)
    overrides = {key: (kind, default) for text in modules.values() for kind, key, default in re.findall(
        r"\[\[vk::constant_id\(\d+\)\]\] const (\w+) (\w+) = ([^;]+);", text)}
    with (tmp / (root + ".blood")).open("w") as out:
        print("// SPDX-License-Identifier: MIT OR Apache-2.0", file=out)
        print("// Generated by scripts/compile-slang-r3d.sh. Sources and attribution:", file=out)
        for name in modules:
            print(f"// ../slang/{name}", file=out)
            # Preserve each module's introductory provenance/licence block plus
            # any inline upstream attribution comments omitted by slangc.
            lines = modules[name].splitlines()
            intro_end = 1
            for idx, line in enumerate(lines[1:], start=1):
                if line.startswith("//"):
                    print(line, file=out)
                    intro_end = idx + 1
                elif line and not line.startswith("#"):
                    break
            idx = intro_end
            while idx < len(lines):
                if lines[idx].lstrip().startswith("//"):
                    block = []
                    while idx < len(lines) and lines[idx].lstrip().startswith("//"):
                        block.append(lines[idx].lstrip())
                        idx += 1
                    joined = "\n".join(block)
                    if any(tok in joined for tok in ("LICENSE", "Apache-2.0", "MIT", "Copyright", "Khronos", "Three.js")):
                        for b in block:
                            print(b, file=out)
                else:
                    idx += 1
        print("namespace sgl.r3d", file=out)
        for pair, layout in variants.items():
            try:
                w, m, check_list = compile_pass(root, pair, layout, overrides)
            except Exception as error:
                raise SystemExit(f"{root} {pair}: {error}") from error
            checks.extend(check_list)
            suffix = root + "_" + pair.split()[-1]
            print(f'\npriv const WG_{suffix}: str = r#"{w}"#\n', file=out)
            print(f'priv const MS_{suffix}: str = r#"{m}"#', file=out)
subprocess.run([tmp / "compile", *checks], check=True)
print(f"Validated {len(checks)} r3d Metal compilations (defaults + macro overrides) and all WGSL modules.")
