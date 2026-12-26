// SPDX-License-Identifier: MIT
// This file is part of the FidelityFX SDK.
//
// Copyright (C) 2024 Advanced Micro Devices, Inc.
// Copyright (c) 2026 Steve Pryde (Rust/WGSL port and tooling).
//
// Permission is hereby granted, free of charge, to any person obtaining a copy
// of this software and associated documentation files(the "Software"), to deal
// in the Software without restriction, including without limitation the rights
// to use, copy, modify, merge, publish, distribute, sublicense, and /or sell
// copies of the Software, and to permit persons to whom the Software is
// furnished to do so, subject to the following conditions :
//
// The above copyright notice and this permission notice shall be included in
// all copies or substantial portions of the Software.
//
// THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
// IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
// FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
// AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
// LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
// OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN
// THE SOFTWARE.

// What an R8_UNORM texel holding `code` (0 to 255) returns: code / 255
// rounded to the nearest float. In binary, code / 255 is code's eight bits
// repeating, so the 24-bit mantissa is that pattern from its leading one and
// the bits cut off, the same pattern again, are always more than half a unit:
// no division, whose rounding WGSL does not fix.
float ffxUnorm8Value(uint code)
{
    if (code == 0u) { return 0.0; }
    if (code >= 255u) { return 1.0; }
    let leading = (31u - firstbithigh(code)) - 24u;
    let pattern = ((code << leading) | (code >> (8u - leading))) & 0xffu;
    return asfloat(((126u - leading) << 23u) | ((pattern * 0x010101u + 1u) & 0x7fffffu));
}

// What an R8_UNORM texel returns after a store of `value`: the store clamps
// to [0, 1] (a NaN stores 0) and rounds value * 255 to the nearest code. The
// product is taken on the float's integer mantissa, where it is exact: a
// float multiply rounds it first and can carry a value just under a half up
// to the next code.
float ffxUnorm8(float value)
{
    if (!(value > 0.0)) { return 0.0; }
    if (value >= 1.0) { return 1.0; }
    let bits = asuint(value);
    // value = mantissa * 2^-shift, with shift at least 24 below 1.
    let shift = 150u - (bits >> 23u);
    // Under 2^-9 (subnormals among them) the product is under a half.
    if (shift > 32u) { return 0.0; }
    let product = ((bits & 0x7fffffu) | 0x800000u) * 255u;
    if (shift == 32u) { return ffxUnorm8Value(product >> 31u); }
    return ffxUnorm8Value((product >> shift) + ((product >> (shift - 1u)) & 1u));
}
