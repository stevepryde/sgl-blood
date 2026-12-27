// SPDX-License-Identifier: MIT OR Apache-2.0
//! WGSL -> SPIR-V translation for the direct Vulkan 1.3 backend (Linux + Windows).
use naga::{
    ShaderStage,
    back::{PipelineConstants, pipeline_constants::process_overrides, spv},
    proc::{BoundsCheckPolicies, BoundsCheckPolicy},
    valid::{Capabilities, ValidationFlags, Validator},
};
use spirv::{Op, StorageClass};
use std::{
    collections::HashMap,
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

// Naga 30 always decorates arrays and structs for buffer layout (wgpu#7696).
// Vulkan forbids those decorations on Workgroup memory, even in SPIR-V 1.4.
// Clone only the affected types, since a buffer may use the same WGSL type.
fn workgroup_type(
    id: u32,
    composites: &HashMap<u32, &[u32]>,
    copies: &mut HashMap<u32, u32>,
    out: &mut Vec<u32>,
) -> u32 {
    if let Some(&copy) = copies.get(&id) {
        return copy;
    }
    let Some(&declaration) = composites.get(&id) else {
        return id;
    };
    let mut copy = declaration.to_vec();
    // OpTypeArray ends with a length ID, OpTypeStruct has only member types.
    let end = if copy[0] as u16 == Op::TypeArray as u16 {
        3
    } else {
        copy.len()
    };
    for ty in &mut copy[2..end] {
        *ty = workgroup_type(*ty, composites, copies, out);
    }
    copy[1] = out[3]; // SPIR-V header ID bound
    out[3] += 1;
    copies.insert(id, copy[1]);
    out.extend_from_slice(&copy);
    copy[1]
}

// This sees only the SPIR-V emitted by naga below. Keep value types intact
// across aggregate loads and stores, including Naga's zero initialization.
fn separate_workgroup_layout(words: &[u32]) -> Vec<u32> {
    const COPY: u32 = (4 << 16) | Op::CopyLogical as u32;
    let mut composites = HashMap::new();
    let mut copies = HashMap::new();
    let mut pointee = HashMap::new();
    let mut out = Vec::with_capacity(words.len());
    out.extend_from_slice(&words[..5]);
    let mut rest = &words[5..];
    while !rest.is_empty() {
        let inst;
        (inst, rest) = rest.split_at((rest[0] >> 16) as usize);
        match Op::from_u32(inst[0] & 0xffff) {
            Some(Op::TypeArray | Op::TypeStruct) => {
                composites.insert(inst[1], inst);
            }
            Some(Op::TypePointer) if inst[2] == StorageClass::Workgroup as u32 => {
                let ty = workgroup_type(inst[3], &composites, &mut copies, &mut out);
                if ty != inst[3] {
                    pointee.insert(inst[1], ty);
                    out.extend([inst[0], inst[1], inst[2], ty]);
                    continue;
                }
            }
            Some(Op::Variable | Op::AccessChain | Op::FunctionParameter) => {
                if let Some(&ty) = pointee.get(&inst[1]) {
                    pointee.insert(inst[2], ty);
                }
            }
            Some(Op::Load) if pointee.contains_key(&inst[3]) => {
                let temp = out[3];
                out[3] += 1;
                out.extend([inst[0], pointee[&inst[3]], temp]);
                out.extend_from_slice(&inst[3..]);
                out.extend([COPY, inst[1], inst[2], temp]);
                continue;
            }
            Some(Op::Store) if pointee.contains_key(&inst[1]) => {
                let temp = out[3];
                out[3] += 1;
                out.extend([COPY, pointee[&inst[1]], temp, inst[2]]);
                out.extend([inst[0], inst[1], temp]);
                out.extend_from_slice(&inst[3..]);
                continue;
            }
            _ => {}
        }
        out.extend_from_slice(inst);
    }
    out
}

// Without a pipeline layout the standalone translator emits a real runtime
// descriptor array. Naga 30 emits OpTypeRuntimeArray without its capability
// and only requests the SPIR-V 1.4 extension for nonuniform indexing.
fn declare_runtime_descriptors(words: &mut Vec<u32>) {
    let capability = spirv::Capability::RuntimeDescriptorArray as u32;
    let mut end = 5; // SPIR-V header
    while words[end] as u16 == Op::Capability as u16 {
        if words[end + 1] == capability {
            return;
        }
        end += 2;
    }
    let mut declarations = vec![(2 << 16) | Op::Capability as u32, capability];
    let name = b"SPV_EXT_descriptor_indexing\0".chunks_exact(4);
    declarations.push(((name.len() as u32 + 1) << 16) | Op::Extension as u32);
    declarations.extend(name.map(|word| u32::from_le_bytes(word.try_into().unwrap())));
    let mut ext = end;
    while words[ext] as u16 == Op::Extension as u16 {
        if words[ext..].starts_with(&declarations[2..]) {
            declarations.truncate(2);
            break;
        }
        ext += (words[ext] >> 16) as usize;
    }
    words.splice(end..end, declarations);
}

fn translate(
    source: &str,
    stage: u32,
    entry: &str,
    overrides: &str,
    arrays: Option<&[[u32; 3]]>,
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

    // Naga uses the declared size when clamping a fixed array index. Replacing
    // that size with a shorter layout would leave the original clamp in place.
    // Specialize only unsized arrays, after resolving overrides for this entry.
    let mut binding_map = spv::BindingMap::default();
    let mut runtime_descriptors = false;
    for (handle, var) in module.global_variables.iter() {
        let naga::TypeInner::BindingArray { size, .. } = module.types[var.ty].inner else {
            continue;
        };
        if info.get_entry_point(0)[handle].is_empty() {
            continue;
        }
        let Some(arrays) = arrays else {
            runtime_descriptors |= size == naga::ArraySize::Dynamic;
            continue;
        };
        let Some(key) = var.binding else { continue };
        let Some(&[group, binding, count]) = arrays
            .iter()
            .find(|a| a[0] == key.group && a[1] == key.binding)
        else {
            return Err(format!(
                "missing layout for binding array at group {} binding {}",
                key.group, key.binding
            ));
        };
        if count == 0 || matches!(size, naga::ArraySize::Constant(n) if n.get() > count) {
            return Err(format!(
                "binding array at group {group} binding {binding} exceeds layout count {count}"
            ));
        }
        if size == naga::ArraySize::Dynamic {
            binding_map.insert(
                key,
                spv::BindingInfo {
                    descriptor_set: group,
                    binding,
                    binding_array_size: Some(count),
                },
            );
        }
    }

    // Vulkan 1.3 with negative-height viewport matches WebGPU/Metal/D3D12 NDC Y-up directly,
    // so leave ADJUST_COORDINATE_SPACE unset (consistent with Slang SPIR-V output).
    let options = spv::Options {
        // Naga 30 emits Offset and ArrayStride even on Function and Private
        // types. Vulkan permits those decorations through SPIR-V 1.4.
        lang_version: (1, 4),
        flags: spv::WriterFlags::LABEL_VARYINGS | spv::WriterFlags::CLAMP_FRAG_DEPTH,
        binding_map,
        bounds_check_policies: BoundsCheckPolicies {
            // Like wgpu's Vulkan backend, clamp indices in the shader. Naga
            // cannot emit conditional accesses for atomic read-modify-write.
            index: BoundsCheckPolicy::Restrict,
            buffer: BoundsCheckPolicy::Restrict,
            image_load: BoundsCheckPolicy::ReadZeroSkipWrite,
            // The original standalone ABI has no layout to use for a dynamic
            // array clamp. The Vulkan driver always supplies the actual layout.
            binding_array: if arrays.is_some() {
                BoundsCheckPolicy::Restrict
            } else {
                BoundsCheckPolicy::Unchecked
            },
        },
        zero_initialize_workgroup_memory: spv::ZeroInitializeWorkgroupMemoryMode::Polyfill,
        ..Default::default()
    };
    let pipeline_options = spv::PipelineOptions {
        shader_stage,
        entry_point: entry.to_owned(),
    };
    let mut words = spv::write_vec(&module, &info, &options, Some(&pipeline_options))
        .map_err(|e| format!("SPIR-V write failed: {e}"))?;
    if words.is_empty() {
        return Err("empty SPIR-V output".into());
    }
    if runtime_descriptors {
        declare_runtime_descriptors(&mut words);
    }
    let words = if module.global_variables.iter().any(|(_, var)| {
        var.space == naga::AddressSpace::WorkGroup
            && matches!(
                module.types[var.ty].inner,
                naga::TypeInner::Array { .. } | naga::TypeInner::Struct { .. }
            )
    }) {
        separate_workgroup_layout(&words)
    } else {
        words
    };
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
    unsafe {
        sgl_wgsl_to_spv_with_layout(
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
/// As for `sgl_wgsl_to_spv`. Each layout entry is a readable triple of u32s.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn sgl_wgsl_to_spv_with_layout(
    source: *const u8,
    len: usize,
    stage: u32,
    entry: *const u8,
    entry_len: usize,
    overrides: *const u8,
    overrides_len: usize,
    arrays: *const [u32; 3],
    array_count: usize,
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
            if arrays.is_null() && array_count == 0 {
                None
            } else {
                Some(input(arrays, array_count)?)
            },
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
    fn fixed_binding_arrays_cannot_shrink_below_shader_accesses() {
        let shader = "
            enable wgpu_binding_array;
            @group(0) @binding(0) var maps: binding_array<texture_2d<f32>, 8>;
            @fragment fn fs() -> @location(0) vec4f {
                return textureLoad(maps[5], vec2i(0), 0);
            }
        ";
        let mut valid = translate(shader, 2, "fs", "", Some(&[[0, 0, 8]])).unwrap();
        unsafe { sgl_spv_free(&mut valid) };
        assert!(translate(shader, 2, "fs", "", Some(&[[0, 0, 2]])).is_err());
        let unused = shader.replace("textureLoad(maps[5], vec2i(0), 0)", "vec4f(0)");
        let mut valid = translate(&unused, 2, "fs", "", Some(&[[0, 0, 2]])).unwrap();
        unsafe { sgl_spv_free(&mut valid) };
    }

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
        let mut vs = translate(shader, 1, "vs", "", Some(&[])).unwrap();
        assert!(vs.spv_len > 5);
        unsafe { assert_eq!(*vs.spv_words, 0x07230203) };
        unsafe { sgl_spv_free(&mut vs) };

        let mut fs = translate(shader, 2, "fs", "gain=0.5", Some(&[])).unwrap();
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
        let mut cs = translate(shader, 4, "cs", "", Some(&[[1, 0, 4], [1, 1, 1]])).unwrap();
        assert_eq!(cs.workgroup_size, [4, 1, 1]);
        assert!(cs.spv_len > 5);
        unsafe { sgl_spv_free(&mut cs) };
        let mut standalone = SglSpvResult::default();
        unsafe {
            let ok = sgl_wgsl_to_spv(
                shader.as_ptr(),
                shader.len(),
                4,
                b"cs".as_ptr(),
                2,
                ptr::null(),
                0,
                &mut standalone,
            );
            sgl_spv_free(&mut standalone);
            assert_eq!(ok, 1);
        }
    }
}
