// SPDX-License-Identifier: MIT OR Apache-2.0
//! Opaque `u64` handle management and shared descriptor/format translation.

use std::sync::atomic::AtomicU8;
use std::sync::{Arc, Mutex};

pub type SglHandle = u64;

pub const MAX_LAYOUT_ENTRIES: usize = 64;
pub const MAX_ATTRIBUTES: usize = 16;
pub const MAX_SLOTS: usize = 8;

/// Wrapper for `wgpu::Device` carrying optional pipeline cache and Metal capability flags.
pub struct DeviceHandle {
    pub device: wgpu::Device,
    pub cache: Option<wgpu::PipelineCache>,
    pub cache_path: Option<std::path::PathBuf>,
    pub is_metal: bool,
    pub metalfx_supported: bool,
}

/// wgpu 30 forbids mixing raw HAL and regular commands in one encoder.
/// Keep every segment together until the host submits or drops the frame.
pub struct EncoderHandle {
    pub current: wgpu::CommandEncoder,
    pub prior: Vec<wgpu::CommandBuffer>,
}

impl EncoderHandle {
    pub fn new(device: &wgpu::Device) -> Self {
        Self {
            current: device.create_command_encoder(&Default::default()),
            prior: Vec::new(),
        }
    }
}

/// Wrapper for `wgpu::Blas` tracking async compaction readiness.
pub struct BlasHandle {
    pub blas: wgpu::Blas,
    pub device: wgpu::Device,
    /// 0 = idle, 1 = pending, 2 = ready, 3 = failed
    pub compact_state: Arc<AtomicU8>,
    /// On a compact copy, wait for its submission rather than sizing it again.
    pub copy_queue: Option<wgpu::Queue>,
}

/// Wrapper for `wgpu::Tlas` with interior mutability for instance updates.
pub struct TlasHandle {
    pub tlas: Mutex<wgpu::Tlas>,
}

#[inline]
pub fn arc_into_handle<T>(v: T) -> SglHandle {
    Arc::into_raw(Arc::new(v)) as usize as u64
}

/// Borrow an `Arc<T>` handle without changing its refcount.
///
/// # Safety
/// `h` must be a live handle created by `arc_into_handle::<T>`.
#[inline]
pub unsafe fn arc_borrow<'a, T>(h: SglHandle) -> Option<&'a T> {
    if h == 0 {
        return None;
    }
    Some(unsafe { &*(h as usize as *const T) })
}

/// Increment refcount of an `Arc<T>` handle.
///
/// # Safety
/// `h` must be a live handle created by `arc_into_handle::<T>`.
#[inline]
pub unsafe fn arc_retain<T>(h: SglHandle) {
    if h == 0 {
        return;
    }
    unsafe { Arc::increment_strong_count(h as usize as *const T) };
}

/// Decrement refcount of an `Arc<T>` handle (freeing when it hits zero).
///
/// # Safety
/// `h` must be a live handle created by `arc_into_handle::<T>`.
#[inline]
pub unsafe fn arc_release<T>(h: SglHandle) {
    if h == 0 {
        return;
    }
    unsafe { drop(Arc::from_raw(h as usize as *const T)) };
}

#[inline]
pub fn box_into_handle<T>(v: T) -> SglHandle {
    Box::into_raw(Box::new(v)) as usize as u64
}

/// Borrow a `Box<T>` handle mutably.
///
/// # Safety
/// `h` must be a live handle created by `box_into_handle::<T>` with exclusive access.
#[inline]
pub unsafe fn box_borrow_mut<'a, T>(h: SglHandle) -> Option<&'a mut T> {
    if h == 0 {
        return None;
    }
    Some(unsafe { &mut *(h as usize as *mut T) })
}

/// Consume a `Box<T>` handle.
///
/// # Safety
/// `h` must be a live handle created by `box_into_handle::<T>`.
#[inline]
pub unsafe fn box_take<T>(h: SglHandle) -> Option<Box<T>> {
    if h == 0 {
        return None;
    }
    Some(unsafe { Box::from_raw(h as usize as *mut T) })
}

pub fn texture_format(code: u32) -> Option<wgpu::TextureFormat> {
    use wgpu::TextureFormat as F;
    Some(match code {
        1 => F::Rgba8Unorm,
        2 => F::Rgba8UnormSrgb,
        3 => F::Bgra8Unorm,
        4 => F::Bgra8UnormSrgb,
        5 => F::Rgba16Float,
        6 => F::Depth32Float,
        7 => F::R8Unorm,
        8 => F::Rg8Uint,
        9 => F::R16Float,
        10 => F::R32Float,
        11 => F::Rg16Float,
        12 => F::Rg32Float,
        13 => F::Rgba32Float,
        14 => F::R32Uint,
        15 => F::Rg8Unorm,
        16 => F::R16Uint,
        17 => F::R8Uint,
        18 => F::Rg11b10Ufloat,
        19 => F::Rgb10a2Unorm,
        20 => F::Rg32Uint,
        21 => F::Rgba32Uint,
        22 => F::Stencil8,
        23 => F::Depth32FloatStencil8,
        24 => F::Bc7RgbaUnorm,
        25 => F::Bc7RgbaUnormSrgb,
        26 => F::Bc6hRgbUfloat,
        27 => F::Etc2Rgba8Unorm,
        28 => F::Astc {
            block: wgpu::AstcBlock::B4x4,
            channel: wgpu::AstcChannel::Unorm,
        },
        _ => return None,
    })
}

pub fn format_code(fmt: wgpu::TextureFormat) -> u32 {
    for code in 1..=28u32 {
        if texture_format(code) == Some(fmt) {
            return code;
        }
    }
    0
}

pub fn storage_kind(k: u32) -> bool {
    (13..=15).contains(&k) || (24..=27).contains(&k)
}

pub fn valid_layout(w: &[u32]) -> bool {
    if !w.len().is_multiple_of(4) || w.len() > MAX_LAYOUT_ENTRIES * 4 {
        return false;
    }
    let count = w.len() / 4;
    for i in 0..count {
        let base = i * 4;
        let vis = w[base + 1];
        let k = w[base + 2];
        let f = w[base + 3];
        if vis == 0 || vis > 7 || k == 0 || k > 30 {
            return false;
        }
        if storage_kind(k) {
            if f == 0 || f > 21 || f == 2 || f == 4 || f == 6 {
                return false;
            }
        } else if f != 0 {
            return false;
        }
        for j in 0..i {
            if w[base] == w[j * 4] {
                return false;
            }
        }
    }
    true
}

pub fn valid_group(w: &[u64]) -> bool {
    if !w.len().is_multiple_of(5) || w.len() > MAX_LAYOUT_ENTRIES * 5 {
        return false;
    }
    let count = w.len() / 5;
    for i in 0..count {
        let base = i * 5;
        let binding = w[base];
        let kind = w[base + 1];
        let handle = w[base + 2];
        let offset = w[base + 3];
        let size = w[base + 4];
        if binding > u32::MAX as u64 || kind == 0 || kind > 4 || handle == 0 {
            return false;
        }
        if kind != 1 && (offset != 0 || size != 0) {
            return false;
        }
        if offset > u64::MAX - size {
            return false;
        }
        for j in 0..i {
            if binding == w[j * 5] {
                return false;
            }
        }
    }
    true
}

pub fn valid_view(dim: u32, base: u32, layers: u32, mips: u32, format: u32, aspect: u32) -> bool {
    (1..=5).contains(&dim)
        && layers > 0
        && mips > 0
        && format <= 28
        && aspect <= 2
        && (dim != 1 || layers == 1)
        && (dim != 3 || layers == 6)
        && (dim != 4 || layers.is_multiple_of(6))
        && (dim != 5 || (base == 0 && layers == 1))
}

pub fn valid_sampler(
    linear: u32,
    mip: u32,
    compare: u32,
    u: u32,
    v: u32,
    w: u32,
    aniso: u32,
) -> bool {
    linear <= 1
        && mip <= 1
        && compare <= 6
        && u <= 2
        && v <= 2
        && w <= 2
        && (1..=16).contains(&aniso)
        && (aniso == 1 || (linear != 0 && mip != 0))
}

pub fn valid_upload(
    format: u32,
    w: u32,
    h: u32,
    d: u32,
    pitch: u32,
    rows: u32,
    length: usize,
) -> bool {
    const BYTES: [u64; 29] = [
        0, 4, 4, 4, 4, 8, 4, 1, 2, 2, 4, 4, 8, 16, 4, 2, 2, 1, 4, 4, 8, 16, 1, 8, 16, 16, 16, 16,
        16,
    ];
    if w == 0 || h == 0 || d == 0 || format == 0 || format > 28 {
        return false;
    }
    let block = if format >= 24 { 4u64 } else { 1u64 };
    let row = ((w as u64 + block - 1) / block) * BYTES[format as usize];
    let height = (h as u64 + block - 1) / block;
    let pitch = pitch as u64;
    let length = length as u64;
    if pitch < row || length < row || (d > 1 && (rows as u64) < height) {
        return false;
    }
    (d as u64 - 1) * (rows as u64) + height - 1 <= (length - row) / pitch
}

pub fn valid_layouts(layouts: &[u64]) -> bool {
    layouts.len() <= 4 && layouts.iter().all(|&h| h != 0)
}

pub fn valid_pipeline(
    vs_len: usize,
    fs_len: usize,
    t: &[u32],
    s: &[u32],
    a: &[u32],
) -> bool {
    if vs_len == 0
        || vs_len > 256
        || fs_len > 256
        || t.len() > 24
        || !t.len().is_multiple_of(3)
        || (!t.is_empty() && fs_len == 0)
        || s.len() != 10
        || !a.len().is_multiple_of(6)
        || a.len() > MAX_ATTRIBUTES * 6
    {
        return false;
    }
    if (s[0] != 1 && s[0] != 4)
        || s[1] > 1
        || s[2] > 2
        || s[3] > 3
        || (s[4] != 0 && s[4] != 6 && s[4] != 22 && s[4] != 23)
        || s[5] > 1
        || s[6] > 6
        || (s[8] & 0x7f80_0000) == 0x7f80_0000
        || s[9] > 3
        || (s[9] != 0 && s[4] < 22)
        || (t.is_empty() && s[4] == 0)
        || ((s[4] == 0 || s[4] == 22) && (s[5] != 0 || s[6] != 0 || s[7] != 0 || s[8] != 0))
    {
        return false;
    }
    for chunk in t.chunks_exact(3) {
        if (chunk[0] == 0 && (chunk[1] != 0 || chunk[2] != 0))
            || chunk[0] == 6
            || chunk[0] > 21
            || chunk[1] > 11
            || chunk[2] > 15
        {
            return false;
        }
    }
    const SIZES: [u32; 7] = [0, 8, 12, 16, 8, 4, 4];
    for i in (0..a.len()).step_by(6) {
        let slot = a[i];
        let stride = a[i + 1];
        let step = a[i + 2];
        let loc = a[i + 3];
        let off = a[i + 4];
        let fmt = a[i + 5];
        if slot as usize >= MAX_SLOTS
            || (i == 0 && slot != 0)
            || (i > 0 && (slot < a[i - 6] || slot > a[i - 6] + 1))
            || (i > 0 && slot == a[i - 6] && (stride != a[i - 5] || step != a[i - 4]))
            || fmt == 0
            || fmt > 6
            || step > 1
            || !stride.is_multiple_of(4)
            || !off.is_multiple_of(4)
            || off > stride
            || SIZES[fmt as usize] > stride - off
        {
            return false;
        }
        for j in (0..i).step_by(6) {
            if loc == a[j + 3] {
                return false;
            }
        }
    }
    true
}

#[allow(clippy::too_many_arguments)]
pub fn valid_pass(
    views: &[u64],
    resolves_len: usize,
    ops: &[u32],
    clears_len: usize,
    depth: u64,
    depth_ops: &[u32],
    depth_clear: f32,
) -> bool {
    let n = views.len();
    if n > 8
        || (resolves_len != 0 && resolves_len != n)
        || ops.len() != 2 * n
        || clears_len != 4 * n
        || (if depth != 0 {
            depth_ops.len() != 3 && depth_ops.len() != 6
        } else {
            !depth_ops.is_empty()
        })
    {
        return false;
    }
    let mut attached = depth != 0;
    for i in 0..n {
        if ops[i * 2] > 1 || ops[i * 2 + 1] > 1 {
            return false;
        }
        attached |= views[i] != 0;
    }
    if !attached {
        return false;
    }
    if depth_ops.iter().any(|&v| v > 1) {
        return false;
    }
    depth == 0 || depth_ops[2] != 0 || depth_ops[0] != 0 || (0.0..=1.0).contains(&depth_clear)
}

pub fn parse_overrides(data: &[u8], strict: bool) -> Option<Vec<(String, f64)>> {
    if strict && data.len() > 8192 {
        return None;
    }
    if data.is_empty() {
        return Some(Vec::new());
    }
    let s = std::str::from_utf8(data).ok()?;
    let s = s.strip_suffix('\n').unwrap_or(s);
    if s.is_empty() {
        return None;
    }
    let mut out: Vec<(String, f64)> = Vec::new();
    for line in s.split('\n') {
        if out.len() == 32 {
            return None;
        }
        let (key, val_str) = line.split_once('=')?;
        if key.is_empty() || val_str.is_empty() || val_str.len() >= 64 {
            return None;
        }
        if strict {
            if key.len() > 128 {
                return None;
            }
            for (idx, b) in key.bytes().enumerate() {
                let ok = b == b'_'
                    || b.is_ascii_alphabetic()
                    || (idx > 0 && b.is_ascii_digit());
                if !ok {
                    return None;
                }
            }
            if out.iter().any(|(k, _)| k == key) {
                return None;
            }
        }
        let val: f64 = val_str.parse().ok()?;
        if !val.is_finite() {
            return None;
        }
        out.push((key.to_string(), val));
    }
    Some(out)
}
