// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
// One normal layer (MATERIAL_NORMAL_LAYERS; content::material::NormalLayer):
// the material's normal map drawn `scale` times per unit of its UVs, moving
// `cycles` whole repeats of the map along U and V each animation period, its
// slopes taken at `strength` with the material's normal_scale. Rust mirror:
// shading::material::NormalLayerUniform.
struct NormalLayer {
 float2 cycles;
 float scale;
 float strength;
};
// A material's values as the GPU reads them: group 2's uniform
// (bind_material.wgsl) and the first words of its record in the scene's ray
// source (scene_rays.wgsl). Rust mirror: shading::material::MaterialUniform,
// packed from the typed SurfaceMaterial. Flags are MATERIAL_* bits, and
// its maps in effect MATERIAL_MAP_* bits in a word of their own.
struct Material {
 float4 base;
 float3 emission;
 float environment_scale;
 float metallic;
 float roughness;
 float coat;
 float coat_roughness;
 float normal_scale;
 float bump_scale;
 float anisotropy_strength;
 float anisotropy_rotation;
 float alpha_cutoff;
 uint visibility_group;
 uint flags;
 // glTF's occlusionTexture.strength, with MATERIAL_MAP_PACKED_OCCLUSION or
 // MATERIAL_MAP_OCCLUSION (material_occlusion).
 float occlusion_strength;
 // KHR_materials_ior's F0 times KHR_materials_specular's specular colour
 // factor, and its specular strength factor (material_specular,
 // material_dielectric_f0).
 float3 specular_f0;
 float specular;
 NormalLayer normal_layers[2];
 uint maps;
 // glTF's clearcoatNormalTexture.scale, with MATERIAL_MAP_COAT_NORMAL.
 float coat_normal_scale;
 // KHR_materials_iridescence's film: its strength (0 none), IOR and
 // thinnest and thickest thickness in nanometres.
 float iridescence;
 float iridescence_ior;
 float2 iridescence_thickness;
 // Where its first sixteen map bindings sample (map_uv.wgsl): a bit, by
 // MATERIAL_SLOT_*, for each on the second UV set, and from
 // MAP_UV_TRANSFORMED_SHIFT for each whose transform is not the identity;
 // the rest are in the word of the map bindings past them
 // (material_more_map_*).
 uint map_uv_bits;
 uint toon_shadow;
 // KHR_materials_volume's Beer-Lambert attenuation coefficient per metre on
 // each channel, -ln(attenuation colour) / attenuation distance, finite
 // (shading::material::attenuation_coefficient), and
 // KHR_materials_transmission's factor, with MATERIAL_TRANSMISSIVE
 // (transmission.wgsl).
 float3 attenuation;
 float transmission;
 // Its volume's thickness in the mesh's units, 0 for a thin wall; its IOR as
 // KHR_materials_ior writes it, 0 for an infinite one, which refraction
 // alone reads (F0 is specular_f0's); and KHR_materials_dispersion's 20 over
 // the Abbe number.
 float thickness;
 float ior;
 float dispersion;
 uint toon_rim;
 // KHR_materials_sheen's linear colour (0 none) and perceptual roughness.
 float3 sheen;
 float sheen_roughness;
 // KHR_materials_diffuse_transmission's colour, and the share of the light
 // the base diffuses that it passes to its other side (0 none).
 float3 diffuse_transmission_color;
 float diffuse_transmission;
 // The first sixteen map bindings' sampler states (sampler_state.wgsl), a
 // byte by MATERIAL_SLOT_*, four to a word (material_map_sampler); the rest
 // are in the word of the map bindings past them.
 uint4 map_samplers;
};
static const uint MATERIAL_UNLIT=1u;

// Its alpha mode: masked or blended; neither is opaque. A blended one may
// receive the frame's screen-space reflections (AlphaMode::Blend).
static const uint MATERIAL_ALPHA_MASK=32u;
static const uint MATERIAL_ALPHA_BLEND=64u;
static const uint MATERIAL_RECEIVES_SCREEN_SPACE_REFLECTIONS=128u;
// It draws its normal map as two scrolling layers (normal_layers).
static const uint MATERIAL_NORMAL_LAYERS=256u;
// Global illumination gathers the light it gives off itself, its emission
// and an unlit material's whole colour (SurfaceMaterial::emits_into_gi).

// A blended material whose alpha fades its diffuse and emitted light alone,
// its specular keeping full strength (AlphaMode::Blend's keeps_specular):
// Filament's transparent blending, where without it alpha fades all of its
// light, Filament's fade (geometry.wgsl, blended_color).
static const uint MATERIAL_KEEPS_SPECULAR=1024u;
// A transmissive material (SurfaceMaterial::transmission above 0), drawn
// with the blended surfaces whatever its alpha mode, which rays pass through.
static const uint MATERIAL_TRANSMISSIVE=2048u;
static const uint MATERIAL_SURFACE_REFRACTION=8192u;

// Its maps in effect (shading::bind::group2::MaterialMap::bit): those it
// was added with whose binding the device binds, a bump map only without a
// normal map, and an occlusion map either in the red channel of its
// metallic-roughness map (ORM packing, MATERIAL_MAP_PACKED_OCCLUSION) or
// in its own binding (MATERIAL_MAP_OCCLUSION). A map whose white texel is
// not its neutral (the normal, bump and clearcoat normal maps, the
// anisotropy direction) is read only with its bit, on the raster and ray
// paths alike; every other map's white texel leaves its factor alone, and
// the occlusion and specular maps are sampled only with their bits, so a
// material without them takes no sample for them.

static const uint MATERIAL_MAP_PACKED_OCCLUSION=4u;

static const uint MATERIAL_MAP_NORMAL=16u;
static const uint MATERIAL_MAP_BUMP=32u;
static const uint MATERIAL_MAP_ANISOTROPY=64u;

static const uint MATERIAL_MAP_COAT_NORMAL=512u;

static const uint MATERIAL_MAP_OCCLUSION=262144u;
static const uint MATERIAL_MAP_SPECULAR=524288u;
static const uint MATERIAL_MAP_SPECULAR_COLOR=1048576u;
// Each map binding's slot: its index in shading::bind::group2::MAP_BINDINGS,
// which names its byte of map_samplers, its bits of map_uv_bits and its bit
// of material_shader_sampled_maps (material_sampling.wgsl). The
// relief binding holds the normal map, else the bump map; the
// metallic-roughness binding its packed occlusion too.
static const uint MATERIAL_SLOT_BASE=0u;
static const uint MATERIAL_SLOT_METALLIC_ROUGHNESS=1u;
static const uint MATERIAL_SLOT_EMISSION=2u;
static const uint MATERIAL_SLOT_RELIEF=3u;
static const uint MATERIAL_SLOT_ANISOTROPY=4u;
static const uint MATERIAL_SLOT_CLEARCOAT=5u;
static const uint MATERIAL_SLOT_COAT_ROUGHNESS=6u;
static const uint MATERIAL_SLOT_COAT_NORMAL=7u;
static const uint MATERIAL_SLOT_IRIDESCENCE=8u;
static const uint MATERIAL_SLOT_IRIDESCENCE_THICKNESS=9u;
static const uint MATERIAL_SLOT_TRANSMISSION=10u;
static const uint MATERIAL_SLOT_THICKNESS=11u;
static const uint MATERIAL_SLOT_SHEEN_COLOR=12u;
static const uint MATERIAL_SLOT_SHEEN_ROUGHNESS=13u;
static const uint MATERIAL_SLOT_DIFFUSE_TRANSMISSION=14u;
static const uint MATERIAL_SLOT_DIFFUSE_TRANSMISSION_COLOR=15u;
static const uint MATERIAL_SLOT_OCCLUSION=16u;
static const uint MATERIAL_SLOT_SPECULAR=17u;
static const uint MATERIAL_SLOT_SPECULAR_COLOR=18u;
// How many map bindings there are.
static const uint MATERIAL_SLOTS=19u;
// Map binding `slot`'s sampler state in a record's map_samplers, one of its
// first sixteen.
uint material_map_sampler(uint4 samplers,uint slot) {
 return (samplers[slot/4u]>>(8u*(slot%4u)))&255u;
}
// The word of the map bindings past the record's sixteen, from
// MATERIAL_FIRST_MORE_SLOT (an occlusion map of its own and the specular
// maps): for each a bit for the second UV set, one from
// MATERIAL_MORE_MAPS_TRANSFORMED_SHIFT for a transform and its sampler
// state's byte from MATERIAL_MORE_MAPS_SAMPLER_SHIFT. Rust owner:
// shading::material::more_maps. Group 2's material_bindings.more_maps and
// the ray record's SCENE_MATERIAL_MORE_MAPS hold it. Only those maps'
// samples read it.
static const uint MATERIAL_FIRST_MORE_SLOT=16u;
static const uint MATERIAL_MORE_MAPS_TRANSFORMED_SHIFT=3u;
static const uint MATERIAL_MORE_MAPS_SAMPLER_SHIFT=8u;
bool material_more_map_on_uv1(uint word,uint slot) {
 return ((word>>(slot-MATERIAL_FIRST_MORE_SLOT))&1u)!=0u;
}
bool material_more_map_transformed(uint word,uint slot) {
 return ((word>>(slot-MATERIAL_FIRST_MORE_SLOT+MATERIAL_MORE_MAPS_TRANSFORMED_SHIFT))&1u)!=0u;
}
uint material_more_map_sampler(uint word,uint slot) {
 return (word>>(MATERIAL_MORE_MAPS_SAMPLER_SHIFT+8u*(slot-MATERIAL_FIRST_MORE_SLOT)))&255u;
}
// The share of ambient light that reaches a texel of material `m` whose
// occlusion map reads `texel`: with MATERIAL_MAP_PACKED_OCCLUSION or
// MATERIAL_MAP_OCCLUSION its red channel at occlusion_strength, as glTF 2.0
// (3.9.3) defines it, 1 + strength * (texel - 1); else all of it. The
// caller passes the metallic-roughness map's texel where the occlusion is
// packed there, as it does where the material has no occlusion map of its
// own, and the occlusion map's own texel where it has one, so packed and
// absent occlusion take one test and no sample.
float material_occlusion(Material m,float4 texel) {
 if ((m.maps&(MATERIAL_MAP_PACKED_OCCLUSION|MATERIAL_MAP_OCCLUSION))==0u) {
  return 1.;
 }
 return lerp(1.,texel.r,m.occlusion_strength);
}
// Material `m`'s transmission and its volume's thickness at texels
// `transmission` and `thickness` of its transmission and thickness maps:
// KHR_materials_transmission's factor times the first's red channel, and
// KHR_materials_volume's times the second's green, as three.js r185 reads
// them (src/nodes/accessors/MaterialNode.js, TRANSMISSION and THICKNESS;
// commit 2431a09f, MIT, ../../LICENSE-three.txt). White, which an
// absent map reads, is each one's neutral.
float material_transmission(Material m,float4 transmission) {
 return m.transmission*transmission.r;
}
float material_thickness(Material m,float4 thickness) {
 return m.thickness*thickness.g;
}
// Material `m`'s specular strength at a texel whose specular map reads
// `texel` (white without one): its factor times the alpha channel, as
// KHR_materials_specular defines specularTexture and three.js r187 reads it
// (MaterialNode.SPECULAR_INTENSITY). The dielectric's F90, and the scale of
// its F0 (material_dielectric_f0).
float material_specular(Material m,float4 texel) {
 return m.specular*texel.a;
}
// Material `m`'s dielectric reflectance at normal incidence at a texel
// whose specular colour map reads `color` (white without one; its RGB
// decoded from sRGB) and whose specular strength is `specular`
// (material_specular): the IOR's F0 times the colour factor and the map's
// RGB, at most 1, times the strength, as KHR_materials_specular defines it
// (min(f0_ior * specularColor, 1) * specular) and three.js r187 takes it
// (MeshPhysicalNodeMaterial.setupSpecular). Metallic mixes it toward the
// base, so a metal takes none of it (surface_f0).
float3 material_dielectric_f0(Material m,float4 color,float specular) {
 return min(m.specular_f0*color.rgb,float3(1.))*specular;
}
// The reflectance at normal incidence of a dielectric of index of
// refraction `ior` seen from air, ((ior − 1) / (ior + 1))², 1 for the
// record's 0, an infinite one: shading::material::ior_f0's twin.
float material_ior_f0(float ior) {
 if (ior==0.) {
  return 1.;
 }
 let r=1.-2./(ior+1.);
 return r*r;
}
// Material `m`'s dielectric reflectance at normal incidence
// (material_dielectric_f0) at a texel whose specular colour map reads
// `color`, at the IOR `ior` and specular strength `specular` its shader
// gives a fragment (shader_contract.wgsl's MaterialSurface): the record's at
// its own IOR, else its specular colour's tint of its IOR's F0 at `ior`,
// untinted where its IOR reflects nothing, times the map's RGB.
float3 material_surface_f0(Material m,float4 color,float ior,float specular) {
 if (ior==m.ior) {
  return material_dielectric_f0(m,color,specular);
 }
 let recorded=material_ior_f0(m.ior);
 let tint=select(recorded>0., m.specular_f0/max(recorded,1e-6), float3(1.));
 return min(tint*color.rgb*material_ior_f0(ior),float3(1.))*specular;
}
// The unscaled, unnormalised signed tangent-space normal decoded from a
// normal map's `texel` ([0, 1] -> [-1, 1]). Kept unnormalised so Toksvig
// variance (pbr_toksvig_variance) can measure mipmap length shortening
// before normal_scale is applied.
float3 material_raw_normal(float4 texel) {
 return texel.xyz*2.-float3(1.);
}
// The tangent-space normal of material `m`'s normal map texel `texel`: its X
// and Y scaled by normal_scale, as glTF's normalTexture.scale scales them.
float3 material_mapped_normal(Material m,float4 texel) {
 let mapped=material_raw_normal(texel);
 return float3(mapped.xy*m.normal_scale,mapped.z);
}
// Material `m`'s clearcoat at a texel whose clearcoat map reads `texel`
// (white without one): its factor times the red channel, as
// KHR_materials_clearcoat defines clearcoatTexture and the Khronos glTF
// Sample Renderer 0686eb2 reads it (source/Renderer/shaders/
// material_info.glsl 379–382).
float material_coat(Material m,float4 texel) {
 return m.coat*texel.r;
}
// Material `m`'s clearcoat perceptual roughness at a texel whose clearcoat
// roughness map reads `texel`: its factor times the green channel
// (clearcoatRoughnessTexture; material_info.glsl 384–387, and three.js
// 2431a09's lights_physical_fragment, which reads .y).
float material_coat_roughness(Material m,float4 texel) {
 return m.coat_roughness*texel.g;
}
// The tangent-space normal of material `m`'s clearcoat normal map texel
// `texel`: its X and Y scaled by coat_normal_scale, normalised, as the
// Khronos sample renderer builds it (material_info.glsl 200–202) before its
// TBN, the base normal map's tangent frame about the geometry normal.
float3 material_coat_normal(Material m,float4 texel) {
 let mapped=material_raw_normal(texel);
 return normalize(float3(mapped.xy*m.coat_normal_scale,mapped.z));
}
// Material `m`'s film strength at a texel whose iridescence map reads
// `texel`: its factor times the red channel (iridescenceTexture;
// material_info.glsl 323–325).
float material_iridescence(Material m,float4 texel) {
 return m.iridescence*texel.r;
}
// Material `m`'s film thickness in nanometres at a texel whose iridescence
// thickness map reads `texel`: the green channel mixed from the thinnest to
// the thickest, the thickest without a map, whose white texel reads 1
// (iridescenceThicknessTexture; material_info.glsl 321, 327–330).
float material_iridescence_thickness(Material m,float4 texel) {
 return lerp(m.iridescence_thickness.x,m.iridescence_thickness.y,texel.g);
}
// Material `m`'s sheen colour at a texel whose sheen colour map reads
// `texel` (white without one): its factor times the map's RGB, as
// KHR_materials_sheen defines sheenColorTexture and the Khronos glTF Sample
// Renderer 0686eb2 reads it (material_info.glsl 248–251).
float3 material_sheen(Material m,float4 texel) {
 return m.sheen*texel.rgb;
}
// Material `m`'s sheen perceptual roughness at a texel whose sheen roughness
// map reads `texel`: its factor times the alpha channel
// (sheenRoughnessTexture; material_info.glsl 253–256).
float material_sheen_roughness(Material m,float4 texel) {
 return m.sheen_roughness*texel.a;
}
// Material `m`'s diffuse transmission at a texel whose diffuse transmission
// map reads `texel`: its factor times the alpha channel, as
// KHR_materials_diffuse_transmission defines diffuseTransmissionTexture and
// the Sample Renderer reads it (material_info.glsl 358–360).
float material_diffuse_transmission(Material m,float4 texel) {
 return m.diffuse_transmission*texel.a;
}
// Material `m`'s diffuse transmission colour at a texel whose diffuse
// transmission colour map reads `texel`: its factor times the map's RGB
// (diffuseTransmissionColorTexture; material_info.glsl 362–364).
float3 material_diffuse_transmission_color(Material m,float4 texel) {
 return m.diffuse_transmission_color*texel.rgb;
}
// Where normal layer `layer` samples its material's normal map at material
// UV `uv` at the frame's animation phase `phase` (Frame.animation_phase):
// the map at the layer's scale, moved back by the whole repeats it travels
// each period times the phase, so its pattern moves along its velocity.
// Wicked Engine 4323a33 offsets its water's two normal map samples by the
// material's texture animation (shaders/objectHF.hlsli, SHADERTYPE_WATER),
// and Bevy 9d12036's water example each octave's UV by its velocity times
// the time (assets/shaders/water_material.wesl); MIT, see ../../LICENSE-wicked.txt
// and ../../LICENSE-bevy.txt.
float2 material_normal_layer_uv(NormalLayer layer,float2 uv,float phase) {
 return uv*layer.scale-frac(layer.cycles*phase);
}
// The tangent-space normal of material `m`'s two normal layers, from their
// map texels `first` and `second`: the height fields they draw added, so
// their slopes add, each scaled by its layer's strength and normal_scale.
// Barré-Brisebois and Hill's partial derivative blend ("Blending in Detail",
// 2012), unnormalised: Wicked Engine's water adds its two samples' X and Y
// over a unit Z, which agrees for shallow slopes.
float3 material_layered_normal(Material m,float4 first,float4 second) {
 let a=material_raw_normal(first);
 let b=material_raw_normal(second);
 let a_slope=a.xy*m.normal_scale*m.normal_layers[0].strength;
 let b_slope=b.xy*m.normal_scale*m.normal_layers[1].strength;
 return float3(a_slope*b.z+b_slope*a.z,a.z*b.z);
}
// Whether material `m` cuts out a texel of base alpha `alpha`: a masked
// material below its cutoff. Bevy 9d12036's alpha_discard
// (crates/bevy_pbr/src/render/pbr_functions.wesl), MIT OR Apache-2.0
// (../../LICENSE-bevy.txt); its shadow casters and prepass cut out the same
// texels (prepass_alpha_discard in pbr_prepass_functions.wesl).
bool material_cut_out(Material m,float alpha) {
 return (m.flags&MATERIAL_ALPHA_MASK)!=0u && alpha<m.alpha_cutoff;
}
// Whether a mesh whose material's flags are `flags` is drawn blended, its
// alpha its coverage, on an instance whose material override fades it or
// not (`faded`, object_override_blends): a blended material's on every
// instance, and an opaque one's on a faded instance. A masked material
// stays masked there, its cut-out taking the override's alpha. Rays pass
// through what this names. Which pass draws a mesh is
// scene::instances::Instance::draws_blended's, which sends a transmissive
// material's to the blended pass too, whatever its alpha mode.
bool material_blends(uint flags,bool faded) {
 return (flags&MATERIAL_ALPHA_BLEND)!=0u || (faded && (flags&MATERIAL_ALPHA_MASK)==0u);
}

static const uint MATERIAL_DOUBLE_SIDED=2u;
// Global illumination gathers the light it gives off itself, its emission
// and an unlit material's whole colour (SurfaceMaterial::emits_into_gi).
static const uint MATERIAL_EMITS_INTO_GI=512u;
static const uint MATERIAL_TOON=4096u;
