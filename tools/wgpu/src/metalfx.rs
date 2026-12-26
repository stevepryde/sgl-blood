// SPDX-License-Identifier: MIT OR Apache-2.0
//! Optional macOS Apple Silicon MetalFX temporal upscaler (`MTLFXTemporalScaler`)
//! bridged directly into `wgpu::CommandEncoder` via `wgpu::hal::api::Metal`.

use crate::handles::SglHandle;

#[cfg(target_os = "macos")]
mod imp {
    use crate::handles::{
        DeviceHandle, EncoderHandle, SglHandle, arc_borrow, arc_into_handle, box_borrow_mut,
        texture_format,
    };
    use objc2::rc::Retained;
    use objc2::runtime::ProtocolObject;
    use objc2_metal::MTLPixelFormat;
    use objc2_metal_fx::{
        MTLFXTemporalScaler, MTLFXTemporalScalerBase, MTLFXTemporalScalerDescriptor,
    };

    pub struct MetalFxScaler {
        device: wgpu::Device,
        scaler: Retained<ProtocolObject<dyn MTLFXTemporalScaler>>,
    }

    // MetalFX scaler is only encoded from the host render thread on a single command buffer.
    unsafe impl Send for MetalFxScaler {}
    unsafe impl Sync for MetalFxScaler {}

    fn to_mtl_pixel_format(fmt: wgpu::TextureFormat) -> Option<MTLPixelFormat> {
        use wgpu::TextureFormat as F;
        Some(match fmt {
            F::Rgba8Unorm => MTLPixelFormat::RGBA8Unorm,
            F::Rgba8UnormSrgb => MTLPixelFormat::RGBA8Unorm_sRGB,
            F::Bgra8Unorm => MTLPixelFormat::BGRA8Unorm,
            F::Bgra8UnormSrgb => MTLPixelFormat::BGRA8Unorm_sRGB,
            F::Rgba16Float => MTLPixelFormat::RGBA16Float,
            F::Rg11b10Ufloat => MTLPixelFormat::RG11B10Float,
            F::Rgb10a2Unorm => MTLPixelFormat::RGB10A2Unorm,
            F::Depth32Float => MTLPixelFormat::Depth32Float,
            F::Depth32FloatStencil8 => MTLPixelFormat::Depth32Float_Stencil8,
            F::Rg16Float => MTLPixelFormat::RG16Float,
            F::Rg32Float => MTLPixelFormat::RG32Float,
            F::R32Float => MTLPixelFormat::R32Float,
            F::R16Float => MTLPixelFormat::R16Float,
            _ => return None,
        })
    }

    pub fn is_supported(device: &wgpu::Device) -> bool {
        unsafe {
            device.as_hal::<wgpu::hal::api::Metal>().is_some_and(|hal| {
                MTLFXTemporalScalerDescriptor::supportsDevice(hal.raw_device().as_ref())
            })
        }
    }

    #[allow(clippy::too_many_arguments)]
    pub fn create(
        device: SglHandle,
        in_w: u32,
        in_h: u32,
        out_w: u32,
        out_h: u32,
        color_fmt: u32,
        depth_fmt: u32,
        motion_fmt: u32,
        out_fmt: u32,
    ) -> SglHandle {
        if in_w == 0 || in_h == 0 || out_w == 0 || out_h == 0 {
            return 0;
        }
        let Some(dev) = (unsafe { arc_borrow::<DeviceHandle>(device) }) else {
            return 0;
        };
        if !dev.metalfx_supported {
            return 0;
        }
        let Some(c_fmt) = texture_format(color_fmt).and_then(to_mtl_pixel_format) else {
            return 0;
        };
        let Some(d_fmt) = texture_format(depth_fmt).and_then(to_mtl_pixel_format) else {
            return 0;
        };
        let Some(m_fmt) = texture_format(motion_fmt).and_then(to_mtl_pixel_format) else {
            return 0;
        };
        let Some(o_fmt) = texture_format(out_fmt).and_then(to_mtl_pixel_format) else {
            return 0;
        };
        let scaler = unsafe {
            dev.device
                .as_hal::<wgpu::hal::api::Metal>()
                .and_then(|hal| {
                    let desc = MTLFXTemporalScalerDescriptor::new();
                    desc.setInputWidth(in_w as usize);
                    desc.setInputHeight(in_h as usize);
                    desc.setOutputWidth(out_w as usize);
                    desc.setOutputHeight(out_h as usize);
                    desc.setColorTextureFormat(c_fmt);
                    desc.setDepthTextureFormat(d_fmt);
                    desc.setMotionTextureFormat(m_fmt);
                    desc.setOutputTextureFormat(o_fmt);
                    desc.setAutoExposureEnabled(false);
                    desc.setInputContentPropertiesEnabled(false);
                    desc.newTemporalScalerWithDevice(hal.raw_device().as_ref())
                })
        };
        match scaler {
            Some(s) => arc_into_handle(MetalFxScaler {
                device: dev.device.clone(),
                scaler: s,
            }),
            None => 0,
        }
    }

    #[allow(clippy::too_many_arguments)]
    pub fn encode(
        encoder: SglHandle,
        scaler_h: SglHandle,
        color_tex: SglHandle,
        depth_tex: SglHandle,
        motion_tex: SglHandle,
        out_tex: SglHandle,
        jitter_x: f32,
        jitter_y: f32,
        motion_scale_x: f32,
        motion_scale_y: f32,
        reset: u32,
    ) -> u32 {
        let Some(enc) = (unsafe { box_borrow_mut::<EncoderHandle>(encoder) }) else {
            return 0;
        };
        let Some(mfx) = (unsafe { arc_borrow::<MetalFxScaler>(scaler_h) }) else {
            return 0;
        };
        let Some(c_tex) = (unsafe { arc_borrow::<wgpu::Texture>(color_tex) }) else {
            return 0;
        };
        let Some(d_tex) = (unsafe { arc_borrow::<wgpu::Texture>(depth_tex) }) else {
            return 0;
        };
        let Some(m_tex) = (unsafe { arc_borrow::<wgpu::Texture>(motion_tex) }) else {
            return 0;
        };
        let Some(o_tex) = (unsafe { arc_borrow::<wgpu::Texture>(out_tex) }) else {
            return 0;
        };
        unsafe {
            let Some(c_hal) = c_tex.as_hal::<wgpu::hal::api::Metal>() else {
                return 0;
            };
            let Some(d_hal) = d_tex.as_hal::<wgpu::hal::api::Metal>() else {
                return 0;
            };
            let Some(m_hal) = m_tex.as_hal::<wgpu::hal::api::Metal>() else {
                return 0;
            };
            let Some(o_hal) = o_tex.as_hal::<wgpu::hal::api::Metal>() else {
                return 0;
            };
            mfx.scaler.setColorTexture(Some(c_hal.raw_handle()));
            mfx.scaler.setDepthTexture(Some(d_hal.raw_handle()));
            mfx.scaler.setMotionTexture(Some(m_hal.raw_handle()));
            mfx.scaler.setOutputTexture(Some(o_hal.raw_handle()));
            mfx.scaler.setJitterOffsetX(jitter_x);
            mfx.scaler.setJitterOffsetY(jitter_y);
            mfx.scaler.setMotionVectorScaleX(motion_scale_x);
            mfx.scaler.setMotionVectorScaleY(motion_scale_y);
            mfx.scaler.setDepthReversed(true);
            mfx.scaler.setReset(reset != 0);

            let mut raw = mfx.device.create_command_encoder(&Default::default());
            let ok = raw.as_hal_mut::<wgpu::hal::api::Metal, _, _>(|hal_enc| {
                let Some(hal_enc) = hal_enc else {
                    return false;
                };
                let Some(cmd_buf) = hal_enc.raw_command_buffer() else {
                    return false;
                };
                mfx.scaler.encodeToCommandBuffer(cmd_buf);
                true
            });
            if !ok {
                return 0;
            }
            let next = mfx.device.create_command_encoder(&Default::default());
            let before = std::mem::replace(&mut enc.current, next);
            enc.prior.push(before.finish());
            enc.prior.push(raw.finish());
            1
        }
    }

    pub unsafe fn release(handle: SglHandle) {
        unsafe { crate::handles::arc_release::<MetalFxScaler>(handle) };
    }
}

#[cfg(not(target_os = "macos"))]
mod imp {
    use crate::handles::SglHandle;

    pub fn is_supported(_device: &wgpu::Device) -> bool {
        false
    }
    #[allow(clippy::too_many_arguments)]
    pub fn create(
        _: SglHandle,
        _: u32,
        _: u32,
        _: u32,
        _: u32,
        _: u32,
        _: u32,
        _: u32,
        _: u32,
    ) -> SglHandle {
        0
    }
    #[allow(clippy::too_many_arguments)]
    pub fn encode(
        _: SglHandle,
        _: SglHandle,
        _: SglHandle,
        _: SglHandle,
        _: SglHandle,
        _: SglHandle,
        _: f32,
        _: f32,
        _: f32,
        _: f32,
        _: u32,
    ) -> u32 {
        0
    }
    pub unsafe fn release(_handle: SglHandle) {}
}

pub use imp::{is_supported, release};

#[unsafe(no_mangle)]
pub extern "C" fn sgl_metalfx_create(
    device: SglHandle,
    in_w: u32,
    in_h: u32,
    out_w: u32,
    out_h: u32,
    color_fmt: u32,
    depth_fmt: u32,
    motion_fmt: u32,
    out_fmt: u32,
) -> SglHandle {
    imp::create(
        device, in_w, in_h, out_w, out_h, color_fmt, depth_fmt, motion_fmt, out_fmt,
    )
}

#[unsafe(no_mangle)]
pub extern "C" fn sgl_metalfx_encode(
    encoder: SglHandle,
    scaler: SglHandle,
    color_tex: SglHandle,
    depth_tex: SglHandle,
    motion_tex: SglHandle,
    out_tex: SglHandle,
    jitter_x: f32,
    jitter_y: f32,
    motion_scale_x: f32,
    motion_scale_y: f32,
    reset: u32,
) -> u32 {
    imp::encode(
        encoder,
        scaler,
        color_tex,
        depth_tex,
        motion_tex,
        out_tex,
        jitter_x,
        jitter_y,
        motion_scale_x,
        motion_scale_y,
        reset,
    )
}
