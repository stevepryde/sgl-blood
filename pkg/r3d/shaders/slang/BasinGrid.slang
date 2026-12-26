// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
[[vk::binding(0, 7)]] StructuredBuffer<uint> sgl_sizes;
struct OceanSample { float3 displacement; float3 normal; float2 slope; float folding; float foam;};

struct OceanHeader { float4 tile; float4 eye; uint4 options;};
struct OceanCell { float4 displacement; float4 gradient;};

// At a grid vertex, combine (height, -dh/dx, -dh/dz, foam) from both
// sources. edge is the distance to an open rim in cells, negative outside.
// A two-cell transition leaves a full interval between endpoint samples.
// Negative shore denotes no mask. Never extrapolate a cliff offshore.
float4 sgl_water_wave(float4 local, float4 sea, float edge, float shore, float spacing) {
    let influence=smoothstep(.5,2.5,edge);
    let wet=select(shore>=0., smoothstep(0.,2.*spacing,shore), 1.);
    let damping=lerp(1.,wet,influence);
    let breaker=select(shore>0., influence*(1.-wet), 0.);
    let foam=max(breaker,max(local.w*influence,sea.w)*damping);
    return float4((sea.xyz+local.xyz*influence)*damping,foam);
}
// One instantiation per physical binding. Only the generated accessors
// see it. Both axes wrap, including the neighbour across the tile edge.
OceanCell basin_sea_mix(OceanCell a,OceanCell b,float t) {
    return OceanCell(lerp(a.displacement,b.displacement,t),lerp(a.gradient,b.gradient,t));
}

OceanCell basin_sea_bilinear(uint start, uint2 cell, float2 t) {
    let next = (cell+1u) % 64u;
    let top = start+cell.y*64u;
    let bottom = start+next.y*64u;
    return basin_sea_mix(
        basin_sea_mix(seaCell(top+cell.x),seaCell(top+next.x),t.x),
        basin_sea_mix(seaCell(bottom+cell.x),seaCell(bottom+next.x),t.x),t.y);
}

OceanSample basin_sea_sample(float3 p, float spacing) {
    let up = float3(0.,1.,0.);
    if (basin_seaCount() == 1u) {
        return OceanSample(float3(0),up,float2(0),0.,0.);
    }
    let tile = basin_sea[0];
    let eye = basin_sea[1];
    let options = asuint(basin_sea[2]);
    // Project the transverse pixel interval onto the rest plane by
    // dividing by |ray.y|. A horizontal ray has no finite footprint.
    var pixel = eye.w;
    if (options.z != 0u) {
        let ray = p-eye.xyz;
        pixel = select(ray.y!=0., dot(ray,ray)*eye.w/max(abs(ray.y),1e-10), tile.z);
    }
    let interval = max(pixel,spacing);
    var period = tile.z;
    var displacement = float4(0);
    var gradient = float4(0);
    // Expand the fixed band count at composition. The waterline DDA
    // can call this for each vertex without a nested traversal.
        {
        let band=0u;
        let wavelength=period/8.;
        if (band<options.x && 2.*interval<wavelength) {
            let weight = 1.-smoothstep(0.25,0.5,interval/wavelength);
            let at = frac((p.xz+tile.xy)/period)*64.;
            let cell = uint2(at) % 64u;
            let value = basin_sea_bilinear(band*(64u*64u),cell,frac(at));
            displacement += weight*value.displacement;
            gradient += weight*value.gradient;
        }
        period/=4.;
    }
    {
        let band=1u;
        let wavelength=period/8.;
        if (band<options.x && 2.*interval<wavelength) {
            let weight = 1.-smoothstep(0.25,0.5,interval/wavelength);
            let at = frac((p.xz+tile.xy)/period)*64.;
            let cell = uint2(at) % 64u;
            let value = basin_sea_bilinear(band*(64u*64u),cell,frac(at));
            displacement += weight*value.displacement;
            gradient += weight*value.gradient;
        }
        period/=4.;
    }
    {
        let band=2u;
        let wavelength=period/8.;
        if (band<options.x && 2.*interval<wavelength) {
            let weight = 1.-smoothstep(0.25,0.5,interval/wavelength);
            let at = frac((p.xz+tile.xy)/period)*64.;
            let cell = uint2(at) % 64u;
            let value = basin_sea_bilinear(band*(64u*64u),cell,frac(at));
            displacement += weight*value.displacement;
            gradient += weight*value.gradient;
        }
        period/=4.;
    }
    {
        let band=3u;
        let wavelength=period/8.;
        if (band<options.x && 2.*interval<wavelength) {
            let weight = 1.-smoothstep(0.25,0.5,interval/wavelength);
            let at = frac((p.xz+tile.xy)/period)*64.;
            let cell = uint2(at) % 64u;
            let value = basin_sea_bilinear(band*(64u*64u),cell,frac(at));
            displacement += weight*value.displacement;
            gradient += weight*value.gradient;
        }
        period/=4.;
    }

    // Wicked Engine 4323a33 shaders/oceanUpdateGradientFoldingCS.hlsl
    // (MIT, ../../LICENSE-wicked.txt), using summed analytic derivatives.
    let tx = float3(1.+gradient.y,displacement.w,gradient.z);
    let tz = float3(gradient.z,gradient.x,1.+gradient.w);
    let area = cross(tz,tx);
    let fold = max(1.-area.y,0.);
    var normal = up;
    if (area.y > 0. && dot(area,area) > 1e-12) {
        normal = normalize(area);
    }
    var foam = 0.;
    if (options.y != 0u) {
        foam = smoothstep(0.5,1.,fold);
    }
    let offset = displacement.xyz * min(1.,tile.w/max(length(displacement.xyz),1e-10));
    return OceanSample(offset,normal,float2(displacement.w,gradient.x),fold,foam);
}
// Match material_vertex at all three vertices, including the spectrum's
// footprint at rest. The top is a height field, with no horizontal chop.
[[vk::binding(14, 0)]] StructuredBuffer<float4> basin_sea;
[[vk::binding(15, 0)]] Texture2D<float4> basin_shore;

float4 wave_vertex(float2 cell) {
    var sea=float4(0.);
    if ((basin.flags&4u)!=0u) {
        let xz=basin.grid_origin+(cell+.5)*basin.spacing;
        let sampleValue=basin_sea_sample(float3(xz.x,basin.high.y,xz.y),basin.spacing);
        sea=float4(sampleValue.displacement.y,-sampleValue.slope,sampleValue.foam);
    }
    if (basin.side==0u) {return sea;}
    let sides=float4(cell+.5,float(basin.side)-.5-cell).xzyw;
    let open=select((uint4(basin.flags)&uint4(16u,32u,64u,128u))!=uint4(0u), sides, float4(3.));
    let edge=min(min(open.x,open.y),min(open.z,open.w));
    if (edge<=.5) {return sea;}
    let p=uint2(clamp(cell,float2(0.),float2(float(basin.side-1u))));
    let local=waves[p.x+basin.side*p.y];
    var shore=-1.;
    if ((basin.flags&8u)!=0u) {
        shore=basin_shore[p].x;
    }
    return sgl_water_wave(local,sea,edge,shore,basin.spacing);
}

float2 grid_cell(float2 xz) {
    return (xz-basin.grid_origin)/basin.spacing-.5;
}

struct Wave {
    float height;
    float3 normal;
    float foam;
};
float3 vertex_normal(float4 wave) {
    return normalize(float3(wave.y,1.,wave.z));
}
Wave wave_at(float3 world) {
    if (basin.spacing==0.) {return Wave(0.,float3(0.,1.,0.),0.);}
    let cell=grid_cell(world.xz);
    let first=floor(cell);
    let f=cell-first;
    let upper=f.x+f.y>1.;
    let a=wave_vertex(select(upper, first+1., first));
    let b=wave_vertex(first+float2(1.,0.));
    let c=wave_vertex(first+float2(0.,1.));
    let weights=select(upper, float3(f.x+f.y-1.,1.-f.yx), float3(1.-f.x-f.y,f));
    let values=a.xw*weights.x+b.xw*weights.y+c.xw*weights.z;
    // material_shaded_vertex normalizes before raster interpolation.
    let normal=vertex_normal(a)*weights.x+vertex_normal(b)*weights.y+vertex_normal(c)*weights.z;
    return Wave(values.x,normalize(normal),values.y);
}

OceanCell seaCell(uint i) { return OceanCell(basin_sea[3+2*i],basin_sea[4+2*i]); }

uint basin_seaCount() {
 __target_switch {
  case metal: return sgl_sizes[0] > 48u ? (sgl_sizes[0] - 48u) / 32u : 0u;
  default:
   uint count, stride;
   basin_sea.GetDimensions(count, stride);
   return count > 3u ? (count - 3u) / 2u : 0u;
 }
}
