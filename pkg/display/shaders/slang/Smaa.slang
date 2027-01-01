// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
#include <sgl/color_space.slang>
#include "PostDither.slang"

// Copyright (C) 2013 Jorge Jimenez (jorge@iryoku.com)
// Copyright (C) 2013 Jose I. Echevarria (joseignacioechevarria@gmail.com)
// Copyright (C) 2013 Belen Masia (bmasia@unizar.es)
// Copyright (C) 2013 Fernando Navarro (fernandn@microsoft.com)
// Copyright (C) 2013 Diego Gutierrez (diegog@unizar.es)
//
// Permission is hereby granted, free of charge, to any person obtaining a copy
// this software and associated documentation files (the "Software"), to deal in
// the Software without restriction, including without limitation the rights to
// use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies of
// the Software, and to permit persons to whom the Software is furnished to do so,
// subject to the following conditions:
//
// The above copyright notice and this permission notice shall be included in all
// copies or substantial portions of the Software. As clarification, there is no
// requirement that the copyright notice and permission be included in binary
// distributions of the Software.
//
// THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
// IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY, FITNESS
// FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR
// COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER
// IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN
// CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.
// SMAA 1x, color edge detection, at the preset the pipeline constants set.
// Port of Three.js SMAANode.js (SMAA 1x Medium), with SMAA.hlsl's own search
// table addressing (SMAASearchLength), edge mask (usage note 9) and two-sided
// SMAANeighborhoodBlendingPS in place of Three's. The presets are SMAA.hlsl's
// (iryoku/smaa 27fad0b, SMAA_PRESET_*): each one's threshold and search
// steps, and for High and Ultra its diagonal and corner detection
// (SMAADecodeDiagBilinearAccess, SMAASearchDiag1 and 2, SMAAAreaDiag,
// SMAACalculateDiagWeights, SMAADetectHorizontalCornerPattern and
// SMAADetectVerticalCornerPattern), translated with Bevy 9d12036's WGSL port
// of them (crates/bevy_anti_alias/src/smaa/smaa.wesl, MIT OR Apache-2.0,
// ../../LICENSE-bevy.txt) as a guide. Changes: SMAA 1x's zero subsample
// offsets are left out, and the corners take Three's search ends and
// distances, rounded as SMAA.hlsl rounds its own; the input is tone-mapped,
// display-linear colour, whose sRGB encoding edges are detected on
// (`encoded`) and which blending mixes linearly, as SMAA.hlsl asks of its
// colour input; and where SMAA's is the frame's last pass, blending
// writes the output, with its transfer and dither (`blend_direct`,
// dither.wgsl; D-175). Local contrast keeps SMAAColorEdgeDetectionPS's centre-to-
// left-left/top-top pairs (iryoku/smaa 27fad0b, SMAA.hlsl), as Three does.
// SMAALumaEdgeDetectionPS instead compares each neighbour with its next one;
// that luma-specific arithmetic does not belong in this colour detector.
// Copyright and permission notices: ../../LICENSE-three.txt and ../../LICENSE-smaa.txt.

// SMAA_THRESHOLD and SMAA_MAX_SEARCH_STEPS; diagonal and corner detection
// run where SMAA_DISABLE_DIAG_DETECTION and SMAA_DISABLE_CORNER_DETECTION
// are not defined, with SMAA_MAX_SEARCH_STEPS_DIAG and SMAA_CORNER_ROUNDING.
[[vk::constant_id(0)]] const float SMAA_THRESHOLD = 0.1;
[[vk::constant_id(1)]] const int SMAA_MAX_SEARCH_STEPS = 16;
[[vk::constant_id(2)]] const bool SMAA_DIAG_DETECTION = false;
[[vk::constant_id(3)]] const int SMAA_MAX_SEARCH_STEPS_DIAG = 16;
[[vk::constant_id(4)]] const bool SMAA_CORNER_DETECTION = false;
[[vk::constant_id(5)]] const float SMAA_CORNER_ROUNDING = 25.0;
[[vk::binding(0, 0)]] Texture2D<float4> source;
[[vk::binding(1, 0)]] SamplerState linear_sampler;
[[vk::binding(2, 0)]] Texture2D<float4> edges;
[[vk::binding(3, 0)]] Texture2D<float4> area;
[[vk::binding(4, 0)]] Texture2D<float4> search;
[[vk::binding(5, 0)]] SamplerState point_sampler;
[[vk::binding(6, 0)]] Texture2D<float4> weights;
[[vk::binding(7, 0)]] ConstantBuffer<float2> inverse_size;

struct Varyings {
    float4 position : SV_Position;
    float2 uv : TEXCOORD0;
    float4 o0 : TEXCOORD1;
    float4 o1 : TEXCOORD2;
    float4 o2 : TEXCOORD3;
    float2 pixel : TEXCOORD4;
};
Varyings fullscreen(uint index) {
    // Same triangle and UVs as Three's QuadGeometry. Offsets must be computed
    // before interpolation: recomputing them per fragment changes searches at
    // discontinuous edges, even when the expressions are algebraically equal.
    float2 corners[3] = {float2(0.0,-1.0),float2(0.0,1.0),float2(2.0,1.0)};
    let uv = corners[index];
    Varyings outValue = {};
    outValue.position = float4(uv * float2(2.0,-2.0) + float2(-1.0,1.0),0.0,1.0);
    outValue.uv = uv;
    outValue.pixel = uv / inverse_size;
    return outValue;
}
[shader("vertex")]
Varyings detect_vertex(uint index : SV_VertexID) {
    var outValue = fullscreen(index);
    outValue.o0 = outValue.uv.xyxy + inverse_size.xyxy * float4(-1.0,0.0,0.0,-1.0);
    outValue.o1 = outValue.uv.xyxy + inverse_size.xyxy * float4(1.0,0.0,0.0,1.0);
    outValue.o2 = outValue.uv.xyxy + inverse_size.xyxy * float4(-2.0,0.0,0.0,-2.0);
    return outValue;
}
[shader("vertex")]
Varyings calculate_vertex(uint index : SV_VertexID) {
    var outValue = fullscreen(index);
    outValue.o0 = outValue.uv.xyxy + inverse_size.xyxy * float4(-0.25,-0.125,1.25,-0.125);
    outValue.o1 = outValue.uv.xyxy + inverse_size.xyxy * float4(-0.125,-0.25,-0.125,1.25);
    outValue.o2 = float4(outValue.o0.xz,outValue.o1.yw) + (float4(-2.0,2.0,-2.0,2.0)*inverse_size.xxyy)*float(SMAA_MAX_SEARCH_STEPS);
    return outValue;
}
[shader("vertex")]
Varyings blend_vertex(uint index : SV_VertexID) {
    var outValue = fullscreen(index);
    outValue.o1 = outValue.uv.xyxy + inverse_size.xyxy * float4(1.0,0.0,0.0,1.0);
    return outValue;
}
float4 color(float2 uv) {
    return source.SampleLevel(linear_sampler, uv, 0.0);
}
// The source is tone-mapped, display-linear colour, which blending mixes;
// edges are detected on its sRGB encoding, the gamma-space colour SMAA.hlsl's
// thresholds are for (SMAAColorEdgeDetectionPS), as Godot's SMAA detects on
// its tone mapper's sRGB output.
float3 encoded(float2 uv) {
    return linear_to_srgb(max(color(uv).rgb, float3(0.0)));
}
float2 edge(float2 uv) {
    return edges.SampleLevel(linear_sampler, uv, 0.0).rg;
}
float difference(float3 a, float3 b) {
    let d = abs(a-b);
    return max(d.r, max(d.g,d.b));
}
[shader("fragment")]
float2 detect(Varyings v) : SV_Target0 {
    let uv = v.uv;
    let c = encoded(uv);
    let d = float2(difference(c, encoded(v.o0.xy)),
                      difference(c, encoded(v.o0.zw)));
    var e = step(float2(SMAA_THRESHOLD), d);
    // A pixel without an edge keeps the cleared target and is left out of
    // the pass's stencil mark, so `calculate` does not run on it (SMAA.hlsl
    // usage note 9; its SMAAColorEdgeDetectionPS discards here).
    if (dot(e,float2(1.0)) == 0.0) { discard; }
    let right = difference(c,encoded(v.o1.xy));
    let bottom = difference(c,encoded(v.o1.zw));
    let left2 = difference(c,encoded(v.o2.xy));
    let top2 = difference(c,encoded(v.o2.zw));
    let largest = max(max(d.x,d.y),max(max(right,bottom),max(left2,top2)));
    e *= step(float2(0.5*largest),d);
    return e;
}
// SMAASearchLength for the uncropped 66x33 table: how far a search's last
// step went (0, 1 or 2 pixels), from the edges `e` it fetched. The fetch
// takes 33 values each way, texel 32 * e; the left searches' table is the
// left half (`bias` 0) and the right searches' the right (`bias` 0.5). The
// texel's centre is addressed, as SMAA.hlsl's scale and bias do: Three's
// `bias + e.x * 0.5` puts a left search's `e.x` of 1, crossing edges at all
// four fetched texels, on the boundary with the right half, whose first
// texel a point sampler then returns.
static const float2 SEARCH_SIZE = float2(66.0, 33.0);
float search_length(float2 e, float bias) {
    let texel = float2(bias * SEARCH_SIZE.x, 0.0) + 32.0 * e + 0.5;
    return 255.0 * search.SampleLevel(point_sampler, texel / SEARCH_SIZE, 0.0).r;
}
// Keep upstream arithmetic sequencing; collecting these corrections changes
// subtexel lookup rounding and can flip the final neighborhood direction.
// Explicit fma preserves Three WebGPU's final correction and prevents the
// Metal compiler from reassociating px * 255 * the atlas sample differently.
float search_left(float2 start, float end, float2 px) {
    var coord = start;
    var e = float2(0.0,1.0);
    for(var i=0; i<SMAA_MAX_SEARCH_STEPS; i++) {
        e = edge(coord);
        coord = coord - float2(2.0,0.0) * px;
        if (coord.x<=end || e.g<=0.8281 || e.r!=0.0) { break; }
    }
    coord.x += 0.25 * px.x;
    coord.x += px.x;
    coord.x += 2.0 * px.x;
    coord.x = fma(-px.x,search_length(e,0.0),coord.x);
    return coord.x;
}
float search_right(float2 start, float end, float2 px) {
    var coord = start;
    var e = float2(0.0,1.0);
    for(var i=0; i<SMAA_MAX_SEARCH_STEPS; i++) {
        e = edge(coord);
        coord = coord + float2(2.0,0.0) * px;
        if (coord.x>=end || e.g<=0.8281 || e.r!=0.0) { break; }
    }
    coord.x -= 0.25 * px.x;
    coord.x -= px.x;
    coord.x -= 2.0 * px.x;
    coord.x = fma(px.x,search_length(e,0.5),coord.x);
    return coord.x;
}
float search_up(float2 start, float end, float2 px) {
    var coord = start;
    var e = float2(1.0,0.0);
    for(var i=0; i<SMAA_MAX_SEARCH_STEPS; i++) {
        e = edge(coord);
        coord = coord + float2(0.0,-2.0) * px;
        if (coord.y<=end || e.r<=0.8281 || e.g!=0.0) { break; }
    }
    coord.y += 0.25 * px.y;
    coord.y += px.y;
    coord.y += 2.0 * px.y;
    coord.y = fma(-px.y,search_length(e.gr,0.0),coord.y);
    return coord.y;
}
float search_down(float2 start, float end, float2 px) {
    var coord = start;
    var e = float2(1.0,0.0);
    for(var i=0; i<SMAA_MAX_SEARCH_STEPS; i++) {
        e = edge(coord);
        coord = coord - float2(0.0,-2.0) * px;
        if (coord.y>=end || e.r<=0.8281 || e.g!=0.0) { break; }
    }
    coord.y -= 0.25 * px.y;
    coord.y -= px.y;
    coord.y -= 2.0 * px.y;
    coord.y = fma(px.y,search_length(e.gr,0.5),coord.y);
    return coord.y;
}
float2 round_even(float2 v) {
    __target_switch {
    case metal: __intrinsic_asm "rint($0)";
    default: return round(v);
    }
}
float4 round_even(float4 v) {
    __target_switch {
    case metal: __intrinsic_asm "rint($0)";
    default: return round(v);
    }
}
float2 area_weight(float2 distance, float e1, float e2) {
    // SMAA 1x uses subpixel index zero. The full upstream atlas is retained.
    let pixel = float2(1.0/160.0,1.0/560.0);
    let coord = pixel*(16.0*round_even(4.0*float2(e1,e2))+distance)+0.5*pixel;
    return area.SampleLevel(linear_sampler, coord, 0.0).rg;
}
// SMAADecodeDiagBilinearAccess: the two edges a bilinear fetch at a 0.25
// offset blends, red to 0.25 or 1 and green to 0.75 or 1, as 0 or 1.
float2 decode_diag_bilinear_access_2(float2 blended) {
    var e = blended;
    e.r = e.r * abs(5.0 * e.r - 5.0 * 0.75);
    return round_even(e);
}
float4 decode_diag_bilinear_access_4(float4 blended) {
    var e = blended;
    let rb = e.rb * abs(5.0 * e.rb - 5.0 * 0.75);
    e.r = rb.x;
    e.b = rb.y;
    return round_even(e);
}
// SMAASearchDiag1: steps along `dir` while both edges continue the line;
// returns the steps taken and whether the last fetch held both, and the
// last fetch's edges in `e`.
float2 search_diag_1(float2 uv, float2 dir, inout float2 e) {
    var coord = float4(uv, -1.0, 1.0);
    let t = float3(inverse_size, 1.0);
    while (coord.z < float(SMAA_MAX_SEARCH_STEPS_DIAG - 1) && coord.w > 0.9) {
        coord = float4(t * float3(dir, 1.0) + coord.xyz, coord.w);
        e = edge(coord.xy);
        coord.w = dot(e, float2(0.5));
    }
    return coord.zw;
}
// SMAASearchDiag2: as search_diag_1 for the other diagonal, fetching the
// pixel's top edge and its right neighbour's left edge in one bilinear
// access.
float2 search_diag_2(float2 uv, float2 dir, inout float2 e) {
    var coord = float4(uv, -1.0, 1.0);
    coord.x += 0.25 * inverse_size.x;
    let t = float3(inverse_size, 1.0);
    while (coord.z < float(SMAA_MAX_SEARCH_STEPS_DIAG - 1) && coord.w > 0.9) {
        coord = float4(t * float3(dir, 1.0) + coord.xyz, coord.w);
        e = decode_diag_bilinear_access_2(edge(coord.xy));
        coord.w = dot(e, float2(0.5));
    }
    return coord.zw;
}
// SMAAAreaDiag: the areas for a diagonal of `distance` with crossing edges
// `e`, from the atlas's diagonal half (SMAA_AREATEX_MAX_DISTANCE_DIAG 20).
float2 area_diag(float2 distance, float2 e) {
    let pixel = float2(1.0/160.0,1.0/560.0);
    var coord = pixel*(20.0*e+distance)+0.5*pixel;
    coord.x += 0.5;
    return area.SampleLevel(linear_sampler, coord, 0.0).rg;
}
// SMAACalculateDiagWeights: the weights of the diagonal lines through a
// pixel with edge `e` at its north.
float2 calculate_diag_weights(float2 uv, float2 e) {
    let px = inverse_size;
    var weights = float2(0.0);
    var d = float4(0.0);
    var end = float2(0.0);
    if (e.r > 0.0) {
        let xz = search_diag_1(uv, float2(-1.0, 1.0), end);
        d.x = xz.x + float(end.y > 0.9);
        d.z = xz.y;
    }
    let yw = search_diag_1(uv, float2(1.0, -1.0), end);
    d.y = yw.x;
    d.w = yw.y;
    if (d.x + d.y > 2.0) {
        // The crossing edges, two at a time.
        let coords = float4(-d.x + 0.25, d.x, d.y, -d.y - 0.25) * px.xyxy + uv.xyxy;
        let c = decode_diag_bilinear_access_4(float4(
            edges.SampleLevel(linear_sampler, coords.xy, 0.0, int2(-1, 0)).rg,
            edges.SampleLevel(linear_sampler, coords.zw, 0.0, int2(1, 0)).rg)).yxwz;
        // Each side's crossing edges as one value, none where the line's
        // end was not found.
        let cc = select(d.zw >= float2(0.9), float2(0.0), 2.0 * c.xz + c.yw);
        weights += area_diag(d.xy, cc);
    }
    let xz = search_diag_2(uv, float2(-1.0, -1.0), end);
    d.x = xz.x;
    d.z = xz.y;
    if (edges.SampleLevel(linear_sampler, uv, 0.0, int2(1, 0)).r > 0.0) {
        let yw = search_diag_2(uv, float2(1.0, 1.0), end);
        d.y = yw.x + float(end.y > 0.9);
        d.w = yw.y;
    } else {
        d.y = 0.0;
        d.w = 0.0;
    }
    if (d.x + d.y > 2.0) {
        let coords = float4(-d.x, -d.x, d.y, d.y) * px.xyxy + uv.xyxy;
        let c = float4(
            edges.SampleLevel(linear_sampler, coords.xy, 0.0, int2(-1, 0)).g,
            edges.SampleLevel(linear_sampler, coords.xy, 0.0, int2(0, -1)).r,
            edges.SampleLevel(linear_sampler, coords.zw, 0.0, int2(1, 0)).gr);
        let cc = select(d.zw >= float2(0.9), float2(0.0), 2.0 * c.xz + c.yw);
        weights += area_diag(d.xy, cc).gr;
    }
    return weights;
}
// SMAADetectHorizontalCornerPattern: less blending at a horizontal line's
// sharp corners, at its ends `coords` (left in xy, right in zw), `d` pixels
// away.
float2 detect_horizontal_corner_pattern(float2 weights, float4 coords, float2 d) {
    let left_right = step(d.xy, d.yx);
    // Less for pixels in the centre of a line.
    let rounding = (1.0 - SMAA_CORNER_ROUNDING / 100.0) * left_right / (left_right.x + left_right.y);
    var factor = float2(1.0);
    factor.x -= rounding.x * edges.SampleLevel(linear_sampler, coords.xy, 0.0, int2(0, 1)).r;
    factor.x -= rounding.y * edges.SampleLevel(linear_sampler, coords.zw, 0.0, int2(1, 1)).r;
    factor.y -= rounding.x * edges.SampleLevel(linear_sampler, coords.xy, 0.0, int2(0, -2)).r;
    factor.y -= rounding.y * edges.SampleLevel(linear_sampler, coords.zw, 0.0, int2(1, -2)).r;
    return weights * saturate(factor);
}
// SMAADetectVerticalCornerPattern: as detect_horizontal_corner_pattern for
// a vertical line, top in xy and bottom in zw.
float2 detect_vertical_corner_pattern(float2 weights, float4 coords, float2 d) {
    let left_right = step(d.xy, d.yx);
    let rounding = (1.0 - SMAA_CORNER_ROUNDING / 100.0) * left_right / (left_right.x + left_right.y);
    var factor = float2(1.0);
    factor.x -= rounding.x * edges.SampleLevel(linear_sampler, coords.xy, 0.0, int2(1, 0)).g;
    factor.x -= rounding.y * edges.SampleLevel(linear_sampler, coords.zw, 0.0, int2(1, 1)).g;
    factor.y -= rounding.x * edges.SampleLevel(linear_sampler, coords.xy, 0.0, int2(-2, 0)).g;
    factor.y -= rounding.y * edges.SampleLevel(linear_sampler, coords.zw, 0.0, int2(-2, 1)).g;
    return weights * saturate(factor);
}
[shader("fragment")]
float4 calculate(Varyings v) : SV_Target0 {
    let px = inverse_size;
    let uv = v.uv;
    let e = edge(uv);
    let o0 = v.o0;
    let o1 = v.o1;
    let ends = v.o2;
    var w = float4(0.0);
    if (e.g>0.0) {
        if (SMAA_DIAG_DETECTION) {
            // Diagonals have north and west edges, so the north finds them;
            // a diagonal takes priority over horizontal and vertical lines.
            let diagonal = calculate_diag_weights(uv, e);
            if (diagonal.r + diagonal.g != 0.0) {
                return float4(diagonal, 0.0, 0.0);
            }
        }
        let left = search_left(o0.xy,ends.x,px);
        let right = search_right(o0.zw,ends.y,px);
        let e1 = edge(float2(left,o1.y)).r;
        let e2 = edge(float2(right+px.x,o1.y)).r;
        let d = abs(float2(left,right)/px.x-v.pixel.x);
        let a = area_weight(sqrt(d),e1,e2);
        w = float4(a,w.ba);
        if (SMAA_CORNER_DETECTION) {
            w = float4(detect_horizontal_corner_pattern(w.rg, float4(left, uv.y, right, uv.y), round_even(d)), w.ba);
        }
    }
    if (e.r>0.0) {
        let up = search_up(o1.xy,ends.z,px);
        let down = search_down(o1.zw,ends.w,px);
        let e1 = edge(float2(o0.x,up)).g;
        let e2 = edge(float2(o0.x,down+px.y)).g;
        let d = abs(float2(up,down)/px.y-v.pixel.y);
        let a = area_weight(sqrt(d),e1,e2);
        w = float4(w.rg,a);
        if (SMAA_CORNER_DETECTION) {
            w = float4(w.rg, detect_vertical_corner_pattern(w.ba, float4(uv.x, up, uv.x, down), round_even(d)));
        }
    }
    return w;
}
// SMAANeighborhoodBlendingPS (SMAA.hlsl, iryoku/smaa 27fad0b): a pixel
// crossed by a line on each of two opposite sides takes from both
// neighbours, each by its own weight and in proportion to it, where Three's
// blend (SMAA 2.7's) took from the heavier side alone. Each of the two
// fetches is offset from the pixel's centre by its weight, so the linear
// sampler mixes the pixel with that neighbour.
float4 blended(Varyings v) {
    let px = inverse_size;
    let uv = v.uv;
    let center = weights.SampleLevel(linear_sampler, uv, 0.0);
    // Toward the right, below, the left and above.
    let a = float4(weights.SampleLevel(linear_sampler, v.o1.xy, 0.0).a,
        weights.SampleLevel(linear_sampler, v.o1.zw, 0.0).g,
        center.b,center.r);
    if (dot(a,float4(1.0))<0.00001) { return color(uv); }
    // The axis holding the heaviest weight.
    let horizontal = max(a.x,a.z)>max(a.y,a.w);
    let offset = select(horizontal, float4(a.x,0.0,a.z,0.0), float4(0.0,a.y,0.0,a.w));
    var share = select(horizontal, a.xz, a.yw);
    share /= dot(share,float2(1.0));
    let coord = offset*float4(px,-px)+uv.xyxy;
    return share.x*color(coord.xy)+share.y*color(coord.zw);
}
// Into SMAA's own target, which a later pass resamples, upscales or
// sharpens to the output.
[shader("fragment")]
float4 blend(Varyings v) : SV_Target0 {
    return blended(v);
}
// To the output, where the scene is at its size and nothing follows SMAA:
// as the tone map's resample of SMAA's own target wrote it there texel for
// texel (present_rounded), without that target or pass.
[shader("fragment")]
float4 blend_direct(Varyings v) : SV_Target0 {
    return present_rounded(blended(v).rgb, v.position.xy);
}
