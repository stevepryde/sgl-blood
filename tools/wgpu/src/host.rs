// SPDX-License-Identifier: MIT OR Apache-2.0
//! Native `wgpu 30.0.1` GPU host, surface lifecycle, readback, 4-slot async
//! timestamp ring, disk pipeline cache, and Xcode GPU frame capture.

use crate::handles::{
    DeviceHandle, EncoderHandle, SglHandle, arc_borrow, arc_into_handle, arc_release, box_borrow_mut,
    box_into_handle, box_take, texture_format,
};
use std::ffi::c_void;
use std::path::PathBuf;
use std::sync::Arc;
use std::sync::atomic::{AtomicBool, AtomicU8, AtomicU32, Ordering};
use std::time::Instant;

const TIMING_SLOTS: usize = 4;
const TIMING_IDLE: u8 = 0;
const TIMING_RUNNING: u8 = 1;
const TIMING_RESOLVABLE: u8 = 2;
const TIMING_MAPPING: u8 = 3;
const TIMING_READABLE: u8 = 4;
const TIMING_FAILED: u8 = 5;

const RAY_MAP_SAMPLERS: u32 = 18;
const RAY_MAP_MAX_VIEWS: u32 = 4096;

struct TimingSlot {
    query: SglHandle,
    resolve: wgpu::Buffer,
    readback: wgpu::Buffer,
    capacity: u32,
    count: u32,
    state: Arc<AtomicU8>,
}

struct ActiveFrame {
    surface_texture: wgpu::SurfaceTexture,
    view_handle: SglHandle,
    encoder_handle: SglHandle,
}

pub struct SglGpuHost {
    instance: wgpu::Instance,
    surface: Option<wgpu::Surface<'static>>,
    surface_configured: bool,
    device_handle: SglHandle,
    queue_handle: SglHandle,
    failed: Arc<AtomicBool>,
    in_flight: Arc<AtomicU32>,
    has_timestamps: bool,
    timestamp_period: f32,
    max_texture_2d: u32,
    timings: [Option<TimingSlot>; TIMING_SLOTS],
    timing_first: usize,
    timing_busy: usize,
    timing_capacity: u32,
    active_frame: Option<ActiveFrame>,
}

fn pipeline_cache_path() -> Option<PathBuf> {
    if let Ok(p) = std::env::var("SGL_PIPELINE_CACHE") {
        if p.is_empty() || p == "0" || p == "off" {
            return None;
        }
        return Some(PathBuf::from(p));
    }
    let home = std::env::var("HOME").ok()?;
    if home.is_empty() {
        return None;
    }
    Some(PathBuf::from(home).join(".cache/sgl-blood/wgpu_pipeline_cache.bin"))
}

pub fn ray_maps_capacity(features: wgpu::Features, limits: &wgpu::Limits) -> u32 {
    let required = wgpu::Features::TEXTURE_BINDING_ARRAY
        | wgpu::Features::SAMPLED_TEXTURE_AND_STORAGE_BUFFER_ARRAY_NON_UNIFORM_INDEXING;
    if !features.contains(required)
        || limits.max_binding_array_sampler_elements_per_shader_stage < RAY_MAP_SAMPLERS
    {
        return 0;
    }
    limits
        .max_binding_array_elements_per_shader_stage
        .saturating_sub(RAY_MAP_SAMPLERS)
        .min(RAY_MAP_MAX_VIEWS)
        / 2
}

enum NativeSurface {
    None,
    Metal(*mut c_void),
    Xlib(*mut c_void, u64),
    Wayland(*mut c_void, *mut c_void),
    Win32(*mut c_void, *mut c_void),
}

fn make_wgpu_surface(instance: &wgpu::Instance, target: NativeSurface) -> Option<wgpu::Surface<'static>> {
    match target {
        NativeSurface::None => None,
        NativeSurface::Metal(layer) => {
            #[cfg(target_os = "macos")]
            {
                if layer.is_null() {
                    return None;
                }
                unsafe {
                    instance
                        .create_surface_unsafe(wgpu::SurfaceTargetUnsafe::CoreAnimationLayer(layer))
                        .ok()
                }
            }
            #[cfg(not(target_os = "macos"))]
            {
                let _ = layer;
                None
            }
        }
        NativeSurface::Xlib(dpy, win) => {
            #[cfg(target_os = "linux")]
            {
                use std::ptr::NonNull;
                use wgpu::rwh::{RawDisplayHandle, RawWindowHandle, XlibDisplayHandle, XlibWindowHandle};
                if dpy.is_null() || win == 0 {
                    return None;
                }
                let raw_display_handle = RawDisplayHandle::Xlib(XlibDisplayHandle::new(NonNull::new(dpy), 0));
                let raw_window_handle = RawWindowHandle::Xlib(XlibWindowHandle::new(win as _));
                unsafe {
                    instance
                        .create_surface_unsafe(wgpu::SurfaceTargetUnsafe::RawHandle {
                            raw_display_handle,
                            raw_window_handle,
                        })
                        .ok()
                }
            }
            #[cfg(not(target_os = "linux"))]
            {
                let _ = (dpy, win);
                None
            }
        }
        NativeSurface::Wayland(dpy, surf) => {
            #[cfg(target_os = "linux")]
            {
                use std::ptr::NonNull;
                use wgpu::rwh::{RawDisplayHandle, RawWindowHandle, WaylandDisplayHandle, WaylandWindowHandle};
                let (Some(d), Some(s)) = (NonNull::new(dpy), NonNull::new(surf)) else {
                    return None;
                };
                let raw_display_handle = RawDisplayHandle::Wayland(WaylandDisplayHandle::new(d));
                let raw_window_handle = RawWindowHandle::Wayland(WaylandWindowHandle::new(s));
                unsafe {
                    instance
                        .create_surface_unsafe(wgpu::SurfaceTargetUnsafe::RawHandle {
                            raw_display_handle,
                            raw_window_handle,
                        })
                        .ok()
                }
            }
            #[cfg(not(target_os = "linux"))]
            {
                let _ = (dpy, surf);
                None
            }
        }
        NativeSurface::Win32(hinst, hwnd) => {
            #[cfg(target_os = "windows")]
            {
                use std::num::NonZeroIsize;
                use wgpu::rwh::{RawDisplayHandle, RawWindowHandle, Win32WindowHandle, WindowsDisplayHandle};
                let Some(nz_hwnd) = NonZeroIsize::new(hwnd as isize) else {
                    return None;
                };
                let mut wh = Win32WindowHandle::new(nz_hwnd);
                wh.hinstance = NonZeroIsize::new(hinst as isize);
                let raw_display_handle = RawDisplayHandle::Windows(WindowsDisplayHandle::new());
                let raw_window_handle = RawWindowHandle::Win32(wh);
                unsafe {
                    instance
                        .create_surface_unsafe(wgpu::SurfaceTargetUnsafe::RawHandle {
                            raw_display_handle,
                            raw_window_handle,
                        })
                        .ok()
                }
            }
            #[cfg(not(target_os = "windows"))]
            {
                let _ = (hinst, hwnd);
                None
            }
        }
    }
}

fn open_gpu(target: NativeSurface) -> Option<Box<SglGpuHost>> {
    let backends = if cfg!(target_os = "macos") {
        wgpu::Backends::METAL
    } else if cfg!(target_os = "windows") {
        wgpu::Backends::DX12 | wgpu::Backends::VULKAN
    } else {
        wgpu::Backends::VULKAN
    };
    let instance = wgpu::Instance::new(wgpu::InstanceDescriptor {
        backends,
        ..wgpu::InstanceDescriptor::new_without_display_handle()
    });

    let wants_surface = !matches!(target, NativeSurface::None);
    let surface = make_wgpu_surface(&instance, target);
    if wants_surface && surface.is_none() {
        return None;
    }

    let adapter = match pollster::block_on(instance.request_adapter(&wgpu::RequestAdapterOptions {
        power_preference: wgpu::PowerPreference::HighPerformance,
        compatible_surface: surface.as_ref(),
        force_fallback_adapter: false,
        apply_limit_buckets: false,
    })) {
        Ok(a) => a,
        Err(e) => {
            eprintln!("sgl.host: adapter unavailable: {e}");
            return None;
        }
    };

    let info = adapter.get_info();
    let is_metal = info.backend == wgpu::Backend::Metal;
    let adapter_features = adapter.features();
    let adapter_limits = adapter.limits();

    let mut wanted = wgpu::Features::DEPTH_CLIP_CONTROL
        | wgpu::Features::DEPTH32FLOAT_STENCIL8
        | wgpu::Features::TEXTURE_COMPRESSION_BC
        | wgpu::Features::TEXTURE_COMPRESSION_ETC2
        | wgpu::Features::TEXTURE_COMPRESSION_ASTC
        | wgpu::Features::TIMESTAMP_QUERY
        | wgpu::Features::TIMESTAMP_QUERY_INSIDE_ENCODERS
        | wgpu::Features::TIMESTAMP_QUERY_INSIDE_PASSES
        | wgpu::Features::INDIRECT_FIRST_INSTANCE
        | wgpu::Features::SHADER_F16
        | wgpu::Features::RG11B10UFLOAT_RENDERABLE
        | wgpu::Features::BGRA8UNORM_STORAGE
        | wgpu::Features::FLOAT32_FILTERABLE
        | wgpu::Features::FLOAT32_BLENDABLE
        | wgpu::Features::DUAL_SOURCE_BLENDING
        | wgpu::Features::CLIP_DISTANCES
        | wgpu::Features::SUBGROUP
        | wgpu::Features::SUBGROUP_BARRIER
        | wgpu::Features::MULTI_DRAW_INDIRECT_COUNT
        | wgpu::Features::IMMEDIATES
        | wgpu::Features::PIPELINE_CACHE
        | wgpu::Features::SHADER_BARYCENTRICS;

    // Request adapter-specific storage formats only when all three compact targets support storage.
    if [
        wgpu::TextureFormat::R16Float,
        wgpu::TextureFormat::Rg8Unorm,
        wgpu::TextureFormat::R8Unorm,
    ]
    .into_iter()
    .all(|fmt| {
        adapter
            .get_texture_format_features(fmt)
            .flags
            .contains(wgpu::TextureFormatFeatureFlags::STORAGE_WRITE_ONLY)
    }) {
        wanted |= wgpu::Features::TEXTURE_ADAPTER_SPECIFIC_FORMAT_FEATURES;
    }

    let slots = ray_maps_capacity(adapter_features, &adapter_limits);
    if slots > 0 {
        wanted |= wgpu::Features::TEXTURE_BINDING_ARRAY
            | wgpu::Features::SAMPLED_TEXTURE_AND_STORAGE_BUFFER_ARRAY_NON_UNIFORM_INDEXING
            | wgpu::Features::PARTIALLY_BOUND_BINDING_ARRAY;
    }

    let want_rt = std::env::var("SGL_DISABLE_HW_RT").map_or(true, |v| v != "1")
        && adapter_features.contains(wgpu::Features::EXPERIMENTAL_RAY_QUERY)
        && adapter_limits.max_blas_primitive_count > 0
        && adapter_limits.max_blas_geometry_count > 0
        && adapter_limits.max_tlas_instance_count > 0
        && adapter_limits.max_acceleration_structures_per_shader_stage > 0;
    if want_rt {
        wanted |= wgpu::Features::EXPERIMENTAL_RAY_QUERY;
    }

    let required_features = adapter_features & wanted;
    let experimental_features = if required_features.contains(wgpu::Features::EXPERIMENTAL_RAY_QUERY)
    {
        // SAFETY: SGL opts into wgpu's experimental ray queries when the adapter supports them.
        unsafe { wgpu::ExperimentalFeatures::enabled() }
    } else {
        wgpu::ExperimentalFeatures::disabled()
    };

    let mut required_limits = adapter_limits.clone();
    if slots > 0 {
        required_limits.max_binding_array_elements_per_shader_stage =
            slots * 2 + RAY_MAP_SAMPLERS;
        required_limits.max_binding_array_sampler_elements_per_shader_stage = RAY_MAP_SAMPLERS;
    } else {
        required_limits.max_binding_array_elements_per_shader_stage = 0;
        required_limits.max_binding_array_sampler_elements_per_shader_stage = 0;
    }
    if !required_features.contains(wgpu::Features::IMMEDIATES) {
        required_limits.max_immediate_size = 0;
    }

    let (device, queue) = match pollster::block_on(adapter.request_device(&wgpu::DeviceDescriptor {
        label: Some("sgl.host"),
        required_features,
        required_limits,
        experimental_features,
        memory_hints: wgpu::MemoryHints::Performance,
        trace: wgpu::Trace::Off,
    })) {
        Ok(pair) => pair,
        Err(e) => {
            eprintln!("sgl.host: device request failed: {e}");
            return None;
        }
    };

    let failed = Arc::new(AtomicBool::new(false));
    {
        let err_flag = Arc::clone(&failed);
        device.on_uncaptured_error(Arc::new(move |err| {
            err_flag.store(true, Ordering::SeqCst);
            eprintln!("sgl.host WebGPU error: {err}");
        }));
    }
    {
        let lost_flag = Arc::clone(&failed);
        device.set_device_lost_callback(move |reason, msg| {
            if reason != wgpu::DeviceLostReason::Destroyed {
                lost_flag.store(true, Ordering::SeqCst);
                eprintln!("sgl.host WebGPU device lost ({reason:?}): {msg}");
            }
        });
    }

    let (cache, cache_path) = if device.features().contains(wgpu::Features::PIPELINE_CACHE) {
        if let Some(path) = pipeline_cache_path() {
            let existing = std::fs::read(&path).ok();
            // SAFETY: fallback=true ensures incompatible or corrupt cache files are ignored safely.
            let pc = unsafe {
                device.create_pipeline_cache(&wgpu::PipelineCacheDescriptor {
                    label: Some("sgl.host.pipeline_cache"),
                    data: existing.as_deref(),
                    fallback: true,
                })
            };
            (Some(pc), Some(path))
        } else {
            (None, None)
        }
    } else {
        (None, None)
    };

    let has_timestamps = device.features().contains(wgpu::Features::TIMESTAMP_QUERY);
    let timestamp_period = if has_timestamps {
        queue.get_timestamp_period()
    } else {
        0.0
    };
    let max_texture_2d = device.limits().max_texture_dimension_2d;
    let metalfx_supported = crate::metalfx::is_supported(&device);

    let device_handle = arc_into_handle(DeviceHandle {
        device,
        cache,
        cache_path,
        is_metal,
        metalfx_supported,
    });
    let queue_handle = arc_into_handle(queue);

    Some(Box::new(SglGpuHost {
        instance,
        surface,
        surface_configured: false,
        device_handle,
        queue_handle,
        failed,
        in_flight: Arc::new(AtomicU32::new(0)),
        has_timestamps,
        timestamp_period,
        max_texture_2d,
        timings: [None, None, None, None],
        timing_first: 0,
        timing_busy: 0,
        timing_capacity: 0,
        active_frame: None,
    }))
}

impl SglGpuHost {
    fn device(&self) -> Option<&DeviceHandle> {
        unsafe { arc_borrow::<DeviceHandle>(self.device_handle) }
    }
    fn queue(&self) -> Option<&wgpu::Queue> {
        unsafe { arc_borrow::<wgpu::Queue>(self.queue_handle) }
    }
    fn release_timings(&mut self) {
        for slot in &mut self.timings {
            if let Some(t) = slot.take() {
                unsafe { arc_release::<wgpu::QuerySet>(t.query) };
            }
        }
        self.timing_first = 0;
        self.timing_busy = 0;
        self.timing_capacity = 0;
    }
    fn flush_pipeline_cache(&self) {
        if let Some(dev) = self.device()
            && let (Some(cache), Some(path)) = (&dev.cache, &dev.cache_path)
            && let Some(bytes) = cache.get_data()
            && !bytes.is_empty()
        {
            if let Some(parent) = path.parent() {
                let _ = std::fs::create_dir_all(parent);
            }
            let tmp = path.with_extension("tmp");
            if std::fs::write(&tmp, &bytes).is_ok() {
                let _ = std::fs::rename(&tmp, path);
            }
        }
    }
    fn drop_active_frame(&mut self) {
        if let Some(frame) = self.active_frame.take() {
            if frame.encoder_handle != 0 {
                unsafe { drop(box_take::<EncoderHandle>(frame.encoder_handle)) };
            }
            if frame.view_handle != 0 {
                unsafe { arc_release::<wgpu::TextureView>(frame.view_handle) };
            }
            drop(frame.surface_texture);
        }
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn sgl_host_gpu_open_headless() -> SglHandle {
    match open_gpu(NativeSurface::None) {
        Some(h) => Box::into_raw(h) as usize as u64,
        None => 0,
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn sgl_host_gpu_open_metal_layer(layer: *mut c_void) -> SglHandle {
    match open_gpu(NativeSurface::Metal(layer)) {
        Some(h) => Box::into_raw(h) as usize as u64,
        None => 0,
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn sgl_host_gpu_open_xlib(display: *mut c_void, window: u64) -> SglHandle {
    match open_gpu(NativeSurface::Xlib(display, window)) {
        Some(h) => Box::into_raw(h) as usize as u64,
        None => 0,
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn sgl_host_gpu_open_wayland(display: *mut c_void, surface: *mut c_void) -> SglHandle {
    match open_gpu(NativeSurface::Wayland(display, surface)) {
        Some(h) => Box::into_raw(h) as usize as u64,
        None => 0,
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn sgl_host_gpu_open_win32(hinstance: *mut c_void, hwnd: *mut c_void) -> SglHandle {
    match open_gpu(NativeSurface::Win32(hinstance, hwnd)) {
        Some(h) => Box::into_raw(h) as usize as u64,
        None => 0,
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn sgl_host_gpu_close(h: SglHandle) {
    let Some(mut host) = (unsafe { box_take::<SglGpuHost>(h) }) else {
        return;
    };
    host.drop_active_frame();
    if let Some(dev) = host.device() {
        let _ = dev.device.poll(wgpu::PollType::wait_indefinitely());
    }
    host.flush_pipeline_cache();
    host.release_timings();
    host.surface = None;
    unsafe {
        arc_release::<wgpu::Queue>(host.queue_handle);
        arc_release::<DeviceHandle>(host.device_handle);
    }
    drop(host);
}

#[unsafe(no_mangle)]
pub extern "C" fn sgl_host_gpu_device(h: SglHandle) -> SglHandle {
    unsafe { box_borrow_mut::<SglGpuHost>(h) }.map_or(0, |host| host.device_handle)
}

#[unsafe(no_mangle)]
pub extern "C" fn sgl_host_gpu_queue(h: SglHandle) -> SglHandle {
    unsafe { box_borrow_mut::<SglGpuHost>(h) }.map_or(0, |host| host.queue_handle)
}

#[unsafe(no_mangle)]
pub extern "C" fn sgl_host_gpu_error(h: SglHandle) -> i32 {
    unsafe { box_borrow_mut::<SglGpuHost>(h) }
        .map_or(1, |host| i32::from(host.failed.load(Ordering::SeqCst)))
}

#[unsafe(no_mangle)]
pub extern "C" fn sgl_host_gpu_clear_error(h: SglHandle) {
    if let Some(host) = unsafe { box_borrow_mut::<SglGpuHost>(h) } {
        host.failed.store(false, Ordering::SeqCst);
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn sgl_host_gpu_has_timestamps(h: SglHandle) -> i32 {
    unsafe { box_borrow_mut::<SglGpuHost>(h) }.map_or(0, |host| i32::from(host.has_timestamps))
}

#[unsafe(no_mangle)]
pub extern "C" fn sgl_host_gpu_timestamp_period(h: SglHandle) -> f32 {
    unsafe { box_borrow_mut::<SglGpuHost>(h) }.map_or(0.0, |host| host.timestamp_period)
}

#[unsafe(no_mangle)]
pub extern "C" fn sgl_host_gpu_max_texture_2d(h: SglHandle) -> u32 {
    unsafe { box_borrow_mut::<SglGpuHost>(h) }.map_or(0, |host| host.max_texture_2d)
}

#[unsafe(no_mangle)]
pub extern "C" fn sgl_host_gpu_poll(h: SglHandle, wait: i32) {
    if let Some(host) = unsafe { box_borrow_mut::<SglGpuHost>(h) }
        && let Some(dev) = host.device()
    {
        let ty = if wait != 0 {
            wgpu::PollType::wait_indefinitely()
        } else {
            wgpu::PollType::Poll
        };
        let _ = dev.device.poll(ty);
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn sgl_host_capture_start(h: SglHandle) {
    if let Some(host) = unsafe { box_borrow_mut::<SglGpuHost>(h) }
        && let Some(dev) = host.device()
    {
        unsafe { dev.device.start_graphics_debugger_capture() };
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn sgl_host_capture_stop(h: SglHandle) {
    if let Some(host) = unsafe { box_borrow_mut::<SglGpuHost>(h) }
        && let Some(dev) = host.device()
    {
        unsafe { dev.device.stop_graphics_debugger_capture() };
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn sgl_host_encoder_new(h: SglHandle) -> SglHandle {
    let Some(host) = (unsafe { box_borrow_mut::<SglGpuHost>(h) }) else {
        return 0;
    };
    let Some(dev) = host.device() else { return 0 };
    box_into_handle(EncoderHandle::new(&dev.device))
}

#[unsafe(no_mangle)]
pub extern "C" fn sgl_host_encoder_drop(encoder: SglHandle) {
    unsafe { drop(box_take::<EncoderHandle>(encoder)) };
}

#[unsafe(no_mangle)]
pub extern "C" fn sgl_host_encoder_submit(h: SglHandle, encoder: SglHandle) -> i32 {
    let Some(enc) = (unsafe { box_take::<EncoderHandle>(encoder) }) else {
        return 0;
    };
    let Some(host) = (unsafe { box_borrow_mut::<SglGpuHost>(h) }) else {
        return 0;
    };
    if host.failed.load(Ordering::SeqCst) {
        return 0;
    }
    let Some(queue) = host.queue() else { return 0 };
    let cmd = enc.current.finish();
    if host.failed.load(Ordering::SeqCst) {
        return 0;
    }
    queue.submit(enc.prior.into_iter().chain([cmd]));
    1
}

#[unsafe(no_mangle)]
pub extern "C" fn sgl_host_encoder_submit_tracked(h: SglHandle, encoder: SglHandle) -> i32 {
    let submitted = sgl_host_encoder_submit(h, encoder);
    if submitted != 0 {
        sgl_host_queue_track(h);
    }
    submitted
}

#[unsafe(no_mangle)]
pub extern "C" fn sgl_host_queue_track(h: SglHandle) -> u32 {
    let Some(host) = (unsafe { box_borrow_mut::<SglGpuHost>(h) }) else {
        return 0;
    };
    let Some(queue) = host.queue() else { return 0 };
    let counter = Arc::clone(&host.in_flight);
    let prev = counter.fetch_add(1, Ordering::SeqCst);
    queue.on_submitted_work_done(move || {
        counter.fetch_sub(1, Ordering::SeqCst);
    });
    prev + 1
}

#[unsafe(no_mangle)]
pub extern "C" fn sgl_host_queue_in_flight(h: SglHandle) -> u32 {
    unsafe { box_borrow_mut::<SglGpuHost>(h) }
        .map_or(0, |host| host.in_flight.load(Ordering::SeqCst))
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn sgl_host_read_buffer(
    h: SglHandle,
    buffer: SglHandle,
    size: u64,
    dst: *mut u8,
    length: usize,
) -> i32 {
    if dst.is_null() || size == 0 || (length as u64) < size {
        return 0;
    }
    let Some(host) = (unsafe { box_borrow_mut::<SglGpuHost>(h) }) else {
        return 0;
    };
    let Some(dev) = host.device() else { return 0 };
    let Some(buf) = (unsafe { arc_borrow::<wgpu::Buffer>(buffer) }) else {
        return 0;
    };
    let slice = buf.slice(0..size);
    let ok = Arc::new(AtomicU8::new(0));
    let ok_cb = Arc::clone(&ok);
    let fail_cb = Arc::clone(&host.failed);
    slice.map_async(wgpu::MapMode::Read, move |res| match res {
        Ok(()) => ok_cb.store(1, Ordering::SeqCst),
        Err(e) => {
            fail_cb.store(true, Ordering::SeqCst);
            eprintln!("sgl.host readback map failed: {e}");
            ok_cb.store(2, Ordering::SeqCst);
        }
    });
    let _ = dev.device.poll(wgpu::PollType::wait_indefinitely());
    if ok.load(Ordering::SeqCst) != 1 {
        return 0;
    }
    {
        let Ok(view) = slice.get_mapped_range() else {
            buf.unmap();
            return 0;
        };
        let out = unsafe { std::slice::from_raw_parts_mut(dst, size as usize) };
        out.copy_from_slice(&view);
    }
    buf.unmap();
    if host.failed.load(Ordering::SeqCst) {
        0
    } else {
        1
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn sgl_host_now_ns() -> u64 {
    static START: std::sync::OnceLock<Instant> = std::sync::OnceLock::new();
    let origin = START.get_or_init(Instant::now);
    origin.elapsed().as_nanos() as u64
}

// --- 4-slot async GPU timestamp ring ---

#[unsafe(no_mangle)]
pub extern "C" fn sgl_host_timing_init(h: SglHandle, query_capacity: u32) -> i32 {
    let Some(host) = (unsafe { box_borrow_mut::<SglGpuHost>(h) }) else {
        return 0;
    };
    if !host.has_timestamps || query_capacity == 0 {
        return 0;
    }
    host.release_timings();
    let dev_h = host.device_handle;
    let Some(dev) = (unsafe { arc_borrow::<DeviceHandle>(dev_h) }) else {
        return 0;
    };
    let bytes = (query_capacity as u64) * 8;
    for slot in &mut host.timings {
        let query = dev.device.create_query_set(&wgpu::QuerySetDescriptor {
            label: Some("sgl.host.timing"),
            ty: wgpu::QueryType::Timestamp,
            count: query_capacity,
        });
        let resolve = dev.device.create_buffer(&wgpu::BufferDescriptor {
            label: Some("sgl.host.timing.resolve"),
            size: bytes,
            usage: wgpu::BufferUsages::QUERY_RESOLVE | wgpu::BufferUsages::COPY_SRC,
            mapped_at_creation: false,
        });
        let readback = dev.device.create_buffer(&wgpu::BufferDescriptor {
            label: Some("sgl.host.timing.readback"),
            size: bytes,
            usage: wgpu::BufferUsages::COPY_DST | wgpu::BufferUsages::MAP_READ,
            mapped_at_creation: false,
        });
        *slot = Some(TimingSlot {
            query: arc_into_handle(query),
            resolve,
            readback,
            capacity: query_capacity,
            count: 0,
            state: Arc::new(AtomicU8::new(TIMING_IDLE)),
        });
    }
    if host.failed.load(Ordering::SeqCst) {
        host.release_timings();
        return 0;
    }
    host.timing_capacity = query_capacity;
    1
}

#[unsafe(no_mangle)]
pub extern "C" fn sgl_host_timing_poll(h: SglHandle) -> i32 {
    let Some(host) = (unsafe { box_borrow_mut::<SglGpuHost>(h) }) else {
        return 0;
    };
    let Some(dev) = host.device() else { return 0 };
    let _ = dev.device.poll(wgpu::PollType::Poll);
    if host.failed.load(Ordering::SeqCst) {
        return 0;
    }
    let Some(queue) = host.queue() else { return 0 };
    for i in 0..host.timing_busy {
        let idx = (host.timing_first + i) % TIMING_SLOTS;
        let Some(t) = host.timings[idx].as_ref() else {
            continue;
        };
        let st = t.state.load(Ordering::SeqCst);
        if st == TIMING_FAILED {
            return 0;
        }
        if st != TIMING_RESOLVABLE {
            continue;
        }
        let Some(qs) = (unsafe { arc_borrow::<wgpu::QuerySet>(t.query) }) else {
            return 0;
        };
        let bytes = (t.count as u64) * 8;
        let mut enc = dev
            .device
            .create_command_encoder(&wgpu::CommandEncoderDescriptor::default());
        enc.resolve_query_set(qs, 0..t.count, &t.resolve, 0);
        enc.copy_buffer_to_buffer(&t.resolve, 0, &t.readback, 0, bytes);
        queue.submit(std::iter::once(enc.finish()));
        if host.failed.load(Ordering::SeqCst) {
            return 0;
        }
        t.state.store(TIMING_MAPPING, Ordering::SeqCst);
        let state_cb = Arc::clone(&t.state);
        let fail_cb = Arc::clone(&host.failed);
        t.readback
            .slice(0..bytes)
            .map_async(wgpu::MapMode::Read, move |res| match res {
                Ok(()) => state_cb.store(TIMING_READABLE, Ordering::SeqCst),
                Err(e) => {
                    fail_cb.store(true, Ordering::SeqCst);
                    eprintln!("sgl.host timestamp map failed: {e}");
                    state_cb.store(TIMING_FAILED, Ordering::SeqCst);
                }
            });
    }
    if host.failed.load(Ordering::SeqCst) {
        0
    } else {
        1
    }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn sgl_host_timing_acquire(h: SglHandle, out_slot: *mut u32) -> SglHandle {
    let Some(host) = (unsafe { box_borrow_mut::<SglGpuHost>(h) }) else {
        return 0;
    };
    if host.timing_capacity == 0 || host.timing_busy >= TIMING_SLOTS {
        return 0;
    }
    let idx = (host.timing_first + host.timing_busy) % TIMING_SLOTS;
    let Some(t) = host.timings[idx].as_ref() else {
        return 0;
    };
    if !out_slot.is_null() {
        unsafe { *out_slot = idx as u32 };
    }
    t.query
}

#[unsafe(no_mangle)]
pub extern "C" fn sgl_host_timing_mark_submitted(h: SglHandle, slot: u32, count: u32) {
    let Some(host) = (unsafe { box_borrow_mut::<SglGpuHost>(h) }) else {
        return;
    };
    let idx = slot as usize;
    if idx >= TIMING_SLOTS || count == 0 || count > host.timing_capacity {
        return;
    }
    let q_h = host.queue_handle;
    let Some(queue) = (unsafe { arc_borrow::<wgpu::Queue>(q_h) }) else {
        return;
    };
    let Some(t) = host.timings[idx].as_mut() else {
        return;
    };
    if count > t.capacity {
        return;
    }
    t.count = count;
    t.state.store(TIMING_RUNNING, Ordering::SeqCst);
    host.timing_busy += 1;
    let state_cb = Arc::clone(&t.state);
    queue.on_submitted_work_done(move || {
        state_cb.store(TIMING_RESOLVABLE, Ordering::SeqCst);
    });
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn sgl_host_timing_read(
    h: SglHandle,
    out_slot: *mut u32,
    out_ticks: *mut u64,
    max_ticks: usize,
) -> u32 {
    let Some(host) = (unsafe { box_borrow_mut::<SglGpuHost>(h) }) else {
        return 0;
    };
    if host.timing_busy == 0 {
        return 0;
    }
    let idx = host.timing_first;
    let Some(t) = host.timings[idx].as_mut() else {
        return 0;
    };
    if t.state.load(Ordering::SeqCst) != TIMING_READABLE {
        return 0;
    }
    let count = t.count;
    let bytes = (count as u64) * 8;
    let mut copied = 0u32;
    {
        if let Ok(view) = t.readback.slice(0..bytes).get_mapped_range() {
            if !out_ticks.is_null() && max_ticks >= count as usize {
                let dst = unsafe { std::slice::from_raw_parts_mut(out_ticks, count as usize) };
                for (i, chunk) in view.chunks_exact(8).enumerate().take(count as usize) {
                    dst[i] = u64::from_ne_bytes(chunk.try_into().unwrap());
                }
                copied = count;
            }
        }
    }
    t.readback.unmap();
    if !out_slot.is_null() {
        unsafe { *out_slot = idx as u32 };
    }
    t.state.store(TIMING_IDLE, Ordering::SeqCst);
    t.count = 0;
    host.timing_first = (host.timing_first + 1) % TIMING_SLOTS;
    host.timing_busy -= 1;
    copied
}

#[unsafe(no_mangle)]
pub extern "C" fn sgl_host_timing_busy(h: SglHandle) -> u32 {
    unsafe { box_borrow_mut::<SglGpuHost>(h) }.map_or(0, |host| host.timing_busy as u32)
}

// --- Surface lifecycle hooks called by window_macos.m ---

#[unsafe(no_mangle)]
pub extern "C" fn sgl_host_surface_configure(
    h: SglHandle,
    width: u32,
    height: u32,
    format_code: u32,
) -> i32 {
    let Some(host) = (unsafe { box_borrow_mut::<SglGpuHost>(h) }) else {
        return 0;
    };
    if width == 0 || height == 0 || width > host.max_texture_2d || height > host.max_texture_2d {
        return 0;
    }
    let Some(fmt) = texture_format(format_code) else {
        return 0;
    };
    let Some(dev) = host.device() else { return 0 };
    let Some(surface) = host.surface.as_ref() else {
        return 0;
    };
    let config = wgpu::SurfaceConfiguration {
        usage: wgpu::TextureUsages::RENDER_ATTACHMENT,
        format: fmt,
        width,
        height,
        present_mode: wgpu::PresentMode::Fifo,
        desired_maximum_frame_latency: 2,
        alpha_mode: wgpu::CompositeAlphaMode::Opaque,
        view_formats: vec![],
        color_space: wgpu::SurfaceColorSpace::Auto,
    };
    surface.configure(&dev.device, &config);
    host.surface_configured = !host.failed.load(Ordering::SeqCst);
    i32::from(host.surface_configured)
}

fn recreate_wgpu_surface(h: SglHandle, target: NativeSurface) -> i32 {
    let Some(host) = (unsafe { box_borrow_mut::<SglGpuHost>(h) }) else {
        return 0;
    };
    host.drop_active_frame();
    host.surface_configured = false;
    host.surface = make_wgpu_surface(&host.instance, target);
    i32::from(host.surface.is_some())
}

#[unsafe(no_mangle)]
pub extern "C" fn sgl_host_surface_recreate_metal(h: SglHandle, layer: *mut c_void) -> i32 {
    recreate_wgpu_surface(h, NativeSurface::Metal(layer))
}

#[unsafe(no_mangle)]
pub extern "C" fn sgl_host_surface_recreate_xlib(h: SglHandle, display: *mut c_void, window: u64) -> i32 {
    recreate_wgpu_surface(h, NativeSurface::Xlib(display, window))
}

#[unsafe(no_mangle)]
pub extern "C" fn sgl_host_surface_recreate_wayland(h: SglHandle, display: *mut c_void, surface: *mut c_void) -> i32 {
    recreate_wgpu_surface(h, NativeSurface::Wayland(display, surface))
}

#[unsafe(no_mangle)]
pub extern "C" fn sgl_host_surface_recreate_win32(h: SglHandle, hinstance: *mut c_void, hwnd: *mut c_void) -> i32 {
    recreate_wgpu_surface(h, NativeSurface::Win32(hinstance, hwnd))
}

/// Returns 1=ready, 0=skip(occluded/timeout), 2=outdated, 3=lost, -1=error.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn sgl_host_surface_begin_frame(
    h: SglHandle,
    out_encoder: *mut SglHandle,
    out_view: *mut SglHandle,
) -> i32 {
    let Some(host) = (unsafe { box_borrow_mut::<SglGpuHost>(h) }) else {
        return -1;
    };
    if host.active_frame.is_some()
        || host.failed.load(Ordering::SeqCst)
        || !host.surface_configured
    {
        return -1;
    }
    let Some(surface) = host.surface.as_ref() else {
        return -1;
    };
    let surface_texture = match surface.get_current_texture() {
        wgpu::CurrentSurfaceTexture::Success(tex)
        | wgpu::CurrentSurfaceTexture::Suboptimal(tex) => tex,
        wgpu::CurrentSurfaceTexture::Timeout | wgpu::CurrentSurfaceTexture::Occluded => return 0,
        wgpu::CurrentSurfaceTexture::Outdated => {
            host.surface_configured = false;
            return 2;
        }
        wgpu::CurrentSurfaceTexture::Lost => {
            host.surface_configured = false;
            return 3;
        }
        wgpu::CurrentSurfaceTexture::Validation => {
            host.failed.store(true, Ordering::SeqCst);
            return -1;
        }
    };
    let Some(dev) = host.device() else { return -1 };
    let view = surface_texture
        .texture
        .create_view(&wgpu::TextureViewDescriptor::default());
    let enc = EncoderHandle::new(&dev.device);
    if host.failed.load(Ordering::SeqCst) {
        return -1;
    }
    let view_handle = arc_into_handle(view);
    let encoder_handle = box_into_handle(enc);
    host.active_frame = Some(ActiveFrame {
        surface_texture,
        view_handle,
        encoder_handle,
    });
    if !out_encoder.is_null() {
        unsafe { *out_encoder = encoder_handle };
    }
    if !out_view.is_null() {
        unsafe { *out_view = view_handle };
    }
    1
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn sgl_host_surface_end_frame(
    h: SglHandle,
    submit: i32,
    out_submitted: *mut u32,
    out_presented: *mut u32,
    out_ok: *mut u32,
) {
    let mut submitted = false;
    let mut presented = false;
    let mut gpu_ok = false;
    if let Some(host) = unsafe { box_borrow_mut::<SglGpuHost>(h) } {
        if let Some(frame) = host.active_frame.take() {
            if frame.encoder_handle != 0 {
                if submit != 0 {
                    submitted = sgl_host_encoder_submit(h, frame.encoder_handle) != 0;
                } else {
                    sgl_host_encoder_drop(frame.encoder_handle);
                }
            }
            gpu_ok = !host.failed.load(Ordering::SeqCst);
            if frame.view_handle != 0 {
                unsafe { arc_release::<wgpu::TextureView>(frame.view_handle) };
            }
            if submitted && gpu_ok {
                if let Some(q) = host.queue() {
                    q.present(frame.surface_texture);
                    presented = true;
                }
            } else {
                drop(frame.surface_texture);
            }
        } else {
            gpu_ok = !host.failed.load(Ordering::SeqCst);
        }
    }
    let ok = gpu_ok && (submit == 0 || (submitted && presented));
    if !out_submitted.is_null() {
        unsafe { *out_submitted = u32::from(submitted) };
    }
    if !out_presented.is_null() {
        unsafe { *out_presented = u32::from(presented) };
    }
    if !out_ok.is_null() {
        unsafe { *out_ok = u32::from(ok) };
    }
}
