// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
// Sprites (content/sprite.rs): a batch's records and look, and where a
// sprite's corners stand in a view. The one owner of billboard facing:
// sprite batches (stages/transparent/sprites.wgsl) and the mist
// (stages/transparent/mist.wgsl) both take their corners from it. Rust
// layout: shading::sprite.
//
// Facing in the view's image plane, the pivot, the rotation about it and
// the size kept at one metre of view depth are three.js r187's sprite vertex
// stage (src/renderers/shaders/ShaderLib/sprite.glsl.js, revision 7e89746,
// MIT, see stages/post/smaa/LICENSE-three.txt), taken from the view's axes in
// the world instead of its model-view matrix. The axis-locked facing is
// Godot b130438's BILLBOARD_FIXED_Y (scene/resources/material.cpp 1263-1271,
// MIT, see LICENSE-godot.txt) about any axis: its right the cross product of
// the axis and the view's backward axis, so every card of a batch is
// parallel.

// One sprite (shading::sprite::SpriteRecord).
struct SpriteRecord {
 float3 position;
 float rotation;
 float2 size;
 float2 pivot;
 // Its image region's top left (xy) and bottom right (zw) in UV.
 float4 region;
 float4 tint;
};
// A batch's look (shading::sprite::SpriteBatchUniform).
struct SpriteBatch {
 // Its facing's world axis; zero for SpriteFacing::Camera.
 float3 axis;
 // SPRITE_FIXED_SIZE.
 uint flags;
 // A masked batch's alpha cutoff; 0 for a blended one.
 float cutoff;
 float soft_distance;
 float stretch_seconds;
};
struct SpriteVelocity {
 float3 velocity;
};
static const uint SPRITE_FIXED_SIZE=1u;
// A sprite's two axes in the world for a view whose world-to-view matrix is
// `view_matrix`: right and up.
struct SpriteAxes {
 float3 right;
 float3 up;
};
// The view's own right, up and backward axes are its matrix's rows, which
// map to the view's +x and +y whatever its handedness: a view that mirrors
// (a negative determinant) shows a sprite unmirrored, as three.js does, and
// an axis-locked card's right is turned to match.
SpriteAxes sprite_axes(float4x4 view_matrix,float3 axis) {
 let right=float3(view_matrix[0].x,view_matrix[1].x,view_matrix[2].x);
 let up=float3(view_matrix[0].y,view_matrix[1].y,view_matrix[2].y);
 if (dot(axis,axis)==0.) {
  return SpriteAxes(right,up);
 }
 let back=float3(view_matrix[0].z,view_matrix[1].z,view_matrix[2].z);
 let a=normalize(axis);
 let handed=sign(dot(cross(right,up),back));
 var turned=cross(a,back)*handed;
 // Looking along the axis, the card is edge-on: its right is the view's,
 // which is then across the axis.
 if (dot(turned,turned)<1e-12) {
  turned=right-a*dot(a,right);
 }
 return SpriteAxes(normalize(turned),a);
}
// Corner `corner` (each in -0.5..0.5, y up) of `sprite` of `batch` in the
// world, as the view whose world-to-view matrix is `view_matrix` and
// projection is `projection` faces it: offset from the pivot, scaled to its
// size (times its view depth, or 0 behind the eye, under a perspective
// projection with SPRITE_FIXED_SIZE), turned by its rotation
// anticlockwise, and laid along the view's sprite axes.
float3 sprite_corner(SpriteRecord sprite,float3 axis,uint flags,float stretch_seconds,float4x4 view_matrix,float4x4 projection,float2 corner,float3 velocity) {
 var scale=sprite.size;
 var axes=sprite_axes(view_matrix,axis);
 let v=float2(dot(velocity,axes.right),dot(velocity,axes.up));
 // Reject residuals from projecting an end-on velocity in f32.
 if (dot(v,v)>1e-12*dot(velocity,velocity)) {
  let up=v/length(v);
  axes=SpriteAxes(axes.right*up.y-axes.up*up.x,axes.right*up.x+axes.up*up.y);
  scale.y+=length(v)*stretch_seconds;
 }
 if ((flags&SPRITE_FIXED_SIZE)!=0u && projection[2][3]!=0.) {
  // None behind the eye: a negative depth would turn an axis-locked card
  // over, bringing a far corner back in front of the near plane.
  scale*=max(-(mul(float4(sprite.position,1.), view_matrix)).z,0.);
 }
 let aligned=(corner-(sprite.pivot-float2(.5)))*scale;
 let turned=rotate_corner(aligned,sprite.rotation);
 return sprite.position+axes.right*turned.x+axes.up*turned.y;
}
// The quad's six corners, two triangles, y up.
float2 sprite_quad_corner(uint vertex) {
 float2 corners[6] = {float2(-.5,-.5),float2(.5,-.5),float2(.5,.5),float2(-.5,-.5),float2(.5,.5),float2(-.5,.5)};
 return corners[vertex];
}
// Image coordinates run down from the top left.
float2 corner_uv(float2 corner) {
 return float2(corner.x+.5,.5-corner.y);
}
float2 rotate_corner(float2 pointValue,float angle) {
 let c=cos(angle);
 let s=sin(angle);
 return float2(c*pointValue.x-s*pointValue.y,s*pointValue.x+c*pointValue.y);
}
float2 sprite_uv(SpriteRecord sprite,float2 corner) {
 return lerp(sprite.region.xy,sprite.region.zw,corner_uv(corner));
}
