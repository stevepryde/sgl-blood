// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
// Group 1 of scene geometry: every instance's object record, at its index in
// the scene's object buffer. The scene's ray buffers (scene_rays.wgsl) are
// bindings 1 and 2 of the same group. Rust layout: shading::bind::scene.
[[vk::binding(0, 1)]] StructuredBuffer<Object> objects;

#ifdef SGL_RASTER
Object raster_object(uint index) {return objects[index];}
uint2 raster_identity(uint2 id) {return id;}
float3 raster_placed(uint index,float3 p,bool previous) {return p;}
#endif
