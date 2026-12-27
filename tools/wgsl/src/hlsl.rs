// SPDX-License-Identifier: MIT OR Apache-2.0
//! WGSL -> HLSL SM 6.6 translation for the direct D3D12 backend (Windows).
use naga::{
    ArraySize, ShaderStage, TypeInner,
    back::{PipelineConstants, hlsl, pipeline_constants::process_overrides},
    valid::{Capabilities, ValidationFlags, Validator},
};
use std::{
    collections::{BTreeMap, HashSet},
    ffi::{CString, c_char, c_void},
    ptr, slice, str,
};

#[repr(C)]
#[derive(Default)]
pub struct SglHlslResult {
    pub hlsl_source: *mut c_char,
    pub hlsl_len: usize,
    pub entry_name: *mut c_char,
    pub error: *mut c_char,
    pub workgroup_size: [u32; 3],
}

unsafe extern "C" {
    fn malloc(size: usize) -> *mut c_void;
    fn free(p: *mut c_void);
}

fn c_strdup(s: &str) -> *mut c_char {
    let Ok(c) = CString::new(s.replace('\0', "\\0")) else {
        return ptr::null_mut();
    };
    let bytes = c.as_bytes_with_nul();
    unsafe {
        let p = malloc(bytes.len()).cast::<c_char>();
        if !p.is_null() {
            ptr::copy_nonoverlapping(bytes.as_ptr().cast::<c_char>(), p, bytes.len());
        }
        p
    }
}

/// # Safety
/// Pass NULL or an unmodified result from a WGSL or Slang HLSL translation.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn sgl_hlsl_free(out: *mut SglHlslResult) {
    let Some(out) = (unsafe { out.as_mut() }) else {
        return;
    };
    unsafe {
        free(out.hlsl_source.cast());
        free(out.entry_name.cast());
        free(out.error.cast());
    }
    *out = SglHlslResult::default();
}

fn parse_overrides(text: &str) -> Result<PipelineConstants, String> {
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

// Naga 30 keys storage image queries by WGSL format and access. Different
// keys can produce the same RWTexture type, e.g. LumaTail's read and write
// rgba16float textures. DXC also treats unorm/snorm as the same overload
// as plain float (SSR's stencil mask and ray direction). Compare complete
// helper blocks modulo that qualifier, leaving actual texture types intact.
fn dedup_storage_queries(code: String) -> String {
    if !code.contains(" NagaRW") {
        return code;
    }
    let mut seen = HashSet::new();
    code.split_inclusive("\n\n")
        .filter(|&block| {
            let Some(("uint" | "uint2" | "uint3", name)) = block.split_once(' ') else {
                return true;
            };
            let query = name.starts_with("NagaRWDimensions") || name.starts_with("NagaRWNumLayers");
            if !query || !block.ends_with("\n}\n\n") {
                return true;
            }
            let Some((signature, rest)) = block.split_once('<') else {
                return true;
            };
            let normalized = rest
                .strip_prefix("unorm ")
                .or_else(|| rest.strip_prefix("snorm "))
                .unwrap_or(rest);
            seen.insert((signature, normalized))
        })
        .collect()
}

fn translate(
    source: &str,
    stage: u32,
    entry: &str,
    overrides: &str,
    bindings: Option<&[[u32; 3]]>,
) -> Result<SglHlslResult, String> {
    let shader_stage = match stage {
        1 => ShaderStage::Vertex,
        2 => ShaderStage::Fragment,
        4 => ShaderStage::Compute,
        _ => return Err("invalid shader stage".into()),
    };
    let normalized;
    let source = if source.contains("enable subgroups;") {
        normalized = source.replace("enable subgroups;", "                 ");
        &normalized
    } else {
        source
    };
    let module = naga::front::wgsl::parse_str(source).map_err(|e| e.emit_to_string(source))?;
    let mut validator = Validator::new(ValidationFlags::all(), Capabilities::all());
    let info = validator
        .validate(&module)
        .map_err(|e| e.emit_to_string(source))?;
    let (mut module, mut info) = process_overrides(
        &module,
        &info,
        Some((shader_stage, entry)),
        &parse_overrides(overrides)?,
    )
    .map_err(|e| e.to_string())?;
    let ep = module
        .entry_points
        .first()
        .filter(|ep| ep.stage == shader_stage && ep.name == entry)
        .ok_or_else(|| format!("no {shader_stage:?} entry point '{entry}'"))?;
    let workgroup_size = if shader_stage == ShaderStage::Compute {
        ep.workgroup_size
    } else {
        [0; 3]
    };

    // process_overrides can skip compaction for a single entry point. An
    // unused array can share a binding with an active resource, so omitting
    // its binding target alone cannot keep Naga from emitting it unsized.
    if module.global_variables.iter().any(|(handle, var)| {
        matches!(module.types[var.ty].inner, TypeInner::BindingArray { .. })
            && info.get_entry_point(0)[handle].is_empty()
    }) {
        naga::compact::compact(module.to_mut(), naga::compact::KeepUnused::No);
        info = std::borrow::Cow::Owned(
            validator
                .validate_resolved_overrides(&module)
                .map_err(|e| e.emit_to_string(source))?,
        );
    }

    // Map every WGSL (@group(g), @binding(b)) directly to HLSL (space = g, register = b).
    // For samplers, Naga 30 indexes into a per-group sampler index buffer (t<g>, space253)
    // referencing the shader-visible sampler heap (s0 space254 / space255).
    let mut binding_map = BTreeMap::new();
    let mut sampler_buffer_binding_map = BTreeMap::new();
    for g in 0..4u32 {
        sampler_buffer_binding_map.insert(
            hlsl::SamplerIndexBufferKey { group: g },
            hlsl::BindTarget {
                space: 253,
                register: g,
                binding_array_size: None,
                dynamic_storage_buffer_offsets_index: None,
                restrict_indexing: false,
            },
        );
    }
    for (handle, var) in module.global_variables.iter() {
        let Some(rb) = var.binding else { continue };
        if info.get_entry_point(0)[handle].is_empty() {
            continue;
        }
        let mut target = hlsl::BindTarget {
            space: rb.group as u8,
            register: rb.binding,
            ..Default::default()
        };
        if let TypeInner::BindingArray { size, .. } = module.types[var.ty].inner {
            let group = rb.group;
            let binding = rb.binding;
            let count = match (bindings, size) {
                // The original ABI has no layout. Only declared bounds are available.
                (None, ArraySize::Constant(n)) => n.get(),
                _ => bindings
                    .unwrap_or_default()
                    .iter()
                    .find(|b| b[0] == group && b[1] == binding)
                    .map(|b| b[2])
                    .ok_or_else(|| {
                        format!("missing layout for array at group {group} binding {binding}")
                    })?,
            };
            if count == 0 || matches!(size, ArraySize::Constant(n) if n.get() > count) {
                return Err(format!(
                    "binding array at group {group} binding {binding} exceeds layout count {count}"
                ));
            }
            if size == ArraySize::Dynamic {
                target.binding_array_size = Some(count);
            }
        }
        binding_map.insert(rb, target);
    }

    let options = hlsl::Options {
        shader_model: hlsl::ShaderModel::V6_6,
        binding_map,
        sampler_heap_target: hlsl::SamplerHeapBindTargets {
            standard_samplers: hlsl::BindTarget {
                space: 254,
                register: 0,
                ..Default::default()
            },
            comparison_samplers: hlsl::BindTarget {
                space: 255,
                register: 0,
                ..Default::default()
            },
        },
        sampler_buffer_binding_map,
        fake_missing_bindings: false,
        zero_initialize_workgroup_memory: true,
        restrict_indexing: true,
        ..Default::default()
    };
    let pipeline_options = hlsl::PipelineOptions {
        entry_point: Some((shader_stage, entry.to_owned())),
    };
    let mut hlsl_code = String::new();
    let mut writer = hlsl::Writer::new(&mut hlsl_code, &options, &pipeline_options);
    let reflection = writer
        .write(&module, &info, None)
        .map_err(|e| format!("HLSL write failed: {e}"))?;
    let resolved_entry = reflection
        .entry_point_names
        .into_iter()
        .next()
        .ok_or("missing HLSL entry point")?
        .map_err(|e| format!("HLSL entry error: {e}"))?;

    let hlsl_code = dedup_storage_queries(hlsl_code);
    let hlsl_len = hlsl_code.len();
    let hlsl_source = c_strdup(&hlsl_code);
    let entry_name = c_strdup(&resolved_entry);
    if hlsl_source.is_null() || entry_name.is_null() {
        unsafe {
            free(hlsl_source.cast());
            free(entry_name.cast());
        }
        return Err("out of memory".into());
    }
    Ok(SglHlslResult {
        hlsl_source,
        hlsl_len,
        entry_name,
        error: ptr::null_mut(),
        workgroup_size,
    })
}

unsafe fn input<'a, T>(ptr: *const T, len: usize) -> Result<&'a [T], String> {
    if len == 0 {
        return Ok(&[]);
    }
    if ptr.is_null() || len > isize::MAX as usize / size_of::<T>().max(1) {
        return Err("null or oversized input slice".into());
    }
    Ok(unsafe { slice::from_raw_parts(ptr, len) })
}

/// # Safety
/// All non-empty input slices must be readable for the duration of the call; `out` must be writable.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn sgl_wgsl_to_hlsl(
    source: *const u8,
    len: usize,
    stage: u32,
    entry: *const u8,
    entry_len: usize,
    overrides: *const u8,
    overrides_len: usize,
    out: *mut SglHlslResult,
) -> u32 {
    unsafe {
        sgl_wgsl_to_hlsl_with_layout(
            source,
            len,
            stage,
            entry,
            entry_len,
            overrides,
            overrides_len,
            ptr::null(),
            0,
            out,
        )
    }
}

/// # Safety
/// As for `sgl_wgsl_to_hlsl`. Each layout entry is a readable triple of u32s.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn sgl_wgsl_to_hlsl_with_layout(
    source: *const u8,
    len: usize,
    stage: u32,
    entry: *const u8,
    entry_len: usize,
    overrides: *const u8,
    overrides_len: usize,
    bindings: *const [u32; 3],
    binding_count: usize,
    out: *mut SglHlslResult,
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
            if bindings.is_null() && binding_count == 0 {
                None
            } else {
                Some(input(bindings, binding_count)?)
            },
        )
    })
    .unwrap_or_else(|_| Err("Naga HLSL translation panicked".into()));
    let ok = result.is_ok();
    unsafe {
        out.write(result.unwrap_or_else(|error| SglHlslResult {
            error: c_strdup(&error),
            ..Default::default()
        }));
    }
    u32::from(ok)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn unsized_ray_maps_require_only_active_bindings() {
        let shader = "
            enable wgpu_binding_array;
            @group(0) @binding(0) var<storage, read_write> pixels: array<u32, 4>;
            @group(1) @binding(0) var maps: binding_array<texture_2d<f32>>;
            @group(1) @binding(1) var filters: binding_array<sampler>;
            @group(0) @binding(0) var unused: binding_array<texture_2d<f32>>;
            @compute @workgroup_size(1) fn cs(@builtin(global_invocation_id) id: vec3u) {
                let c = textureSampleLevel(maps[id.x / 2u], filters[17u * (id.x % 2u)], vec2f(1.25, 0.5), 0.0);
                pixels[id.x] = pack4x8unorm(c);
            }
        ";
        let mut cs = translate(shader, 4, "cs", "", Some(&[[1, 0, 2], [1, 1, 18]])).unwrap();
        unsafe { sgl_hlsl_free(&mut cs) };
        assert!(translate(shader, 4, "cs", "", None).is_err());
        assert!(translate(shader, 4, "cs", "", Some(&[[1, 0, 2]])).is_err());
        assert!(translate(shader, 4, "cs", "", Some(&[[1, 0, 0], [1, 1, 18]])).is_err());
    }

    #[test]
    fn fixed_binding_arrays_cannot_shrink_below_shader_accesses() {
        let shader = "
            enable wgpu_binding_array;
            @group(0) @binding(0) var maps: binding_array<texture_2d<f32>, 8>;
            @fragment fn fs() -> @location(0) vec4f {
                return textureLoad(maps[5], vec2i(0), 0);
            }
        ";
        let mut fs = translate(shader, 2, "fs", "", None).unwrap();
        unsafe { sgl_hlsl_free(&mut fs) };
        assert!(translate(shader, 2, "fs", "", Some(&[[0, 0, 2]])).is_err());
    }

    #[test]
    fn translates_graphics_and_compute_to_hlsl_sm66() {
        let shader = "
            override gain: f32 = 1.0;
            @group(0) @binding(0) var<uniform> color: vec4f;
            @group(1) @binding(2) var tex: texture_2d<f32>;
            @group(1) @binding(3) var samp: sampler;
            @vertex fn vs(@builtin(vertex_index) i: u32) -> @builtin(position) vec4f {
                return vec4f(f32(i), 0.0, 0.0, 1.0);
            }
            @fragment fn fs() -> @location(0) vec4f {
                return textureSample(tex, samp, vec2f(0.5)) * color * gain;
            }
        ";
        let mut vs = translate(shader, 1, "vs", "", None).unwrap();
        assert!(vs.hlsl_len > 20);
        unsafe { sgl_hlsl_free(&mut vs) };

        let mut fs = translate(shader, 2, "fs", "gain=0.5", None).unwrap();
        let text = unsafe {
            str::from_utf8(slice::from_raw_parts(fs.hlsl_source.cast::<u8>(), fs.hlsl_len)).unwrap()
        };
        assert!(text.contains("register(b0)"));
        assert!(text.contains("register(t2, space1)"));
        assert!(text.contains("space253"));
        assert!(text.contains("space254"));
        unsafe { sgl_hlsl_free(&mut fs) };
    }
}
