// SPDX-License-Identifier: MIT OR Apache-2.0
// Shared by the renderer and the isolated check of game-authored callbacks.

// Scene constants come from shader.blood. Emit references to those globals
// without allocating a GPU binding or baking a scene into the offline build.
#ifdef SGL_NATIVE_SPIRV
#define SCENE(type, name) type get_##name() { return __sgl_scene::name; }
#else
#define STRINGIFY(x) #x
#define SCENE(type, name) \
    __target_intrinsic(metal, STRINGIFY((name))) \
    __target_intrinsic(wgsl, STRINGIFY((name))) type get_##name();
#endif
SCENE(uint, GRID_WIDTH)
SCENE(uint, SHADOW_SIZE)
SCENE(uint, MAX_LIGHTS)
SCENE(uint, MAX_EMITTERS)
SCENE(uint, LIGHT_COUNT)
SCENE(uint, EMITTER_COUNT)
SCENE(bool, HAS_WATER)
SCENE(bool, HAS_SPOT)
SCENE(bool, OUTPUT_SRGB)
SCENE(float2, water_origin)
SCENE(float3, sun)
SCENE(float3, solar)
SCENE(float3, sx)
SCENE(float3, sy)
SCENE(float3, spot)
SCENE(float3, axis)
SCENE(float3, side)
SCENE(float3, vertical)
SCENE(float3, spot_color)
SCENE(float, spot_power)
SCENE(float, spot_range)

struct Frame
{
    float4 eye;
    float4 right;
    float4 up;
    float4 fwd;
    float4 viewport;
    // Pass number, reflection height, second mirror. The scene clock is in eye.w.
    float4 mode;
    float4 shadow[4];
    float4 probe;
};

struct Emitter
{
    float4 pos;
    float4 color;
};

struct SurfaceContext
{
    float3 position;
    float3 geometry_normal;
    float3 view;
    float4 color;
    float2 uv;
    float4 instance;
    float time;
    float view_depth;
    float world_pixel_size;
    float3 position_dx;
    float3 position_dy;
};

struct MaterialSurface
{
    float4 base_color;
    float3 normal;
    float3 emission;
    float roughness;
    float occlusion;
    float specular;
    float ior;
    float clearcoat;
    float coat_roughness;
};

struct Vertex
{
    float3 p : TEXCOORD0;
    float3 n : TEXCOORD1;
    float2 uv : TEXCOORD2;
    float4 tangent : TEXCOORD3;
    float4 color : TEXCOORD4;
    float4 x : TEXCOORD5;
    float4 y : TEXCOORD6;
    float4 z : TEXCOORD7;
    float4 w : TEXCOORD8;
    float4 tint : TEXCOORD9;
};

struct Particle
{
    float4 clip : SV_Position;
    float2 uv : TEXCOORD0;
    float4 color : TEXCOORD1;
    nointerpolation uint kind : TEXCOORD2;
};

struct EffectContext
{
    float3 eye;
    float3 ray;
    float distance;
    float time;
    float2 pixel;
};

[[vk::binding(0, 0)]] ConstantBuffer<Frame> cam;
[[vk::binding(1, 0)]] SamplerState linear_sampler;
[[vk::binding(9, 0)]] Texture2D<float4> coast;
[[vk::binding(0, 1)]] ConstantBuffer<float4> mat;
