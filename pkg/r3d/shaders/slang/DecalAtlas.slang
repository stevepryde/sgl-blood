// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
#include <sgl/dimensions.slang>

// The texel of the image at `rect` (offset in xy and size in zw, in atlas
// UV) at image UV `uv`, along the UV's screen gradients `ddx` and `ddy`;
// zero gradients sample level 0. The atlas UV is clamped half a level-0
// texel inside the image, so level 0's bilinear footprint stays on the
// image's texels; coarser levels' footprints reach into its gutter, which
// holds its edge texels.
float4 decal_atlas_texel(float4 rect,float2 uv,float2 ddx,float2 ddy) {
 let half_texel=.5/float2(textureDimensions(decal_atlas));
 let atlas_uv=clamp(uv*rect.zw+rect.xy,rect.xy+half_texel,rect.xy+rect.zw-half_texel);
 return decal_atlas.SampleGrad(decal_sampler,atlas_uv,ddx*rect.zw,ddy*rect.zw);
}
