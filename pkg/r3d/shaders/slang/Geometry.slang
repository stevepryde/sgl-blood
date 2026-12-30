// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
// Scene geometry's camera and probe-capture passes, all over pulled vertices
// (source_vs; opaque depth_vs lives in depth_prepass.wgsl): the masked depth
// prepass (depth_masked_fs), the G-buffer (stable_fs and its fallbacks),
// lit color (fs), lit color with its ambient light, motion and
// exact primitive identity (source_fs), the G-buffer and source_fs's outputs
// at once at the prepass's depth (fused_opaque_fs), blended receivers as the
// surface (receiver_fs),
// blended surfaces' colour (blended_fs), the temporal transparency and
// composition mask over moving opaque surfaces (temporal_composition_fs) and
// the volume layers' depth (volume_entry_fs, volume_exit_fs,
// volume_second_exit_fs). A
// masked material's pipelines discard the texels it cuts out in each opaque
// pass (material_alpha_discard), after the fragment's last derivative.
// The motion a fragment of the camera's passes writes (gbuffer.wgsl) from
// its unjittered clip positions this frame and the last submitted one,
// which the fragment carries as x, y and w, all that motion reads. While
// FRAME_HDR_EFFECT_MASK is set, alpha also carries the instance's 8-bit
// effect_mask without altering the > 0 depth-motion validity sign.
float4 fragment_velocity(Fragment i) {
 var payload=0u;
 if ((frame.flags&FRAME_HDR_EFFECT_MASK)!=0u) {
  payload=raster_object(fragment_object(i)).effect_mask&0xffu;
 }
 return gbuffer_encode_velocity(float4(i.current_clip.xy,0.,i.current_clip.z),float4(i.previous_clip.xy,0.,i.previous_clip.z),payload);
}
struct StableMaterial {
 float4 normal;
 float4 material;
 float4 f0;
 float4 anisotropy;
};
StableMaterial stable_material_lobe(Surface s,SurfaceBaseLobe lobe) {
 // Preserve both lobes: the base follows normal/bump maps, the coat its
 // clearcoat normal map where the record has a coat, else the geometry
 // normal, also where the Surface takes the base normal for want of a coat:
 // the ray-traced shadow trace reaches by this normal, and its texel
 // carries onto neighbours whose own mapped normals may face a light this
 // pixel's does not (traced_visible). The base's F0 and F90 are those its
 // environment lights at the camera's view, beneath its sheen
 // (surface_environment_lobe).
 StableMaterial o = {};
 o.normal=gbuffer_encode_normals(s.normal,select(clearcoat_enabled && material.coat>0., s.coat_normal, s.geometry_normal));
 // Match inline cone directions. Attachment conversion may truncate
 // toward zero, tilting axial normals at octahedral seams.
 if (frame.dynamic_gi.count!=0u) { o.normal=quantizeToF16(o.normal); }
 o.f0=gbuffer_encode_f0(lobe.f0,!s.unlit,s.occlusion);
 o.material=gbuffer_encode_material(select(clearcoat_enabled, s.coat_roughness, 0.),s.roughness,select(clearcoat_enabled, s.coat, 0.),lobe.f90);
 o.anisotropy=gbuffer_encode_anisotropy(select(anisotropy_enabled, s.anisotropy, float4(0.)),select(anisotropy_enabled, s.environment_scale, 1.));
 return o;
}
StableMaterial stable_material_reflecting(Surface s,SurfaceReflectance reflectance) {
 return stable_material_lobe(s,surface_environment_lobe(reflectance.f0,reflectance.f90,reflectance.sheen_scaling));
}
StableMaterial stable_material(Surface s) {
 return stable_material_lobe(s,surface_environment_lobe(surface_f0(s),surface_f90(s),surface_sheen_scaling(s)));
}
struct StableOutput {
 float4 normal : SV_Target0;
 float4 material : SV_Target1;
 float4 motion : SV_Target2;
 float4 f0 : SV_Target3;
 float4 anisotropy : SV_Target4;
};
StableOutput stable_surface(Fragment i,Surface s) {
 let m=stable_material(s);
 return StableOutput(m.normal,m.material,fragment_velocity(i),m.f0,m.anisotropy);
}
// Unlit G-buffer early-out, shared by two-pass and fused entry points (AR-3):
// writes the shaded side's world geometry normal (for SSR hit validation on
// unlit emitters), neutral material and anisotropy, unlit f0 (0) and motion,
// skipping normal/bump maps, roughness filtering, decals and raster_surface.
void unlit_alpha_discard(Fragment i,bool front) {
 if (alpha_mask) {
  float alpha = {};
  if (MATERIAL_HAS_SHADER) {
   alpha=raster_material(i,front).base_color.a;
  } else {
   alpha=material_base_color(i.uv,i.uv1,i.color).a*object_override_tint(fragment_object(i)).a;
  }
  material_alpha_discard(alpha);
 }
}
StableOutput stable_unlit(Fragment i,bool front) {
 let n=surface_geometry_normal(i,front);
 return StableOutput(
  gbuffer_encode_normals(n,n),
  gbuffer_encode_material(0.,1.,0.,0.),
  fragment_velocity(i),
  float4(0.),
  gbuffer_encode_anisotropy(float4(0.),1.),
 );
}
struct UnlitShaded {
 Shaded shaded;
 float alpha;
};
UnlitShaded raster_unlit_shaded(Fragment i,bool front) {
 float4 base = {};
 float3 emission = {};
 if (MATERIAL_HAS_SHADER || MATERIAL_WET) {
  let m=raster_material(i,front);
  base=m.base_color;
  emission=m.emission;
 } else {
  let object=fragment_object(i);
  base=material_base_color(i.uv,i.uv1,i.color)*object_override_tint(object);
  emission=material.emission*material_map_sample(emission_map,MATERIAL_SLOT_EMISSION,surface_map_uv(i,MATERIAL_SLOT_EMISSION),view.eye_mip_bias.w).rgb+object_override_emission(object);
 }
 material_alpha_discard(base.a);
 return UnlitShaded(shade_unlit(unlit_surface(base,raster_emission(i,emission))),base.a);
}
// The G-buffer records no emission and shades no lights; only decals
// read the cluster list here.
Surface stable_raster_surface(Fragment i,bool front) {
 var clusters=ClusterRange(0u,0u,0u);
 if (decals_enabled) {
  clusters=cluster_range(i.world,i.clip.xy);
 }
 return raster_surface(i,front,raster_material(i,front),clusters);
}
[shader("fragment")]
StableOutput stable_fs(Fragment i,bool raster_front : SV_IsFrontFace) {
 let front=object_front_face(i,raster_front);
 if ((material.flags&MATERIAL_UNLIT)!=0u) {
  unlit_alpha_discard(i,front);
  return stable_unlit(i,front);
 }
 let s=stable_raster_surface(i,front);
 material_alpha_discard(s.base.a);
 return stable_surface(i,s);
}
// A lit raster fragment: its shading and the surface's alpha.
struct ShadedFragment {
 Shaded shaded;
 float alpha;
};
// A camera view's lit colour and ambient target texel for `shaded`: its
// ambient light, and that light's split and sky visibility in lit colour's
// alpha, which source completion and composition read (shading/gbuffer.wgsl).
float4 camera_color(Shaded shaded) {
 let split=gbuffer_encode_ambient_split(shaded.ambient,shaded.multi,shaded.albedo,shaded.sky_visibility);
 if (shaded.deferred) {
  return float4(shaded.color,gbuffer_encode_deferred_split(split));
 }
 return float4(shaded.color,split);
}
float4 camera_ambient(Shaded shaded) {
 return gbuffer_encode_ambient(shaded.ambient,shaded.multi);
}
[[vk::constant_id(104)]] const bool raster_toon_enabled = false;
Shaded raster_shade(Surface s,ShadeContext context,SurfaceReflectance reflectance) {
 if (raster_toon_enabled) {
  return shade_visible(s,context,reflectance,decode_toon(material.toon_shadow,material.toon_rim));
 }
 return shade_lit_reflecting(s,context,reflectance);
}
ShadedFragment shade_surface(Fragment i,bool raster_front,bool camera_only) {
 let front=object_front_face(i,raster_front);
 // Skip lighting and decals for unlit draws. Only plain dry surfaces
 // can read base colour and emission without evaluating the full material.
 if ((material.flags&MATERIAL_UNLIT)!=0u) {
  let unlit=raster_unlit_shaded(i,front);
  return ShadedFragment(unlit.shaded,unlit.alpha);
 }
 ShadeContext context = {};
 if (camera_only) {
  context=camera_raster_context(i);
 } else {
  context=raster_context(i);
 }
 let s=raster_surface(i,front,raster_material(i,front),context.clusters);
 material_alpha_discard(s.base.a);
 return ShadedFragment(raster_shade(s,context,surface_view_reflectance(s)),s.base.a);
}
// Probe captures, which keep their ambient light, occluded by their
// material's occlusion, in color.
[shader("fragment")]
float4 fs(Fragment i,bool front : SV_IsFrontFace) : SV_Target0 {
 let s=shade_surface(i,front,false);
 return float4(s.shaded.color,s.alpha);
}

// Devices with the original 32-byte material budget write orientation and
// the environment scale, a material value, in a second depth-equal material
// pass, retaining the complete anisotropic response.
struct LegacyStableOutput {
 float4 normal : SV_Target0;
 float4 material : SV_Target1;
 float4 motion : SV_Target2;
 float4 f0 : SV_Target3;
};
[shader("fragment")]
LegacyStableOutput stable_legacy_fs(Fragment i,bool raster_front : SV_IsFrontFace) {
 let front=object_front_face(i,raster_front);
 if ((material.flags&MATERIAL_UNLIT)!=0u) {
  unlit_alpha_discard(i,front);
  let u=stable_unlit(i,front);
  return LegacyStableOutput(u.normal,u.material,u.motion,u.f0);
 }
 let surface=stable_raster_surface(i,front);
 material_alpha_discard(surface.base.a);
 let s=stable_surface(i,surface);
 return LegacyStableOutput(s.normal,s.material,s.motion,s.f0);
}
[shader("fragment")]
float4 anisotropy_fs(Fragment i,bool raster_front : SV_IsFrontFace) : SV_Target0 {
 let front=object_front_face(i,raster_front);
 if ((material.flags&MATERIAL_UNLIT)!=0u) {
  unlit_alpha_discard(i,front);
  return gbuffer_encode_anisotropy(float4(0.),1.);
 }
 let s=stable_raster_surface(i,front);
 material_alpha_discard(s.base.a);
 return gbuffer_encode_anisotropy(s.anisotropy,s.environment_scale);
}

// Nonindexed pulled vertices, with source identity carrying the primitive.
// Every camera opaque pass (G-buffer, lighting, fused) draws them, so the
// split and fused forms rasterize one primitive stream: an indexed draw of
// the same triangles changes screen-space derivatives (filtered roughness,
// normal maps, texture LOD) in 2x2 quads spanning two primitives. Godot and
// Wicked likewise share one vertex path between depth prepass and colour pass.
// Each instance of a draw reads its own object record (DrawInstance); a
// GPU-built draw's instance is a section, whose vertices past its triangles
// are dummies.
[shader("vertex")]
Fragment source_vs(uint draw_vertex : SV_VertexID,DrawInstance drawn) {
 if (drawn_dummy(drawn,draw_vertex)) {
  Fragment dummy = {};
  dummy.clip=SCENE_DUMMY_CLIP;
  return dummy;
 }
 let v=scene_source_vertex(drawn.object,drawn.mesh,drawn_index(drawn,draw_vertex));
 let rest=MaterialVertex(v.position,v.normal,v.tangent,v.uv,v.color,v.shader_data,float4(0.));
 var o=vertex(drawn.object,rest,v.uv1,v.previous_position);
 o.source_id=v.source_id;
 return o;
}
// A masked material's prepass fragment, through source_vs: its cut-out
// texels discarded, so its depth is its coverage's.
[shader("fragment")]
void depth_masked_fs(Fragment i,bool raster_front : SV_IsFrontFace) {
 material_alpha_discard(raster_material(i,object_front_face(i,raster_front)).base_color.a);
}
struct SourceOutput {
 float4 color : SV_Target0;
 float4 ambient : SV_Target1;
 float4 motion : SV_Target2;
 uint2 source_id : SV_Target3;
};
[shader("fragment")]
SourceOutput source_fs(Fragment i,bool front : SV_IsFrontFace) {
 let s=shade_surface(i,front,true);
 return SourceOutput(camera_color(s.shaded),camera_ambient(s.shaded),float4(0.),raster_identity(i.source_id));
}

// One pass writes both the stable inputs and their primary source, at the
// depth prepass's depth: each pixel's surface once. A masked material's
// fragment still discards its cut-out texels, so one coplanar with the
// surface the prepass kept leaves it.
struct FusedOpaqueOutput {
 float4 normal : SV_Target0;
 float4 material : SV_Target1;
 float4 motion : SV_Target2;
 float4 f0 : SV_Target3;
 float4 color : SV_Target4;
 float4 ambient : SV_Target5;
 uint2 source_id : SV_Target6;
 float4 anisotropy : SV_Target7;
};
[shader("fragment")]
FusedOpaqueOutput fused_opaque_fs(Fragment i,bool raster_front : SV_IsFrontFace) {
 let front=object_front_face(i,raster_front);
 if ((material.flags&MATERIAL_UNLIT)!=0u) {
  let unlit=raster_unlit_shaded(i,front);
  let stable=stable_unlit(i,front);
  return FusedOpaqueOutput(stable.normal,stable.material,stable.motion,stable.f0,camera_color(unlit.shaded),float4(0.),raster_identity(i.source_id),stable.anisotropy);
 }
 let context=camera_raster_context(i);
 let s=raster_surface(i,front,raster_material(i,front),context.clusters);
 material_alpha_discard(s.base.a);
 let reflectance=surface_view_reflectance(s);
 let m=stable_material_reflecting(s,reflectance);
 let shaded=raster_shade(s,context,reflectance);
 return FusedOpaqueOutput(m.normal,m.material,fragment_velocity(i),m.f0,camera_color(shaded),camera_ambient(shaded),raster_identity(i.source_id),m.anisotropy);
}

// The receiver pass (stages/transparent): a blended receiver of screen-space
// reflections as the surface at its pixels, drawn through source_vs as
// blended_fs draws it, over the surface depth it tests strictly nearer and
// writes: its traced lobe into the receiver layer and its unjittered motion
// into the G-buffer's, as HDRP's transparent depth prepass and motion
// vectors draw a material that receives SSR.
struct ReceiverOutput {
 float4 receiver : SV_Target0;
 float4 motion : SV_Target1;
};
[[vk::constant_id(105)]] const bool water_receiver = false;
[shader("fragment")]
ReceiverOutput receiver_fs(Fragment i,bool raster_front : SV_IsFrontFace) {
 let front=object_front_face(i,raster_front);
 let recorded=stable_material(stable_raster_surface(i,front));
 let lobe=gbuffer_traced_lobe(recorded.normal,recorded.material,recorded.f0);
 var receiver=gbuffer_encode_receiver(lobe);
 if (water_receiver) {
  receiver.a=select(front, 1., -1.);
 }
 return ReceiverOutput(receiver,fragment_velocity(i));
}

// The volume layers (stages/transparent/volumes.rs): the blended materials
// whose shader reads its volume path, drawn through source_vs as
// blended_fs draws them, over a depth cleared to the far value, which each
// pass tests strictly nearer and writes, with no colour. Each
// keeps one side, the one the surface function's `front` reports: the
// entry layer the material's front, the exit layer its back, and the
// second exit layer its back behind the exit layer's at the fragment's
// pixel, which it reads (volume_exit_layer); the same triangles rasterised
// through the same position make that comparison exact, so the
// exit layer's own faces are peeled. A single-sided material's other side
// is culled before it is rasterised (view::pipelines::PipelineKey::cull);
// a double-sided one's, whose batches hold both windings, is discarded
// here. Coverage plays no part: a volume's boundary is its geometry.
[shader("fragment")]
void volume_entry_fs(Fragment i,bool raster_front : SV_IsFrontFace) {
 if (!object_front_face(i,raster_front)) {
  discard;
 }
}
[shader("fragment")]
void volume_exit_fs(Fragment i,bool raster_front : SV_IsFrontFace) {
 if (object_front_face(i,raster_front)) {
  discard;
 }
}
[shader("fragment")]
void volume_second_exit_fs(Fragment i,bool raster_front : SV_IsFrontFace) {
 if (object_front_face(i,raster_front) || i.clip.z>=volume_exit_layer(int2(i.clip.xy))) {
  discard;
 }
}

// What the frame's screen-space method returned for a blended fragment's
// traced lobe (bind_blended.wgsl): the method's result where the fragment is
// a receiver that is the surface at its pixel, its depth equal to the
// surface depth there, as the receiver pass drew it through the same vertex
// entry (its position @invariant), primitive and depth state; for every
// other fragment, a receiver behind it included, none.
// A transmitting reflector can take its picture in the incident draw
// too. Only the composite draw also has a screen-space trace.
[[vk::constant_id(106)]] const bool planar_receiver = false;
TracedReflection blended_traced_reflection(Fragment i) {
 let receives=(material.flags&MATERIAL_RECEIVES_SCREEN_SPACE_REFLECTIONS)!=0u;
 if (!receives || (!planar_receiver && blended_trace.cutoff<=0.)) {
  return untraced_reflection();
 }
 let pixel=int2(i.clip.xy);
 if (blended_surface_depth[pixel]!=i.clip.z) {
  return untraced_reflection();
 }
 let result=blended_reflections[pixel];
 if (planar_receiver) {
  // The picture pass already faded the screen-space share. Take
  // the combined incident light once across the full material range.
  return TracedReflection(receiver_bounce(pixel),result,2.,1.);
 }
 return TracedReflection(float4(-1.),result,blended_trace.cutoff,blended_trace.fade);
}
// Blended surfaces, which the transparent stage draws back to front over the
// beauty: lit as opaque surfaces are, with the probe and sky specular that
// source completion gives opaque ones (probe_environment), a receiver that
// is the surface composing the screen-space method's result into its traced
// lobe in its place, then fogged from the frame's fog volume where they lie,
// as Bevy 9d12036's forward transparent pass shades and fogs each fragment
// (crates/bevy_pbr/src/render/pbr.wesl) and Godot b130438's samples its
// volumetric fog (scene_forward_clustered.glsl), and blended with their
// alpha, premultiplied, as Filament ef1a133 blends both its transparent
// modes (docs_src/src_markdeep/Filament.md.html, Transparency; Apache-2.0,
// ../../LICENSE-filament.txt): with MATERIAL_KEEPS_SPECULAR, Filament's
// transparent mode, its base colour and emission premultiplied before
// shading, so alpha fades its diffuse and emitted light alone, as gltfio
// premultiplies a blended material's base (libs/gltfio/src/
// JitShaderProvider.cpp 177–181) and Filament its emission
// (shaders/src/surface_shading_lit.fs 349–358); else Filament's fade, all
// of its light premultiplied after shading (surface_shading_lit.fs 340–346).
//
// A transmissive material (MATERIAL_TRANSMISSIVE), whatever its alpha mode,
// gives the share of its diffuse light its transmission takes to the light
// transmitted through it from the frame behind it (transmission.wgsl), as
// three.js r185 mixes its total diffuse toward its backdrop
// (src/nodes/lighting/LightsNode.js 399-405, commit 2431a09f, MIT,
// ../../LICENSE-three.txt), under the coat as that diffuse light
// is. Its coverage is its alpha where it is blended (material_blends: a
// blended material, or an opaque one on an instance its material override
// fades), else whole, a masked one's cut-out texels discarded. Where the transparent stage's copy holds
// the frame, the transmitted light joins after the surface's fog, the copy
// already fogged to its depth as the blend's destination is, and the
// fragment covers its pixel by its coverage; where none does (the Basic
// binding tier, or the draw into the reflection input), the blend passes
// the light behind it unrefracted: the fragment covers its pixel by its own
// share, its coverage less the share its transmission passes. Its fog
// scatters light over the share of its pixel that takes none from behind:
// that own share where the blend passes the rest, and where the copy gives
// it, each channel's own, its coverage less what its transmission passes
// of that channel, since the copy's light holds the fog in front of the
// fragment by exactly that much (D-116).
struct BlendedColor {
 // Premultiplied colour and the share of the pixel it covers.
 float4 color;
 // The share of the pixel's light it gives itself, where the frame behind
 // it is lit alike: its own share and, where it keeps its specular, the
 // reflection its alpha does not fade (the reactive mask).
 float own;
 // Its coverage (the transparency and composition mask).
 float coverage;
};
float3 surface_rest_normal(Fragment i,bool front,float3 v) {
 let raw=fragment_rest_normal(i);
 let len2=dot(raw,raw);
 let n=select(len2>1e-30,raw*rsqrt(max(len2,1e-30))*select(front,1.,-1.),v);
 let nv=dot(n,v);
 return select(nv<1e-4,normalize(n+v*(1e-4-nv)),n);
}
BlendedColor blended_color(Fragment i,bool raster_front,uint samples) {
 let front=object_front_face(i,raster_front);
 var clusters=ClusterRange(0u,0u,0u);
 if (local_lights_enabled || decals_enabled) {
  clusters=cluster_range(i.world,i.clip.xy);
 }
 let context=ShadeContext(i.clip.xy,SHADOW_RECEIVER_CAMERA,true,true,clusters,blended_traced_reflection(i),raster_position_dx(i.world),raster_position_dy(i.world));
 let m=raster_material(i,front);
 var s=raster_surface(i,front,m,context.clusters);
 // Material derivatives need the whole quad. Past this point an
 // uncovered helper would only see another primitive's depth and
 // force a full fallback trace for its covered neighbours.
 if (samples==0u) { return BlendedColor(float4(0.),0.,0.); }
 let coverage=select(material_blends(material.flags,object_override_blends(fragment_object(i))), s.base.a, 1.);
 // The light transmitted through it, times its share of the diffuse light
 // under the sheen and coat, and the share of its pixel it shades itself:
 // compiled in only while the scene holds a transmissive material
 // (transmission_enabled).
 var transmitted=TransmittedLight(float3(0.),float3(0.),0.);
 var through=0.;
 var own_share=coverage;
 if (transmission_enabled && (material.flags&MATERIAL_TRANSMISSIVE)!=0u) {
  // A masked material is drawn here only where it is transmissive.
  if (material_cut_out(material,s.base.a)) {
   discard;
  }
  s.transmission=m.transmission;
  let model=raster_object(fragment_object(i)).model;
  // The fragment on the frame the copy holds, and its linear view depth.
  let depth=-(mul(float4(s.position,1.),view.view)).z;
  transmitted=getIBLVolumeRefraction((material.flags&MATERIAL_SURFACE_REFRACTION)!=0u,s.normal,surface_rest_normal(i,front,s.view),s.view,s.roughness,s.base.rgb*(1.-s.metallic),surface_f0(s),surface_f90(s),s.position,model,m.ior,m.thickness,m.attenuation,m.dispersion,i.clip.xy/view.viewport,depth);
  through=s.transmission*surface_sheen_scaling(s)*select(clearcoat_enabled, 1.-pbr_coat_fresnel(s.coat_normal,s.view,s.coat), 1.);
  own_share=coverage*(1.-through*transmitted.share);
 }
 let keeps_specular=(material.flags&MATERIAL_KEEPS_SPECULAR)!=0u;
 if (keeps_specular) {
  s.base=float4(s.base.rgb*coverage,s.base.a);
  s.emission*=coverage;
  // KHR_materials_diffuse_transmission is diffuse light too: its BTDF
  // fades with coverage as the front BRDF does.
  s.diffuse_transmission_color*=coverage;
  // A metal's iridescent F0, which raster_surface refit from its base
  // before the coverage, takes it as the base does: its F0 mixes the two by
  // the film's strength, linearly (surface_f0s).
  s.film.metal*=coverage;
 }
 Shaded shaded = {};
 var own=own_share;
 if (s.unlit) {
  shaded=shade_unlit(s);
 } else {
  shaded=raster_shade(s,context,surface_view_reflectance(s));
  if (keeps_specular) {
   own=1.-(1.-own_share)*(1.-blended_reflectance(s));
  }
 }
 let premultiplied=select(keeps_specular, shaded.color, shaded.color*coverage);
 let held=transmission_frame_held();
 // The share of its pixel whose fog it scatters, by channel.
 let fogged=select(held, coverage*(float3(1.)-through*transmitted.passed), float3(own_share));
 let color=frame_fog_premultiplied(premultiplied,fogged,i.clip.xy,fragment_view_depth(view.projection,i.clip))+transmitted.light*through*coverage;
 return BlendedColor(float4(color,select(held, coverage, own_share)),own,coverage);
}
// The mean share of the light along its view a surface reflects, its coat
// over its base, as their split-sum Fresnel gives it: what a blended
// surface that keeps its specular gives the pixel whatever its alpha.
float blended_reflectance(Surface s) {
 let base=pbr_split_sum(surface_f0(s),surface_f90(s),surface_dfg(specular_nv(s.normal,s.view),s.roughness));
 let mean=(base.r+base.g+base.b)/3.;
 if (!clearcoat_enabled) {
  return mean;
 }
 let coat=pbr_coat_fresnel(s.coat_normal,s.view,s.coat);
 return coat+(1.-coat)*mean;
}
[shader("fragment")]
float4 blended_fs(Fragment i,bool front : SV_IsFrontFace,uint samples : SV_Coverage) : SV_Target0 {
 return blended_color(i,front,samples).color;
}
// Records the nearest contributing depth of blended surfaces into a
// displaced planar reflector's picture depth without changing colour
// blending order or adding work to ordinary views.
[shader("fragment")]
void blended_depth_fs(Fragment i,bool front : SV_IsFrontFace) {
 let m=raster_material(i,object_front_face(i,front));
 if ((material.flags&MATERIAL_TRANSMISSIVE)!=0u && material_cut_out(material,m.base_color.a)) {
  discard;
 }
 let coverage=select(material_blends(material.flags,object_override_blends(fragment_object(i))), m.base_color.a, 1.);
 if ((material.flags&MATERIAL_KEEPS_SPECULAR)==0u && coverage<=0.) {
  discard;
 }
}
// The temporal masks (view::targets::mask_targets): AMD's FSR documentation
// (FidelityFX SDK 1.1.4, MIT, see ../../LICENSE-amd-fidelityfx.txt,
// docs/techniques/super-resolution-upscaler.md 131-132, 172, "Reactive
// mask") asks that alpha-blended surfaces without their own depth and motion
// write their alpha as reactivity, capped at 0.9 (temporal_reactive), and
// AMD's sample writes alpha as transparency and composition
// (framework/rendermodules/translucency/shaders/translucencyps.hlsl). A
// blended receiver that owns the surface at its pixel (depth equal to
// blended_surface_depth) already wrote its own depth and unjittered motion in
// receiver_fs (M-12) and leaves both masks unmarked so FSR3 accumulation and
// TAA's still-pixel hold remain intact across water and glass surfaces and
// their 3x3 shorelines (U-12); any non-receiver blended surface, or a receiver
// behind the nearest receiver, writes the share of the pixel's light it gives
// itself (BlendedColor.own) as reactivity and its coverage as transparency and
// composition.
struct BlendedMasked {
 float4 color : SV_Target0;
 float4 reactive : SV_Target1;
 float composition : SV_Target2;
};
[shader("fragment")]
BlendedMasked blended_masked_fs(Fragment i,bool front : SV_IsFrontFace,uint samples : SV_Coverage) {
 let blended=blended_color(i,front,samples);
 let receives=(material.flags&MATERIAL_RECEIVES_SCREEN_SPACE_REFLECTIONS)!=0u;
 let owns_surface=receives && blended_surface_depth[int2(i.clip.xy)]==i.clip.z;
 let reactive=select(owns_surface, float4(0.), temporal_reactive(blended.own));
 let composition=select(owns_surface, 0., blended.coverage);
 return BlendedMasked(blended.color,reactive,composition);
}
// The temporal transparency and composition mask over an opaque or masked
// surface whose shading changes in this frame where its geometry stands
// still (Scene::shading_changes; stages/transparent), drawn at the
// G-buffer's depth: 1, as AMD's FSR sample's animated textures write it,
// its depth and motion a static surface's but its contents changing
// (framework/rendermodules/animatedtextures/shaders/AnimatedTexture.hlsl;
// FidelityFX SDK 1.1.4, MIT, see ../../LICENSE-amd-fidelityfx.txt). The reactive
// mask at location 0 is kept (view::targets::composition_targets). A masked
// material's cut-out texels are not its surface, except in the footprint
// pass (view::pipelines::GeometryPass::TemporalComposition), which compiles
// the discard out.
[shader("fragment")]
CompositionMask temporal_composition_fs(Fragment i,bool raster_front : SV_IsFrontFace) SGL_COMPOSITION_SEMANTIC {
 material_alpha_discard(raster_material(i,object_front_face(i,raster_front)).base_color.a);
 return CompositionMask(1.);
}
// The planar coverage mask over an opaque or masked surface whose material
// names a planar reflector the view shows (shading/planar_coverage.rs;
// view::pipelines::GeometryPass::PlanarCoverage), drawn at the surface
// depth: 1, which the target's blend scales to the reflector's place among
// those the view shows. A masked material's cut-out texels are not its
// surface.
[shader("fragment")]
float planar_coverage_fs(Fragment i,bool raster_front : SV_IsFrontFace) : SV_Target0 {
 material_alpha_discard(raster_material(i,object_front_face(i,raster_front)).base_color.a);
 return 1.;
}
