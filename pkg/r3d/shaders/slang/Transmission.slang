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
// exit point that does not project in front of the eye, or that projects
// onto an opaque surface nearer than the fragment, reads the frame at the
// fragment instead (transmission_coordinates; D-116).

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
 let room_x=select(delta.x>=0.,hi.x-fragCoord.x,fragCoord.x-lo.x);
 let room_y=select(delta.y>=0.,hi.y-fragCoord.y,fragCoord.y-lo.y);
 // Keep the direction, easing to full displacement at three offsets
 // from the edge. s*(2-s) uses at most two thirds of the room and
 // has zero slope at s=1. Keep both select operands finite at rest.
 let ad=abs(delta);
 let span=3.*max(ad,float2(1e-6));
 let sx=select(ad.x>1e-6,saturate(max(room_x,0.)/span.x),1.);
 let sy=select(ad.y>1e-6,saturate(max(room_y,0.)/span.y),1.);
 let scale=min(sx*(2.-sx),sy*(2.-sy));
 let exitCoord=clamp(fragCoord+delta*scale,lo,hi);
 // Changed: the copy holds the nearest opaque surface at each texel, the
 // fragment's own surroundings in front of it included, which light
 // through the fragment never crossed. Where the one at the exit point's
 // texel lies in front of the fragment, the frame behind the fragment is
 // read unrefracted, as Godot b130438 falls back to its screen UV where
 // the depth at its refraction offset is not behind the fragment
 // (scene/resources/material.cpp 1805-1812; it fades over the first metre
 // behind, which would unbend what lies just behind a pane), and at the
 // fragment itself nothing opaque lies in front: the blended draws test
 // the same depth.
 if (transmission_frame_depth(exitCoord)<viewDepth*(1.-TRANSMISSION_FOREGROUND)) {
  return fragCoord;
 }
 return exitCoord;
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
