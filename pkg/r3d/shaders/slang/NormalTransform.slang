// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
// The normal `normal` under the linear part of `model`, unnormalised: its
// cofactor times the normal, which is inverse-transpose(model) times its
// determinant. For a surface's tangents a and b it is Ma × Mb, so it faces
// the transformed surface's winding, needs no inverse, and stays the
// flattened surface's normal where `model` scales an axis to zero, zero only
// where it collapses the normal's plane to a line or a point.
float3 cofactor_normal(float4x4 model,float3 normal) {
 let x=model[0].xyz;
 let y=model[1].xyz;
 let z=model[2].xyz;
 return mul(normal,float3x3(cross(y,z),cross(z,x),cross(x,y)));
}
