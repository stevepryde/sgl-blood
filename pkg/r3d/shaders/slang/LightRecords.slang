// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
// The scene-light records every view shades from (group 0's `lights`, at
// each light's identity index) and each light's shadow in the local-light
// shadow atlas (group 0's `local_shadows`). Rust mirrors: shading/lights.rs;
// the layout test compares the two.
// Whether the pipeline evaluates spot light cones and spot shadow maps: off
// while the scene holds no spot lights (`LitConstants::spot_lights`), letting
// the backend strip `local_shadow_spot_soft` from fragment shaders.
[[vk::constant_id(10)]] const bool spot_lights_enabled = true;
// One point, spot or rectangle light. A point or spot light's shading reads
// its first four rows and, for its shadow, its sixth; a rectangle's the
// first six. A spot's cookie (light_cookie.wgsl) reads its last two, which
// are zero for a light without one.
struct Light {
 float3 position;
 // Filament's falloff: one over the squared range.
 float inverse_square_range;
 // Linear RGB times intensity per steradian; a rectangle's luminance.
 float3 color;
 // Godot's light_specular: the scale of the light's specular lobes.
 float specular;
 // A spot light's unit direction or a rectangle's unit normal; zero for a
 // point light.
 float3 direction;
 float range;
 // Filament's spot scale and offset; 0 and 1 leave a point light and a
 // rectangle whole.
 float spot_scale;
 float spot_offset;
 // LIGHT_PUNCTUAL or LIGHT_RECT.
 uint shape;
 // Godot's volumetric_fog_energy: the scale of its light in the fog.
 float fog_energy;
 // A rectangle's half width along its width's axis (Bevy's RectLight right
 // times half its width), and half its height along Bevy's up, the width's
 // axis crossed with its normal.
 float3 half_width;
 float half_height;
 // Godot's shadow_opacity: how dark its shadow is, 0 to 1
 // (shadow_sampling.wgsl's shadow_opacity_visibility).
 float shadow_opacity;
 // LIGHT_* bits.
 uint flags;
 // A point or spot light's radius in metres (LightShape's radius): its
 // highlights spread over its sphere (pbr_sized_light), and a ray toward the
 // light ends at a point of it; zero for a rectangle, whose rays end on its
 // face.
 float radius;
 // A spot's cookie's place in the decal atlas, in atlas UV: offset in xy,
 // size in zw; all zero for a light without one.
 float4 cookie_rect;
 // A cookied spot's unit right axis: its direction crossed with the
 // cookie's up (LightCookie::up).
 float3 cookie_right;
 // A cookied spot's outer cone's cotangent, which fits its projector square
 // to the cone.
 float cookie_cotangent;
};
// A rectangle's half height along its height's axis: its width's axis
// crossed with its normal (Bevy's RectLight up).
float3 light_rect_half_height(Light rect) {
 return normalize(cross(rect.half_width,rect.direction))*rect.half_height;
}
// A scene light's shadow in the local-light shadow atlas, at its identity's
// index in group 0's `local_shadows`: its faces' places in the atlas and
// how a point projects into them. A cube has six faces around its light
// (View::local_shadow_face), a spot one (View::spot_shadow).
struct LocalShadow {
 // A spot face's reversed-Z projection, from the world, out to the range.
 float4x4 clip_from_world;
 // Each face's top-left corner in atlas UV: face 2i in xy, 2i+1 in zw.
 float4 corners[3];
 // A face's size in atlas UV.
 float size;
 // The near plane of the faces' projections, in metres.
 float near;
 // World metres per atlas texel at a metre along a face's axis.
 float texel_scale;
 // LOCAL_SHADOW_NONE, LOCAL_SHADOW_CUBE, LOCAL_SHADOW_SPOT or LOCAL_SHADOW_UNAVAILABLE.
 uint kind;
 // 1 while its static layers hold its static casters; 0 for a light that
 // moved this frame, whose faces hold every caster.
 uint layers;
 // The faces drawn, bit i for face i (View::local_shadow_face's order for
 // a cube). A face not drawn keeps whatever its slot last held, and is
 // read as holding no caster.
 uint faces;
 uint padding[2];
};
// Light.shape: a point or spot light, and a rectangle.
static const uint LIGHT_PUNCTUAL=0u;
static const uint LIGHT_RECT=1u;
// Light.flags: the light casts a shadow (Light::casts_shadow). The camera's
// surfaces, captures and ray hits take a light's shadow from its shadow
// record. Voxel lighting uses the same flag for structural visibility.
static const uint LIGHT_CASTS_SHADOW=1u;

// LocalShadow.kind: a light without a shadow, one with six cube faces, and
// a spot with one face.
static const uint LOCAL_SHADOW_NONE=0u;
static const uint LOCAL_SHADOW_CUBE=1u;

// A requested shadow map outside the view or beyond atlas capacity.
static const uint LOCAL_SHADOW_UNAVAILABLE=3u;

// Light.flags: voxel GI gathers direct illumination from this light (Light::emits_into_gi).
static const uint LIGHT_EMITS_INTO_GI=2u;
