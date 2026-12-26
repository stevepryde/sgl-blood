// SPDX-License-Identifier: MIT OR Apache-2.0
//! WGSL -> SPIR-V translation for the direct Vulkan 1.3 backend (Linux + Windows).
use naga::{
    ShaderStage,
    back::{PipelineConstants, pipeline_constants::process_overrides, spv},
    proc::{BoundsCheckPolicies, BoundsCheckPolicy},
    valid::{Capabilities, ValidationFlags, Validator},
};
use std::{
    ffi::{CString, c_char, c_void},
    ptr, slice, str,
};

#[repr(C)]
#[derive(Default)]
pub struct SglSpvResult {
    pub spv_words: *mut u32,
    pub spv_len: usize,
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
/// Pass NULL or an unmodified result from `sgl_wgsl_to_spv` / `sgl_slang_to_spv`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn sgl_spv_free(out: *mut SglSpvResult) {
    let Some(out) = (unsafe { out.as_mut() }) else {
        return;
    };
    unsafe {
        free(out.spv_words.cast());
        free(out.entry_name.cast());
        free(out.error.cast());
    }
    *out = SglSpvResult::default();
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

fn translate(
    source: &str,
    stage: u32,
    entry: &str,
    overrides: &str,
) -> Result<SglSpvResult, String> {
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
    let info = Validator::new(ValidationFlags::all(), Capabilities::all())
        .validate(&module)
        .map_err(|e| e.emit_to_string(source))?;
    let (module, info) = process_overrides(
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

    // Vulkan 1.3 with negative-height viewport matches WebGPU/Metal/D3D12 NDC Y-up directly,
    // so leave ADJUST_COORDINATE_SPACE unset (consistent with Slang SPIR-V output).
    let options = spv::Options {
        lang_version: (1, 5),
        flags: spv::WriterFlags::LABEL_VARYINGS | spv::WriterFlags::CLAMP_FRAG_DEPTH,
        bounds_check_policies: BoundsCheckPolicies {
            index: BoundsCheckPolicy::ReadZeroSkipWrite,
            buffer: BoundsCheckPolicy::ReadZeroSkipWrite,
            image_load: BoundsCheckPolicy::ReadZeroSkipWrite,
            binding_array: BoundsCheckPolicy::Unchecked,
        },
        zero_initialize_workgroup_memory: spv::ZeroInitializeWorkgroupMemoryMode::Polyfill,
        ..Default::default()
    };
    let pipeline_options = spv::PipelineOptions {
        shader_stage,
        entry_point: entry.to_owned(),
    };
    let words = spv::write_vec(&module, &info, &options, Some(&pipeline_options))
        .map_err(|e| format!("SPIR-V write failed: {e}"))?;
    if words.is_empty() {
        return Err("empty SPIR-V output".into());
    }
    let byte_len = words
        .len()
        .checked_mul(size_of::<u32>())
        .ok_or("SPIR-V size overflow")?;
    let spv_words = unsafe { malloc(byte_len).cast::<u32>() };
    if spv_words.is_null() {
        return Err("out of memory".into());
    }
    unsafe {
        ptr::copy_nonoverlapping(words.as_ptr(), spv_words, words.len());
    }
    let entry_name = c_strdup(entry);
    if entry_name.is_null() {
        unsafe { free(spv_words.cast()) };
        return Err("out of memory".into());
    }
    Ok(SglSpvResult {
        spv_words,
        spv_len: words.len(),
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
pub unsafe extern "C" fn sgl_wgsl_to_spv(
    source: *const u8,
    len: usize,
    stage: u32,
    entry: *const u8,
    entry_len: usize,
    overrides: *const u8,
    overrides_len: usize,
    out: *mut SglSpvResult,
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
        )
    })
    .unwrap_or_else(|_| Err("Naga SPIR-V translation panicked".into()));
    let ok = result.is_ok();
    unsafe {
        out.write(result.unwrap_or_else(|error| SglSpvResult {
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
    fn translates_graphics_and_compute_to_spirv() {
        let shader = "
            override gain: f32 = 1.0;
            @group(0) @binding(0) var<uniform> color: vec4f;
            @vertex fn vs(@builtin(vertex_index) i: u32) -> @builtin(position) vec4f {
                return vec4f(f32(i), 0.0, 0.0, 1.0);
            }
            @fragment fn fs() -> @location(0) vec4f { return color * gain; }
        ";
        let mut vs = translate(shader, 1, "vs", "").unwrap();
        assert!(vs.spv_len > 5);
        unsafe { assert_eq!(*vs.spv_words, 0x07230203) };
        unsafe { sgl_spv_free(&mut vs) };

        let mut fs = translate(shader, 2, "fs", "gain=0.5").unwrap();
        assert!(fs.spv_len > 5);
        unsafe { sgl_spv_free(&mut fs) };
    }

    #[test]
    fn translates_ray_query_and_binding_array_to_spirv() {
        let shader = "
            enable wgpu_ray_query;
            enable wgpu_binding_array;
            @group(0) @binding(0) var scene: acceleration_structure;
            @group(1) @binding(0) var maps: binding_array<texture_2d<f32>>;
            @group(1) @binding(1) var filters: binding_array<sampler>;
            @group(0) @binding(1) var<storage, read_write> out_buf: array<vec4f, 4>;
            @compute @workgroup_size(4) fn cs(@builtin(global_invocation_id) id: vec3u) {
                var q: ray_query;
                rayQueryInitialize(&q, scene, RayDesc(0u, 255u, 0.01, 10.0, vec3f(0), vec3f(0,0,1)));
                while rayQueryProceed(&q) {}
                out_buf[id.x] = textureSampleLevel(maps[id.x], filters[0], vec2f(0.5), 0.0);
            }
        ";
        let mut cs = translate(shader, 4, "cs", "").unwrap();
        assert_eq!(cs.workgroup_size, [4, 1, 1]);
        assert!(cs.spv_len > 5);
        unsafe { sgl_spv_free(&mut cs) };
    }
}
