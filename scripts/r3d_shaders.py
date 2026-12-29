# SPDX-License-Identifier: MIT OR Apache-2.0
"""Lower R3D passes for the requested driver and bundle native callback slots."""
from concurrent.futures import ThreadPoolExecutor
from functools import lru_cache
from pathlib import Path
import re

from .r3d_passes import lengths, passes, refs, specializations, wave5a, wave5e
from .slang_source import native_parts

source = Path(__file__).resolve().parents[1] / "pkg/r3d/shaders/slang"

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
        if msl is not None:
            msl = replace(msl, r"(uint3 grid_\d+) \[\[thread_position_in_threadgroup\]\]",
                          r"\1 [[threadgroups_per_grid]]")
    if msl is None:
        return wgsl, None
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


def compile_pass(pack, root, pair, layout):
    entries = pair.split()
    module, define = specializations.get(root, (root, None))
    path = source / (module + ".slang")
    args = ["-matrix-layout-row-major", "-no-mangle", "-line-directive-mode", "none"]
    flags = (define or ()) if root in wave5e else ()
    if root in wave5e:
        args.extend("-D" + flag for flag in flags)
    elif define and define != "DEPTH_R16":
        args.append("-D" + define)
    for entry in entries:
        args.extend(["-entry", entry])
    # Only native ray queries need a separate front end for the intermediate
    # WGSL binding map. Other stages can lower the same IR to either target.
    ray_query = "BASELINE" in flags or "CANDIDATES" in flags
    wgsl = pack.compile(path, "wgsl", *args, *(["-DSGL_WGSL"] if ray_query else []))
    msl = None
    if pack.target == "metal":
        msl = pack.compile(path, "metal", *args, "-capability", "metallib_3_1")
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
        if msl is not None:
            msl = replace(msl, r"(uint3 num_workgroups_\d+) \[\[thread_position_in_grid\]\]",
                          r"\1 [[threadgroups_per_grid]]")
    if module == "SpriteDraw":
        # Slang drops precise on SV_Position. Mark just the vertex output,
        # leaving the fragment's position input alone.
        wgsl = replace(wgsl, r"@builtin\(position\) clip_\d+ : vec4<f32>,", r"@invariant \g<0>")
        if msl is not None:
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
    if root == "HeatWet" or "t32f" in layout:
        wgsl = replace(wgsl, "rg32float, read_write", "rg32float, read")
    if msl is None:
        return web_overrides(wgsl, module)
    msl, size_slot = compact(msl, wgsl, layout, entries, refs, flags)
    if root not in wave5a:
        # Slang emits natural Metal layouts, with 16-byte float3 uniforms
        # and scalar-aligned packed storage. WGSL vec3 has size 12, align 16.
        msl = metal_layout(msl, ray_records(module, flags, pair) if root in wave5e else None)
        if root == "DepthPyramid" and "first" in pair:
            # Metal depth gather has no component argument.
            msl = replace(msl, r", metal::component[(][(]int[(]0[)][)][)]", "")
    if root == "HeatWet" or "t32f" in layout:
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

    # Keep Slang's function constants and their defaults in the library.
    return header + msl


def web_overrides(wgsl, module):
    # WebGPU addresses @id constants by number. Presets use names and include
    # switches that Slang may have eliminated for this particular entry.
    wgsl = re.sub(r"@id\(\d+\) override ", "override ", wgsl)
    types = dict(bool="bool", uint="u32", int="i32", float="f32")
    declarations = r"\[\[vk::constant_id\(\d+\)\]\] const (\w+) (\w+) = ([^;]+);"
    for text in dependencies(module).values():
        for kind, key, default in re.findall(declarations, text):
            if f"override {key} " not in wgsl and f"override {key}:" not in wgsl:
                wgsl += f"override {key}: {types[kind]} = {default};\n"
    return wgsl


@lru_cache(None)
def dependencies(root):
    modules = {}

    def visit(name):
        if name not in modules:
            text = (source / name).read_text(encoding="utf-8")
            modules[name] = text
            for dep in re.findall(r'#include "([^"]+)"', text):
                if dep != "Game.slang":  # Callback slot in on-demand native variants.
                    visit(dep)

    visit(root + ".slang")
    return modules


def native_callbacks(pack):
    # The game supplies a validated Slang callback at pipeline creation time.
    # Keep the common includes in the pack even on Metal for these custom paths.
    for module in ("Raster", "Glow", "Backdrop", "SkyEnvironment", "HdrEffectPass",
                   "BakeEmission", "DisplaceVertex", "TraceStage"):
        slot = "@game\n"
        parts = native_parts(source / (module + ".slang"), includes={"Game.slang": slot})
        header = next(parts)
        key = "r3d_" + module
        if module == "TraceStage":
            pack.add(key, parts)
            continue
        if pack.target == "metal":
            grid = " grid" if module in ("SkyEnvironment", "DisplaceVertex") else ""
            header = f"//sgl:slang metal{grid}\n"
            if module == "Raster":
                header += "".join(f"//sgl:sizes {entry} {inputs}\n" for entry, inputs in refs.items())
            header += "#define SGL_NATIVE_METAL 1\n"
        body = list(parts)
        index = body.index(slot)
        pack.add(key + "_header", header)
        pack.add(key + "_before", body[:index])
        pack.add(key + "_after", body[index + 1:])


def build(pack):
    if pack.target == "web":
        from . import r3d_web
        r3d_web.build(pack)
    else:
        native_callbacks(pack)
    jobs = []
    for root, variants in passes.items():
        if pack.target == "web" and root in native_only:
            continue
        if pack.target == "spirv":
            module, flags = specializations.get(root, (root, ()))
            flags = (flags,) if isinstance(flags, str) else flags or ()
            parts = list(native_parts(source / (module + ".slang"), flags, includes={"Game.slang": "\n"}))
        for pair, layout in variants.items():
            key = "r3d_" + root + "_" + "_".join(pair.split())
            if pack.target == "spirv":
                pack.add(key, parts)
            else:
                jobs.append((key, root, pair, layout))

    def compile_job(job):
        key, root, pair, layout = job
        try:
            return key, compile_pass(pack, root, pair, layout)
        except Exception as error:
            raise ValueError(f"{root} {pair}: {error}") from error

    with ThreadPoolExecutor(6) as pool:
        for key, text in pool.map(compile_job, jobs):
            if pack.target == "metal":
                pack.metal(key, text)
            else:
                pack.add(key, text)
    if pack.target == "metal":
        from . import r3d_raster
        r3d_raster.build(pack)
