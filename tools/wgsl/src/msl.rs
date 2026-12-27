// SPDX-License-Identifier: MIT OR Apache-2.0
//! Native shader translation. C layout and ownership live in tools/metal/shader_bridge.h.
use naga::{
    ResourceBinding, ShaderStage,
    back::{PipelineConstants, msl, pipeline_constants::process_overrides},
    proc::{BoundsCheckPolicies, BoundsCheckPolicy},
    valid::{Capabilities, ValidationFlags, Validator},
};
use std::{
    ffi::{CString, c_char, c_void},
    ptr, slice, str,
};

#[repr(C)]
#[derive(Clone, Copy, Default)]
pub struct SglMslBinding {
    group: u32,
    binding: u32,
    stage_mask: u8,
    resource_kind: u8,
    is_mutable: u8,
    _pad: u8,
    metal_index: u32,
    array_count: u32,
}

#[repr(C)]
#[derive(Default)]
pub struct SglMslResult {
    msl_source: *mut c_char,
    msl_len: usize,
    entry_name: *mut c_char,
    error: *mut c_char,
    workgroup_size: [u32; 3],
    sizes_buffer_slot: i32,
    needs_sizes_mask: u32,
    sizes_count: u32,
    sizes_groups: *mut u32,
    sizes_bindings: *mut u32,
    bindings: *mut SglMslBinding,
    bindings_len: usize,
}

// Both translators use the C allocator for strings. Only WGSL has size arrays.
unsafe extern "C" {
    #[cfg_attr(target_env = "msvc", link_name = "_strdup")]
    fn strdup(s: *const c_char) -> *mut c_char;
    fn free(p: *mut c_void);
}

fn owned_string(s: String) -> *mut c_char {
    let Ok(c) = CString::new(s) else {
        return ptr::null_mut();
    };
    unsafe { strdup(c.as_ptr()) }
}

/// # Safety
/// Pass NULL or an unmodified result from either translator, with exclusive access.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn sgl_msl_free(out: *mut SglMslResult) {
    let Some(out) = (unsafe { out.as_mut() }) else {
        return;
    };
    unsafe {
        free(out.msl_source.cast());
        free(out.entry_name.cast());
        free(out.error.cast());
        free(out.bindings.cast());
        for p in [out.sizes_groups, out.sizes_bindings] {
            if !p.is_null() {
                drop(Box::from_raw(ptr::slice_from_raw_parts_mut(
                    p,
                    out.sizes_count as usize,
                )));
            }
        }
    }
    *out = SglMslResult::default();
}

fn constants(text: &str) -> Result<PipelineConstants, String> {
    let mut values = PipelineConstants::default();
    if text.is_empty() {
        return Ok(values);
    }
    for line in text.strip_suffix('\n').unwrap_or(text).split('\n') {
        let (key, value) = line.split_once('=').ok_or("expected NAME=number")?;
        let number: f64 = value
            .parse()
            .map_err(|_| format!("invalid override {key}"))?;
        if key.is_empty()
            || value.len() >= 64
            || !number.is_finite()
            || values.len() == 32
            || values.insert(key.to_owned(), number).is_some()
        {
            return Err(format!("invalid or duplicate override {key}"));
        }
    }
    Ok(values)
}

fn translate(
    source: &str,
    stage: u32,
    entry: &str,
    overrides: &str,
    bindings: &[SglMslBinding],
    sizes_slot: i32,
    point_size: bool,
) -> Result<SglMslResult, String> {
    let shader_stage = match stage {
        1 => ShaderStage::Vertex,
        2 => ShaderStage::Fragment,
        4 => ShaderStage::Compute,
        _ => return Err("invalid shader stage".into()),
    };
    // Naga 30 accepts subgroup builtins but rejects the enable directive
    // (wgpu#5555). Blank it in place to preserve diagnostic byte offsets.
    let normalized;
    let source = if source.contains("enable subgroups;") {
        normalized = source.replace("enable subgroups;", "                 ");
        &normalized
    } else {
        source
    };
    let module = naga::front::wgsl::parse_str(source).map_err(|e| e.emit_to_string(source))?;
    let info = Validator::new(ValidationFlags::all(), Capabilities::all())
        .validate(&module)
        .map_err(|e| e.emit_to_string(source))?;
    let (module, info) = process_overrides(
        &module,
        &info,
        Some((shader_stage, entry)),
        &constants(overrides)?,
    )
    .map_err(|e| e.to_string())?;
    let ep = module
        .entry_points
        .first()
        .filter(|ep| ep.stage == shader_stage && ep.name == entry)
        .ok_or_else(|| format!("no {shader_stage:?} entry point '{entry}'"))?;

    let mut resources = msl::EntryPointResources::default();
    if sizes_slot != -1 {
        resources.sizes_buffer = Some(
            sizes_slot
                .try_into()
                .map_err(|_| "invalid sizes buffer slot")?,
        );
    }
    let mut pipeline = msl::PipelineOptions {
        entry_point: Some((shader_stage, entry.to_owned())),
        allow_and_force_point_size: point_size,
        // This ABI supplies Metal stage-in attributes, no pulling mappings.
        vertex_pulling_transform: false,
        ..Default::default()
    };
    for b in bindings
        .iter()
        .filter(|b| u32::from(b.stage_mask) & stage != 0)
    {
        let key = ResourceBinding {
            group: b.group,
            binding: b.binding,
        };
        let slot = b.metal_index.try_into().map_err(|_| "invalid Metal slot")?;
        let mut target = msl::BindTarget {
            mutable: b.is_mutable != 0,
            ..Default::default()
        };
        match b.resource_kind {
            1 | 4 => target.buffer = Some(slot),
            2 => target.texture = Some(slot),
            3 => target.sampler = Some(msl::BindSamplerTarget::Resource(slot)),
            5 | 6 if b.array_count > 0 => {
                target.buffer = Some(slot);
                pipeline.binding_array_length_map.insert(key, b.array_count);
            }
            _ => return Err(format!("invalid binding kind or count for {key:?}")),
        }
        if resources.resources.insert(key, target).is_some() {
            return Err(format!("duplicate binding {key:?}"));
        }
    }

    // Naga 30 writer.rs builds _mslBufferSizes from *all* globals remaining
    // after specialization, even unused declarations in a single-entry module.
    // Only the decision to pass that struct depends on entry point liveness.
    let used = info.get_entry_point(0);
    let mut groups = Vec::new();
    let mut numbers = Vec::new();
    let mut mask = 0u32;
    for (handle, var) in module.global_variables.iter() {
        let ty = &module.types[var.ty].inner;
        if !ty.needs_host_buffer_byte_size(&module.types) {
            continue;
        }
        if matches!(ty, naga::TypeInner::BindingArray { .. }) {
            return Err("storage buffer binding arrays are unsupported".into());
        }
        let key = var.binding.ok_or("runtime array without a binding")?;
        if !used[handle].is_empty() {
            mask |= 1u32
                .checked_shl(groups.len() as u32)
                .ok_or("too many size fields")?;
        }
        groups.push(key.group);
        numbers.push(key.binding);
    }
    if mask == 0 {
        groups.clear();
        numbers.clear();
    } else if groups.len() > u32::BITS as usize {
        return Err("too many size fields".into());
    } else if resources.sizes_buffer.is_some()
        && resources
            .resources
            .values()
            .any(|b| b.buffer == resources.sizes_buffer)
    {
        return Err("sizes slot overlaps a buffer binding".into());
    }

    let options = msl::Options {
        lang_version: (3, 1),
        per_entry_point_map: msl::EntryPointResourceMap::from([(entry.to_owned(), resources)]),
        fake_missing_bindings: false,
        bounds_check_policies: BoundsCheckPolicies {
            index: BoundsCheckPolicy::Restrict,
            buffer: BoundsCheckPolicy::Restrict,
            image_load: BoundsCheckPolicy::Restrict,
            // Like wgpu-hal, avoid Naga's storage-array checks for opaque handles.
            binding_array: BoundsCheckPolicy::Unchecked,
        },
        zero_initialize_workgroup_memory: true,
        ray_query_initialization_tracking: true,
        ..Default::default()
    };
    let (msl, names) =
        msl::write_string(&module, &info, &options, &pipeline).map_err(|e| e.to_string())?;
    let name = names
        .entry_point_names
        .into_iter()
        .next()
        .ok_or("missing Metal entry")?
        .map_err(|e| e.to_string())?;
    let mut result = SglMslResult {
        workgroup_size: if shader_stage == ShaderStage::Compute {
            ep.workgroup_size
        } else {
            [0; 3]
        },
        sizes_buffer_slot: if mask == 0 { -1 } else { sizes_slot },
        needs_sizes_mask: mask,
        sizes_count: groups.len() as u32,
        msl_len: msl.len(),
        msl_source: owned_string(msl),
        entry_name: owned_string(name),
        ..Default::default()
    };
    if result.msl_source.is_null() || result.entry_name.is_null() {
        unsafe { sgl_msl_free(&mut result) };
        return Err("allocation failed".into());
    }
    if mask != 0 {
        result.sizes_groups = Box::into_raw(groups.into_boxed_slice()).cast();
        result.sizes_bindings = Box::into_raw(numbers.into_boxed_slice()).cast();
    }
    Ok(result)
}

unsafe fn input<'a, T>(p: *const T, n: usize) -> Result<&'a [T], String> {
    if n == 0 {
        return Ok(&[]);
    }
    if p.is_null() || n > isize::MAX as usize / size_of::<T>() {
        return Err("invalid input slice".into());
    }
    Ok(unsafe { slice::from_raw_parts(p, n) })
}

/// # Safety
/// All inputs must be aligned, readable for their stated counts and live for
/// this call. `out` must be fresh, writable and disjoint from the inputs.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn sgl_wgsl_to_msl(
    source: *const u8,
    len: usize,
    stage: u32,
    entry: *const u8,
    entry_len: usize,
    overrides: *const u8,
    overrides_len: usize,
    bindings: *const SglMslBinding,
    bindings_len: usize,
    sizes_slot: i32,
    allow_point_size: u32,
    out: *mut SglMslResult,
) -> u32 {
    if out.is_null() {
        return 0;
    }
    let result = std::panic::catch_unwind(|| unsafe {
        let text = |p, n| str::from_utf8(input(p, n)?).map_err(|e| e.to_string());
        translate(
            text(source, len)?,
            stage,
            text(entry, entry_len)?,
            text(overrides, overrides_len)?,
            input(bindings, bindings_len)?,
            sizes_slot,
            allow_point_size != 0,
        )
    })
    .unwrap_or_else(|_| Err("Naga translation panicked".into()));
    let ok = result.is_ok();
    unsafe {
        out.write(result.unwrap_or_else(|error| SglMslResult {
            sizes_buffer_slot: -1,
            error: owned_string(error.replace('\0', "\\0")),
            ..Default::default()
        }))
    };
    u32::from(ok)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn binding(group: u32, binding: u32, resource_kind: u8, metal_index: u32) -> SglMslBinding {
        SglMslBinding {
            group,
            binding,
            resource_kind,
            metal_index,
            stage_mask: 7,
            ..Default::default()
        }
    }

    fn run(
        source: &str,
        stage: u32,
        entry: &str,
        overrides: &str,
        layout: &[SglMslBinding],
        slot: i32,
        check: impl FnOnce(&SglMslResult),
    ) {
        let mut out = translate(source, stage, entry, overrides, layout, slot, false).unwrap();
        check(&out);
        unsafe { sgl_msl_free(&mut out) };
    }

    #[test]
    fn graphics_specializes_only_the_selected_stage() {
        let shader = "
            override gain: f32;
            @group(0) @binding(0) var<uniform> origin: vec4f;
            @group(0) @binding(1) var<storage> offsets: array<vec4f, 4>;
            @group(1) @binding(2) var color: texture_2d<f32>;
            @group(1) @binding(3) var filter0: sampler;
            @vertex fn vs(@location(0) p: vec4f, @builtin(vertex_index) i: u32) -> @builtin(position) vec4f {
                return p + origin + offsets[i];
            }
            @fragment fn fs() -> @location(0) vec4f {
                return textureSample(color, filter0, vec2f(0.5)) * gain;
            }";
        let vs = [binding(0, 0, 1, 2), binding(0, 1, 1, 3)];
        let fs = [binding(1, 2, 2, 4), binding(1, 3, 3, 5)];
        run(shader, 1, "vs", "", &vs, 22, |out| {
            assert_eq!(out.workgroup_size, [0; 3]);
            assert_eq!(out.sizes_buffer_slot, -1);
        });
        run(shader, 2, "fs", "gain=0.25\n", &fs, -1, |_| {});
        assert!(translate(shader, 2, "fs", "", &fs, -1, false).is_err());
        assert!(translate(shader, 2, "fs", "gain=1", &vs, -1, false).is_err());
    }

    #[test]
    fn runtime_sizes_preserve_holes_and_global_order() {
        let shader = "
            struct Data { header: u32, words: array<u32> }
            @group(3) @binding(8) var<storage> first: Data;
            @group(1) @binding(4) var<storage> inactive: array<f32>;
            @group(0) @binding(2) var<storage,read_write> last: array<u32>;
            @compute @workgroup_size(4) fn lengths() {
                last[0] = arrayLength(&first.words) + arrayLength(&last);
            }";
        let layout = [
            SglMslBinding {
                is_mutable: 1,
                ..binding(0, 2, 1, 1)
            },
            binding(3, 8, 1, 9),
        ];
        run(shader, 4, "lengths", "", &layout, 22, |out| {
            assert_eq!(out.sizes_buffer_slot, 22);
            assert_eq!(out.sizes_count, 3);
            assert_eq!(out.needs_sizes_mask, 0b101);
            unsafe {
                assert_eq!(slice::from_raw_parts(out.sizes_groups, 3), &[3, 1, 0]);
                assert_eq!(slice::from_raw_parts(out.sizes_bindings, 3), &[8, 4, 2]);
            }
        });
        assert!(translate(shader, 4, "lengths", "", &layout, -1, false).is_err());
    }

    #[test]
    fn subgroup_and_half_with_specialized_workgroup() {
        let shader = "
            enable subgroups;
            enable f16;
            override width: u32 = 16;
            @group(0) @binding(0) var<storage,read_write> value: f32;
            @compute @workgroup_size(width,2,1) fn sum(@builtin(local_invocation_index) id: u32) {
                let total = subgroupAdd(f32(f16(id)));
                if id == 0 { value = total; }
            }";
        let layout = [SglMslBinding {
            is_mutable: 1,
            ..binding(0, 0, 1, 2)
        }];
        run(shader, 4, "sum", "width=32", &layout, -1, |out| {
            assert_eq!(out.workgroup_size, [32, 2, 1]);
        });
        assert!(translate(shader, 4, "sum", "width=0", &layout, -1, false).is_err());
    }

    #[test]
    fn ray_query_uses_acceleration_structure_buffer() {
        let shader = "
            enable wgpu_ray_query;
            @group(3) @binding(16) var tlas: acceleration_structure;
            @compute @workgroup_size(1) fn trace() {
                var q: ray_query;
                rayQueryInitialize(&q, tlas, RayDesc(0u, 255u, 0.01, 10.0, vec3f(0), vec3f(0,0,1)));
                while rayQueryProceed(&q) {}
            }";
        run(shader, 4, "trace", "", &[binding(3, 16, 4, 7)], -1, |_| {});
        assert!(translate(shader, 4, "trace", "", &[binding(3, 16, 2, 7)], -1, false).is_err());
    }

    #[test]
    fn bindless_ray_maps_take_argument_buffers_without_size_words() {
        let shader = "
            enable wgpu_binding_array;
            @group(2) @binding(0) var maps: binding_array<texture_2d<f32>>;
            @group(2) @binding(1) var filters: binding_array<sampler>;
            @group(0) @binding(0) var<storage,read_write> pixel: vec4f;
            @compute @workgroup_size(1) fn sample_maps(@builtin(global_invocation_id) id: vec3u) {
                pixel = textureSampleLevel(maps[id.x],filters[id.y],vec2f(0.5),0.0);
            }";
        let layout = [
            SglMslBinding {
                array_count: 64,
                ..binding(2, 0, 5, 8)
            },
            SglMslBinding {
                array_count: 18,
                ..binding(2, 1, 6, 9)
            },
            SglMslBinding {
                is_mutable: 1,
                ..binding(0, 0, 1, 1)
            },
        ];
        run(shader, 4, "sample_maps", "", &layout, 22, |out| {
            assert_eq!(out.sizes_buffer_slot, -1);
            assert_eq!(out.sizes_count, 0);
        });
    }
}
