// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
// Whether a value is neither infinite nor NaN, judged by its exponent bits:
// a comparison such as abs(v)<=f32::MAX or v==v is one a compiler under fast
// math (Metal's default, which wgpu-hal leaves) may assume true of every
// value and fold away.
static const uint FINITE_EXPONENT_BITS=0x7f800000u;
bool finite(float value) {
 return (asuint(value)&FINITE_EXPONENT_BITS)!=FINITE_EXPONENT_BITS;
}
// Whether no component of `value` is infinite or NaN. A narrower vector
// passes its components with finite padding, e.g. vec4(v,0.).
bool all_finite(float4 value) {
 let exponent=asuint(value)&uint4(FINITE_EXPONENT_BITS);
 return all(exponent!=uint4(FINITE_EXPONENT_BITS));
}
