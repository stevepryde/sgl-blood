# SPDX-License-Identifier: MIT OR Apache-2.0
"""Generate WebGPU and offline Metal variants of R3D's built-in pipelines."""
import itertools
import os
from concurrent.futures import ThreadPoolExecutor
import re
import subprocess
import sys
from pathlib import Path

from r3d_passes import (blend, camera, geometry, lengths, lit, outline, pairs, passes,
                        refs, shade, specializations, trace_jobs, wave5a, wave5e)

tmp = Path(sys.argv[1])
source = Path("pkg/r3d/shaders/slang")
slangc = Path(os.getenv("SGL_SLANG_ROOT", ".local/slang")) / "bin/slangc"

# Slang's intermediate WGSL supplies resource names and workgroup sizes
# for Metal even when WebGPU cannot bind the material tables or TLAS.
native_only = {name for name, (_, flags) in specializations.items()
               if name in wave5e and {"RAY_MAPS", "BASELINE", "CANDIDATES"}.intersection(flags)}

def replace(text, pattern, replacement, expected=1):
    result, count = re.subn(pattern, replacement, text)
    if count != expected:
        raise ValueError(f"{pattern}: expected {expected} matches, got {count}")
    return result


def compact(msl, wgsl, layout, entries, refs, flags):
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
    if "BASELINE" in flags or "CANDIDATES" in flags:
        # The acceleration structure is declared only on native targets.
        bindings["scene_tlas"] = 3, 16
    resources = {name: indices[key] for name, key in bindings.items()}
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


def ray_records(module, flags, entry):
    # Counts of 3-component fields and packed 2/4-component fields in
    # the host records. Temporary vectors and native float4s need no edit.
    records = {}
    if module in ("VoxelSections", "Voxelize") or entry in ("reset_jobs", "resolve"):
        records["DirtyBrick_natural"] = (1, 0)
    if entry == "compact_relight":
        records["RelightBrick_natural"] = (1, 0)
    if entry == "sky_environment_capture":
        records["SkyLight"] = (2, 0)
    if module in ("VoxelSections", "Voxelize", "WorldTrace", "TracedShadowsTrace") or "GI_TRACE" in flags:
        records["Object_natural"] = (1, 1)
    if module in ("WorldTrace", "TracedShadowsTrace", "VoxelDirect", "VoxelPropagate"):
        records["PrimarySun"] = (2, 0)
        if module != "VoxelPropagate":
            records["Light_natural"] = (5, 1)
        if module != "TracedShadowsTrace":
            records["Decal_natural"] = (3, 4)
    return records


def metal_layout(msl, expected=None):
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

    changes = {}

    def align(match):
        body = match[0]
        if match[1] not in records:
            return body
        body, triples = re.subn(r"(?m)^    (?:packed_)?(float|uint|int)3 (\w+);",
                                r"    alignas(16) packed_\g<1>3 \2;", body)
        body, packed = re.subn(r"(?m)^    packed_((?:float|uint|int)([24])) (\w+);",
                               lambda m: f"    alignas({4*int(m[2])}) packed_{m[1]} {m[3]};", body)
        if triples or packed:
            name = match[1].rsplit("_", 1)[0]
            if expected is not None and name in changes:
                raise ValueError(f"duplicate Metal buffer record {name}")
            changes[name] = triples, packed
        return body
    result = re.sub(pattern, align, msl)
    if expected is not None and changes != expected:
        raise ValueError(f"Metal buffer fields: expected {expected}, got {changes}")
    return result


def ray_targets(wgsl, msl, flags, entry):
    if entry in ("sky_environment_capture", "sky_environment_filter"):
        # The host packs this top-level step uniform into 24 bytes.
        wgsl = replace(wgsl, r"struct SkyEnvironmentStep_std140_\d+\s*\{[^}]+\}",
                       lambda m: replace(m[0], r"@align\(\d+\) ", "", 5))
    # These entries need both thread and grid identities. Slang has no
    # num_workgroups semantic, so reserve the otherwise unused local ID.
    if entry in ("traced_shadow_rays_observed", "reduce_rays", "sgl_leaves", "sky_environment_capture"):
        wgsl = replace(wgsl, r"@builtin\(local_invocation_id\) (grid_\d+)", r"@builtin(num_workgroups) \1")
        msl = replace(msl, r"(uint3 grid_\d+) \[\[thread_position_in_threadgroup\]\]",
                      r"\1 [[threadgroups_per_grid]]")
    if "RAY_MAPS" in flags:
        # Tier 2 tables each contain one MTLResourceID per descriptor.
        # Slang emits unsized texture/sampler arrays in both the context
        # and the kernel signature, without a Metal binding attribute.
        msl = replace(msl, "using namespace metal;",
                      "using namespace metal;\ntemplate<typename T> struct SglArgWrap { T inner; };")
        for name, ty in (("ray_maps", "texture2d<float, access::sample>"), ("ray_samplers", "sampler")):
            decl = f"constant SglArgWrap<{ty}>* {name}"
            raw = rf"{ty}  {name}\[\]"
            msl = replace(msl, raw + ";", decl + ";")
            msl = replace(msl, raw + r"(?=[,)])", decl + " [[buffer(0)]]")
            msl = replace(msl, rf"(->{name}\[\w+\])", r"\1.inner")
    if "BASELINE" in flags or "CANDIDATES" in flags:
        # Slang 2026.24.2 maps force-opacity but omits the first-hit bit.
        msl = replace(msl, r"raytracing::intersection_params params;",
                      r"\g<0>\n                params.accept_any_intersection((flags & 4u) != 0u);")
    return wgsl, msl


# Only these constants are read by each entry. The driver can still supply
# the full preset when a particular entry does not use every switch.
def ray_overrides(module, flags):
    local = {"spot_lights_enabled", "rect_lights_enabled"}
    trace = {"ray_hdr_enabled", "ray_observation_enabled"}
    if module == "WorldTrace":
        return local | trace | set("""
            light_cookies_enabled clearcoat_enabled sheens_enabled films_enabled decals_enabled
            instance_emission_enabled world_reach_all normal_maps_enabled bump_maps_enabled
            anisotropy_enabled occlusion_specular_maps_enabled diffuse_transmission_enabled
            local_lights_enabled ray_toon_enabled ray_textures_enabled deferred_gi_enabled soft_shadows_enabled
            ray_directional_lights_enabled ray_voxel_gi_enabled ray_probes_enabled ray_bvh_interiors_enabled
        """.split())
    if module == "TracedShadowsTrace":
        return local | trace | {"trace_directional_only"}
    if module == "VoxelDirect":
        return local | {"light_cookies_enabled", "decals_enabled"} | (trace if "GI_TRACE" in flags else set())
    return {"VoxelPropagate": {"decals_enabled"}, "Voxelize": {"ray_hdr_enabled", "ray_textures_enabled"}}.get(module, set())


def compile_pass(root, pair, layout, overrides):
    entries = pair.split()
    stem = tmp / (root + "_" + "_".join(entries))
    module, define = specializations.get(root, (root, None))
    args = [slangc, source / (module + ".slang"), "-matrix-layout-row-major",
            "-no-mangle", "-line-directive-mode", "none"]
    flags = (define or ()) if root in wave5e else ()
    if root in wave5e:
        args.extend("-D" + flag for flag in flags)
    elif define and define != "DEPTH_R16":
        args.append("-D" + define)
    for entry in entries:
        args.extend(["-entry", entry])
    w, m = stem.with_suffix(".wgsl"), stem.with_suffix(".metal")
    subprocess.run([*args, "-target", "wgsl", "-DSGL_WGSL", "-o", w], check=True)
    subprocess.run([*args, "-target", "metal", "-capability", "metallib_3_1", "-o", m], check=True)
    wgsl, msl = w.read_text(), m.read_text()
    if root not in wave5e:
        wgsl = small_uniforms(wgsl)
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
    refs = lengths.get(entries[-1])
    if root in wave5e:
        wgsl, msl = ray_targets(wgsl, msl, flags, pair)
        if "GI_TRACE" in flags:
            refs = "0:11 1:2"
    msl, size_slot = compact(msl, wgsl, layout, entries, refs, flags)
    if root not in wave5a:
        # Slang emits natural Metal layouts, with 16-byte float3 uniforms
        # and scalar-aligned packed storage. WGSL vec3 has size 12, align 16.
        msl = metal_layout(msl, ray_records(module, flags, pair) if root in wave5e else None)
        if root == "DepthPyramid" and "first" in pair:
            # Metal depth gather has no component argument.
            msl = replace(msl, r", metal::component[(][(]int[(]0[)][)][)]", "")
    if root == "HeatWet" or "t32f" in layout:
        wgsl = replace(wgsl, "rg32float, read_write", "rg32float, read")
        msl = replace(msl, "texture2d<float, access::read_write> water_span",
                      "texture2d<float, access::read> water_span", 3 if root == "HeatWet" else 2)
    header = "//sgl:msl\n"
    if len(entries) == 1 and pair != "clear_vs":
        size = re.search(r"@workgroup_size\((\d+), (\d+), (\d+)\)", wgsl).groups()
        header += f"//sgl:workgroup {pair} {' '.join(size)}\n"
    elif root in wave5a:
        msl = vertex_visibility(msl)
    if refs:
        header += f"//sgl:sizes {entries[-1]} {size_slot} {refs}\n"
    if entries[-1] == "main":
        # Metal reserves main. Export the caller's name via the host ABI.
        stage = "kernel" if len(entries) == 1 else "fragment"
        msl = replace(msl, rf"\[\[{stage}\]\] (\w+) main_0\(", rf'[[{stage}, host_name("main")]] \1 main_0(')

    # WebGPU addresses @id constants by number. Remove the id so that
    # the original string keys work. Keep keys even when DCE eliminated
    # their uses, since callers supply whole presets to individual passes.
    expected_ray = set(ray_overrides(module, flags)) if root in wave5e else set()
    missing_ray = expected_ray - overrides.keys()
    if missing_ray:
        raise ValueError(f"missing expected ray override declarations in {root}: {sorted(missing_ray)}")
    for key, (kind, default) in overrides.items():
        if key in expected_ray:
            wgsl = replace(wgsl, rf"@id\(\d+\) override {key} :", f"override {key} :")
            msl = replace(msl, rf"constant bool fc_{key} \[\[function_constant\(\d+\)\]\];\n"
                          rf"constant bool {key} = is_function_constant_defined\(fc_{key}\) [^;]+;",
                          f"constant bool sgl_{key} = bool({key});\n#undef {key}\nconstant bool {key} = sgl_{key};")
        elif root not in wave5e and f"override {key} :" in wgsl:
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
    m.write_text(msl)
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
                if dep != "Game.slang":  # Callback slot in on-demand native variants.
                    visit(dep)

    visit(root + ".slang")
    return modules


def provenance(out, modules):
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
                joined_lower = "\n".join(block).lower()
                if any(tok in joined_lower for tok in ("license", "apache-2.0", "mit", "copyright", "khronos", "three.js", "intel", "xegtao", "hillaire", "bruneton", "wicked", "bevy", "godot", "spdx", "gpu gems", "filament", "falcor", "fidelityfx", "nvidia", "et al.")):
                    for b in block:
                        print(b, file=out)
            else:
                idx += 1
    print("namespace sgl.r3d", file=out)


# Keep selection and compilation in lockstep for the three trace roots.
with (tmp / "TraceSources.blood").open("w") as out:
    print("// SPDX-License-Identifier: MIT OR Apache-2.0", file=out)
    print("// Generated by scripts/compile-slang-r3d.sh.\nnamespace sgl.r3d\n", file=out)
    print("priv fn trace_source(metal: bool, root: ShaderModule, trace: ShaderModule, arrays: bool, observed: bool) -> str {", file=out)
    for name, (module, form, maps) in trace_jobs.items():
        query = {"Portable": "Portable", "Baseline": "HybridOpaque", "Candidates": "HybridCandidates"}[form]
        test = "arrays" if maps else "!arrays"
        target = "metal && " if name in native_only else ""
        print(f"    if {target}root == .{module} && trace == .SceneRays{query} && {test} {{", file=out)
        for entry in reversed(wave5e[name]):
            key = f"{name}_{entry}"
            value = f"MS_{key}" if name in native_only else f"if metal {{ MS_{key} }} else {{ WG_{key} }}"
            if entry.endswith("_observed"):
                print(f"        if observed {{ return {value} }}", file=out)
            else:
                print(f"        return {value}", file=out)
        print("    }", file=out)
    print('    ""\n}', file=out)


checks = []
web_modules = 0
for root, variants in passes.items():
    modules = dependencies(specializations.get(root, (root, None))[0])
    overrides = {key: (kind, default) for text in modules.values() for kind, key, default in re.findall(
        r"\[\[vk::constant_id\(\d+\)\]\] const (\w+) (\w+) = ([^;]+);", text)}
    with (tmp / (root + ".blood")).open("w") as out:
        provenance(out, modules)
        for pair, layout in variants.items():
            try:
                w, m, check_list = compile_pass(root, pair, layout, overrides)
            except Exception as error:
                raise SystemExit(f"{root} {pair}: {error}") from error
            checks.extend(check_list)
            suffix = root + "_" + ("_".join(pair.split()) if root in ("ParticleDraw", "ParticleDrawWet", "SpriteDraw", "SpriteDrawWet") else pair.split()[-1])
            if root not in native_only:
                print(f'\npriv const WG_{suffix}: str = r#"{w}"#\n', file=out)
                web_modules += 1
            print(f'priv const MS_{suffix}: str = r#"{m}"#', file=out)
subprocess.run([tmp / "compile", *checks], check=True)
print(f"Compiled {len(checks)} Metal variants and generated {web_modules} WebGPU modules.")



# Built-in raster stages are compiled separately. Namespaces isolate their
# Slang-generated helpers, host_name preserves PipelineKey.entries().
flags = ["SGL_DETAIL", "MATERIAL_WET", "SGL_SHADOW_MASK", "SGL_CONTACT", "SGL_CAUSTICS", "SGL_WATER_FOG"]
optional = {(2, 25), (2, 26), (2, 27), (3, 8), (3, 9), (3, 12), (3, 13), (3, 14), (0, 31), (0, 32)}


def profiles(entry):
    modes = range(6) if entry in camera else range(1)
    water = range(2) if entry in blend or entry == "source_vs" else range(1)
    for detail, wet, mode, fog in itertools.product(range(2), range(2), modes, water):
        yield detail, wet, int(mode % 3 == 1), int(mode % 3 == 2), int(mode >= 3), fog


def layout(entry, extended, profile):
    detail, wet, shadow, contact, caustics, fog = profile
    vertex = entry.endswith("_vs")
    caster = entry.startswith(("shadow_", "scatter_local"))
    frame = "b0 b1" if vertex or caster else lit + " t27 s28"
    if fog:
        frame += " b31" if vertex else " b31 t32"
    scene = "b0 b1 b3" if vertex else "b0 b1 b2"
    material = "b20 b21" if vertex else "b0 t1 t2 s3 t4 t5 b7 b20 b21"
    if not vertex:
        if extended:
            material += " t8 t9 t10 t11 t12 t13 t14 t15 t16 t17 t18 t19 t22 t23 t24"
        if detail or wet:
            material += " b25"
        if detail:
            material += " t26 s27"
    extra = ""
    if entry == "depth_vs" or entry.startswith(("shadow_pulled", "shadow_paired")):
        extra = "b0"
    if entry.startswith("ink_"):
        extra = "b20 b21" if vertex else "b21"
    if entry in blend or entry == "volume_second_exit_fs":
        extra = "t0 t1 b2" + (" t3 t4 t5 t6 t7" if extended else "")
    if shadow:
        extra += " t8 b9"
    if contact:
        extra += " t12"
    if caustics:
        extra += " b13 t14"
    slots = {}
    count = dict(b=0, t=0, s=0)
    for group, row in enumerate([frame, scene, material, extra]):
        for slot in sorted(row.split(), key=lambda s: int(s[1:])):
            kind = slot[0]
            slots[group, int(slot[1:])] = kind, count[kind]
            count[kind] += 1
    if entry in refs:
        slots[7, 0] = "b", count["b"]
    return slots


def compile_raster(job):
    entry, scatter, extended = job
    vertex = entry.endswith("_vs")
    stage = "vertex" if vertex else "fragment"
    args = [slangc, source / "Raster.slang", "-matrix-layout-row-major",
            "-no-mangle", "-line-directive-mode", "none", "-entry", entry]
    if scatter:
        args.append("-DSGL_SCATTER")
    if extended:
        args.append("-DSGL_EXTENDED")
    if entry.startswith(("shadow_", "scatter_local", "depth_vs")):
        args.append("-DSGL_PULL")
    w = subprocess.check_output([*args, "-target", "wgsl"]).decode()
    m = subprocess.check_output([*args, "-target", "metal", "-capability", "metallib_3_1"]).decode()
    # Slang retains flat on the internal Fragment record when emitted alone.
    if entry in (*geometry, *outline):
        w = replace(w, r"@interpolate\(flat\)\s+(source_id_\d+ : vec2<u32>)", r"\1")
    if entry in blend:
        w = replace(w, r"rg32float, read_write", "rg32float, read")
        m = replace(m, r"texture2d<float, access::read_write> water_span",
                    "texture2d<float, access::read> water_span",
                    expected=2 if "KernelContext_" in m else 1)
    m = metal_layout(m)
    if vertex:
        w = replace(w, r"@builtin\(position\) (\w+) : vec4<f32>,", r"@invariant \g<0>")
        m = replace(m, r"\[\[position\]\];", "[[position, invariant]];")
        # Slang offsets the explicit DrawInstance locations by the preceding
        # float3 position in the indexed caster signatures. Follow WGSL.
        attrs = dict(re.findall(r"@location\((\d+)\) (\w+) :", re.search(
            r"struct vertexInput_\d+\s*\{[^}]*\}", w)[0]))
        for loc, name in attrs.items():
            field = name.rsplit("_", 1)[0]
            m = replace(m, rf"({field}_\d+ )\[\[attribute\(\d+\)\]\]", rf"\1[[attribute({loc})]]")
    bindings = {name: (int(g), int(b)) for b, g, name in re.findall(
        r"@binding\((\d+)\) @group\((\d+)\) var(?:<[^>]+>)? (\w+) :", w)}
    if entry in refs:
        bindings["sgl_sizes"] = 7, 0
    # Build the exact stage table for each structural profile. Only arguments
    # whose presence or slot varies need a macro. Omit their context writes
    # too when the corresponding constant folds the provider away.
    tables = {p: layout(entry, extended, p) for p in profiles(entry)}
    found = set()
    defines = {p: "" for p in tables}

    def argument(match):
        name, kind = match[1], match[2]
        key = bindings[name]
        if name in found:
            raise ValueError(f"duplicate {name} in {job}")
        found.add(name)
        indices = {}
        for p, table in tables.items():
            if key not in table and key in optional:
                continue
            tag, index = table[key]
            if tag != kind[0]:
                raise ValueError(f"wrong resource type for {name} in {job}")
            indices[p] = index
        if len(indices) == len(tables) and len(set(indices.values())) == 1:
            slot = next(iter(indices.values()))
        else:
            slot = "SGL_" + stage + "_" + name
            for p, index in indices.items():
                defines[p] += f"#define {slot} {index}\n"
            if len(indices) != len(tables):
                conditional[name] = slot
        return match[0].split("[[")[0] + f"[[{kind}({slot})]]"

    conditional = {}
    signature = re.search(rf"\[\[{stage}\]\][^{{]+", m)[0]
    pattern = r"(\w+) \[\[(buffer|texture|sampler)\(\d+\)\]\]"
    rewritten = re.sub(pattern, argument, signature)
    if found != bindings.keys() or len(found) != len(re.findall(r"\[\[(?:buffer|texture|sampler)\(", m)):
        raise ValueError(f"stage resource mismatch {job}: {bindings.keys() - found}")
    rewritten_sig = replace(rewritten, rf"\[\[{stage}\]\]", f'[[{stage}, host_name("{entry}")]]')
    m = replace(m, re.escape(signature), lambda _: rewritten_sig)
    for name, macro in conditional.items():
        guard = f"\n#ifdef {macro}\n" + r"\g<0>" + "\n#endif\n"
        m = replace(m, rf", (?:const )?\w+(?:<[^>]+>| (?:device|constant)\*)? {name} \[\[\w+\({macro}\)\]\]", guard)
        m = replace(m, rf"    \(&kernelContext_\d+\)->{name} = {name};", guard)
    for key, (kind, default) in overrides.items():
        if f"fc_{key} [[" in m:
            m = replace(m, rf"constant {kind} fc_{key} \[\[function_constant\(\d+\)\]\];\n"
                        rf"constant {kind} {key} = is_function_constant_defined\(fc_{key}\) [^;]+;", "")
            m, count = re.subn(rf"\b{key}\b", f"{kind}({key})", m)
            if not count:
                raise ValueError(f"no Metal uses of override {key} in {job}")
    if "function_constant(" in m:
        raise ValueError(f"unhandled override {job}")
    m = replace(m, "using namespace metal;", f"using namespace metal;\nnamespace sgl_{stage} {{")
    m = "".join(line.rstrip() + "\n" for line in m.splitlines()) + "}\n"
    # Numeric sizes records must precede the first #directive. Their slots
    # come from exactly the same stage tables as the argument indices.
    headers = {}
    for p, table in tables.items():
        size = f"//sgl:sizes {entry} {table[7, 0][1]} {refs[entry]}\n" if entry in refs else ""
        headers[p] = size, defines[p]
    return job, (headers, m)


modules = dependencies("Raster")
overrides = {key: (kind, default) for text in modules.values() for kind, key, default in re.findall(
    r"\[\[vk::constant_id\(\d+\)\]\] const (\w+) (\w+) = ([^;]+);", text)}
defaults = "".join(f"#ifndef {k}\n#define {k} {v}\n#endif\n" for k, (_, v) in overrides.items() if k not in flags)
alt = ",".join(f"{k}={int(v != 'true')}" for k, (_, v) in overrides.items() if k not in flags)
jobs = [(e, s, t) for e in sorted(set(itertools.chain(*pairs)) - {""}) for s in range(2)
        if s or not e.startswith("scatter_local") for t in range(1 + int(e in geometry))]
with ThreadPoolExecutor(6) as pool:
    stages = dict(pool.map(compile_raster, jobs))


def variants():
    for v, f in pairs:
        for s in range(int(v.startswith("scatter_local")), 2):
            for t in range(1 + int(f in geometry)):
                for p in profiles(f):
                    yield v, f, s, t, p


def combine(v, f, s, t, p):
    vh, vm = stages[v, s, 0]
    fh, fm = stages[f, s, t] if f else ({p: ("", "")}, "")
    vp = (0, 0, 0, 0, 0, p[-1])
    settings = "".join(f"#define {k} {value}\n" for k, value in zip(flags, p))
    return "//sgl:msl\n" + vh[vp][0] + fh[p][0] + vh[vp][1] + fh[p][1] + settings + defaults + vm + fm


def bits(profile):
    return sum(v << i for i, v in enumerate(profile))


# Intern byte-identical bodies. Header selection is derived from the very
# same tables used for offline compilation, including the sizes metadata.
def emit_raster(out):
    provenance(out, modules)
    print(f'\npriv const MS_Raster_defaults: str = r#"{defaults}"#', file=out)
    bodies, headers = {}, {}
    routes = []
    for (entry, scatter, extended), (table, body) in stages.items():
        suffix = entry + ("_scatter" if scatter else "") + ("_extended" if extended else "")
        name = bodies.setdefault(body, "MS_Raster_" + suffix)
        code = []
        if any(a or b for a, b in table.values()):
            mask = 0
            for p in table:
                mask |= bits(p)
            if entry.endswith("_vs"):
                mask &= bits((0, 0, 0, 0, 0, 1))
            choices = {bits(p) & mask: item for p, item in table.items()}
            key = mask, tuple(choices.items())
            label = headers.setdefault(key, "raster_layout_" + suffix)
            code.append(f"{label}(mut metadata,mut defines,profile)")
        code.append(f"return {name}")
        cond = f'entry == "{entry}" && ' + ("" if scatter else "!") + "scatter"
        if entry in geometry:
            cond += " && " + ("" if extended else "!") + "extended"
        routes.append("    if " + cond + " { " + "; ".join(code) + " }")
    for body, name in bodies.items():
        print(f'\npriv const {name}: str = r#"{body}"#', file=out)
    for (mask, choices), label in headers.items():
        print(f"\npriv fn {label}(mut metadata: str, mut defines: str, profile: u32) {{", file=out)
        for i, (index, (size, macros)) in enumerate(choices):
            if i + 1 < len(choices):
                print(f"    if (profile & {mask}) == {index} {{", file=out)
            indent = "        " if i + 1 < len(choices) else "    "
            for target, text in [("metadata", size), ("defines", macros)]:
                if text:
                    print(indent + f'{target}.push(r#"{text}"#)', file=out)
            if i + 1 < len(choices):
                print("        return\n    }", file=out)
        print("}", file=out)
    print("\npriv fn raster_stage(mut metadata: str, mut defines: str, entry: str, scatter: bool, extended: bool, profile: u32) -> str {", file=out)
    print('    if entry.len() == 0 { return "" }', file=out)
    print("\n".join(routes), file=out)
    print('    assert false\n    ""\n}', file=out)


with (tmp / "Raster.blood").open("w") as out:
    emit_raster(out)


def check_batch(batch):
    specs = []
    for index, job in batch:
        path = tmp / f"raster_{index}.metal"
        path.write_text(combine(*job))
        entries = [e for e in job[:2] if e]
        for macros in ("", alt):
            specs.append(":".join([str(path), macros, *entries]))
    subprocess.run([tmp / "compile", *specs], check=True)


work = list(enumerate(variants()))
with ThreadPoolExecutor(4) as pool:
    list(pool.map(check_batch, [work[i:i+16] for i in range(0, len(work), 16)]))
print(f"Generated {len(stages)} WebGPU raster stages and compiled {len(work)*2} Metal variants.")
