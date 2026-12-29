// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
// Preserve authored opaque normals. On front-facing transmitting receivers,
// move an invalid normal toward the visible face without reversing its
// tangent; on back faces (e.g. underwater TIR), keep steep visible normals
// and only clamp away-facing ones above grazing.
float3 surface_valid_normal(float3 n,float3 dx,float3 dy,float3 v,bool front) {
 if ((material.flags&MATERIAL_TRANSMISSIVE)==0u) { return n; }
 let nv=dot(n,v);
 // Test the angle between derivatives independently of world texel size.
 if (front && dot(dx,dx)>1e-30 && dot(dy,dy)>1e-30) {
  let face_raw=cross(normalize(dx),normalize(-dy));
  if (dot(face_raw,face_raw)>1e-12) {
   let face=normalize(face_raw);
   let ng=select(dot(face,v)>=0.,face,-face);
   let a=dot(ng,v);
   if (a>1e-4) {
    let r=reflect(-v,n);
    if (nv>0. && dot(ng,r)>=0.) { return n; }
    // For m=n+k*ng, require dot(ng,reflect(-v,normalize(m)))=t.
    // This gives A*k*k+2*B*k+C=0. Take the root facing the eye.
    let t=min(1e-4,0.9*a);
    let b=dot(n,ng);
    let A=a-t;
    let B=nv-t*b;
    let C=2.*b*nv-(a+t)*dot(n,n);
    let k=(sqrt(max(B*B-A*C,0.))-B)/A;
    let m=n+ng*k;
    if (dot(m,m)>1e-8) { return normalize(m); }
    return ng;
   }
  }
 }
 // No reliable horizon on an edge-on or degenerate triangle.
 if (nv<1e-4) { return normalize(n+v*(1e-4-nv)); }
 return n;
}
// A rasterized fragment's Surface: its evaluated material, decals and
// per-lobe filtered roughness, shared by every camera and capture pass.
// Each lobe filters its perceptual roughness in uniform control flow from
// its own normal's screen derivatives (pbr_kernel_roughness) plus its own
// normal map's Toksvig variance (base already folded in raster_material,
// clearcoat added here), so a high-frequency base normal map does not
// roughen a smooth clearcoat. Sheen stays filtered by the geometry normal.
// Its decals are those of `clusters`, the cluster that holds it; its
// material `m` (raster_material).
Surface raster_surface(Fragment i,bool front,MaterialSurface m,ClusterRange clusters) {
 let object=fragment_object(i);
 let geometry_normal=surface_geometry_normal(i,front);
 let unlit=(material.flags&MATERIAL_UNLIT)!=0u;
 let position_dx=raster_position_dx(i.world);
 let position_dy=raster_position_dy(i.world);
 var geometry_kernel=0.;
 if (clearcoat_enabled || sheens_enabled) {
  geometry_kernel=surface_kernel_roughness(i);
 }
 var decaled=DecalSurface(m.base_color.rgb,m.normal,m.roughness,m.metallic);
 if (!unlit) {
  decaled=decal_surface(decaled,clusters,i.world,geometry_normal,position_dx,position_dy);
 }
 let base_kernel=pbr_kernel_roughness(decaled.normal);
 let v=material_view(i.world);
 let n=surface_valid_normal(decaled.normal,position_dx,position_dy,v,front);
 var anisotropy=float4(0.);
 if (anisotropy_enabled && material.anisotropy_strength>0.) {
  anisotropy=surface_anisotropy(i,front,n);
 }
 Surface s = {};
 s.position=i.world;
 s.gi_position=i.world;
 // Match the deferred receiver, including raster depth interpolation.
 if (frame.dynamic_gi.count>0u && (view.flags&VIEW_PROBE_CAPTURE)==0u) {
  let uv=(floor(i.clip.xy)+.5)/view.viewport;
  let h=mul(float4(uv*float2(2.,-2.)+float2(-1.,1.),i.clip.z,1.),view.inverse_view_projection);
  s.gi_position=h.xyz/h.w;
 }
 s.view=v;
 s.normal=n;
 s.geometry_normal=geometry_normal;
 s.base=float4(decaled.base,m.base_color.a);
 s.metallic=decaled.metallic;
 // The specular colour map's texel, from the program's occlusion and
 // specular provider, as raster_material takes the specular map's, whose
 // strength is the material surface's.
 let specular_color=material_specular_color_texel(i.uv,i.uv1);
 s.dielectric_f0=material_surface_f0(material,specular_color,m.ior,m.specular);
 s.specular=m.specular;
 s.roughness=pbr_filtered_roughness(decaled.roughness,base_kernel);
 // The coat's normal is the record's coat's, taken only where the record
 // has a coat: a uniform branch, since its frame and per-lobe normal
 // filtering take derivatives (surface_map_frame, pbr_kernel_roughness),
 // which WGSL allows only in uniform control flow.
 s.coat_normal=n;
 if (clearcoat_enabled) {
  s.coat=m.clearcoat;
  s.coat_normal=geometry_normal;
  var coat_kernel=geometry_kernel;
  var coat_toksvig=0.;
  if (material.coat>0.) {
   let coat_sample=surface_coat_normal_sample(i,front);
   s.coat_normal=coat_sample.normal;
   coat_toksvig=coat_sample.variance;
   if (normal_maps_enabled && (material.maps&MATERIAL_MAP_COAT_NORMAL)!=0u) {
    coat_kernel=pbr_kernel_roughness(s.coat_normal);
    s.coat_normal_mapped=true;
   }
  }
  // A coatless surface's coat normal is its base normal (Surface). A coated
  // record keeps its coat normal where its texel's coat is 0, as the
  // G-buffer records it (stable_material).
  if (material.coat<=0. && s.coat<=0.) {
   s.coat_normal=n;
  } else {
   s.coat_normal=surface_valid_normal(s.coat_normal,position_dx,position_dy,v,front);
  }
  s.coat_roughness=pbr_filtered_roughness(m.coat_roughness,coat_kernel+coat_toksvig);
 }
 // The sheen's and the diffuse transmission's maps are sampled only where
 // their factor leaves them anything to scale. The sheen's roughness is
 // filtered by the geometry normal's variance, as Filament ef1a133 filters
 // it (surface_shading_lit.fs 154–160).
 if (sheens_enabled) {
  var sheen_roughness=material.sheen_roughness;
  if (any(material.sheen>float3(0.))) {
   s.sheen=material_sheen(material,material_sheen_color_texel(i.uv,i.uv1));
   sheen_roughness=material_sheen_roughness(material,material_sheen_roughness_texel(i.uv,i.uv1));
  }
  s.sheen_roughness=pbr_filtered_roughness(sheen_roughness,geometry_kernel);
 }
 s.diffuse_transmission_color=material.diffuse_transmission_color;
 if (material.diffuse_transmission>0.) {
  s.diffuse_transmission=material_diffuse_transmission(material,material_diffuse_transmission_texel(i.uv,i.uv1));
  s.diffuse_transmission_color=material_diffuse_transmission_color(material,material_diffuse_transmission_color_texel(i.uv,i.uv1));
  // Its volume, which the transmitted lobe lies behind and crosses.
  s.volume_thickness=transmission_world_thickness(m.thickness,raster_object(object).model);
  s.volume_attenuation=m.attenuation;
 }
 s.anisotropy=anisotropy;
 s.emission=raster_emission(i,m.emission);
 s.environment_scale=select(anisotropy_enabled, material.environment_scale, 1.);
 s.occlusion=m.occlusion;
 s.unlit=unlit;
 s.moving=(raster_object(object).flags&OBJECT_STATIC)==0u;
 if (films_enabled && material.iridescence>0.) {
  let strength=material_iridescence(material,material_iridescence_texel(i.uv,i.uv1));
  let thickness=material_iridescence_thickness(material,material_iridescence_thickness_texel(i.uv,i.uv1));
  s.film=surface_film(s,strength,material.iridescence_ior,thickness);
 }
 return s;
}
// The camera's pixel and the cluster that holds the fragment: opaque
// camera passes (`source_fs`, `fused_opaque_fs`) never draw a probe capture,
// so keeping these literals lets the shader compiler fold away probe-capture
// environment specular and non-camera shadow paths.
ShadeContext camera_raster_context(Fragment i) {
 var clusters=ClusterRange(0u,0u,0u);
 if (local_lights_enabled || decals_enabled) {
  clusters=cluster_range(i.world,i.clip.xy);
 }
 return ShadeContext(i.clip.xy,SHADOW_RECEIVER_CAMERA,false,false,clusters,untraced_reflection(),raster_position_dx(i.world),raster_position_dy(i.world));
}
// The view's pixel and the cluster that holds a forward-drawn fragment (`fs`).
// A probe capture is not the frame's camera: it adds its own environment
// specular and occludes by its material's occlusion itself.
ShadeContext raster_context(Fragment i) {
 let capture=(view.flags&VIEW_PROBE_CAPTURE)!=0u;
 var clusters=ClusterRange(0u,0u,0u);
 if (local_lights_enabled || decals_enabled) {
  clusters=cluster_range(i.world,i.clip.xy);
 }
 return ShadeContext(i.clip.xy,select(capture, SHADOW_RECEIVER_CAPTURE, SHADOW_RECEIVER_CAMERA),capture,capture,clusters,untraced_reflection(),raster_position_dx(i.world),raster_position_dy(i.world));
}
