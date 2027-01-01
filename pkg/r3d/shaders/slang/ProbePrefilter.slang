// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
#include <sgl/dimensions.slang>
#include "SpecularProbeLevels.slang"

// GGX prefiltering of a captured HDR cube into a cube with the perceptual
// roughness specular_probe_levels.wgsl assigns each mip. Filtered importance
// sampling (Colbert and Krivanek, GPU Gems 3, ch. 20) reads the captured
// cube's mip chain so a small HDR emitter contributes its angular footprint.
[[vk::binding(0, 0)]] TextureCube<float4> captured;
[[vk::binding(1, 0)]] SamplerState linear_sampler;
[[vk::binding(2, 0)]] [format("rgba16f")] WTexture2DArray<float4> filtered;
[[vk::binding(5, 0)]] ConstantBuffer<uint> level;
static const float PI=3.14159265359;
float radical_inverse(uint i) {
 return float(reversebits(i))*2.3283064365386963e-10;
}
float3x3 basis(float3 n) {
 let up=select(abs(n.y)>0.99, float3(0.,0.,1.), float3(0.,1.,0.));
 let t=normalize(cross(up,n));
 return float3x3(t,cross(n,t),n);
}
float3 radiance(float3 direction,float lod) {
 return captured.SampleLevel(linear_sampler, direction, lod).rgb;
}
float sample_lod(float3 direction,float pdf,uint count) {
 let size=float(textureDimensions(captured).x);
 let major=max(abs(direction.x),max(abs(direction.y),abs(direction.z)));
 let texel_solid_angle=4.*major*major*major/(size*size);
 return max(0.,0.5*log2(1./(float(count)*pdf*texel_solid_angle)));
}
// The direction through a cube texel centre: WebGPU's (and D3D's) cube face
// orientation, the inverse of the lookup textureSampleLevel performs.
float3 texel_direction(uint face,float2 uv) {
 let s=uv.x*2.-1.;
 let t=uv.y*2.-1.;
 switch (face) {
  case 0u: {return float3(1.,-t,-s);}
  case 1u: {return float3(-1.,-t,s);}
  case 2u: {return float3(s,1.,t);}
  case 3u: {return float3(s,-1.,-t);}
  case 4u: {return float3(s,-t,1.);}
  default: {return float3(-s,-t,-1.);}
 }
}
[shader("compute")]
[numthreads(8,8,1)]
void prefilter(uint3 id : SV_DispatchThreadID) {
 let size=textureDimensions(filtered).x;
 if (id.x>=size || id.y>=size || id.z>=6u) {return;}
 let n=normalize(texel_direction(id.z,(float2(id.xy)+0.5)/float(size)));
 // A destination texel spans 2^level source texels. The captured cube is
 // already each texel's box average (the capture resolves each face), so
 // the sharp level reads it as is, and the footprint only floors the lod of
 // rough levels 1-6.
 let footprint_lod=log2(float(textureDimensions(captured).x)/float(size));
 if (level==0u) {
  filtered.Store(uint3(int2(id.xy),int(id.z)), float4(radiance(n,footprint_lod),1.));
  return;
 }
 let frame=basis(n);
 let count=64u;
 var total=float3(0.);
 var weight=0.;
 let roughness=specular_probe_roughness(level);
 let alpha=roughness*roughness;
 for(var i=0u;i<count;i++) {
  let xi=float2((float(i)+0.5)/float(count),radical_inverse(i));
  let angle=2.*PI*xi.y;
  let cos_theta=sqrt((1.-xi.x)/(1.+(alpha*alpha-1.)*xi.x));
  let sin_theta=sqrt(max(0.,1.-cos_theta*cos_theta));
  let h=mul(float3(sin_theta*cos(angle),sin_theta*sin(angle),cos_theta), frame);
  let l=normalize(2.*dot(n,h)*h-n);
  let ndotl=max(dot(n,l),0.);
  let denominator=cos_theta*cos_theta*(alpha*alpha-1.)+1.;
  let pdf=max(alpha*alpha/(4.*PI*denominator*denominator),0.000001);
  if (ndotl>0.) {
   total+=radiance(l,max(footprint_lod,sample_lod(l,pdf,count)))*ndotl;
   weight+=ndotl;
  }
 }
 filtered.Store(uint3(int2(id.xy),int(id.z)), float4(total/max(weight,0.0001),1.));
}

// One level of a uniform box mip chain: each texel the mean of the 2x2 it
// covers in the level above, over every layer (a capture face's chain down
// to the face size, then the cube's).
[[vk::binding(3, 0)]] Texture2DArray<float4> previous_mip;
[[vk::binding(4, 0)]] [format("rgba16f")] WTexture2DArray<float4> next_mip;
[shader("compute")]
[numthreads(8,8,1)]
void mip_reduce(uint3 id : SV_DispatchThreadID) {
 let size=textureDimensions(next_mip);
 if (id.x>=size.x || id.y>=size.y || id.z>=textureNumLayers(next_mip)) {return;}
 let p=int2(id.xy)*2;
 let color=previous_mip[uint3(p,int(id.z))]+previous_mip[uint3(p+int2(1,0),int(id.z))]
          +previous_mip[uint3(p+int2(0,1),int(id.z))]+previous_mip[uint3(p+int2(1,1),int(id.z))];
 next_mip.Store(uint3(int2(id.xy),int(id.z)), color*0.25);
}
