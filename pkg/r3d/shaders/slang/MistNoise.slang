// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
// MaterialX 2D gradient noise's hash, translated from Three.js mx_noise.js
// (MIT), which the vertex stage seeds each billboard's noise with (mist.wgsl).
uint rotate(uint x,uint k) {return (x<<k)|(x>>(32u-k));}
uint hash_final(uint aa,uint bb,uint cc) {
 var a=aa;var b=bb;var c=cc;
 c=(c^b)-rotate(b,14u);a=(a^c)-rotate(c,11u);b=(b^a)-rotate(a,25u);
 c=(c^b)-rotate(b,16u);a=(a^c)-rotate(c,4u);b=(b^a)-rotate(a,14u);
 return (c^b)-rotate(b,24u);
}
// The noise: a table of that gradient noise (stages/transparent/mist.rs,
// `noise_table`), read bilinearly, where every pixel evaluated twelve
// lattice hashes (D-174). Its lattice repeats every MIST_NOISE_PERIOD
// cells, more than the finest octave spans of a billboard, and the table
// holds MIST_NOISE_TEXELS texels a side, sixteen a cell, texel (i, j) the
// noise at lattice point (i, j) / 16, from -1 to 1 as 0 to 1.
static const float MIST_NOISE_PERIOD=32.;
static const float MIST_NOISE_TEXELS=512.;
[[vk::binding(0, 1)]] Texture2D<float4> mist_noise;
[[vk::binding(1, 1)]] SamplerState mist_noise_sampler;
float noise2(float2 p) {
 return mist_noise.SampleLevel(mist_noise_sampler, p/MIST_NOISE_PERIOD+float2(.5/MIST_NOISE_TEXELS), 0.).r*2.-1.;
}

/*
The MIT License

Copyright © 2010-2026 three.js authors

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
inValue the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included inValue
all copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN
THE SOFTWARE.
*/
