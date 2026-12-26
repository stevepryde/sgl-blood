// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
// Along one axis: the first texel of the level above that texel `at` of
// this level covers, and the shares of its footprint that texel and the
// next two hold. The level above is `size` texels long and this one
// max(size/2, 1): its one texel whole where size is 1; two texels equally
// where it is even; and where it is odd, 2m+1, three, weighted m-at, m and
// at+1 over 2m+1.
struct MipFootprint {
 uint first;
 float3 shares;
};
MipFootprint mip_footprint(uint at,uint size) {
 if (size==1u) {
  return MipFootprint(0u,float3(1.,0.,0.));
 }
 if ((size&1u)==0u) {
  return MipFootprint(2u*at,float3(.5,.5,0.));
 }
 let below=size/2u;
 return MipFootprint(2u*at,float3(float(below-at),float(below),float(at+1u))/float(size));
}
