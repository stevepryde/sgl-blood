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


# Sorted by binding within each group, as in metal_resources.m. The v/f
# qualifiers below mark resources visible only to one graphics stage.
lit = "b0 b1 s2 t5 s7 b10 b11 t12 b13 t15 b16 t17 s20 t22 t23 s24 b25 t29 t30"
inject = lit + "/b0 t1 s2 t3 b6 b9 t12 t13"
temporal = "b0 t1 t2 t3 t4 t5 t6 t7 t8 s9 t10"
pyramid = "t0 t1 t2 t3 t4 t5 t6 s7 b8"
waterline = "b0f b1f b2f b3f t4f t5f t6f t7f t8f t9f s10f t11f"
wave5a = set(passes)
passes.update({
    "DepthPyramid": {"downsample_depth_first": pyramid, "downsample_depth_second": "b8 t9 t10 t11 t12 t13 t14 t15",
                     "downsample_depth_first_four": "t0 t1 t2 t3 t4 s7 b8",
                     "downsample_depth_next_four": "b8 t9 t10 t11 t12 t13"},
    "Cull": {"cull_" + name + suffix: slots for suffix in ("", "_late") for name, slots in [
        ("instances", "b0 b1 b2 b3 b4 b5 b6 t10 b11"), ("finalize", "b0 b5 b9"),
        ("sections", "b0 b1 b3 b4 b5 b6 b7 b8 t10 b11")]},
    "ScatterCull": {"scatter_cull": "b0 b1 b2 b3 b5 b7 t10 b11"},
    "Deform": {"deform": "b0 b1"},
    "LightCulling": {"cull": "b0 t1 b2 b3 b4 b5"},
    "ParticleSimulation": {entry + suffix: "b0 b1 b2 b3 b4" + (" t5" if suffix else "")
                           for entry in ("emit", "simulate") for suffix in ("", "_field")},
    "ParticleCull": {"particle_cull": "b0/b0 b1 b2 b3"},
    "MipChain": {"fullscreen_vs " + fs: "t0f t1f t2f t3f" for fs in ("mip_chain_fs", "mip_chain_batch_fs")},
    "RayEmission": {"refresh": "t0 b1 b2"},
    "ProbePrefilter": {"prefilter": "t0 s1 t2 b5", "mip_reduce": "t3 t4"},
    "ProbeCulling": {"main": "t0 b1 b2 b3"},
    "SkyMap": {"map_axes": lit + "/b0"},
    "AmbientOcclusion": {"prefilter_depths": "b0 t1 t3 t7 t8 t9", "prefilter_depth4": "b0 t2 t10",
                         "main_pass": "b0 t2 t4 t5 t11 s12 t13", "denoise": "b0 t5 t6"},
    "AoTemporal": {entry: temporal for entry in ("resolve", "resolve_from_half", "resolve_from_working")},
    "WaterCaustics": {"authored_field": "b0 b1 t4", "simulate": "b0 b1 b3", "resolve": "b0 b1 t2"},
    "VolumetricFog": {"bound_columns": "/b0 t14 t15", "spread_bounds": "/b0 t16 t17",
                      "inject": inject, "filter_froxels": "/b0 t7 t8 t12", "integrate": "/b0 t4 t5 t10 s11 t12"},
    "FogFields": {"inject_fields": inject + "/b0 t1 t2 t3 t4 t5"},
    "TransmissionCopy": {"fullscreen_vs transmission_copy_fs": "t0f", "transmission_downsample_cs": "t0 s1 t2 t3 t4 t5"},
    "Waterline": {"fullscreen_vs water_fs": waterline + " b14f t15f",
                  "fullscreen_vs water_temporal_fs": waterline + " t12f t13f b14f t15f"},
    "Footprints": {entry: "b0 b1 t3f t5f s7f t27f s28f/b0 b1 b2f b3v"
                   for entry in ("footprint_vs footprint_fs", "departed_vs departed_fs")},
    "Heat": {"vs " + fs: "b0 t1 t2" for fs in ("fs", "fs_masked")},
    "HeatWet": {"vs " + fs: "b0 t1 t2 t3" for fs in ("fs", "fs_masked")},
})
passes["AmbientOcclusionR16"] = {entry: slots for entry, slots in passes["AmbientOcclusion"].items()
                                  if entry.startswith("prefilter")}
passes["AoTemporalHalf"] = passes["AoTemporal"]
# TransparentStage draws masked sprites before installing the water layout.
# Reflected depth always uses the dry frame and an empty soft-effects set
# (group 1 for glow and particles). Mist keeps its noise set instead.
dry_frame = "b0 b1 t3f t5f s7f t27f s28f"
soft_effects = "t1f t2f"
for wet in ("", "Wet"):
    frame = dry_frame + (" b31 t32f" if wet else "")
    mist = passes["Mist" + wet] = {"mist_vs " + fs: frame + "/t0f s1f"
                                   for fs in ("mist_fs", "mist_masked_fs")}
    glow = passes["Glow" + wet] = {"glow_vs " + fs: frame + "/" + soft_effects
                                   for fs in ("glow_soft_fs", "glow_soft_masked_fs")}
    if not wet:
        mist["mist_vs mist_depth_fs"] = dry_frame + "/t0f s1f"
        glow["glow_vs glow_depth_fs"] = dry_frame + "/"
    particles = passes["ParticleDraw" + wet] = {}
    sprites = passes["SpriteDraw" + wet] = {}
    for appearance in ("", "image_", "orb_"):
        for kind in ("image", "orb"):
            if appearance and appearance != kind + "_":
                continue
            batch = "b0 b1 b2" + (" t3 s4" if kind == "image" else "") + (" b5" if appearance else "")
            for suffix in ("", "_masked"):
                particles[f"particle_{appearance}vs {kind}{suffix}_fs"] = frame + "/" + soft_effects + "/" + batch
            if not wet:
                particles[f"particle_{appearance}vs {kind}_depth_fs"] = dry_frame + "//" + batch
    for velocity in ("", "velocity_"):
        batch = "/b0 b1 t2 s3" + (" b4" if velocity else "")
        for kind in ("masked", "masked_masked") + (() if wet else ("depth", "present", "footprint")):
            sprites[f"sprite_{velocity}vs sprite_{kind}_fs"] = dry_frame + (batch.replace(" t2 s3", "") if kind == "footprint" else batch)
        for soft in ("", "soft_"):
            for blend in ("blended", "additive"):
                for mask in ("", "_masked"):
                    sprites[f"sprite_ordered_{velocity}vs sprite_{soft}{blend}{mask}_fs"] = frame + batch + "/b0v" + ("/t0f" if soft else "")

specializations = {"AoTemporalHalf": ("AoTemporal", "HALF_PRECISION"),
                   "AmbientOcclusionR16": ("AmbientOcclusion", "DEPTH_R16")}
specializations.update({root + "Wet": (root, "SGL_WET") for root in ("Mist", "Glow", "ParticleDraw", "SpriteDraw")})

# Reflection render layouts expose every resource to the fragment stage only.
def fragment(slots):
    return "/".join(" ".join(slot + "f" for slot in group.split()) for group in slots.split("/"))


planar = "b0 t1 t2 t3 t4 t5 t6 s7"
receiver = planar + " t8 t9"
world = "///t0 t1 t2 t3 b4"
completion = "t0 t3 t4 t5 b6 t7 t8 s10 b12 t13 t17 t18 b19 b21 t22 t24 t25 s26"
compose_screen = fragment("t3 t4 t5 b6 t7 s10 b12 t13 t20 t23 t27 t28")
wave5c = {
    "LocalShadowCopy": {"fullscreen_vs copy_fs": "t0f"},
    "ShadowClear": {"clear_vs": ""},
    "TracedInputs": {"pack_traced_inputs": "t0 t1 t2 t3 t4 t5 t6 t7"},
    "TracedShadowsUpsample": {"traced_shadow_upsample": "b0 t1 t2 b3 t4 b5 t6"},
    "PlanarReflections": {"fullscreen_vs planar_fs": fragment(planar)},
    "PlanarReceiver": {"fullscreen_vs " + entry: fragment(layout) for entry, layout in [
        ("receiver_mask_clear_fs", "t2 t8"), ("receiver_planar_fs", receiver),
        ("receiver_screen_fs", receiver), ("receiver_fade_fs", "b0 t1 t2 t8 t9"), ("receiver_over_fs", "t10")]},
    "VelvetInputs": {"inputs_half": "t0 t1 t2 t3 b4 t5 t7 t8 t9", "inputs_full": "t0 t1 t2 t3 b4 t5 t6 t7 t8 t9"},
    "VelvetDownsample": {"main": "t0 t1 t2 t3 t4 t5 t6"},
    "VelvetHiz": {"main": "t0 t1"},
    "VelvetTrace": {"main": "t0 t1 t2 t3 t4 b5 b6 s7 t8 t9"},
    "VelvetTemporal": {"main": "t0 t1 t2 t3 t4 t5 t6 s7 b8 t9 t10"},
    "VelvetFilter": {"main": "t0 t1 b2 s3"},
    "VelvetResolve": {"resolve_half": "t0 t1 t2 t3 t4 t5 t6 s7", "resolve_full": "t4 t5 t6 s7"},
    "WorldClassify": {"world_classify": "t10 t11 t12 t13 b14 b17///t0 t2 t3 b4 t5 t7",
                      "world_prepare_tiles": "b14 b16 b17///b4", "world_prepare_rays": "b14 b17///b4"},
    "WorldDenoise": {"world_resolve": "t10 t11 t12 t20 t21 t22 b60" + world,
                     "world_temporal": "s8 t30 t31 t32 t33 t34 t35 t36 t40 t41 t42 b60" + world + " t7",
                     "world_upsample": "s8 t50 t51 t52 b60" + world + " t7"},
    "Completion": {"fullscreen_vs main": fragment(completion), "fullscreen_vs compose_screen_space": compose_screen},
    "CompletionDeferredGi": {"fullscreen_vs resolve_gi": fragment("t0 t3 t4 t5 b6 t13 t17/b0 t1 s2"),
                             "fullscreen_vs main": fragment(completion + "/b0 t1 s2 t3 t4 t5 t6")},
}
wave5c["VelvetResolveHalf"] = wave5c["VelvetResolve"]
specializations.update({"VelvetResolveHalf": ("VelvetResolve", "HALF_PRECISION"),
                        "Completion": ("DeferredGiNone", None),
                        "CompletionDeferredGi": ("DeferredGi", "DEFERRED_GI")})
for reach in ("Short", "Medium", "Long"):
    wave5c["ContactShadows" + reach] = {"contact_shadows": "t0 t1 b2"}
    specializations["ContactShadows" + reach] = ("ContactShadows", "CONTACT_" + reach.upper())
for lanes in ("One", "Four"):
    for name, entry, slots in [
        ("TracedDenoiseTileclassification", "traced_denoise_tile_classification",
         "t0 t1 t2 t3 t4 t5 t6 b7 b8 t9 t10 t11 t12 b13 s14 t15 b16 b17 b18"),
        ("TracedDenoiseFilter", "traced_denoise_filter", "t1 t2 t3 b4 t5 b6 t7 b8 b9"),
    ]:
        wave5c[name + lanes] = {entry: slots}
        specializations[name + lanes] = (name, "SINGLE_LANE" if lanes == "One" else None)
passes.update(wave5c)

# In the order used by the target switches in the Slang count helpers.
lengths = {
    "world_prepare_rays": "0:17",
    "deform": "0:1 0:0", "cull": "0:4 0:2 0:3", "emit": "0:1", "emit_field": "0:1",
    "inject": "0:11 0:16 1:9", "inject_fields": "0:11 0:16",
    "water_fs": "0:14", "water_temporal_fs": "0:14",
}


def replace(text, pattern, replacement, expected=1):
    result, count = re.subn(pattern, replacement, text)
    if count != expected:
        raise ValueError(f"{pattern}: expected {expected} matches, got {count}")
    return result


def compact(msl, wgsl, layout, entries):
    indices = {}
    visibility = {}
    counts = dict(b=0, t=0, s=0)
    for group, slots in enumerate(layout.split("/")):
        for slot in slots.split():
            kind = slot[0]
            key = group, int(slot[1:].rstrip("vf"))
            visibility[key] = slot[-1] if slot[-1] in "vf" else ""
            indices[key] = (kind, counts[kind])
            counts[kind] += 1
    # Slang keeps unused resources out of WGSL, but assigns Metal slots
    # across the entire source. Match emitted globals per stage signature so
    # an unmatched binding in one stage cannot be masked by another stage.
    bindings = {name: (int(g), int(b)) for b, g, name in re.findall(
        r"@binding\((\d+)\) @group\((\d+)\) var(?:<[^>]+>)? (\w+) :", wgsl)}
    resources = {name: indices[key] for name, key in bindings.items()}
    refs = lengths.get(entries[-1])
    if refs:
        resources["sgl_sizes"] = "b", counts["b"]
    if not resources and entries not in (["departed_vs", "departed_fs"], ["clear_vs"]):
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
    expected_stages = ["vertex"] if entries == ["clear_vs"] else (
        ["kernel"] if len(entries) == 1 else ["vertex", "fragment"])
    if sorted(stages) != sorted(expected_stages):
        raise ValueError(f"expected Metal stages {expected_stages}, got {stages}")
    if matched_attrs != total_attrs:
        raise ValueError(f"stray Metal resource attributes outside stage signatures: {total_attrs - matched_attrs}")
    if len(entries) == 2 and any(visibility.values()):
        # Both signatures have now passed strict resource matching. Slang
        # shares one context, but the driver skips invisible layout entries.
        def restrict(match):
            stage = match[1][0]
            body = match[0]
            for name, (tag, index) in resources.items():
                only = visibility[bindings[name]] if name in bindings else "f"
                if only and only != stage:
                    body = replace(body, rf", (?:const )?\w+(?:<[^>]+>| (?:device|constant)\*)? {name} \[\[\w+\(\d+\)\]\]", "")
                    if "thread KernelContext_" in body:
                        body = replace(body, rf"    \(&kernelContext_\d+\)->{name} = {name};\n", "")
                else:
                    skip = sum(k == tag and i < index and visibility[key] not in ("", stage)
                               for key, (k, i) in indices.items())
                    if skip:
                        body = replace(body, rf"({name} \[\[\w+\(){index}\)", rf"\g<1>{index-skip})")
            return body

        result = re.sub(r"(?s)\[\[(vertex|fragment)\]\].*?\n\}", restrict, result)
    return result, counts["b"]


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
    for name, fields in (("PyramidConstants", 1), ("BloomSettings", 1), ("LocalExposureBloom", 1),
                         ("MotionBlur", 2), ("DepthOfField", 5)):
        if re.search(rf"\b{name}_\w+", wgsl):
            wgsl = replace(wgsl, rf"struct {name}_std140_\d+\s*\{{[^}}]+\}}",
                           lambda m: replace(m[0], r"@align\(\d+\) ", "", fields))
    return wgsl


def metal_layout(msl):
    # Follow the fields of uniform and storage arguments, including nested
    # records and array wrappers. Temporary vectors must stay native for
    # Metal's matrix constructor overloads.
    pattern = r"struct (\w+)\s*\{([^}]*)\};"
    structs = dict(re.findall(pattern, msl))
    pending = re.findall(r"\b(\w+) (?:constant|device)\*", msl)
    records = set()
    while pending:
        name = pending.pop()
        if name in structs and name not in records:
            records.add(name)
            pending.extend(re.findall(r"\b\w+\b", structs[name]))

    def align(match):
        body = match[0]
        if match[1] not in records:
            return body
        body = re.sub(r"(?m)^    (?:packed_)?(float|uint|int)3 (\w+);",
                      r"    alignas(16) packed_\g<1>3 \2;", body)
        body = re.sub(r"(?m)^    packed_((?:float|uint|int)([24])) (\w+);",
                      lambda m: f"    alignas({4*int(m[2])}) packed_{m[1]} {m[3]};", body)
        return body
    return re.sub(pattern, align, msl)


def compile_pass(root, pair, layout, overrides):
    entries = pair.split()
    stem = tmp / (root + "_" + "_".join(entries))
    module, define = specializations.get(root, (root, None))
    args = [".local/slang/bin/slangc", source / (module + ".slang"), "-matrix-layout-row-major",
            "-no-mangle", "-line-directive-mode", "none"]
    if define and define != "DEPTH_R16":
        args.append("-D" + define)
    for entry in entries:
        args.extend(["-entry", entry])
    w, m = stem.with_suffix(".wgsl"), stem.with_suffix(".metal")
    subprocess.run([*args, "-target", "wgsl", "-o", w], check=True)
    subprocess.run([*args, "-target", "metal", "-capability", "metallib_3_1", "-o", m], check=True)
    wgsl, msl = small_uniforms(w.read_text()), m.read_text()
    # Restore the WGSL uniformity proof for branches around later barriers.
    # Slang expresses a workgroupUniformLoad as barrier / load / barrier.
    uniform_loads = {
        "traced_denoise_tile_classification": (
            "g_FFX_DNSR_Shadows_false_count", "g_FFX_DNSR_Shadows_region_flags"),
        "traced_denoise_filter": ("denoise_tile_meta_data",),
        "resolve_half": ("tile_active_uniform",),
        "world_classify": ("tile_base",),
        "world_prepare_tiles": ("tiles_base",),
    }
    for name in uniform_loads.get(pair, ()):
        load = rf"atomicLoad\(&\({name}\)\)" if name.endswith("_false_count") else name
        wgsl = replace(wgsl, rf"workgroupBarrier\(\);\s+(var \w+ : (?:u32|vec4<u32>) = ){load};\s+workgroupBarrier\(\);",
                       rf"\1workgroupUniformLoad(&{name});")
    if module == "ContactShadows":
        # Slang has no system semantic for the grid's workgroup count.
        # Only this parameter uses the dispatch ID as a stand-in.
        wgsl = replace(wgsl, r"@builtin\(global_invocation_id\) (num_workgroups_\d+)",
                       r"@builtin(num_workgroups) \1")
        msl = replace(msl, r"(uint3 num_workgroups_\d+) \[\[thread_position_in_grid\]\]",
                      r"\1 [[threadgroups_per_grid]]")
    if module == "SpriteDraw":
        # Slang drops precise on SV_Position. Mark just the vertex output,
        # leaving the fragment's position input alone.
        wgsl = replace(wgsl, r"@builtin\(position\) clip_\d+ : vec4<f32>,", r"@invariant \g<0>")
        msl = replace(msl, r"(float4 clip_\d+) \[\[position\]\];", r"\1 [[position, invariant]];")
    # Slang 2026.24.2 silently widens r16f to rgba32float on WGSL.
    # Both Metal formats bind texture2d<float, access::write>.
    if define == "DEPTH_R16":
        wgsl = replace(wgsl, "texture_storage_2d<r32float, write>", "texture_storage_2d<r16float, write>",
                       4 if pair == "prefilter_depths" else 1)
    msl, size_slot = compact(msl, wgsl, layout, entries)
    if root not in wave5a:
        # Slang emits natural Metal layouts, with 16-byte float3 uniforms
        # and scalar-aligned packed storage. WGSL vec3 has size 12, align 16.
        msl = metal_layout(msl)
        if root == "DepthPyramid" and "first" in pair:
            # Metal depth gather has no component argument.
            msl = replace(msl, r", metal::component[(][(]int[(]0[)][)][)]", "")
        wgsl = wgsl.replace("rg32float, read_write", "rg32float, read")
        msl = msl.replace("texture2d<float, access::read_write> water_span", "texture2d<float, access::read> water_span")
    header = "//sgl:msl\n"
    if len(entries) == 1 and pair != "clear_vs":
        size = re.search(r"@workgroup_size\((\d+), (\d+), (\d+)\)", wgsl).groups()
        header += f"//sgl:workgroup {pair} {' '.join(size)}\n"
    elif root in wave5a:
        msl = vertex_visibility(msl)
    if entries[-1] in lengths:
        header += f"//sgl:sizes {entries[-1]} {size_slot} {lengths[entries[-1]]}\n"
    if entries[-1] == "main":
        # Metal reserves main. Export the caller's name via the host ABI.
        stage = "kernel" if len(entries) == 1 else "fragment"
        msl = replace(msl, rf"\[\[{stage}\]\] (\w+) main_0\(", rf'[[{stage}, host_name("main")]] \1 main_0(')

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
    modules = dependencies(specializations.get(root, (root, None))[0])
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
                    if any(tok in joined for tok in ("LICENSE", "Apache-2.0", "MIT", "Copyright", "Khronos", "Three.js", "Intel", "XeGTAO", "Hillaire", "Bruneton", "Wicked", "Bevy", "Godot", "SPDX", "GPU Gems", "Filament", "Falcor", "FidelityFX", "NVIDIA", "et al.")):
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
            suffix = root + "_" + ("_".join(pair.split()) if root in ("ParticleDraw", "ParticleDrawWet", "SpriteDraw", "SpriteDrawWet") else pair.split()[-1])
            print(f'\npriv const WG_{suffix}: str = r#"{w}"#\n', file=out)
            print(f'priv const MS_{suffix}: str = r#"{m}"#', file=out)
subprocess.run([tmp / "compile", *checks], check=True)
print(f"Validated {len(checks)} r3d Metal compilations (defaults + macro overrides) and {sum(map(len, passes.values()))} WGSL modules.")
