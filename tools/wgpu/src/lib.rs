// SPDX-License-Identifier: MIT OR Apache-2.0
//! Native `wgpu 30.0.1` backend for `sgl.gpu.Driver` and `sgl.host.Native`.
//! Also links `sgl-wgsl` (`sgl_validate`, `sgl_r3d_validate`) into one archive.
//! See `tools/wgpu/README.md` for architecture and the `wgpu-native` switch-back note.

// Ensure sgl_validate and sgl_r3d_validate are linked into libsgl_wgpu.a.
pub use sgl_wgsl::{sgl_r3d_validate, sgl_validate};

pub mod driver;
pub mod handles;
pub mod host;
pub mod metalfx;
