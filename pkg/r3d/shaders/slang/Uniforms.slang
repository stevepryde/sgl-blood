// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
// View and frame data (group 0 bindings 0 and 1) and the per-instance object
// record (group 1 binding 0). Rust mirrors: shading/uniforms.rs; the layout test
// compares the two. Colours are linear RGB, lengths metres and angles radians
// about +Y.
// One rendered view: the camera, a probe-capture face or a shadow face.
// Group adjacent vec3/scalar pairs into 16-byte lanes. Metal float3
// occupies all 16 bytes whereas WGSL packs the scalar at byte 12.
struct View {
 float4x4 view;
 // Unjittered.
 float4x4 projection;
 // What raster uses: the jittered projection times the view.
 float4x4 view_projection;
 float4x4 inverse_view_projection;
 // Unjittered, for motion.
 float4x4 stable_view_projection;
 float4x4 previous_view_projection;
 float4 eye_mip_bias;
 // Half the NDC jitter: raster offsets clip xy by 2 jitter w.
 float2 jitter;
 float2 viewport;
 uint flags;
 float2 output_size;
};
static const uint VIEW_PROBE_CAPTURE=1u;
// A light at infinity (FrameInput::directional_lights).
struct DirectionalLight {
 // From a receiver toward the light; any nonzero length.
 float4 direction_flags;
 float4 color_illuminance;
 // Godot's volumetric_fog_energy: the scale of its light in the fog.
 float fog_energy;
 // Godot's shadow_opacity: how dark its shadow is, 0 to 1
 // (shadow_sampling.wgsl's shadow_opacity_visibility).
 float shadow_opacity;
 // The tangent of half its angular diameter (DirectionalLight's
 // angular_diameter): the radius of its disc at unit distance, which sizes
 // its highlights (pbr_sized_light) and its rays.
 float disc_radius;
};
struct ShadowCascade {
 // Reversed-Z orthographic view-projection.
 float4x4 clip_from_world;
 // World metres per shadow-map texel.
 float texel_size;
 // The camera's view depth where the cascade ends; a probe capture's cascade
 // ends this far from its centre along each axis.
 float far_bound;
 // Distance added by outward rounding of the orthographic near plane.
 float search_padding;
};
// The most shadow cascades a frame holds (shading::uniforms::MAX_SHADOW_CASCADES).
static const uint FRAME_SHADOW_CASCADES=4u;
// The directional lights a frame holds (FrameInput::directional_lights).
static const uint FRAME_DIRECTIONAL_LIGHTS=2u;
// What every view of one frame shares.
struct Frame {
 DirectionalLight directional_lights[FRAME_DIRECTIONAL_LIGHTS];
 // The shadowed light's cascades, nearest first: the first
 // shadow_cascade_count are in use.
 ShadowCascade shadow_cascades[FRAME_SHADOW_CASCADES];
 // Three.js's HemisphereLight: irradiance facing up and facing down.
 float4 hemisphere_sky_intensity;
 float4 hemisphere_ground_yaw;
 float4 backdrop_color_intensity;
 float4 mist_thin_opacity;
 float4 mist_dense_yaw;
 // Each mist billboard's width and height, and how far its noise moves
 // across it each second (Mist::drift).
 float2 mist_size;
 float2 mist_drift;
 float backdrop_brightness;
 float reflection_yaw;
 float reflection_intensity;
 float elapsed_seconds;
 uint visibility_mask;
 uint flags;
 uint shadow_cascade_count;
 // Frames since history restarted: the temporal shadow filter's noise
 // turns with it.
 uint frame_count;
 // The frame's time within the period over which material animation
 // repeats, as a fraction of it (shading::material::animation_phase): a
 // normal layer moves its whole repeats per period times it (material.wgsl).
 float animation_phase;
 // Multiplies shadow filter blur radius and PCSS penumbra width (FrameInput::shadow_softness).
 float shadow_softness;
 float4 grid_origin_step;
 float4 grid_cell_size_padding;
 VoxelGiUniform dynamic_gi;
 float4 diffuse_sky[6];
 uint gi_padding;
 // With FRAME_AMBIENT_FLOOR, residual share (0..=1) retained at and beyond
 // ambient_floor_far.
 float ambient_floor_far_scale;
 // The last submitted frame's elapsed_seconds and animation_phase, which a
 // material's vertex function evaluates the motion it writes at
 // (material_shader.wgsl); this frame's after history restarts.
 float previous_elapsed_seconds;
 float previous_animation_phase;
 // The last submitted frame's backdrop yaw, which the sky's motion turns
 // from (backdrop.wgsl); backdrop_yaw after history restarts or where either
 // frame's backdrop is a colour.
 float previous_backdrop_yaw;
 // With FRAME_BACKDROP_SKY, the procedural sky's backdrop (backdrop.wgsl):
 // the camera's distance from the planet's centre, and each directional
 // light's disc, its radiance through the air (rgb, black for a light that
 // is off) and its angular radius (a).
 float sky_camera_radius;
 // With FRAME_AMBIENT_FLOOR, viewer-distance-attenuated ambient fill for
 // sky-occluded interiors (FrameInput::ambient_floor): sky and ground
 // irradiance / PI (pre-multiplied by intensity / PI) and near/far metres.
 float4 ambient_floor_sky_near;
 float4 ambient_floor_ground_far;
 float4 sky_discs[FRAME_DIRECTIONAL_LIGHTS];
 // The view's first active directional light (primary_sun.wgsl).
 PrimarySun primary_sun;
 // With FRAME_FOG, the frame's one fog volume's slices (fog.wgsl), last.
 FogLayout fog;
};
static const uint FRAME_BACKDROP_COLOR=8u;
static const uint FRAME_BACKDROP_SKY=256u;

static const uint FRAME_FOG=1u;

// The camera's shadows take one hardware 2x2 tap (the Low shadow quality).
static const uint FRAME_HARDWARE_SHADOW_FILTER=32u;

// The camera's shadows take the frame-independent soft (PCSS) filter
// (Settings::soft_shadows).
static const uint FRAME_SOFT_SHADOW_FILTER=512u;

// The view's frame applies an HDR effect, so geometry and masked sprites
// encode their surface mask payload into MOTION.a.
static const uint FRAME_HDR_EFFECT_MASK=4096u;

// One instance's record, at its index in the scene's object buffer. That
// index plus one is the source identity the G-buffer stores.
struct Object {
 float4x4 model;
 float4x4 previous_model;
 uint flags;
 // A deforming instance's vertices in the scene source (deformation.wgsl):
 // its positions this frame and in the last submitted frame, and its
 // normals and tangents. Zero for an instance that does not deform.
 uint deformed_positions;
 uint previous_positions;
 uint deformed_normals;
 // Its material override (object_override.wgsl), read only where
 // OBJECT_HAS_OVERRIDE is set: the factor of its meshes' base colour and
 // alpha, and the light added to what they emit.
 float4 override_tint;
 float3 override_emission;
 // Per-instance 8-bit surface mask (Scene::set_instance_effect_mask) in the
 // low 8 bits; high 24 bits zero.
 uint effect_mask;
};
// Object.flags: a static instance (a moving one has the bit clear); the
// main camera draws it (InstanceState::visible); the other views show it
// (InstanceState::capture_visible); it deforms; it has a material override
// (Scene::set_instance_material_override), whose fields its record holds;
// that override fades it, so its opaque meshes draw blended; its pose
// mirrors (its determinant is negative, as the CPU finds it where it
// chooses the instance's pipeline variant's cull).
static const uint OBJECT_STATIC=1u;
static const uint OBJECT_VISIBLE=2u;
static const uint OBJECT_CAPTURE_VISIBLE=4u;
static const uint OBJECT_DEFORMING=8u;

static const uint DIRECTIONAL_LIGHT_SHADOW=1u;

// The viewer-distance-attenuated ambient floor for sky-occluded interiors is
// active (FrameInput::ambient_floor).
static const uint FRAME_AMBIENT_FLOOR=2048u;

// The frame supplies a non-black specular environment map with positive
// reflection intensity, so receivers need directional sky visibility.
static const uint FRAME_SKY_ENVIRONMENT=8192u;

static const uint OBJECT_HAS_OVERRIDE=16u;
static const uint OBJECT_OVERRIDE_BLENDED=32u;
static const uint OBJECT_MIRRORED=64u;
static const uint OBJECT_NO_GI_EMISSION=128u;
static const uint OBJECT_GI_STRUCTURAL=512u;
