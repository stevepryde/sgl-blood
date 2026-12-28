// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
#ifdef SGL_RASTER
BakedProbe collection_probe(uint index) { return raster_probe(index); }
uint collection_count() { return collection[0]; }
#else
#define collection_probe(index) collection[0].probes[index]
#define collection_count() collection[0].counts.x
#endif
// Baked specular probes (Lagarde and Zanuttini, "Local Image-based Lighting
// With Parallax-corrected Cubemaps", SIGGRAPH 2012). Consumers declare
// `collection` (ProbeCollection) and `baked` (the cube array).
//
// A probe's influence weight is Godot's blend distance, given per axis here
// (scene_forward_lights_inc.glsl reflection_process): one at `blend` inside
// each face of its influence box, falling linearly to zero at the face.
// Godot also clamps the distance to the box's half extent and squares the
// product; this takes neither, so a blend wider than the half extent on an
// axis caps the weight below one.
float probe_influence(float3 world,BakedProbe probe) {
 let p=(mul(float4(world,1.),probe.world_to_local)).xyz;
 let inside=min(p-probe.influence_min.xyz,probe.influence_max.xyz-p);
 if (any(inside<float3(0.))) {
  return 0.;
 }
 let ramp=select(probe.blend.xyz>float3(0.), clamp(inside/max(probe.blend.xyz,float3(0.000001)),float3(0.),float3(1.)), float3(1.));
 return ramp.x*ramp.y*ramp.z;
}
// Captures store the cube in the capture views' Z-mirrored convention
// (`View::probe_face`), with roughness by mip as specular_probe_levels.wgsl
// maps it.
float3 probe_radiance(uint index,float3 world,float3 direction,float rough,SamplerState filter_sampler) {
 let probe=collection_probe(index);
 var d=direction;
 if (probe.center.w>0.5) {
  d=probe_parallax_direction(world,direction,probe);
 }
 return baked.SampleLevel(filter_sampler, float4(d.xy,-d.z, float(index)), specular_probe_lod(clamp(rough,0.,1.))).rgb;
}
float3 collection_sky_radiance(Texture2DArray<float4> sky,SamplerState filter_sampler,float3 direction,float rough,float rotation,float strength) {
 return pmrem_sample(sky,filter_sampler,pmrem_direction(direction,rotation),rough)*strength;
}
// A receiver's environment specular is walked as Wicked's TiledLighting walks
// a tile: over the 32-probe buckets the collection occupies
// (ShaderEntityIterator's first and last bucket), each bucket's probes in
// turn. Overlapping probes are normalised by their total weight (Lagarde
// 2012), so neighbours' linear blends partition exactly; where the total
// falls below one, as at the edge of the probes, the sky fills the rest
// (Godot's accumulation).
struct ProbeSum {
 float3 radiance;
 float weight;};
uint collection_buckets() {
 return min((collection_count()+PROBE_BUCKET_PROBES-1u)/PROBE_BUCKET_PROBES,PROBE_BUCKETS);
}
// Adds probe `index` if it contains the receiver.
ProbeSum collection_add(ProbeSum sum,uint index,float3 world,float3 direction,float rough,SamplerState filter_sampler) {
 var result=sum;
 let weight=probe_influence(world,collection_probe(index));
 if (weight>0.) {
  result.radiance+=weight*probe_radiance(index,world,direction,rough,filter_sampler);
  result.weight+=weight;
 }
 return result;
}
// Adds the probes of bucket `bucket` in `bits` that contain the receiver.
// Each pass takes one set bit, so a bucket's walk is capped at its
// PROBE_BUCKET_PROBES bits (AR-12) and the caller's walk over PROBE_BUCKETS
// buckets at MAX_PROBES, each probe once; the empty mask ends it sooner.
ProbeSum collection_bucket(ProbeSum sum,uint bucket,uint bucket_bits,float3 world,float3 direction,float rough,SamplerState filter_sampler) {
 var result=sum;
 var bits=bucket_bits;
 for(var i=0u;i<PROBE_BUCKET_PROBES;i++) {
  if (bits==0u) {
   break;
  }
  let bit=firstbitlow(bits);
  bits^=1u<<bit;
  result=collection_add(result,bucket*PROBE_BUCKET_PROBES+bit,world,direction,rough,filter_sampler);
 }
 return result;
}
// A lobe's environment specular at a receiver, each share times `scale`:
// the probes' and the sky's beyond them, which the volumes' sky visibility
// occludes apart (specular_occlusion).
struct EnvironmentSpecular {
 float3 probes;
 float3 sky;
 float sky_share;
};
EnvironmentSpecular collection_resolve(ProbeSum sum,float3 direction,float rough,float scale,Texture2DArray<float4> sky,SamplerState filter_sampler,float rotation,float strength) {
 let coverage=min(sum.weight,1.);
 var result=EnvironmentSpecular(float3(0.),float3(0.),0.);
 if (sum.weight>0.) {
  result.probes=sum.radiance/sum.weight*coverage*scale;
 }
 if (coverage<1.) {
  result.sky_share=(1.-coverage)*scale;
  result.sky=collection_sky_radiance(sky,filter_sampler,direction,rough,rotation,strength)*result.sky_share;
 }
 return result;
}
