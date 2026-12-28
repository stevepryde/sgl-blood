# SPDX-License-Identifier: MIT OR Apache-2.0
"""Shared R3D shader pass, descriptor layout and specialization tables."""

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
    "TransmissionCopy": {"fullscreen_vs transmission_copy_fs": "t0f", "fullscreen_vs planar_copy_fs": "t0f t6f b7f",
                         "transmission_downsample_cs": "t0 s1 t2 t3 t4 t5"},
    "Waterline": {"fullscreen_vs water_fs": waterline + " b14f t15f b16f",
                  "fullscreen_vs water_temporal_fs": waterline + " t12f t13f b14f t15f b16f"},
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
                             "fullscreen_vs receiver_gi": fragment("t5 b6 t13 t27/b0 t1 s2"),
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

# Wave 5e. Group 2's argument buffers and group 3's TLAS all use Metal
# buffer indices. Keep unused slots in each pass's actual pipeline layout.
voxel_inputs = "b1 s7 b10 b11 s20 t22 t23 s24 b25 t30"
direct_slots = "b1 b2 t3 b4 b5"
scene_slots = "b0 b1 b2"
wave5e = {
    "SkyEnvironment": {"sky_environment_capture": "b0 s3 b5 t6 t8 b9",
                       "sky_environment_filter": "s3 b5 t7 t8"},
    "VoxelSections": {"cull_sections": "b0 b1 b4 b6/" + scene_slots},
    "VoxelResolve": {
        "reset_section_jobs": "b6 b7 b9", "prepare_tri_dispatch": "b6 b9",
        "prepare_large_dispatch": "b7 b9", "reset_jobs": "b0 b1 b3 b6 b7 b9",
        "resolve": "b0 b1 b2 b3 b5 b8",
    },
    "VoxelFilter": {
        "compact": "b0 b4 b5 b6", "compact_relight": "b0 b4 b5 b6 b8",
        "reduce": "t2 t3", "macro_mask": "t2 t3", "publish": "b0 b1 t2",
        "publish_direct": "b0 b1 t2 b7",
    },
    "VoxelPropagate": {"propagate": "b1 b11 s20 t23 s24 b25/b1 t2 t3 b4"},
    "VoxelDirect": {"direct": voxel_inputs + "/" + direct_slots},
    "ScreenRayReduce": {"reduce_rays": "t0 b1"},
    "Leaves": {"sgl_leaves": "b0 b1 b2"},
}
trace_jobs = {}
for maps in (False, True):
    suffix = "Maps" if maps else ""
    table = "b0 b1" if maps else ""
    defines = ("RAY_MAPS",) if maps else ()
    wave5e["Voxelize" + suffix] = {
        entry: slots + "/" + scene_slots + "/" + table
        for entry, slots in (("voxelize", "b0 b1 b2 b4 b6 b7"), ("voxelize_large", "b0 b1 b2 b4 b7"))
    }
    specializations["Voxelize" + suffix] = ("Voxelize", defines)
    for form in ("Portable", "Baseline", "Candidates"):
        for module, entry, group0, group3 in (
            ("TracedShadowsTrace", "traced_shadow_rays", lit, "t0 t1 t2 b3 b4 t5 t6 t7"),
            ("WorldTrace", "world_trace", lit, "t0 t1 t2 b4 t6 t8 t9 t10 t11 t12"),
            ("VoxelDirect", "direct", voxel_inputs, direct_slots),
        ):
            name = module + form + suffix
            layout = "/".join((group0, scene_slots, table, group3))
            flags = defines
            if form != "Portable":
                layout += " b16"
                flags += (form.upper(),)
            if entry == "direct":
                # direct has no cost-store entry. A trailing unused texture
                # in an observed layout cannot change any active slot.
                flags += ("GI_TRACE",)
            wave5e[name] = {entry: layout}
            if entry != "direct":
                wave5e[name][entry + "_observed"] = layout + " t17"
            specializations[name] = module, flags
            trace_jobs[name] = module, form, maps
passes.update(wave5e)

# In the order used by the target switches in the Slang count helpers.
lengths = {
    "world_trace": "0:11 0:16 0:13 1:2", "world_trace_observed": "0:11 0:16 0:13 1:2",
    "traced_shadow_rays": "1:2 0:10", "traced_shadow_rays_observed": "1:2 0:10",
    "propagate": "0:11", "direct": "0:11",
    "world_prepare_rays": "0:17",
    "deform": "0:1 0:0", "cull": "0:4 0:2 0:3", "emit": "0:1", "emit_field": "0:1",
    "inject": "0:11 0:16 1:9", "inject_fields": "0:11 0:16",
    "water_fs": "0:14", "water_temporal_fs": "0:14",
}

camera = ("source_fs", "fused_opaque_fs")
blend = ("blended_fs", "blended_masked_fs")
clustered = ("stable_fs", "stable_legacy_fs", "anisotropy_fs", "receiver_fs")
shade = ("fs", *camera, *blend)
geometry = (*shade, *clustered, "depth_masked_fs", "blended_depth_fs", "temporal_composition_fs",
            "planar_coverage_fs", "volume_entry_fs", "volume_exit_fs", "volume_second_exit_fs")
outline = ("ink_color_fs", "ink_fused_fs", "ink_stable_fs", "ink_legacy_fs", "ink_anisotropy_fs")
pairs = [("source_vs", fs) for fs in geometry] + [("ink_vs", fs) for fs in outline] + [("depth_vs", "")]
for kind in ("shadow", "shadow_pulled", "shadow_paired", "scatter_local"):
    for mask in ("", "_masked"):
        if kind == "shadow_paired" and mask:
            continue  # paired draws are exclusively opaque
        for clip in (("",) if kind == "scatter_local" else ("", "_unclipped")):
            pairs.append((kind + mask + clip + "_vs", "shadow" + mask + clip + "_fs" if mask or clip else ""))

# In table order, including entries not read by the selected shader.
refs = {**{e: "0:11 0:16 0:13" for e in shade}, **{e: "0:11" for e in clustered}, "ink_vs": "3:20"}
