// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
// Light transmitted through a surface from behind it
// (KHR_materials_transmission), across its volume (KHR_materials_volume)
// and spread by dispersion (KHR_materials_dispersion): three.js r185's
// getIBLVolumeRefraction and its helpers (src/nodes/functions/
// PhysicalLightingModel.js 29-185; commit 2431a09f, MIT,
// ../../LICENSE-three.txt), after the Khronos glTF Sample Viewer,
// translated to Slang via WGSL with upstream's names and order. The frame behind the
// surface comes from the program's transmission provider
// (transmission_frame_held, transmission_frame_size,
// transmission_frame_sample): the transparent stage's mipmapped copy of the
// composed frame on the Extended binding tier (transmission_extended.wgsl),
// none on Basic (transmission_basic.wgsl).
// Changed: the exit point projects through raster's own clip transform,
// jitter included (scene_raster_clip), and to a texture's UV with +Y down,
// as three.js's WebGPU path flips it; Beer-Lambert's coefficient comes
// precomputed and finite in the record (shading::material::
// attenuation_coefficient), and the record's IOR is 0 for an infinite one,
// so no infinity reaches the shader; dispersion clamps each channel's IOR to
// at least 1, as KHR_materials_dispersion advises (Khronos glTF acfcbe65,
// README 135), so a refracted ray never meets total internal reflection,
// whose refract is 0, a NaN once normalised, nor a channel's IOR of 0 the
// record's infinite one; the result carries the share of the light behind the
// surface that its transmission passes, by channel and as their mean
// (TransmittedLight), which the surface's fog and the blend take; and an
// exit point that does not project in front of the eye reads the frame at
// the fragment. As the exit ray approaches an opaque surface nearer than
// the fragment, its offset tapers smoothly toward the fragment
// (transmission_coordinates; D-116).

// Whether a blended pipeline compiles transmission in: while the scene holds
// a transmissive material (view::pipelines::PipelineKey), so that blended
// surfaces pay nothing for it otherwise, as films_enabled spares lit
// fragments a film.
[[vk::constant_id(122)]] const bool transmission_enabled = true;
float3 getVolumeTransmissionRay(float3 n,float3 v,float thickness,float ior,float4x4 modelMatrix) {
 // Direction of refracted light.
 let refractionVector=refract(-v,normalize(n),transmission_eta(ior));
 // Compute rotation-independent scaling of the model matrix
 // (transmission_model_scale, vertex.wgsl).
 let modelScale=transmission_model_scale(modelMatrix);
 // The thickness is specified in local space.
 return normalize(refractionVector)*thickness*modelScale;
}
// Scale roughness with IOR so that an IOR of 1.0 results in no microfacet
// refraction and an IOR of 1.5 results in the default amount of microfacet
// refraction. An infinite IOR takes the default.
float applyIorToRoughness(float roughness,float ior) {
 return roughness*select(ior==0., 1., clamp(ior*2.-2.,0.,1.));
}
// The frame behind the surface at the refracted `uv`, blurred by the level
// its roughness takes.
float4 getTransmissionSample(float3 refractedRayExit,float roughness,float ior,float viewDepth,float2 fragCoord) {
 let uv=transmission_coordinates(refractedRayExit,fragCoord,viewDepth);
 let lod=log2(transmission_frame_size().x)*applyIorToRoughness(roughness,ior);
 return transmission_frame_sample(uv,lod,viewDepth,fragCoord);
}
// How much nearer than the fragment, as a share of its view depth, the
// opaque surface the copy holds at the exit point's UV must lie to be in
// front of it: the two depths are rounded apart where that surface meets
// the fragment's own (about 1e-6 of the depth in f32, as
// SCENE_VOLUME_SAME_FACE says of the volume layers), which this clears with
// margin.
static const float TRANSMISSION_FOREGROUND=1e-4;
// Where the refracted ray leaves the volume at `refractedRayExit`, on the
// frame behind it: its UV, or `fragCoord`, the fragment's own on that
// frame, `viewDepth` metres deep, where the frame holds nothing the ray
// could reach there.
float2 transmission_coordinates(float3 refractedRayExit,float2 fragCoord,float viewDepth) {
 // Project refracted vector on the framebuffer, while mapping to
 // normalized device coordinates.
 let ndcPos=scene_raster_clip(float4(refractedRayExit,1.));
 // Changed: an exit point at or behind the eye's plane (a shading normal
 // that faces away from the view, or a thickness that carries the ray
 // past the eye) has no place on the frame: its division by w is
 // infinite, or mirrors it through the frame's centre. The comparison is
 // false of a NaN too.
 if (!(ndcPos.w>0.)) {
  return fragCoord;
 }
 let refractionCoords=ndcPos.xy/ndcPos.w;
 // Bound the projection before scaling so a w near zero cannot
 // leave an infinite offset. Clamping the exit alone would stretch
 // the last texel over every fragment whose ray leaves the frame.
 let rawExit=clamp(refractionCoords*float2(.5,-.5)+.5,float2(-1.),float2(2.));
 let delta=rawExit-fragCoord;
 let half_px=.5/max(transmission_frame_size(),float2(1.));
 let lo=half_px;
 let hi=float2(1.)-half_px;
 let room=select(delta>=float2(0.),hi-fragCoord,fragCoord-lo);
 // Taper each axis independently so a bottom-edge clamp never shears
 // inward lateral offsets. 0.5*s*(3-s*s) is C1 at s=1 with zero second
 // derivative at s=0, and the smooth L4 span transitions from 10*|delta|
 // for fine ripples to a ~0.30 border margin bounded below by 3.5*|delta|
 // (d(exit)/d(frag) >= 4/7). Keep both select operands finite at rest.
 let ad=abs(delta);
 let ka=10.*ad;
 let ka2=ka*ka;
 let span=ad*sqrt(sqrt(float2(150.0625)+81./(float2(.0081)+ka2*ka2)));
 let safe_span=max(span,float2(1e-6));
 let s=select(ad>float2(1e-6),saturate(max(room,float2(0.))/safe_span),float2(1.));
 let scale=.5*s*(float2(3.)-s*s);
 let exitCoord=clamp(fragCoord+delta*scale,lo,hi);
 // Changed: the copy holds the nearest opaque surface at each texel, the
 // fragment's own surroundings in front of it included, which light
 // through the fragment never crossed. Where a foreground surface lies
 // within two refraction steps ahead (inside the frame), bisect to the
 // clear boundary and compress with the same C1 cubic over R=2 so the
 // offset tapers monotonically (d(exit)/d(frag) >= 1/4) without a
 // shifted silhouette jump or clamped texel smearing, while keeping the
 // fragment itself as a guaranteed-clear lower bound.
 let step=exitCoord-fragCoord;
 let cutoff=viewDepth*(1.-TRANSMISSION_FOREGROUND);
 let occ1=transmission_frame_depth(exitCoord)<cutoff;
 let probe2=fragCoord+step*2.;
 let occ2=all(probe2>=lo) && all(probe2<=hi) && transmission_frame_depth(probe2)<cutoff;
 if (!occ1 && !occ2) {
  return exitCoord;
 }
 var lo_t=select(occ1, 0., 1.);
 var hi_t=select(occ1, 1., 2.);
 for (var k=0;k<5;k++) {
  let mid=.5*(lo_t+hi_t);
  let p=fragCoord+step*mid;
  if (all(p>=lo) && all(p<=hi) && transmission_frame_depth(p)<cutoff) {
   hi_t=mid;
  } else {
   lo_t=mid;
  }
 }
 let s_fg=.5*lo_t;
 let fg_scale=.5*s_fg*(3.-s_fg*s_fg);
 let candidate=clamp(fragCoord+step*fg_scale,lo,hi);
 if (transmission_frame_depth(candidate)<cutoff) {
  return clamp(fragCoord+step*lo_t,lo,hi);
 }
 return candidate;
}
// What getIBLVolumeRefraction gives: the light transmitted through the
// surface, (1 - F) times the transmittance times the frame's light behind
// it, none where no copy holds the frame; the share of the light behind it
// that it passes by channel, (1 - F) times the transmittance, which the
// surface's fog leaves out of its in-scatter where the copy holds the
// frame; and their mean, which the blend passes unrefracted where none
// does. three.js's opacity takes the mean of the transmittance alone
// (transmittanceFactor); with (1 - F), the share blended through carries
// what the refracted light does.
struct TransmittedLight {
 float3 light;
 float3 passed;
 float share;
};
// Dispersion refracts each colour channel apart: one ray per channel.
static const int TRANSMISSION_DISPERSION_CHANNELS=3;
TransmittedLight getIBLVolumeRefraction(float3 n,float3 v,float roughness,float3 diffuseColor,float3 specularColor,float specularF90,float3 position,float4x4 modelMatrix,float ior,float thickness,float3 attenuation,float dispersion,float2 fragCoord,float viewDepth) {
 let held=transmission_frame_held();
 var transmittedLight=float3(0.);
 var transmittance=float3(0.);
 if (dispersion>0. && ior>0.) {
  let halfSpread=(ior-1.)*.025*dispersion;
  let iors=max(float3(ior-halfSpread,ior,ior+halfSpread),float3(1.));
  // A ray, sample and transmittance for each channel.
  for (var i=0;i<TRANSMISSION_DISPERSION_CHANNELS;i++) {
   let transmissionRay=getVolumeTransmissionRay(n,v,thickness,iors[i],modelMatrix);
   let refractedRayExit=position+transmissionRay;
   if (held) {
    // Sample framebuffer to get pixel the refracted ray hits.
    let transmissionSample=getTransmissionSample(refractedRayExit,roughness,iors[i],viewDepth,fragCoord);
    transmittedLight[i]=transmissionSample[i];
   }
   transmittance[i]=diffuseColor[i]*volumeAttenuation(length(transmissionRay),attenuation)[i];
  }
 } else {
  let transmissionRay=getVolumeTransmissionRay(n,v,thickness,ior,modelMatrix);
  let refractedRayExit=position+transmissionRay;
  if (held) {
   // Sample framebuffer to get pixel the refracted ray hits.
   transmittedLight=getTransmissionSample(refractedRayExit,roughness,ior,viewDepth,fragCoord).rgb;
  }
  transmittance=diffuseColor*volumeAttenuation(length(transmissionRay),attenuation);
 }
 let attenuatedColor=transmittance*transmittedLight;
 // Get the specular component.
 let F=pbr_split_sum(specularColor,specularF90,surface_dfg(specular_nv(n,v),roughness));
 let passed=(float3(1.)-F)*transmittance;
 return TransmittedLight((float3(1.)-F)*attenuatedColor,passed,(passed.r+passed.g+passed.b)/3.);
}
