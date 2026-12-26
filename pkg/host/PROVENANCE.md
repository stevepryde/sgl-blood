# Provenance

`pkg/host/include/webgpu/webgpu.h` and `pkg/host/include/webgpu/wgpu.h` are
vendored verbatim from the matching `wgpu-native` v29.0.1.1 release
(`gfx-rs/wgpu-native`, dual-licensed MIT OR Apache-2.0; `webgpu.h` is
BSD-3-Clause, Copyright 2019-2023 WebGPU-Native developers) so that `sgl.host`
compiles inside Blood's isolated external package cache with zero `#include`
paths outside the package root.
