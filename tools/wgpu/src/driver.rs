// SPDX-License-Identifier: MIT OR Apache-2.0
//! `wgpu 30.0.1` implementation of `sgl.gpu.Driver` (`sgl_*`), including
//! bindless ray-map arrays, hardware RT BLAS/TLAS acceleration structures,
//! multi-draw indirect, and pipeline caching.

use crate::handles::{
    BlasHandle, DeviceHandle, MAX_ATTRIBUTES, MAX_LAYOUT_ENTRIES, MAX_SLOTS, SglHandle,
    TlasHandle, arc_borrow, arc_into_handle, arc_release, arc_retain, box_borrow_mut,
    box_into_handle, box_take, format_code, parse_overrides, texture_format, valid_group,
    valid_layout, valid_layouts, valid_pass, valid_pipeline, valid_sampler, valid_upload,
    valid_view,
};
use crate::host::ray_maps_capacity;
use std::num::NonZeroU32;
use std::sync::Arc;
use std::sync::atomic::{AtomicU8, Ordering};

const RAY_MAP_SAMPLERS: u32 = 18;

unsafe fn current_encoder<'a>(encoder: SglHandle) -> Option<&'a mut wgpu::CommandEncoder> {
    unsafe { box_borrow_mut::<crate::handles::EncoderHandle>(encoder) }.map(|e| &mut e.current)
}

fn slice_from_raw<'a, T>(ptr: *const T, len: usize) -> Option<&'a [T]> {
    if len == 0 {
        return Some(&[]);
    }
    if ptr.is_null() {
        return None;
    }
    Some(unsafe { std::slice::from_raw_parts(ptr, len) })
}

fn compare_fn(code: u32) -> Option<wgpu::CompareFunction> {
    use wgpu::CompareFunction as C;
    match code {
        0 => None,
        1 => Some(C::LessEqual),
        2 => Some(C::GreaterEqual),
        3 => Some(C::Greater),
        4 => Some(C::Less),
        5 => Some(C::Always),
        6 => Some(C::Equal),
        _ => None,
    }
}

fn address_mode(code: u32) -> wgpu::AddressMode {
    match code {
        1 => wgpu::AddressMode::Repeat,
        2 => wgpu::AddressMode::MirrorRepeat,
        _ => wgpu::AddressMode::ClampToEdge,
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn sgl_limit(device: SglHandle, which: u32) -> u64 {
    let Some(dev) = (unsafe { arc_borrow::<DeviceHandle>(device) }) else {
        return 0;
    };
    let f = dev.device.features();
    let l = dev.device.limits();
    match which {
        0 => l.max_texture_dimension_2d as u64,
        1 => l.max_buffer_size,
        2 => l.max_storage_buffer_binding_size as u64,
        3 => u64::from(
            f.contains(wgpu::Features::TEXTURE_ADAPTER_SPECIFIC_FORMAT_FEATURES)
                || f.contains(wgpu::Features::RG11B10UFLOAT_RENDERABLE),
        ),
        4 => l.max_storage_textures_per_shader_stage as u64,
        5 => u64::from(f.contains(wgpu::Features::FLOAT32_FILTERABLE)),
        6 => l.max_sampled_textures_per_shader_stage as u64,
        7 => l.max_bind_groups as u64,
        8 => l.max_compute_workgroups_per_dimension as u64,
        9 => u64::from(f.contains(wgpu::Features::SHADER_F16)),
        10 => u64::from(f.contains(wgpu::Features::TEXTURE_COMPRESSION_BC)),
        11 => u64::from(f.contains(wgpu::Features::TEXTURE_COMPRESSION_ETC2)),
        12 => u64::from(f.contains(wgpu::Features::TEXTURE_COMPRESSION_ASTC)),
        13 => l.max_texture_dimension_3d as u64,
        14 => l.max_texture_array_layers as u64,
        15 => l.max_color_attachment_bytes_per_sample as u64,
        16 => u64::from(f.contains(wgpu::Features::DEPTH_CLIP_CONTROL)),
        // --- Extended hardware capabilities (17..29) ---
        17 => ray_maps_capacity(f, &l) as u64,
        18 => u64::from(
            f.contains(wgpu::Features::EXPERIMENTAL_RAY_QUERY)
                && l.max_blas_primitive_count > 0
                && l.max_blas_geometry_count > 0
                && l.max_tlas_instance_count > 0
                && l.max_acceleration_structures_per_shader_stage > 0,
        ),
        19 => l.max_blas_primitive_count as u64,
        20 => l.max_blas_geometry_count as u64,
        21 => l.max_tlas_instance_count as u64,
        22 => l.max_acceleration_structures_per_shader_stage as u64,
        // Metal supports candidate-hit masked triangles in TLAS.
        23 => u64::from(
            dev.is_metal
                && f.contains(wgpu::Features::EXPERIMENTAL_RAY_QUERY)
                && l.max_tlas_instance_count > 0,
        ),
        24 => u64::from(f.contains(wgpu::Features::SUBGROUP)),
        25 => u64::from(f.contains(wgpu::Features::MULTI_DRAW_INDIRECT_COUNT)),
        26 => {
            if f.contains(wgpu::Features::IMMEDIATES) {
                l.max_immediate_size as u64
            } else {
                0
            }
        }
        27 => u64::from(dev.metalfx_supported),
        28 => u64::from(f.contains(wgpu::Features::RG11B10UFLOAT_RENDERABLE)),
        29 => u64::from(dev.cache.is_some()),
        _ => 0,
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn sgl_buffer(device: SglHandle, size: u64, usage: u32) -> SglHandle {
    let Some(dev) = (unsafe { arc_borrow::<DeviceHandle>(device) }) else {
        return 0;
    };
    let mut u = wgpu::BufferUsages::from_bits_truncate(usage);
    // Allow vertex/index buffers to feed BLAS builds automatically when RT is enabled.
    if dev
        .device
        .features()
        .contains(wgpu::Features::EXPERIMENTAL_RAY_QUERY)
        && (u.intersects(wgpu::BufferUsages::VERTEX | wgpu::BufferUsages::INDEX | wgpu::BufferUsages::STORAGE))
    {
        u |= wgpu::BufferUsages::BLAS_INPUT;
    }
    let buf = dev.device.create_buffer(&wgpu::BufferDescriptor {
        label: None,
        size,
        usage: u,
        mapped_at_creation: false,
    });
    arc_into_handle(buf)
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn sgl_write(
    queue: SglHandle,
    buffer: SglHandle,
    bytes: *const u8,
    length: usize,
) {
    let Some(data) = slice_from_raw(bytes, length) else {
        return;
    };
    if data.is_empty() {
        return;
    }
    let Some(q) = (unsafe { arc_borrow::<wgpu::Queue>(queue) }) else {
        return;
    };
    let Some(b) = (unsafe { arc_borrow::<wgpu::Buffer>(buffer) }) else {
        return;
    };
    q.write_buffer(b, 0, data);
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn sgl_rows(
    queue: SglHandle,
    buffer: SglHandle,
    data: *const [f32; 4],
    rows: usize,
) {
    if data.is_null() || rows == 0 || rows > usize::MAX / 16 {
        return;
    }
    let bytes = unsafe { std::slice::from_raw_parts(data as *const u8, rows * 16) };
    let Some(q) = (unsafe { arc_borrow::<wgpu::Queue>(queue) }) else {
        return;
    };
    let Some(b) = (unsafe { arc_borrow::<wgpu::Buffer>(buffer) }) else {
        return;
    };
    q.write_buffer(b, 0, bytes);
}

#[unsafe(no_mangle)]
pub extern "C" fn sgl_texture(
    device: SglHandle,
    w: u32,
    h: u32,
    layers: u32,
    format: u32,
    samples: u32,
    usage: u32,
) -> SglHandle {
    sgl_texture_ex(device, w, h, layers, 1, format, samples, usage)
}

#[unsafe(no_mangle)]
pub extern "C" fn sgl_texture_ex(
    device: SglHandle,
    w: u32,
    h: u32,
    layers: u32,
    mips: u32,
    format: u32,
    samples: u32,
    usage: u32,
) -> SglHandle {
    let Some(fmt) = texture_format(format) else {
        return 0;
    };
    if mips == 0 || w == 0 || h == 0 || layers == 0 {
        return 0;
    }
    let Some(dev) = (unsafe { arc_borrow::<DeviceHandle>(device) }) else {
        return 0;
    };
    let mut alt_storage = [fmt; 1];
    let view_formats: &[wgpu::TextureFormat] = if format <= 4 || format == 24 || format == 25 {
        let alt_code = if format >= 24 {
            format ^ 1
        } else {
            ((format - 1) ^ 1) + 1
        };
        if let Some(alt) = texture_format(alt_code) {
            alt_storage[0] = alt;
            &alt_storage
        } else {
            &[]
        }
    } else {
        &[]
    };
    let tex = dev.device.create_texture(&wgpu::TextureDescriptor {
        label: None,
        size: wgpu::Extent3d {
            width: w,
            height: h,
            depth_or_array_layers: layers,
        },
        mip_level_count: mips,
        sample_count: samples,
        dimension: wgpu::TextureDimension::D2,
        format: fmt,
        usage: wgpu::TextureUsages::from_bits_truncate(usage),
        view_formats,
    });
    arc_into_handle(tex)
}

#[unsafe(no_mangle)]
pub extern "C" fn sgl_texture_3d(
    device: SglHandle,
    w: u32,
    h: u32,
    d: u32,
    mips: u32,
    format: u32,
    usage: u32,
) -> SglHandle {
    let Some(fmt) = texture_format(format) else {
        return 0;
    };
    if w == 0 || h == 0 || d == 0 || mips == 0 {
        return 0;
    }
    let Some(dev) = (unsafe { arc_borrow::<DeviceHandle>(device) }) else {
        return 0;
    };
    let tex = dev.device.create_texture(&wgpu::TextureDescriptor {
        label: None,
        size: wgpu::Extent3d {
            width: w,
            height: h,
            depth_or_array_layers: d,
        },
        mip_level_count: mips,
        sample_count: 1,
        dimension: wgpu::TextureDimension::D3,
        format: fmt,
        usage: wgpu::TextureUsages::from_bits_truncate(usage),
        view_formats: &[],
    });
    arc_into_handle(tex)
}

#[unsafe(no_mangle)]
pub extern "C" fn sgl_view(texture: SglHandle, base: u32, layers: u32) -> SglHandle {
    let Some(tex) = (unsafe { arc_borrow::<wgpu::Texture>(texture) }) else {
        return 0;
    };
    sgl_view_mip(texture, base, layers, 0, tex.mip_level_count(), 0)
}

#[unsafe(no_mangle)]
pub extern "C" fn sgl_view_mip(
    texture: SglHandle,
    base: u32,
    layers: u32,
    mip: u32,
    mips: u32,
    format: u32,
) -> SglHandle {
    if mips == 0 || (format != 0 && texture_format(format).is_none()) {
        return 0;
    }
    let Some(tex) = (unsafe { arc_borrow::<wgpu::Texture>(texture) }) else {
        return 0;
    };
    let view = tex.create_view(&wgpu::TextureViewDescriptor {
        label: None,
        format: if format != 0 {
            texture_format(format)
        } else {
            None
        },
        dimension: Some(if layers == 1 {
            wgpu::TextureViewDimension::D2
        } else {
            wgpu::TextureViewDimension::D2Array
        }),
        usage: None,
        aspect: wgpu::TextureAspect::All,
        base_mip_level: mip,
        mip_level_count: Some(mips),
        base_array_layer: base,
        array_layer_count: Some(if layers != 0 { layers } else { 1 }),
    });
    arc_into_handle(view)
}

#[unsafe(no_mangle)]
pub extern "C" fn sgl_view_ex(
    texture: SglHandle,
    dim: u32,
    base_layer: u32,
    layers: u32,
    base_mip: u32,
    mips: u32,
    format: u32,
    aspect: u32,
) -> SglHandle {
    if !valid_view(dim, base_layer, layers, mips, format, aspect) {
        return 0;
    }
    let Some(tex) = (unsafe { arc_borrow::<wgpu::Texture>(texture) }) else {
        return 0;
    };
    let dimension = match dim {
        1 => wgpu::TextureViewDimension::D2,
        2 => wgpu::TextureViewDimension::D2Array,
        3 => wgpu::TextureViewDimension::Cube,
        4 => wgpu::TextureViewDimension::CubeArray,
        5 => wgpu::TextureViewDimension::D3,
        _ => return 0,
    };
    let aspect = match aspect {
        1 => wgpu::TextureAspect::DepthOnly,
        2 => wgpu::TextureAspect::StencilOnly,
        _ => wgpu::TextureAspect::All,
    };
    let view = tex.create_view(&wgpu::TextureViewDescriptor {
        label: None,
        format: if format != 0 {
            texture_format(format)
        } else {
            None
        },
        dimension: Some(dimension),
        usage: None,
        aspect,
        base_mip_level: base_mip,
        mip_level_count: Some(mips),
        base_array_layer: base_layer,
        array_layer_count: Some(layers),
    });
    arc_into_handle(view)
}

#[unsafe(no_mangle)]
pub extern "C" fn sgl_retain(kind: u32, handle: SglHandle) {
    if handle == 0 {
        return;
    }
    unsafe {
        match kind {
            1 => arc_retain::<wgpu::Buffer>(handle),
            2 => arc_retain::<wgpu::Sampler>(handle),
            3 => arc_retain::<wgpu::TextureView>(handle),
            4 => arc_retain::<wgpu::Texture>(handle),
            5 => arc_retain::<wgpu::ShaderModule>(handle),
            6 => arc_retain::<wgpu::BindGroupLayout>(handle),
            7 => arc_retain::<wgpu::BindGroup>(handle),
            8 => arc_retain::<wgpu::RenderPipeline>(handle),
            9 => arc_retain::<wgpu::ComputePipeline>(handle),
            12 => arc_retain::<BlasHandle>(handle),
            13 => arc_retain::<TlasHandle>(handle),
            _ => {}
        }
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn sgl_retain_view(view: SglHandle) {
    unsafe { arc_retain::<wgpu::TextureView>(view) };
}

#[unsafe(no_mangle)]
pub extern "C" fn sgl_release(kind: u32, handle: SglHandle) {
    if handle == 0 {
        return;
    }
    unsafe {
        match kind {
            1 => arc_release::<wgpu::Buffer>(handle),
            2 => arc_release::<wgpu::Sampler>(handle),
            3 => arc_release::<wgpu::TextureView>(handle),
            4 => arc_release::<wgpu::Texture>(handle),
            5 => arc_release::<wgpu::ShaderModule>(handle),
            6 => arc_release::<wgpu::BindGroupLayout>(handle),
            7 => arc_release::<wgpu::BindGroup>(handle),
            8 => arc_release::<wgpu::RenderPipeline>(handle),
            9 => arc_release::<wgpu::ComputePipeline>(handle),
            12 => arc_release::<BlasHandle>(handle),
            13 => arc_release::<TlasHandle>(handle),
            14 => crate::metalfx::release(handle),
            _ => {}
        }
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn sgl_sampler(
    device: SglHandle,
    compare: u32,
    repeat: u32,
    anisotropy: u32,
) -> SglHandle {
    sgl_sampler_filter(device, 1, compare, repeat, anisotropy)
}

#[unsafe(no_mangle)]
pub extern "C" fn sgl_sampler_filter(
    device: SglHandle,
    linear: u32,
    compare: u32,
    repeat: u32,
    anisotropy: u32,
) -> SglHandle {
    let Some(dev) = (unsafe { arc_borrow::<DeviceHandle>(device) }) else {
        return 0;
    };
    let filter = if linear != 0 {
        wgpu::FilterMode::Linear
    } else {
        wgpu::FilterMode::Nearest
    };
    let addr = if repeat != 0 {
        wgpu::AddressMode::Repeat
    } else {
        wgpu::AddressMode::ClampToEdge
    };
    let mipmap_filter = if repeat != 0 && linear != 0 {
        wgpu::MipmapFilterMode::Linear
    } else {
        wgpu::MipmapFilterMode::Nearest
    };
    let sampler = dev.device.create_sampler(&wgpu::SamplerDescriptor {
        label: None,
        address_mode_u: addr,
        address_mode_v: addr,
        address_mode_w: wgpu::AddressMode::ClampToEdge,
        mag_filter: filter,
        min_filter: filter,
        mipmap_filter,
        compare: if compare != 0 {
            Some(wgpu::CompareFunction::LessEqual)
        } else {
            None
        },
        anisotropy_clamp: if linear != 0 {
            anisotropy.max(1) as u16
        } else {
            1
        },
        ..Default::default()
    });
    arc_into_handle(sampler)
}

#[allow(clippy::too_many_arguments)]
fn make_sampler(
    device: SglHandle,
    mag: u32,
    min: u32,
    mip: u32,
    compare: u32,
    u: u32,
    v: u32,
    w: u32,
    aniso: u32,
) -> SglHandle {
    let Some(dev) = (unsafe { arc_borrow::<DeviceHandle>(device) }) else {
        return 0;
    };
    let sampler = dev.device.create_sampler(&wgpu::SamplerDescriptor {
        label: None,
        address_mode_u: address_mode(u),
        address_mode_v: address_mode(v),
        address_mode_w: address_mode(w),
        mag_filter: if mag != 0 {
            wgpu::FilterMode::Linear
        } else {
            wgpu::FilterMode::Nearest
        },
        min_filter: if min != 0 {
            wgpu::FilterMode::Linear
        } else {
            wgpu::FilterMode::Nearest
        },
        mipmap_filter: if mip == 2 {
            wgpu::MipmapFilterMode::Linear
        } else {
            wgpu::MipmapFilterMode::Nearest
        },
        lod_min_clamp: 0.0,
        lod_max_clamp: if mip == 0 { 0.25 } else { 32.0 },
        compare: compare_fn(compare),
        anisotropy_clamp: aniso.max(1) as u16,
        border_color: None,
    });
    arc_into_handle(sampler)
}

#[unsafe(no_mangle)]
pub extern "C" fn sgl_sampler_ex(
    device: SglHandle,
    linear: u32,
    mip_linear: u32,
    compare: u32,
    addr_u: u32,
    addr_v: u32,
    addr_w: u32,
    anisotropy: u32,
) -> SglHandle {
    if !valid_sampler(linear, mip_linear, compare, addr_u, addr_v, addr_w, anisotropy) {
        return 0;
    }
    make_sampler(
        device,
        linear,
        linear,
        1 + mip_linear,
        compare,
        addr_u,
        addr_v,
        addr_w,
        anisotropy,
    )
}

#[unsafe(no_mangle)]
pub extern "C" fn sgl_sampler_material(
    device: SglHandle,
    mag: u32,
    min: u32,
    mip: u32,
    addr_u: u32,
    addr_v: u32,
    anisotropy: u32,
) -> SglHandle {
    if mag > 1
        || min > 1
        || mip > 2
        || !valid_sampler(
            u32::from(mag != 0 && min != 0),
            u32::from(mip == 2),
            0,
            addr_u,
            addr_v,
            0,
            anisotropy,
        )
    {
        return 0;
    }
    make_sampler(device, mag, min, mip, 0, addr_u, addr_v, 0, anisotropy)
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn sgl_shader(
    device: SglHandle,
    source: *const u8,
    len: usize,
) -> SglHandle {
    let Some(bytes) = slice_from_raw(source, len) else {
        return 0;
    };
    let Ok(code) = std::str::from_utf8(bytes) else {
        return 0;
    };
    let Some(dev) = (unsafe { arc_borrow::<DeviceHandle>(device) }) else {
        return 0;
    };
    // Naga 30 exposes subgroup builtins via Features::SUBGROUP, but rejects
    // the standard WGSL directive (wgpu#5555). Keep browser WGSL intact.
    let code = code.strip_prefix("enable subgroups;\n").unwrap_or(code);
    let module = dev
        .device
        .create_shader_module(wgpu::ShaderModuleDescriptor {
            label: None,
            source: wgpu::ShaderSource::Wgsl(std::borrow::Cow::Borrowed(code)),
        });
    arc_into_handle(module)
}

fn layout_entries(device: SglHandle, words: &[u32], stride: usize) -> SglHandle {
    if !words.len().is_multiple_of(stride) || words.len() / stride > MAX_LAYOUT_ENTRIES {
        return 0;
    }
    let Some(dev) = (unsafe { arc_borrow::<DeviceHandle>(device) }) else {
        return 0;
    };
    let mut entries = Vec::with_capacity(words.len() / stride);
    for chunk in words.chunks_exact(stride) {
        let binding = chunk[0];
        let vis = wgpu::ShaderStages::from_bits_truncate(chunk[1]);
        let kind = chunk[2];
        if stride == 3 && kind > 7 {
            return 0;
        }
        let ty = match kind {
            1 => wgpu::BindingType::Buffer {
                ty: wgpu::BufferBindingType::Uniform,
                has_dynamic_offset: false,
                min_binding_size: None,
            },
            2 => wgpu::BindingType::Buffer {
                ty: wgpu::BufferBindingType::Storage { read_only: true },
                has_dynamic_offset: false,
                min_binding_size: None,
            },
            3 => wgpu::BindingType::Sampler(wgpu::SamplerBindingType::Filtering),
            4 => wgpu::BindingType::Sampler(wgpu::SamplerBindingType::Comparison),
            5 => wgpu::BindingType::Texture {
                sample_type: wgpu::TextureSampleType::Float { filterable: true },
                view_dimension: wgpu::TextureViewDimension::D2,
                multisampled: false,
            },
            6 => wgpu::BindingType::Texture {
                sample_type: wgpu::TextureSampleType::Float { filterable: true },
                view_dimension: wgpu::TextureViewDimension::D2Array,
                multisampled: false,
            },
            7 => wgpu::BindingType::Texture {
                sample_type: wgpu::TextureSampleType::Depth,
                view_dimension: wgpu::TextureViewDimension::D2Array,
                multisampled: false,
            },
            8 => wgpu::BindingType::Buffer {
                ty: wgpu::BufferBindingType::Storage { read_only: false },
                has_dynamic_offset: false,
                min_binding_size: None,
            },
            9 => wgpu::BindingType::Sampler(wgpu::SamplerBindingType::NonFiltering),
            10 => wgpu::BindingType::Texture {
                sample_type: wgpu::TextureSampleType::Float { filterable: false },
                view_dimension: wgpu::TextureViewDimension::D2,
                multisampled: false,
            },
            11 => wgpu::BindingType::Texture {
                sample_type: wgpu::TextureSampleType::Depth,
                view_dimension: wgpu::TextureViewDimension::D2,
                multisampled: false,
            },
            12 => wgpu::BindingType::Texture {
                sample_type: wgpu::TextureSampleType::Uint,
                view_dimension: wgpu::TextureViewDimension::D2,
                multisampled: false,
            },
            13..=15 | 24..=27 => {
                let access = if kind == 14 || kind == 26 {
                    wgpu::StorageTextureAccess::ReadOnly
                } else if kind == 15 || kind == 27 {
                    wgpu::StorageTextureAccess::ReadWrite
                } else {
                    wgpu::StorageTextureAccess::WriteOnly
                };
                let Some(fmt) = texture_format(chunk[3]) else {
                    return 0;
                };
                let view_dimension = if kind == 24 {
                    wgpu::TextureViewDimension::D2Array
                } else if kind > 24 {
                    wgpu::TextureViewDimension::D3
                } else {
                    wgpu::TextureViewDimension::D2
                };
                wgpu::BindingType::StorageTexture {
                    access,
                    format: fmt,
                    view_dimension,
                }
            }
            16..=23 | 29 => {
                let view_dimension = match kind {
                    16 => wgpu::TextureViewDimension::Cube,
                    17 => wgpu::TextureViewDimension::CubeArray,
                    18 | 21 | 29 => wgpu::TextureViewDimension::D3,
                    19 | 20 => wgpu::TextureViewDimension::D2Array,
                    _ => wgpu::TextureViewDimension::D2,
                };
                let sample_type = match kind {
                    19 | 22 | 29 => wgpu::TextureSampleType::Float { filterable: false },
                    20 | 21 => wgpu::TextureSampleType::Uint,
                    23 => wgpu::TextureSampleType::Depth,
                    _ => wgpu::TextureSampleType::Float { filterable: true },
                };
                wgpu::BindingType::Texture {
                    sample_type,
                    view_dimension,
                    multisampled: kind == 22 || kind == 23,
                }
            }
            28 => wgpu::BindingType::Buffer {
                ty: wgpu::BufferBindingType::Uniform,
                has_dynamic_offset: true,
                min_binding_size: None,
            },
            30 => wgpu::BindingType::AccelerationStructure {
                vertex_return: false,
            },
            _ => return 0,
        };
        entries.push(wgpu::BindGroupLayoutEntry {
            binding,
            visibility: vis,
            ty,
            count: None,
        });
    }
    let layout = dev
        .device
        .create_bind_group_layout(&wgpu::BindGroupLayoutDescriptor {
            label: None,
            entries: &entries,
        });
    arc_into_handle(layout)
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn sgl_layout(
    device: SglHandle,
    words: *const u32,
    count: usize,
) -> SglHandle {
    let Some(w) = slice_from_raw(words, count) else {
        return 0;
    };
    layout_entries(device, w, 3)
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn sgl_layout_ex(
    device: SglHandle,
    words: *const u32,
    count: usize,
) -> SglHandle {
    let Some(w) = slice_from_raw(words, count) else {
        return 0;
    };
    if !valid_layout(w) {
        return 0;
    }
    layout_entries(device, w, 4)
}

/// Bindless ray material maps bind group layout:
/// binding 0 = `binding_array<texture_2d<f32>>` (count = slots * 2),
/// binding 1 = `binding_array<sampler>` (count = 18), visibility = COMPUTE.
#[unsafe(no_mangle)]
pub extern "C" fn sgl_layout_ray_maps(device: SglHandle, slots: u32) -> SglHandle {
    if slots == 0 {
        return 0;
    }
    let Some(dev) = (unsafe { arc_borrow::<DeviceHandle>(device) }) else {
        return 0;
    };
    let Some(view_count) = NonZeroU32::new(slots.saturating_mul(2)) else {
        return 0;
    };
    let Some(sampler_count) = NonZeroU32::new(RAY_MAP_SAMPLERS) else {
        return 0;
    };
    let layout = dev
        .device
        .create_bind_group_layout(&wgpu::BindGroupLayoutDescriptor {
            label: Some("ray material maps"),
            entries: &[
                wgpu::BindGroupLayoutEntry {
                    binding: 0,
                    visibility: wgpu::ShaderStages::COMPUTE,
                    ty: wgpu::BindingType::Texture {
                        sample_type: wgpu::TextureSampleType::Float { filterable: true },
                        view_dimension: wgpu::TextureViewDimension::D2,
                        multisampled: false,
                    },
                    count: Some(view_count),
                },
                wgpu::BindGroupLayoutEntry {
                    binding: 1,
                    visibility: wgpu::ShaderStages::COMPUTE,
                    ty: wgpu::BindingType::Sampler(wgpu::SamplerBindingType::Filtering),
                    count: Some(sampler_count),
                },
            ],
        });
    arc_into_handle(layout)
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn sgl_group_ray_maps(
    device: SglHandle,
    layout: SglHandle,
    views: *const SglHandle,
    views_len: usize,
    samplers: *const SglHandle,
    samplers_len: usize,
) -> SglHandle {
    let Some(v_ids) = slice_from_raw(views, views_len) else {
        return 0;
    };
    let Some(s_ids) = slice_from_raw(samplers, samplers_len) else {
        return 0;
    };
    if v_ids.is_empty() || s_ids.is_empty() {
        return 0;
    }
    let Some(dev) = (unsafe { arc_borrow::<DeviceHandle>(device) }) else {
        return 0;
    };
    let Some(bgl) = (unsafe { arc_borrow::<wgpu::BindGroupLayout>(layout) }) else {
        return 0;
    };
    let mut v_refs: Vec<&wgpu::TextureView> = Vec::with_capacity(v_ids.len());
    for &id in v_ids {
        let Some(v) = (unsafe { arc_borrow::<wgpu::TextureView>(id) }) else {
            return 0;
        };
        v_refs.push(v);
    }
    let mut s_refs: Vec<&wgpu::Sampler> = Vec::with_capacity(s_ids.len());
    for &id in s_ids {
        let Some(s) = (unsafe { arc_borrow::<wgpu::Sampler>(id) }) else {
            return 0;
        };
        s_refs.push(s);
    }
    let bg = dev.device.create_bind_group(&wgpu::BindGroupDescriptor {
        label: Some("ray material maps"),
        layout: bgl,
        entries: &[
            wgpu::BindGroupEntry {
                binding: 0,
                resource: wgpu::BindingResource::TextureViewArray(&v_refs),
            },
            wgpu::BindGroupEntry {
                binding: 1,
                resource: wgpu::BindingResource::SamplerArray(&s_refs),
            },
        ],
    });
    arc_into_handle(bg)
}

fn group_entries(
    device: SglHandle,
    layout: SglHandle,
    words: &[u64],
    stride: usize,
) -> SglHandle {
    if !words.len().is_multiple_of(stride) || words.len() / stride > MAX_LAYOUT_ENTRIES {
        return 0;
    }
    let Some(dev) = (unsafe { arc_borrow::<DeviceHandle>(device) }) else {
        return 0;
    };
    let Some(bgl) = (unsafe { arc_borrow::<wgpu::BindGroupLayout>(layout) }) else {
        return 0;
    };

    // Keep any locked TLAS guards alive across `create_bind_group`.
    let mut tlas_guards: Vec<(u32, std::sync::MutexGuard<'_, wgpu::Tlas>)> = Vec::new();
    for chunk in words.chunks_exact(stride) {
        if chunk[1] == 4 {
            let Some(th) = (unsafe { arc_borrow::<TlasHandle>(chunk[2]) }) else {
                return 0;
            };
            let Ok(g) = th.tlas.lock() else { return 0 };
            tlas_guards.push((chunk[0] as u32, g));
        }
    }

    let mut entries = Vec::with_capacity(words.len() / stride);
    let mut tlas_idx = 0usize;
    for chunk in words.chunks_exact(stride) {
        let binding = chunk[0] as u32;
        let resource = match chunk[1] {
            1 => {
                let Some(buf) = (unsafe { arc_borrow::<wgpu::Buffer>(chunk[2]) }) else {
                    return 0;
                };
                let (offset, size) = if stride == 5 {
                    (chunk[3], std::num::NonZeroU64::new(chunk[4]))
                } else {
                    (0, None)
                };
                wgpu::BindingResource::Buffer(wgpu::BufferBinding {
                    buffer: buf,
                    offset,
                    size,
                })
            }
            2 => {
                let Some(s) = (unsafe { arc_borrow::<wgpu::Sampler>(chunk[2]) }) else {
                    return 0;
                };
                wgpu::BindingResource::Sampler(s)
            }
            3 => {
                let Some(v) = (unsafe { arc_borrow::<wgpu::TextureView>(chunk[2]) }) else {
                    return 0;
                };
                wgpu::BindingResource::TextureView(v)
            }
            4 => {
                let g = &tlas_guards[tlas_idx].1;
                tlas_idx += 1;
                wgpu::BindingResource::AccelerationStructure(g)
            }
            _ => return 0,
        };
        entries.push(wgpu::BindGroupEntry { binding, resource });
    }
    let bg = dev.device.create_bind_group(&wgpu::BindGroupDescriptor {
        label: None,
        layout: bgl,
        entries: &entries,
    });
    arc_into_handle(bg)
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn sgl_group(
    device: SglHandle,
    layout: SglHandle,
    words: *const u64,
    count: usize,
) -> SglHandle {
    let Some(w) = slice_from_raw(words, count) else {
        return 0;
    };
    group_entries(device, layout, w, 3)
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn sgl_group_ex(
    device: SglHandle,
    layout: SglHandle,
    words: *const u64,
    count: usize,
) -> SglHandle {
    let Some(w) = slice_from_raw(words, count) else {
        return 0;
    };
    if !valid_group(w) {
        return 0;
    }
    group_entries(device, layout, w, 5)
}

fn make_pipeline_layout(device: &wgpu::Device, ids: &[u64]) -> Option<wgpu::PipelineLayout> {
    let mut bgls: Vec<&wgpu::BindGroupLayout> = Vec::with_capacity(ids.len());
    for &id in ids {
        bgls.push(unsafe { arc_borrow::<wgpu::BindGroupLayout>(id)? });
    }
    Some(
        device.create_pipeline_layout(&wgpu::PipelineLayoutDescriptor {
            label: None,
            bind_group_layouts: &bgls.iter().map(|b| Some(*b)).collect::<Vec<_>>(),
            immediate_size: 0,
        }),
    )
}

#[allow(clippy::too_many_arguments)]
fn build_render_pipeline(
    device: SglHandle,
    shader: SglHandle,
    layouts: &[u64],
    state: Option<&[u32]>,
    vs: &str,
    fs: Option<&str>,
    targets: &[u32],
    samples: u32,
    depth: u32,
    constants: &[(String, f64)],
    attribs: &[u32],
) -> SglHandle {
    if !attribs.len().is_multiple_of(6) || attribs.len() / 6 > MAX_ATTRIBUTES {
        return 0;
    }
    let Some(dev) = (unsafe { arc_borrow::<DeviceHandle>(device) }) else {
        return 0;
    };
    let Some(module) = (unsafe { arc_borrow::<wgpu::ShaderModule>(shader) }) else {
        return 0;
    };
    let Some(pl) = make_pipeline_layout(&dev.device, layouts) else {
        return 0;
    };

    let mut parsed_attrs: Vec<wgpu::VertexAttribute> = Vec::with_capacity(attribs.len() / 6);
    let mut slot_meta: Vec<(u64, wgpu::VertexStepMode, usize, usize)> = Vec::new();
    for (i, chunk) in attribs.chunks_exact(6).enumerate() {
        let slot = chunk[0] as usize;
        if slot >= MAX_SLOTS || slot > slot_meta.len() || (!slot_meta.is_empty() && slot + 1 < slot_meta.len()) {
            return 0;
        }
        if slot == slot_meta.len() {
            let step = if chunk[2] != 0 {
                wgpu::VertexStepMode::Instance
            } else {
                wgpu::VertexStepMode::Vertex
            };
            slot_meta.push((chunk[1] as u64, step, i, 0));
        }
        let format = match chunk[5] {
            1 => wgpu::VertexFormat::Float32x2,
            2 => wgpu::VertexFormat::Float32x3,
            3 => wgpu::VertexFormat::Float32x4,
            4 => wgpu::VertexFormat::Unorm16x4,
            5 => wgpu::VertexFormat::Float32,
            6 => wgpu::VertexFormat::Uint32,
            _ => return 0,
        };
        parsed_attrs.push(wgpu::VertexAttribute {
            format,
            offset: chunk[4] as u64,
            shader_location: chunk[3],
        });
        slot_meta[slot].3 += 1;
    }
    let buffers: Vec<Option<wgpu::VertexBufferLayout<'_>>> = slot_meta
        .iter()
        .map(|&(stride, step_mode, start, count)| {
            Some(wgpu::VertexBufferLayout {
                array_stride: stride,
                step_mode,
                attributes: &parsed_attrs[start..start + count],
            })
        })
        .collect();

    let mut color_targets: Vec<Option<wgpu::ColorTargetState>> = Vec::with_capacity(targets.len() / 3);
    for chunk in targets.chunks_exact(3) {
        if state.is_some() && chunk[0] == 0 {
            color_targets.push(None);
            continue;
        }
        let Some(fmt) = texture_format(chunk[0]) else {
            return 0;
        };
        let blend_code = chunk[1];
        let mask_code = chunk[2];
        if blend_code > if state.is_some() { 11 } else { 3 } || mask_code > 15 {
            return 0;
        }
        let blend = if blend_code == 0 {
            None
        } else if blend_code <= 3 {
            use wgpu::BlendFactor as F;
            Some(wgpu::BlendState {
                color: wgpu::BlendComponent {
                    src_factor: if blend_code == 1 { F::SrcAlpha } else { F::One },
                    dst_factor: if blend_code == 2 {
                        F::One
                    } else {
                        F::OneMinusSrcAlpha
                    },
                    operation: wgpu::BlendOperation::Add,
                },
                alpha: wgpu::BlendComponent {
                    src_factor: if blend_code == 1 { F::Zero } else { F::One },
                    dst_factor: if blend_code == 3 {
                        F::OneMinusSrcAlpha
                    } else {
                        F::One
                    },
                    operation: wgpu::BlendOperation::Add,
                },
            })
        } else {
            use wgpu::BlendFactor as F;
            const FACTORS: [[F; 4]; 8] = [
                [F::SrcAlpha, F::OneMinusSrcAlpha, F::One, F::OneMinusSrcAlpha],
                [F::SrcAlpha, F::One, F::One, F::OneMinusSrcAlpha],
                [F::One, F::OneMinusSrcAlpha, F::One, F::Zero],
                [F::OneMinusDst, F::One, F::One, F::Zero],
                [F::One, F::One, F::One, F::Zero],
                [F::Constant, F::OneMinusConstant, F::Zero, F::One],
                [F::Zero, F::SrcAlpha, F::Zero, F::SrcAlpha],
                [F::Constant, F::Zero, F::Constant, F::Zero],
            ];
            let f = FACTORS[(blend_code - 4) as usize];
            Some(wgpu::BlendState {
                color: wgpu::BlendComponent {
                    src_factor: f[0],
                    dst_factor: f[1],
                    operation: wgpu::BlendOperation::Add,
                },
                alpha: wgpu::BlendComponent {
                    src_factor: f[2],
                    dst_factor: f[3],
                    operation: wgpu::BlendOperation::Add,
                },
            })
        };
        let write_mask = if state.is_some() || mask_code != 0 {
            wgpu::ColorWrites::from_bits_truncate(mask_code)
        } else {
            wgpu::ColorWrites::ALL
        };
        color_targets.push(Some(wgpu::ColorTargetState {
            format: fmt,
            blend,
            write_mask,
        }));
    }

    let const_refs: Vec<(&str, f64)> = constants.iter().map(|(k, v)| (k.as_str(), *v)).collect();
    let v_comp_opts = wgpu::PipelineCompilationOptions {
        constants: if state.is_some() { &const_refs } else { &[] },
        zero_initialize_workgroup_memory: true,
    };
    let f_comp_opts = wgpu::PipelineCompilationOptions {
        constants: &const_refs,
        zero_initialize_workgroup_memory: true,
    };

    let mut primitive = wgpu::PrimitiveState::default();
    let depth_stencil = if depth != 0 {
        if let Some(s) = state {
            primitive.topology = if s[1] != 0 {
                wgpu::PrimitiveTopology::TriangleStrip
            } else {
                wgpu::PrimitiveTopology::TriangleList
            };
            primitive.cull_mode = match s[2] {
                2 => Some(wgpu::Face::Back),
                1 => Some(wgpu::Face::Front),
                _ => None,
            };
            primitive.front_face = if (s[3] & 1) != 0 {
                wgpu::FrontFace::Cw
            } else {
                wgpu::FrontFace::Ccw
            };
            primitive.unclipped_depth = (s[3] & 2) != 0;
            let Some(dfmt) = texture_format(depth) else {
                return 0;
            };
            let stencil_face = if s[9] != 0 {
                wgpu::StencilFaceState {
                    compare: match s[9] {
                        1 => wgpu::CompareFunction::Always,
                        2 => wgpu::CompareFunction::Equal,
                        _ => wgpu::CompareFunction::NotEqual,
                    },
                    fail_op: wgpu::StencilOperation::Keep,
                    depth_fail_op: wgpu::StencilOperation::Keep,
                    pass_op: if s[9] == 1 {
                        wgpu::StencilOperation::Replace
                    } else {
                        wgpu::StencilOperation::Keep
                    },
                }
            } else {
                wgpu::StencilFaceState::IGNORE
            };
            Some(wgpu::DepthStencilState {
                format: dfmt,
                depth_write_enabled: Some(s[5] != 0),
                depth_compare: compare_fn(s[6]),
                stencil: wgpu::StencilState {
                    front: stencil_face,
                    back: stencil_face,
                    read_mask: 0xff,
                    write_mask: if s[9] == 1 { 0xff } else { 0 },
                },
                bias: wgpu::DepthBiasState {
                    constant: s[7] as i32,
                    slope_scale: f32::from_bits(s[8]),
                    clamp: 0.0,
                },
            })
        } else {
            Some(wgpu::DepthStencilState {
                format: wgpu::TextureFormat::Depth32Float,
                depth_write_enabled: Some(depth >= 2),
                depth_compare: Some(wgpu::CompareFunction::LessEqual),
                stencil: wgpu::StencilState::default(),
                bias: if depth == 3 {
                    wgpu::DepthBiasState {
                        constant: 1,
                        slope_scale: 1.2,
                        clamp: 0.0,
                    }
                } else {
                    wgpu::DepthBiasState::default()
                },
            })
        }
    } else {
        if let Some(s) = state {
            primitive.topology = if s[1] != 0 {
                wgpu::PrimitiveTopology::TriangleStrip
            } else {
                wgpu::PrimitiveTopology::TriangleList
            };
            primitive.cull_mode = match s[2] {
                2 => Some(wgpu::Face::Back),
                1 => Some(wgpu::Face::Front),
                _ => None,
            };
            primitive.front_face = if (s[3] & 1) != 0 {
                wgpu::FrontFace::Cw
            } else {
                wgpu::FrontFace::Ccw
            };
            primitive.unclipped_depth = (s[3] & 2) != 0;
        }
        None
    };

    let fragment = fs.map(|entry| wgpu::FragmentState {
        module,
        entry_point: Some(entry),
        compilation_options: f_comp_opts,
        targets: &color_targets,
    });

    let pipe = dev
        .device
        .create_render_pipeline(&wgpu::RenderPipelineDescriptor {
            label: fs.or(Some(vs)),
            layout: Some(&pl),
            vertex: wgpu::VertexState {
                module,
                entry_point: Some(vs),
                compilation_options: v_comp_opts,
                buffers: &buffers,
            },
            primitive,
            depth_stencil,
            multisample: wgpu::MultisampleState {
                count: samples,
                mask: !0,
                alpha_to_coverage_enabled: false,
            },
            fragment,
            multiview_mask: None,
            cache: dev.cache.as_ref(),
        });
    arc_into_handle(pipe)
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn sgl_pipeline(
    device: SglHandle,
    shader: SglHandle,
    layout0: SglHandle,
    layout1: SglHandle,
    vs: *const u8,
    vs_len: usize,
    fs: *const u8,
    fs_len: usize,
    format: u32,
    samples: u32,
    depth: u32,
    blend: u32,
    override_name: *const u8,
    name_len: usize,
    attribs: *const u32,
    count: usize,
) -> SglHandle {
    let Some(vs_b) = slice_from_raw(vs, vs_len) else {
        return 0;
    };
    let Some(fs_b) = slice_from_raw(fs, fs_len) else {
        return 0;
    };
    let Some(ov_b) = slice_from_raw(override_name, name_len) else {
        return 0;
    };
    let Some(attr) = slice_from_raw(attribs, count) else {
        return 0;
    };
    let (Ok(vs_s), Ok(fs_s)) = (std::str::from_utf8(vs_b), std::str::from_utf8(fs_b)) else {
        return 0;
    };
    let mut constants = Vec::new();
    if !ov_b.is_empty() {
        let Ok(name) = std::str::from_utf8(ov_b) else {
            return 0;
        };
        constants.push((name.to_string(), 1.0));
    }
    let layouts_arr = [layout0, layout1];
    let layouts = if layout1 != 0 {
        &layouts_arr[..2]
    } else {
        &layouts_arr[..1]
    };
    let target = [format, blend, 0];
    build_render_pipeline(
        device,
        shader,
        layouts,
        None,
        vs_s,
        Some(fs_s),
        &target,
        samples,
        depth,
        &constants,
        attr,
    )
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn sgl_pipeline_ex(
    device: SglHandle,
    shader: SglHandle,
    layout0: SglHandle,
    layout1: SglHandle,
    vs: *const u8,
    vs_len: usize,
    fs: *const u8,
    fs_len: usize,
    targets: *const u32,
    words: usize,
    samples: u32,
    depth: u32,
    overrides_ptr: *const u8,
    overrides_len: usize,
    attribs: *const u32,
    count: usize,
) -> SglHandle {
    if words == 0 || !words.is_multiple_of(3) || words > 12 {
        return 0;
    }
    let Some(vs_b) = slice_from_raw(vs, vs_len) else {
        return 0;
    };
    let Some(fs_b) = slice_from_raw(fs, fs_len) else {
        return 0;
    };
    let Some(t) = slice_from_raw(targets, words) else {
        return 0;
    };
    let Some(ov_b) = slice_from_raw(overrides_ptr, overrides_len) else {
        return 0;
    };
    let Some(attr) = slice_from_raw(attribs, count) else {
        return 0;
    };
    let Some(constants) = parse_overrides(ov_b, false) else {
        return 0;
    };
    let (Ok(vs_s), Ok(fs_s)) = (std::str::from_utf8(vs_b), std::str::from_utf8(fs_b)) else {
        return 0;
    };
    let layouts_arr = [layout0, layout1];
    let layouts = if layout1 != 0 {
        &layouts_arr[..2]
    } else {
        &layouts_arr[..1]
    };
    build_render_pipeline(
        device,
        shader,
        layouts,
        None,
        vs_s,
        Some(fs_s),
        t,
        samples,
        depth,
        &constants,
        attr,
    )
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn sgl_pipeline_3d(
    device: SglHandle,
    shader: SglHandle,
    layouts: *const u64,
    layouts_len: usize,
    vs: *const u8,
    vs_len: usize,
    fs: *const u8,
    fs_len: usize,
    targets: *const u32,
    targets_len: usize,
    state: *const u32,
    state_len: usize,
    overrides_ptr: *const u8,
    overrides_len: usize,
    attribs: *const u32,
    attribs_len: usize,
) -> SglHandle {
    let Some(ls) = slice_from_raw(layouts, layouts_len) else {
        return 0;
    };
    let Some(vs_b) = slice_from_raw(vs, vs_len) else {
        return 0;
    };
    let Some(fs_b) = slice_from_raw(fs, fs_len) else {
        return 0;
    };
    let Some(t) = slice_from_raw(targets, targets_len) else {
        return 0;
    };
    let Some(s) = slice_from_raw(state, state_len) else {
        return 0;
    };
    let Some(ov_b) = slice_from_raw(overrides_ptr, overrides_len) else {
        return 0;
    };
    let Some(a) = slice_from_raw(attribs, attribs_len) else {
        return 0;
    };
    if !valid_layouts(ls) || !valid_pipeline(vs_len, fs_len, t, s, a) {
        return 0;
    }
    let Some(constants) = parse_overrides(ov_b, true) else {
        return 0;
    };
    let Ok(vs_s) = std::str::from_utf8(vs_b) else {
        return 0;
    };
    let fs_opt = if fs_b.is_empty() {
        None
    } else {
        let Ok(s) = std::str::from_utf8(fs_b) else {
            return 0;
        };
        Some(s)
    };
    build_render_pipeline(
        device,
        shader,
        ls,
        Some(s),
        vs_s,
        fs_opt,
        t,
        s[0],
        s[4],
        &constants,
        a,
    )
}

fn build_compute_pipeline(
    device: SglHandle,
    shader: SglHandle,
    layouts: &[u64],
    entry: &[u8],
    overrides_data: &[u8],
    strict: bool,
) -> SglHandle {
    if entry.is_empty() || (strict && (entry.len() > 256 || !valid_layouts(layouts))) {
        return 0;
    }
    let Ok(entry_s) = std::str::from_utf8(entry) else {
        return 0;
    };
    let Some(constants) = parse_overrides(overrides_data, strict) else {
        return 0;
    };
    let Some(dev) = (unsafe { arc_borrow::<DeviceHandle>(device) }) else {
        return 0;
    };
    let Some(module) = (unsafe { arc_borrow::<wgpu::ShaderModule>(shader) }) else {
        return 0;
    };
    let Some(pl) = make_pipeline_layout(&dev.device, layouts) else {
        return 0;
    };
    let const_refs: Vec<(&str, f64)> = constants.iter().map(|(k, v)| (k.as_str(), *v)).collect();
    let pipe = dev
        .device
        .create_compute_pipeline(&wgpu::ComputePipelineDescriptor {
            label: Some(entry_s),
            layout: Some(&pl),
            module,
            entry_point: Some(entry_s),
            compilation_options: wgpu::PipelineCompilationOptions {
                constants: &const_refs,
                zero_initialize_workgroup_memory: true,
            },
            cache: dev.cache.as_ref(),
        });
    arc_into_handle(pipe)
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn sgl_compute_pipeline(
    device: SglHandle,
    shader: SglHandle,
    l0: SglHandle,
    l1: SglHandle,
    entry: *const u8,
    entry_len: usize,
    overrides_ptr: *const u8,
    overrides_len: usize,
) -> SglHandle {
    let Some(e) = slice_from_raw(entry, entry_len) else {
        return 0;
    };
    let Some(ov) = slice_from_raw(overrides_ptr, overrides_len) else {
        return 0;
    };
    let arr = [l0, l1];
    let layouts = if l1 != 0 { &arr[..2] } else { &arr[..1] };
    build_compute_pipeline(device, shader, layouts, e, ov, false)
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn sgl_compute_pipeline_ex(
    device: SglHandle,
    shader: SglHandle,
    layouts: *const u64,
    layouts_len: usize,
    entry: *const u8,
    entry_len: usize,
    overrides_ptr: *const u8,
    overrides_len: usize,
) -> SglHandle {
    let Some(ls) = slice_from_raw(layouts, layouts_len) else {
        return 0;
    };
    let Some(e) = slice_from_raw(entry, entry_len) else {
        return 0;
    };
    let Some(ov) = slice_from_raw(overrides_ptr, overrides_len) else {
        return 0;
    };
    build_compute_pipeline(device, shader, ls, e, ov, true)
}

// --- Render & compute passes ---

#[unsafe(no_mangle)]
pub extern "C" fn sgl_begin(
    encoder: SglHandle,
    color: SglHandle,
    depth: SglHandle,
    resolve: SglHandle,
    load: u32,
    store: u32,
    query: SglHandle,
    start: u32,
    end: u32,
) -> SglHandle {
    let Some(enc) = (unsafe { current_encoder(encoder) }) else {
        return 0;
    };
    let Some(color_view) = (unsafe { arc_borrow::<wgpu::TextureView>(color) }) else {
        return 0;
    };
    let resolve_view = unsafe { arc_borrow::<wgpu::TextureView>(resolve) };
    let depth_view = unsafe { arc_borrow::<wgpu::TextureView>(depth) };
    let qs = unsafe { arc_borrow::<wgpu::QuerySet>(query) };

    let load_op = if load != 0 {
        wgpu::LoadOp::Load
    } else {
        wgpu::LoadOp::Clear(wgpu::Color::TRANSPARENT)
    };
    let store_op = if store != 0 {
        wgpu::StoreOp::Store
    } else {
        wgpu::StoreOp::Discard
    };
    let color_att = [Some(wgpu::RenderPassColorAttachment {
        view: color_view,
        depth_slice: None,
        resolve_target: resolve_view,
        ops: wgpu::Operations {
            load: load_op,
            store: store_op,
        },
    })];
    let depth_att = depth_view.map(|dv| wgpu::RenderPassDepthStencilAttachment {
        view: dv,
        depth_ops: Some(wgpu::Operations {
            load: if load != 0 {
                wgpu::LoadOp::Load
            } else {
                wgpu::LoadOp::Clear(1.0)
            },
            store: store_op,
        }),
        stencil_ops: None,
    });
    let ts_writes = qs.map(|q| wgpu::RenderPassTimestampWrites {
        query_set: q,
        beginning_of_pass_write_index: (start != u32::MAX).then_some(start),
        end_of_pass_write_index: (end != u32::MAX).then_some(end),
    });
    let pass = enc
        .begin_render_pass(&wgpu::RenderPassDescriptor {
            label: None,
            color_attachments: &color_att,
            depth_stencil_attachment: depth_att,
            timestamp_writes: ts_writes,
            occlusion_query_set: None,
            multiview_mask: None,
        })
        .forget_lifetime();
    box_into_handle(pass)
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn sgl_begin_mrt(
    encoder: SglHandle,
    views: *const SglHandle,
    count: usize,
    ops: *const u32,
    op_count: usize,
    clears: *const f32,
    clear_count: usize,
    depth: SglHandle,
    depth_load: u32,
    depth_store: u32,
) -> SglHandle {
    let Some(vs) = slice_from_raw(views, count) else {
        return 0;
    };
    let Some(os) = slice_from_raw(ops, op_count) else {
        return 0;
    };
    let Some(cs) = slice_from_raw(clears, clear_count) else {
        return 0;
    };
    if count == 0 || count > 4 || op_count != count * 2 || clear_count != count * 4 {
        return 0;
    }
    let Some(enc) = (unsafe { current_encoder(encoder) }) else {
        return 0;
    };
    let mut color_atts: Vec<Option<wgpu::RenderPassColorAttachment<'_>>> =
        Vec::with_capacity(count);
    for i in 0..count {
        let Some(v) = (unsafe { arc_borrow::<wgpu::TextureView>(vs[i]) }) else {
            return 0;
        };
        let c = &cs[i * 4..i * 4 + 4];
        color_atts.push(Some(wgpu::RenderPassColorAttachment {
            view: v,
            depth_slice: None,
            resolve_target: None,
            ops: wgpu::Operations {
                load: if os[i * 2] != 0 {
                    wgpu::LoadOp::Load
                } else {
                    wgpu::LoadOp::Clear(wgpu::Color {
                        r: c[0] as f64,
                        g: c[1] as f64,
                        b: c[2] as f64,
                        a: c[3] as f64,
                    })
                },
                store: if os[i * 2 + 1] != 0 {
                    wgpu::StoreOp::Store
                } else {
                    wgpu::StoreOp::Discard
                },
            },
        }));
    }
    let depth_att = unsafe { arc_borrow::<wgpu::TextureView>(depth) }.map(|dv| {
        wgpu::RenderPassDepthStencilAttachment {
            view: dv,
            depth_ops: Some(wgpu::Operations {
                load: if depth_load != 0 {
                    wgpu::LoadOp::Load
                } else {
                    wgpu::LoadOp::Clear(1.0)
                },
                store: if depth_store != 0 {
                    wgpu::StoreOp::Store
                } else {
                    wgpu::StoreOp::Discard
                },
            }),
            stencil_ops: None,
        }
    });
    let pass = enc
        .begin_render_pass(&wgpu::RenderPassDescriptor {
            label: None,
            color_attachments: &color_atts,
            depth_stencil_attachment: depth_att,
            timestamp_writes: None,
            occlusion_query_set: None,
            multiview_mask: None,
        })
        .forget_lifetime();
    box_into_handle(pass)
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn sgl_begin_render_3d(
    encoder: SglHandle,
    views: *const u64,
    views_len: usize,
    resolves: *const u64,
    resolves_len: usize,
    ops: *const u32,
    ops_len: usize,
    clears: *const f32,
    clears_len: usize,
    depth_view: u64,
    depth_ops: *const u32,
    depth_ops_len: usize,
    depth_clear: f32,
    stencil_clear: u32,
    query: u64,
    start: u32,
    end: u32,
) -> SglHandle {
    let Some(vs) = slice_from_raw(views, views_len) else {
        return 0;
    };
    let Some(rs) = slice_from_raw(resolves, resolves_len) else {
        return 0;
    };
    let Some(os) = slice_from_raw(ops, ops_len) else {
        return 0;
    };
    let Some(cs) = slice_from_raw(clears, clears_len) else {
        return 0;
    };
    let Some(zops) = slice_from_raw(depth_ops, depth_ops_len) else {
        return 0;
    };
    if !valid_pass(vs, resolves_len, os, clears_len, depth_view, zops, depth_clear) {
        return 0;
    }
    let Some(enc) = (unsafe { current_encoder(encoder) }) else {
        return 0;
    };
    let mut color_atts: Vec<Option<wgpu::RenderPassColorAttachment<'_>>> =
        Vec::with_capacity(views_len);
    for i in 0..views_len {
        if vs[i] == 0 {
            color_atts.push(None);
            continue;
        }
        let Some(v) = (unsafe { arc_borrow::<wgpu::TextureView>(vs[i]) }) else {
            return 0;
        };
        let resolve_target = if resolves_len != 0 && rs[i] != 0 {
            unsafe { arc_borrow::<wgpu::TextureView>(rs[i]) }
        } else {
            None
        };
        let c = &cs[i * 4..i * 4 + 4];
        color_atts.push(Some(wgpu::RenderPassColorAttachment {
            view: v,
            depth_slice: None,
            resolve_target,
            ops: wgpu::Operations {
                load: if os[i * 2] != 0 {
                    wgpu::LoadOp::Load
                } else {
                    wgpu::LoadOp::Clear(wgpu::Color {
                        r: c[0] as f64,
                        g: c[1] as f64,
                        b: c[2] as f64,
                        a: c[3] as f64,
                    })
                },
                store: if os[i * 2 + 1] != 0 {
                    wgpu::StoreOp::Store
                } else {
                    wgpu::StoreOp::Discard
                },
            },
        }));
    }
    let depth_att = if depth_view != 0 {
        let Some(dv) = (unsafe { arc_borrow::<wgpu::TextureView>(depth_view) }) else {
            return 0;
        };
        let d_ro = zops[2] != 0;
        let s_ro = zops.len() == 3 || zops[5] != 0;
        Some(wgpu::RenderPassDepthStencilAttachment {
            view: dv,
            depth_ops: if d_ro {
                None
            } else {
                Some(wgpu::Operations {
                    load: if zops[0] != 0 {
                        wgpu::LoadOp::Load
                    } else {
                        wgpu::LoadOp::Clear(depth_clear)
                    },
                    store: if zops[1] != 0 {
                        wgpu::StoreOp::Store
                    } else {
                        wgpu::StoreOp::Discard
                    },
                })
            },
            stencil_ops: if s_ro {
                None
            } else {
                Some(wgpu::Operations {
                    load: if zops[3] != 0 {
                        wgpu::LoadOp::Load
                    } else {
                        wgpu::LoadOp::Clear(stencil_clear)
                    },
                    store: if zops[4] != 0 {
                        wgpu::StoreOp::Store
                    } else {
                        wgpu::StoreOp::Discard
                    },
                })
            },
        })
    } else {
        None
    };
    let ts_writes = unsafe { arc_borrow::<wgpu::QuerySet>(query) }.map(|q| {
        wgpu::RenderPassTimestampWrites {
            query_set: q,
            beginning_of_pass_write_index: (start != u32::MAX).then_some(start),
            end_of_pass_write_index: (end != u32::MAX).then_some(end),
        }
    });
    let pass = enc
        .begin_render_pass(&wgpu::RenderPassDescriptor {
            label: None,
            color_attachments: &color_atts,
            depth_stencil_attachment: depth_att,
            timestamp_writes: ts_writes,
            occlusion_query_set: None,
            multiview_mask: None,
        })
        .forget_lifetime();
    box_into_handle(pass)
}

#[unsafe(no_mangle)]
pub extern "C" fn sgl_set_viewport(
    pass: SglHandle,
    x: f32,
    y: f32,
    w: f32,
    h: f32,
    min_depth: f32,
    max_depth: f32,
) {
    if let Some(p) = unsafe { box_borrow_mut::<wgpu::RenderPass<'static>>(pass) } {
        p.set_viewport(x, y, w, h, min_depth, max_depth);
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn sgl_set_scissor(pass: SglHandle, x: u32, y: u32, w: u32, h: u32) {
    if let Some(p) = unsafe { box_borrow_mut::<wgpu::RenderPass<'static>>(pass) } {
        p.set_scissor_rect(x, y, w, h);
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn sgl_set_pipeline(pass: SglHandle, pipeline: SglHandle) {
    if let (Some(p), Some(pl)) = (
        unsafe { box_borrow_mut::<wgpu::RenderPass<'static>>(pass) },
        unsafe { arc_borrow::<wgpu::RenderPipeline>(pipeline) },
    ) {
        p.set_pipeline(pl);
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn sgl_set_group(pass: SglHandle, slot: u32, group: SglHandle) {
    if let (Some(p), Some(bg)) = (
        unsafe { box_borrow_mut::<wgpu::RenderPass<'static>>(pass) },
        unsafe { arc_borrow::<wgpu::BindGroup>(group) },
    ) {
        p.set_bind_group(slot, bg, &[]);
    }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn sgl_set_group_dynamic(
    pass: SglHandle,
    slot: u32,
    group: SglHandle,
    offsets: *const u32,
    count: usize,
) {
    let Some(offs) = slice_from_raw(offsets, count) else {
        return;
    };
    if count > MAX_LAYOUT_ENTRIES {
        return;
    }
    if let (Some(p), Some(bg)) = (
        unsafe { box_borrow_mut::<wgpu::RenderPass<'static>>(pass) },
        unsafe { arc_borrow::<wgpu::BindGroup>(group) },
    ) {
        p.set_bind_group(slot, bg, offs);
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn sgl_vertex(pass: SglHandle, slot: u32, buffer: SglHandle) {
    if let (Some(p), Some(b)) = (
        unsafe { box_borrow_mut::<wgpu::RenderPass<'static>>(pass) },
        unsafe { arc_borrow::<wgpu::Buffer>(buffer) },
    ) {
        p.set_vertex_buffer(slot, b.slice(..));
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn sgl_vertex_ex(
    pass: SglHandle,
    slot: u32,
    buffer: SglHandle,
    offset: u64,
    size: u64,
) {
    if let (Some(p), Some(b)) = (
        unsafe { box_borrow_mut::<wgpu::RenderPass<'static>>(pass) },
        unsafe { arc_borrow::<wgpu::Buffer>(buffer) },
    ) {
        if size != 0 {
            p.set_vertex_buffer(slot, b.slice(offset..offset + size));
        } else {
            p.set_vertex_buffer(slot, b.slice(offset..));
        }
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn sgl_index(pass: SglHandle, buffer: SglHandle) {
    if let (Some(p), Some(b)) = (
        unsafe { box_borrow_mut::<wgpu::RenderPass<'static>>(pass) },
        unsafe { arc_borrow::<wgpu::Buffer>(buffer) },
    ) {
        p.set_index_buffer(b.slice(..), wgpu::IndexFormat::Uint32);
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn sgl_index_ex(
    pass: SglHandle,
    buffer: SglHandle,
    offset: u64,
    size: u64,
    u32_indices: u32,
) {
    if let (Some(p), Some(b)) = (
        unsafe { box_borrow_mut::<wgpu::RenderPass<'static>>(pass) },
        unsafe { arc_borrow::<wgpu::Buffer>(buffer) },
    ) {
        let fmt = if u32_indices != 0 {
            wgpu::IndexFormat::Uint32
        } else {
            wgpu::IndexFormat::Uint16
        };
        if size != 0 {
            p.set_index_buffer(b.slice(offset..offset + size), fmt);
        } else {
            p.set_index_buffer(b.slice(offset..), fmt);
        }
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn sgl_set_stencil_ref(pass: SglHandle, ref_val: u32) {
    if let Some(p) = unsafe { box_borrow_mut::<wgpu::RenderPass<'static>>(pass) } {
        p.set_stencil_reference(ref_val);
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn sgl_set_blend_constant(pass: SglHandle, r: f32, g: f32, b: f32, a: f32) {
    if let Some(p) = unsafe { box_borrow_mut::<wgpu::RenderPass<'static>>(pass) } {
        p.set_blend_constant(wgpu::Color {
            r: r as f64,
            g: g as f64,
            b: b as f64,
            a: a as f64,
        });
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn sgl_draw_vertices(pass: SglHandle, first: u32, count: u32) {
    if let Some(p) = unsafe { box_borrow_mut::<wgpu::RenderPass<'static>>(pass) } {
        p.draw(first..first + count, 0..1);
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn sgl_draw(
    pass: SglHandle,
    indexed: u32,
    count: u32,
    instances: u32,
    first_instance: u32,
) {
    if let Some(p) = unsafe { box_borrow_mut::<wgpu::RenderPass<'static>>(pass) } {
        if indexed != 0 {
            p.draw_indexed(0..count, 0, first_instance..first_instance + instances);
        } else {
            p.draw(0..count, first_instance..first_instance + instances);
        }
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn sgl_draw_indexed(
    pass: SglHandle,
    count: u32,
    instances: u32,
    first_index: u32,
    base_vertex: i32,
    first_instance: u32,
) {
    if let Some(p) = unsafe { box_borrow_mut::<wgpu::RenderPass<'static>>(pass) } {
        p.draw_indexed(
            first_index..first_index + count,
            base_vertex,
            first_instance..first_instance + instances,
        );
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn sgl_draw_indexed_indirect(pass: SglHandle, buffer: SglHandle, offset: u64) {
    if let (Some(p), Some(b)) = (
        unsafe { box_borrow_mut::<wgpu::RenderPass<'static>>(pass) },
        unsafe { arc_borrow::<wgpu::Buffer>(buffer) },
    ) {
        p.draw_indexed_indirect(b, offset);
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn sgl_draw_indirect(pass: SglHandle, buffer: SglHandle, offset: u64) {
    if let (Some(p), Some(b)) = (
        unsafe { box_borrow_mut::<wgpu::RenderPass<'static>>(pass) },
        unsafe { arc_borrow::<wgpu::Buffer>(buffer) },
    ) {
        p.draw_indirect(b, offset);
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn sgl_multi_draw_indexed_indirect(
    pass: SglHandle,
    buffer: SglHandle,
    offset: u64,
    count: u32,
) {
    if count == 0 {
        return;
    }
    if let (Some(p), Some(b)) = (
        unsafe { box_borrow_mut::<wgpu::RenderPass<'static>>(pass) },
        unsafe { arc_borrow::<wgpu::Buffer>(buffer) },
    ) {
        p.multi_draw_indexed_indirect(b, offset, count);
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn sgl_multi_draw_indirect(
    pass: SglHandle,
    buffer: SglHandle,
    offset: u64,
    count: u32,
) {
    if count == 0 {
        return;
    }
    if let (Some(p), Some(b)) = (
        unsafe { box_borrow_mut::<wgpu::RenderPass<'static>>(pass) },
        unsafe { arc_borrow::<wgpu::Buffer>(buffer) },
    ) {
        p.multi_draw_indirect(b, offset, count);
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn sgl_end(pass: SglHandle) {
    unsafe { drop(box_take::<wgpu::RenderPass<'static>>(pass)) };
}

#[unsafe(no_mangle)]
pub extern "C" fn sgl_begin_compute(
    encoder: SglHandle,
    query: SglHandle,
    start: u32,
    end: u32,
) -> SglHandle {
    let Some(enc) = (unsafe { current_encoder(encoder) }) else {
        return 0;
    };
    let ts_writes = unsafe { arc_borrow::<wgpu::QuerySet>(query) }.map(|q| {
        wgpu::ComputePassTimestampWrites {
            query_set: q,
            beginning_of_pass_write_index: (start != u32::MAX).then_some(start),
            end_of_pass_write_index: (end != u32::MAX).then_some(end),
        }
    });
    let pass = enc
        .begin_compute_pass(&wgpu::ComputePassDescriptor {
            label: None,
            timestamp_writes: ts_writes,
        })
        .forget_lifetime();
    box_into_handle(pass)
}

#[unsafe(no_mangle)]
pub extern "C" fn sgl_set_compute_pipeline(pass: SglHandle, pipeline: SglHandle) {
    if let (Some(p), Some(pl)) = (
        unsafe { box_borrow_mut::<wgpu::ComputePass<'static>>(pass) },
        unsafe { arc_borrow::<wgpu::ComputePipeline>(pipeline) },
    ) {
        p.set_pipeline(pl);
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn sgl_set_compute_group(pass: SglHandle, slot: u32, group: SglHandle) {
    if let (Some(p), Some(bg)) = (
        unsafe { box_borrow_mut::<wgpu::ComputePass<'static>>(pass) },
        unsafe { arc_borrow::<wgpu::BindGroup>(group) },
    ) {
        p.set_bind_group(slot, bg, &[]);
    }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn sgl_set_compute_group_dynamic(
    pass: SglHandle,
    slot: u32,
    group: SglHandle,
    offsets: *const u32,
    count: usize,
) {
    let Some(offs) = slice_from_raw(offsets, count) else {
        return;
    };
    if count > MAX_LAYOUT_ENTRIES {
        return;
    }
    if let (Some(p), Some(bg)) = (
        unsafe { box_borrow_mut::<wgpu::ComputePass<'static>>(pass) },
        unsafe { arc_borrow::<wgpu::BindGroup>(group) },
    ) {
        p.set_bind_group(slot, bg, offs);
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn sgl_dispatch(pass: SglHandle, x: u32, y: u32, z: u32) {
    if let Some(p) = unsafe { box_borrow_mut::<wgpu::ComputePass<'static>>(pass) } {
        p.dispatch_workgroups(x, y, z);
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn sgl_dispatch_indirect(pass: SglHandle, buffer: SglHandle, offset: u64) {
    if let (Some(p), Some(b)) = (
        unsafe { box_borrow_mut::<wgpu::ComputePass<'static>>(pass) },
        unsafe { arc_borrow::<wgpu::Buffer>(buffer) },
    ) {
        p.dispatch_workgroups_indirect(b, offset);
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn sgl_end_compute(pass: SglHandle) {
    unsafe { drop(box_take::<wgpu::ComputePass<'static>>(pass)) };
}

// --- Copies & uploads ---

#[unsafe(no_mangle)]
pub unsafe extern "C" fn sgl_write_texture(
    queue: SglHandle,
    texture: SglHandle,
    x: u32,
    y: u32,
    layer: u32,
    w: u32,
    h: u32,
    pitch: u32,
    data: *const u8,
    length: usize,
) {
    unsafe {
        sgl_write_texture_3d(queue, texture, x, y, layer, 0, w, h, 1, pitch, 0, data, length);
    }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn sgl_write_texture_3d(
    queue: SglHandle,
    texture: SglHandle,
    x: u32,
    y: u32,
    z: u32,
    mip: u32,
    w: u32,
    h: u32,
    d: u32,
    bytes_per_row: u32,
    rows_per_image: u32,
    data: *const u8,
    data_len: usize,
) {
    let Some(bytes) = slice_from_raw(data, data_len) else {
        return;
    };
    if bytes.is_empty() || w == 0 || h == 0 || d == 0 {
        return;
    }
    let Some(q) = (unsafe { arc_borrow::<wgpu::Queue>(queue) }) else {
        return;
    };
    let Some(tex) = (unsafe { arc_borrow::<wgpu::Texture>(texture) }) else {
        return;
    };
    let code = format_code(tex.format());
    if !valid_upload(code, w, h, d, bytes_per_row, rows_per_image, data_len) {
        return;
    }
    q.write_texture(
        wgpu::TexelCopyTextureInfo {
            texture: tex,
            mip_level: mip,
            origin: wgpu::Origin3d { x, y, z },
            aspect: wgpu::TextureAspect::All,
        },
        bytes,
        wgpu::TexelCopyBufferLayout {
            offset: 0,
            bytes_per_row: Some(bytes_per_row),
            rows_per_image: (rows_per_image != 0).then_some(rows_per_image),
        },
        wgpu::Extent3d {
            width: w,
            height: h,
            depth_or_array_layers: d,
        },
    );
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn sgl_write_offset(
    queue: SglHandle,
    buffer: SglHandle,
    offset: u64,
    data: *const u8,
    data_len: usize,
) {
    let Some(bytes) = slice_from_raw(data, data_len) else {
        return;
    };
    if bytes.is_empty() {
        return;
    }
    if let (Some(q), Some(b)) = (
        unsafe { arc_borrow::<wgpu::Queue>(queue) },
        unsafe { arc_borrow::<wgpu::Buffer>(buffer) },
    ) {
        q.write_buffer(b, offset, bytes);
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn sgl_copy_buffer(
    encoder: SglHandle,
    src: SglHandle,
    src_offset: u64,
    dst: SglHandle,
    dst_offset: u64,
    size: u64,
) {
    if size == 0 {
        return;
    }
    if let (Some(enc), Some(s), Some(d)) = (
        unsafe { current_encoder(encoder) },
        unsafe { arc_borrow::<wgpu::Buffer>(src) },
        unsafe { arc_borrow::<wgpu::Buffer>(dst) },
    ) {
        enc.copy_buffer_to_buffer(s, src_offset, d, dst_offset, size);
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn sgl_copy_texture(
    encoder: SglHandle,
    src_tex: SglHandle,
    src_mip: u32,
    src_layer: u32,
    dst_tex: SglHandle,
    dst_mip: u32,
    dst_layer: u32,
    w: u32,
    h: u32,
    layers: u32,
) {
    if w == 0 || h == 0 || layers == 0 {
        return;
    }
    if let (Some(enc), Some(s), Some(d)) = (
        unsafe { current_encoder(encoder) },
        unsafe { arc_borrow::<wgpu::Texture>(src_tex) },
        unsafe { arc_borrow::<wgpu::Texture>(dst_tex) },
    ) {
        enc.copy_texture_to_texture(
            wgpu::TexelCopyTextureInfo {
                texture: s,
                mip_level: src_mip,
                origin: wgpu::Origin3d {
                    x: 0,
                    y: 0,
                    z: src_layer,
                },
                aspect: wgpu::TextureAspect::All,
            },
            wgpu::TexelCopyTextureInfo {
                texture: d,
                mip_level: dst_mip,
                origin: wgpu::Origin3d {
                    x: 0,
                    y: 0,
                    z: dst_layer,
                },
                aspect: wgpu::TextureAspect::All,
            },
            wgpu::Extent3d {
                width: w,
                height: h,
                depth_or_array_layers: layers,
            },
        );
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn sgl_copy_texture_to_buffer(
    encoder: SglHandle,
    src_tex: SglHandle,
    mip: u32,
    layer: u32,
    x: u32,
    y: u32,
    w: u32,
    h: u32,
    dst_buf: SglHandle,
    offset: u64,
    bytes_per_row: u32,
    rows_per_image: u32,
) {
    if w == 0 || h == 0 {
        return;
    }
    if let (Some(enc), Some(s), Some(d)) = (
        unsafe { current_encoder(encoder) },
        unsafe { arc_borrow::<wgpu::Texture>(src_tex) },
        unsafe { arc_borrow::<wgpu::Buffer>(dst_buf) },
    ) {
        enc.copy_texture_to_buffer(
            wgpu::TexelCopyTextureInfo {
                texture: s,
                mip_level: mip,
                origin: wgpu::Origin3d { x, y, z: layer },
                aspect: wgpu::TextureAspect::All,
            },
            wgpu::TexelCopyBufferInfo {
                buffer: d,
                layout: wgpu::TexelCopyBufferLayout {
                    offset,
                    bytes_per_row: Some(bytes_per_row),
                    rows_per_image: (rows_per_image != 0).then_some(rows_per_image),
                },
            },
            wgpu::Extent3d {
                width: w,
                height: h,
                depth_or_array_layers: 1,
            },
        );
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn sgl_clear_buffer(
    encoder: SglHandle,
    buffer: SglHandle,
    offset: u64,
    size: u64,
) {
    if size == 0 {
        return;
    }
    if let (Some(enc), Some(b)) = (
        unsafe { current_encoder(encoder) },
        unsafe { arc_borrow::<wgpu::Buffer>(buffer) },
    ) {
        let len = if size == u64::MAX { None } else { Some(size) };
        enc.clear_buffer(b, offset, len);
    }
}

// --- Hardware Ray Tracing (BLAS / TLAS) ---

fn accel_flags(bits: u32) -> wgpu::AccelerationStructureFlags {
    let mut f = wgpu::AccelerationStructureFlags::empty();
    if (bits & 1) != 0 {
        f |= wgpu::AccelerationStructureFlags::ALLOW_COMPACTION;
    }
    if (bits & 2) != 0 {
        f |= wgpu::AccelerationStructureFlags::PREFER_FAST_TRACE;
    }
    if (bits & 4) != 0 {
        f |= wgpu::AccelerationStructureFlags::PREFER_FAST_BUILD;
    }
    if (bits & 8) != 0 {
        f |= wgpu::AccelerationStructureFlags::ALLOW_RAY_HIT_VERTEX_RETURN;
    }
    f
}

/// Create a BLAS from triples `[vertex_count, index_count, opaque_flag]` (index_count == 0 => non-indexed).
#[unsafe(no_mangle)]
pub unsafe extern "C" fn sgl_blas_create(
    device: SglHandle,
    geometries: *const u32,
    geom_words: usize,
    flags: u32,
) -> SglHandle {
    let Some(g) = slice_from_raw(geometries, geom_words) else {
        return 0;
    };
    if g.is_empty() || !g.len().is_multiple_of(3) {
        return 0;
    }
    let Some(dev) = (unsafe { arc_borrow::<DeviceHandle>(device) }) else {
        return 0;
    };
    let mut descs = Vec::with_capacity(g.len() / 3);
    for chunk in g.chunks_exact(3) {
        let vcount = chunk[0];
        let icount = chunk[1];
        let opaque = chunk[2] != 0;
        let mut gflags = wgpu::AccelerationStructureGeometryFlags::empty();
        if opaque {
            gflags |= wgpu::AccelerationStructureGeometryFlags::OPAQUE;
        }
        descs.push(wgpu::BlasTriangleGeometrySizeDescriptor {
            vertex_format: wgpu::VertexFormat::Float32x3,
            vertex_count: vcount,
            index_format: (icount > 0).then_some(wgpu::IndexFormat::Uint32),
            index_count: (icount > 0).then_some(icount),
            flags: gflags,
        });
    }
    // A scene can leave this model on its portable path if the device
    // cannot allocate the acceleration structure. Keep validation errors visible.
    let scope = dev.device.push_error_scope(wgpu::ErrorFilter::OutOfMemory);
    let blas = dev.device.create_blas(
        &wgpu::CreateBlasDescriptor {
            label: None,
            flags: accel_flags(flags),
            update_mode: wgpu::AccelerationStructureUpdateMode::Build,
        },
        wgpu::BlasGeometrySizeDescriptors::Triangles { descriptors: descs },
    );
    if pollster::block_on(scope.pop()).is_some() {
        return 0;
    }
    arc_into_handle(BlasHandle {
        blas,
        device: dev.device.clone(),
        copy_queue: None,
        compact_state: Arc::new(AtomicU8::new(0)),
    })
}

#[unsafe(no_mangle)]
pub extern "C" fn sgl_blas_prepare_compact(blas: SglHandle) {
    let Some(bh) = (unsafe { arc_borrow::<BlasHandle>(blas) }) else {
        return;
    };
    if bh
        .compact_state
        .compare_exchange(0, 1, Ordering::SeqCst, Ordering::SeqCst)
        .is_err()
    {
        return;
    }
    let state = Arc::clone(&bh.compact_state);
    if let Some(queue) = &bh.copy_queue {
        // Called at finish_frame, after the host submitted the compact copy.
        queue.on_submitted_work_done(move || state.store(2, Ordering::SeqCst));
        return;
    }
    bh.blas.prepare_compaction_async(move |res| {
        state.store(if res.is_ok() { 2 } else { 3 }, Ordering::SeqCst);
    });
}

#[unsafe(no_mangle)]
pub extern "C" fn sgl_blas_compact_status(blas: SglHandle) -> u32 {
    unsafe { arc_borrow::<BlasHandle>(blas) }
        .map_or(3, |bh| bh.compact_state.load(Ordering::SeqCst) as u32)
}

#[unsafe(no_mangle)]
pub extern "C" fn sgl_blas_compact(queue: SglHandle, blas: SglHandle) -> SglHandle {
    let Some(q) = (unsafe { arc_borrow::<wgpu::Queue>(queue) }) else {
        return 0;
    };
    let Some(bh) = (unsafe { arc_borrow::<BlasHandle>(blas) }) else {
        return 0;
    };
    if !bh.blas.ready_for_compaction() {
        return 0;
    }
    let scope = bh.device.push_error_scope(wgpu::ErrorFilter::OutOfMemory);
    let compacted = q.compact_blas(&bh.blas);
    if pollster::block_on(scope.pop()).is_some() {
        return 0;
    }
    arc_into_handle(BlasHandle {
        blas: compacted,
        device: bh.device.clone(),
        copy_queue: Some(q.clone()),
        compact_state: Arc::new(AtomicU8::new(0)),
    })
}

#[unsafe(no_mangle)]
pub extern "C" fn sgl_tlas_create(
    device: SglHandle,
    max_instances: u32,
    flags: u32,
) -> SglHandle {
    let Some(dev) = (unsafe { arc_borrow::<DeviceHandle>(device) }) else {
        return 0;
    };
    let scope = dev.device.push_error_scope(wgpu::ErrorFilter::OutOfMemory);
    let tlas = dev.device.create_tlas(&wgpu::CreateTlasDescriptor {
        label: None,
        max_instances,
        flags: accel_flags(flags),
        update_mode: wgpu::AccelerationStructureUpdateMode::Build,
    });
    if pollster::block_on(scope.pop()).is_some() {
        return 0;
    }
    arc_into_handle(TlasHandle {
        tlas: std::sync::Mutex::new(tlas),
    })
}

/// Encode BLAS builds and/or a TLAS build in one `build_acceleration_structures` call.
/// - `blas_handles`: 1 handle per BLAS to build
/// - `blas_geom_counts`: number of triangle geometries per BLAS
/// - `blas_geom_words`: 8 `u64`s per geometry:
///   `[vertex_buffer, vertex_stride, first_vertex, vertex_count, index_buffer, first_index, index_count, opaque_flag]`
/// - `tlas`: optional TLAS handle (`0` to skip TLAS build)
/// - `tlas_blas`: 1 BLAS handle per TLAS instance
/// - `tlas_meta`: pairs `[custom_data_24bit, mask_8bit]` per TLAS instance
/// - `tlas_transforms`: 12 `f32`s (3x4 row-major affine matrix) per TLAS instance
#[unsafe(no_mangle)]
#[allow(clippy::too_many_arguments)]
pub unsafe extern "C" fn sgl_build_accel(
    encoder: SglHandle,
    blas_handles: *const SglHandle,
    blas_count: usize,
    blas_geom_counts: *const u32,
    blas_geom_counts_len: usize,
    blas_geom_words: *const u64,
    blas_geom_words_len: usize,
    tlas: SglHandle,
    tlas_blas: *const SglHandle,
    tlas_count: usize,
    tlas_meta: *const u32,
    tlas_meta_len: usize,
    tlas_transforms: *const f32,
    tlas_transforms_len: usize,
) {
    let Some(enc) = (unsafe { current_encoder(encoder) }) else {
        return;
    };
    let Some(b_handles) = slice_from_raw(blas_handles, blas_count) else {
        return;
    };
    let Some(b_gcounts) = slice_from_raw(blas_geom_counts, blas_geom_counts_len) else {
        return;
    };
    let Some(b_gwords) = slice_from_raw(blas_geom_words, blas_geom_words_len) else {
        return;
    };
    if b_handles.len() != b_gcounts.len() || !b_gwords.len().is_multiple_of(8) {
        return;
    }

    // Build triangle size descriptors & geometry lists owned until build_acceleration_structures finishes.
    let total_geoms = b_gwords.len() / 8;
    let mut size_descs: Vec<wgpu::BlasTriangleGeometrySizeDescriptor> =
        Vec::with_capacity(total_geoms);
    let mut geom_bufs: Vec<(&wgpu::Buffer, u64, u32, Option<&wgpu::Buffer>, Option<u32>)> =
        Vec::with_capacity(total_geoms);
    for chunk in b_gwords.chunks_exact(8) {
        let Some(vbuf) = (unsafe { arc_borrow::<wgpu::Buffer>(chunk[0]) }) else {
            return;
        };
        let stride = chunk[1];
        let first_vertex = chunk[2] as u32;
        let vcount = chunk[3] as u32;
        let ibuf = if chunk[4] != 0 && chunk[6] > 0 {
            let Some(b) = (unsafe { arc_borrow::<wgpu::Buffer>(chunk[4]) }) else {
                return;
            };
            Some(b)
        } else {
            None
        };
        let first_index = ibuf.map(|_| chunk[5] as u32);
        let icount = ibuf.map(|_| chunk[6] as u32);
        let mut gflags = wgpu::AccelerationStructureGeometryFlags::empty();
        if chunk[7] != 0 {
            gflags |= wgpu::AccelerationStructureGeometryFlags::OPAQUE;
        }
        size_descs.push(wgpu::BlasTriangleGeometrySizeDescriptor {
            vertex_format: wgpu::VertexFormat::Float32x3,
            vertex_count: vcount,
            index_format: icount.map(|_| wgpu::IndexFormat::Uint32),
            index_count: icount,
            flags: gflags,
        });
        geom_bufs.push((vbuf, stride, first_vertex, ibuf, first_index));
    }

    let mut per_blas_geoms: Vec<Vec<wgpu::BlasTriangleGeometry<'_>>> =
        Vec::with_capacity(b_handles.len());
    let mut cursor = 0usize;
    for &gc in b_gcounts {
        let gc = gc as usize;
        if cursor + gc > total_geoms {
            return;
        }
        let mut list = Vec::with_capacity(gc);
        for i in cursor..cursor + gc {
            let (vbuf, stride, first_vertex, ibuf, first_index) = geom_bufs[i];
            list.push(wgpu::BlasTriangleGeometry {
                size: &size_descs[i],
                vertex_buffer: vbuf,
                first_vertex,
                vertex_stride: stride,
                index_buffer: ibuf,
                first_index,
                transform_buffer: None,
                transform_buffer_offset: None,
            });
        }
        cursor += gc;
        per_blas_geoms.push(list);
    }

    let mut blas_refs: Vec<&BlasHandle> = Vec::with_capacity(b_handles.len());
    for &bh in b_handles {
        let Some(r) = (unsafe { arc_borrow::<BlasHandle>(bh) }) else {
            return;
        };
        blas_refs.push(r);
    }
    let blas_entries: Vec<wgpu::BlasBuildEntry<'_>> = blas_refs
        .iter()
        .zip(per_blas_geoms)
        .map(|(bh, geoms)| wgpu::BlasBuildEntry {
            blas: &bh.blas,
            geometry: wgpu::BlasGeometries::TriangleGeometries(geoms),
        })
        .collect();

    if tlas != 0 {
        let Some(tb) = slice_from_raw(tlas_blas, tlas_count) else {
            return;
        };
        let Some(tm) = slice_from_raw(tlas_meta, tlas_meta_len) else {
            return;
        };
        let Some(tt) = slice_from_raw(tlas_transforms, tlas_transforms_len) else {
            return;
        };
        if tm.len() != tlas_count * 2 || tt.len() != tlas_count * 12 {
            return;
        }
        let Some(th) = (unsafe { arc_borrow::<TlasHandle>(tlas) }) else {
            return;
        };
        let Ok(mut guard) = th.tlas.lock() else { return };
        let cap = guard.get().len();
        let n = tlas_count.min(cap);
        for i in 0..n {
            let Some(bh) = (unsafe { arc_borrow::<BlasHandle>(tb[i]) }) else {
                guard[i] = None;
                continue;
            };
            let mut xform = [0.0f32; 12];
            xform.copy_from_slice(&tt[i * 12..i * 12 + 12]);
            let custom_data = tm[i * 2] & 0x00ff_ffff;
            let mask = (tm[i * 2 + 1] & 0xff) as u8;
            guard[i] = Some(wgpu::TlasInstance::new(&bh.blas, xform, custom_data, mask));
        }
        for i in n..cap {
            guard[i] = None;
        }
        let tlas_ref: &wgpu::Tlas = &guard;
        enc.build_acceleration_structures(blas_entries.iter(), std::iter::once(tlas_ref));
    } else if !blas_entries.is_empty() {
        enc.build_acceleration_structures(blas_entries.iter(), std::iter::empty());
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::host::*;
    use crate::metalfx::*;

    #[test]
    fn native_gpu_capabilities_and_hardware_ray_query_smoke() {
        let host = sgl_host_gpu_open_headless();
        assert_ne!(host, 0, "headless Metal/native GPU should open");
        let device = sgl_host_gpu_device(host);
        let queue = sgl_host_gpu_queue(host);
        assert_ne!(device, 0);
        assert_ne!(queue, 0);

        let ray_maps_slots = sgl_limit(device, 17);
        let hw_rt = sgl_limit(device, 18);
        let max_blas_prims = sgl_limit(device, 19);
        let max_tlas_insts = sgl_limit(device, 21);
        let candidate_form = sgl_limit(device, 23);
        let subgroups = sgl_limit(device, 24);
        let multi_draw = sgl_limit(device, 25);
        let metalfx = sgl_limit(device, 27);
        let pipeline_cache = sgl_limit(device, 29);
        eprintln!(
            "sgl_wgpu caps: ray_maps={ray_maps_slots} hw_rt={hw_rt} max_blas_prims={max_blas_prims} \
             max_tlas_insts={max_tlas_insts} candidate_form={candidate_form} subgroups={subgroups} \
             multi_draw={multi_draw} metalfx={metalfx} pipeline_cache={pipeline_cache}"
        );

        // Test bindless ray maps layout + group creation if supported.
        if ray_maps_slots > 0 {
            let slots = ray_maps_slots.min(4) as u32;
            let layout = sgl_layout_ray_maps(device, slots);
            assert_ne!(layout, 0);
            let tex = sgl_texture(device, 4, 4, 1, 1, 1, 4);
            let view = sgl_view(tex, 0, 1);
            let sampler = sgl_sampler(device, 0, 1, 1);
            let views = vec![view; (slots * 2) as usize];
            let samplers = vec![sampler; 18];
            let group = unsafe {
                sgl_group_ray_maps(
                    device,
                    layout,
                    views.as_ptr(),
                    views.len(),
                    samplers.as_ptr(),
                    samplers.len(),
                )
            };
            assert_ne!(group, 0);
            sgl_release(7, group);
            sgl_release(2, sampler);
            sgl_release(3, view);
            sgl_release(4, tex);
            sgl_release(6, layout);
        }

        // Test real hardware BLAS + TLAS build + ray query compute shader if supported.
        if hw_rt != 0 {
            let verts: [f32; 9] = [-1.0, -1.0, -2.0, 1.0, -1.0, -2.0, 0.0, 1.0, -2.0];
            let vbytes: &[u8] =
                unsafe { std::slice::from_raw_parts(verts.as_ptr() as *const u8, 36) };
            let vbuf = sgl_buffer(device, 36, 0x20 | 0x08); // VERTEX | COPY_DST
            unsafe { sgl_write(queue, vbuf, vbytes.as_ptr(), vbytes.len()) };

            let geoms = [3u32, 0, 1];
            let blas = unsafe { sgl_blas_create(device, geoms.as_ptr(), geoms.len(), 2) };
            let tlas = sgl_tlas_create(device, 1, 2);
            assert_ne!(blas, 0);
            assert_ne!(tlas, 0);

            let wgsl = r#"
enable wgpu_ray_query;
@group(0) @binding(0) var acc: acceleration_structure;
@group(0) @binding(1) var<storage, read_write> out: array<f32>;
@compute @workgroup_size(1)
fn main() {
    var rq: ray_query;
    rayQueryInitialize(&rq, acc, RayDesc(0u, 0xffu, 0.01, 100.0, vec3<f32>(0.0, 0.0, 0.0), vec3<f32>(0.0, 0.0, -1.0)));
    rayQueryProceed(&rq);
    let hit = rayQueryGetCommittedIntersection(&rq);
    out[0] = f32(hit.kind);
    out[1] = hit.t;
}
"#;
            let shader = unsafe { sgl_shader(device, wgsl.as_ptr(), wgsl.len()) };
            let lwords = [0u32, 4, 30, 0, 1, 4, 8, 0];
            let layout = unsafe { sgl_layout_ex(device, lwords.as_ptr(), lwords.len()) };
            let out_buf = sgl_buffer(device, 16, 0x80 | 0x04); // STORAGE | COPY_SRC
            let read_buf = sgl_buffer(device, 16, 0x01 | 0x08); // MAP_READ | COPY_DST
            let gwords = [0u64, 4, tlas, 0, 0, 1, 1, out_buf, 0, 16];
            let group = unsafe { sgl_group_ex(device, layout, gwords.as_ptr(), gwords.len()) };
            let entry = b"main";
            let pipe = unsafe {
                sgl_compute_pipeline_ex(
                    device,
                    shader,
                    &layout,
                    1,
                    entry.as_ptr(),
                    entry.len(),
                    std::ptr::null(),
                    0,
                )
            };
            assert_ne!(pipe, 0);

            let enc = sgl_host_encoder_new(host);
            let b_gcounts = [1u32];
            let b_gwords = [vbuf, 12, 0, 3, 0, 0, 0, 1];
            let t_meta = [42u32, 0xff];
            let t_xform = [1.0f32, 0.0, 0.0, 0.0, 0.0, 1.0, 0.0, 0.0, 0.0, 0.0, 1.0, 0.0];
            unsafe {
                sgl_build_accel(
                    enc,
                    &blas,
                    1,
                    b_gcounts.as_ptr(),
                    1,
                    b_gwords.as_ptr(),
                    8,
                    tlas,
                    &blas,
                    1,
                    t_meta.as_ptr(),
                    2,
                    t_xform.as_ptr(),
                    12,
                );
            }
            let pass = sgl_begin_compute(enc, 0, u32::MAX, u32::MAX);
            sgl_set_compute_pipeline(pass, pipe);
            sgl_set_compute_group(pass, 0, group);
            sgl_dispatch(pass, 1, 1, 1);
            sgl_end_compute(pass);
            sgl_copy_buffer(enc, out_buf, 0, read_buf, 0, 16);
            assert_eq!(sgl_host_encoder_submit(host, enc), 1);

            let mut result = [0u8; 16];
            assert_eq!(
                unsafe { sgl_host_read_buffer(host, read_buf, 16, result.as_mut_ptr(), 16) },
                1
            );
            let hit_kind = f32::from_le_bytes(result[0..4].try_into().unwrap());
            let hit_t = f32::from_le_bytes(result[4..8].try_into().unwrap());
            eprintln!("hardware RT rayQuery hit: kind={hit_kind}, t={hit_t}");
            assert_eq!(hit_kind, 1.0, "expected RAY_QUERY_INTERSECTION_TRIANGLE (1)");
            assert!((hit_t - 2.0).abs() < 0.001, "expected hit distance ~2.0, got {hit_t}");

            sgl_release(9, pipe);
            sgl_release(7, group);
            sgl_release(1, read_buf);
            sgl_release(1, out_buf);
            sgl_release(6, layout);
            sgl_release(5, shader);
            sgl_release(13, tlas);
            sgl_release(12, blas);
            sgl_release(1, vbuf);
        }

        // Test MetalFX temporal scaler creation if supported.
        if metalfx != 0 {
            let scaler = sgl_metalfx_create(device, 640, 360, 1280, 720, 5, 6, 11, 5);
            assert_ne!(scaler, 0, "MTLFXTemporalScaler creation failed");
            sgl_release(14, scaler);
        }

        assert_eq!(sgl_host_gpu_error(host), 0);
        sgl_host_gpu_close(host);
    }
}
