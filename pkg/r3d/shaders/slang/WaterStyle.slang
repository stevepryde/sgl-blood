// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
// Adapted from Wobble FX Stylized Water (stylized-water/docs/surface.mjs and pond.mjs),
// revision 2b83681fc08ff58f6e9cf44ef2aee468f93d354f.
// Copyright (c) 2026 dxu (MIT License; see ../../LICENSE-wobble-fx.txt).
// Hash adapted from "Hash without Sine" by David Hoskins, Copyright (c) 2014 (MIT License).
// See ../../LICENSE-hash-without-sine.txt.
// Changed: translated to Slang, basin-local coordinates, analytical ray-projected pixel
// footprint for WebGPU uniform control flow, named compile-time loop bounds (AR-12),
// and integration into SGL3D's linear HDR waterline resolve.

static const uint BASIN_STYLIZED=256u;
static const uint BASIN_STYLE_CHANGED=512u;

// Compile-time loop caps (AR-12): 3x3 Voronoi neighborhood, 3 sparkle octaves,
// 4 cover grit octaves, and 6 parallax crack-wall steps.
static const int WATER_STYLE_CELL_RADIUS=1;
static const uint WATER_STYLE_SPARK_OCTAVES=3u;
static const uint WATER_STYLE_GRIT_OCTAVES=4u;
static const uint WATER_STYLE_WALL_STEPS=6u;

struct WaterStyle {
 float3 surface_color;
 float transmission;
 float3 foam_color;
 float reflection_strength;
 float3 caustic_color;
 float surface_caustics;
 float3 caustic_core_color;
 float caustic_jitter;
 float3 caustic_under_color;
 float caustic_strength;
 float3 contour_color;
 float contour_lines;
 float3 emission_color;
 float emission;
 float3 cover_color;
 float floating_cover;
 float depth_bands;
 float flow_speed;
 float foam_emission;
 float foam_cutout;
 float caustic_scale;
 float caustic_sharpness;
 float caustic_glow;
 float caustic_spread;
 float caustic_warp;
 float caustic_roughness;
 float caustic_turn_radians;
 float caustic_base;
 float caustic_patches;
 float caustic_fine;
 float caustic_cutout;
 float caustic_under;
 float caustic_walls;
 float caustic_under_depth;
 float cell_plates;
 float contour_step;
 float contour_taper;
 float contour_highlight;
 float ripple_paint;
 float ripple_softness;
 float ripple_reach;
 float ripple_sparkle;
 float cover_scale;
 float cover_roughness;
 float cover_stretch;
 float cover_pieces;
 float cover_split;
 float cover_sheen;
};

[[vk::binding(16, 0)]] ConstantBuffer<WaterStyle> style;

float2 water_style_hash(float2 p) {
 var q=frac(p.xyx*float3(0.1031,0.11369,0.13787));
 q+=dot(q,q.yzx+float3(19.19));
 return frac((q.xx+q.yz)*q.zy);
}

float water_style_noise(float2 p) {
 let i=floor(p);
 let s=smoothstep(float2(0.),float2(1.),frac(p));
 let a=water_style_hash(i).x;
 let b=water_style_hash(i+float2(1.,0.)).x;
 let c=water_style_hash(i+float2(0.,1.)).x;
 let d=water_style_hash(i+float2(1.,1.)).x;
 return lerp(lerp(a,b,s.x),lerp(c,d,s.x),s.y);
}

float2 water_style_drift(float clock) {
 return float2(0.052,-0.067)*clock;
}

// Nearest Voronoi cell ID (xy) and distance to the cell border (z).
float3 water_style_cell_edge(float2 p,float jitter,float clock) {
 let g=floor(p);
 let w=frac(p);
 var near=float2(0.);
 var least=8.;
 var next=8.;
 for(var j=-WATER_STYLE_CELL_RADIUS;j<=WATER_STYLE_CELL_RADIUS;j++){
  for(var i=-WATER_STYLE_CELL_RADIUS;i<=WATER_STYLE_CELL_RADIUS;i++){
   let cell=float2(float(i),float(j));
   let phase=6.2831853*water_style_hash(g+cell);
   let d=cell+0.5+jitter*sin(phase+clock*0.63)-w;
   let l=dot(d,d);
   if (l<least) {
    next=least;
    least=l;
    near=g+cell;
   } else {
    next=min(next,l);
   }
  }
 }
 return float3(near,sqrt(next)-sqrt(least));
}

float water_style_caustic(float2 p,float clock,float cell_pixel) {
 let h=water_style_cell_edge(p,style.caustic_jitter,clock).z;
 let dh=max(1e-4,1.4142136*cell_pixel);
 let sharp=lerp(style.caustic_sharpness,min(style.caustic_sharpness,0.85/dh),style.surface_caustics);
 return exp(-sharp*h)+style.caustic_glow*exp(-style.caustic_spread*h);
}

float2 water_style_meander(float2 q_in,float clock,float pixel_footprint) {
 var q=q_in;
 if (style.caustic_turn_radians!=0.) {
  let c=cos(style.caustic_turn_radians);
  let s=sin(style.caustic_turn_radians);
  q=float2(c*q.x-s*q.y,s*q.x+c*q.y);
 }
 if (style.caustic_roughness>0.) {
  let seen=float2(1.)-smoothstep(float2(0.012,0.0045),float2(0.035,0.013),float2(pixel_footprint));
  let coarse=float2(water_style_noise(q*11.),water_style_noise(q*11.+31.))-0.5;
  let fine=float2(water_style_noise(q*31.+7.),water_style_noise(q*31.+53.))-0.5;
  q+=style.caustic_roughness*(0.055*seen.x*coarse+0.03*seen.y*fine);
 }
 if (style.caustic_warp>0.) {
  let n=float2(water_style_noise(3.7*q-0.2*clock),water_style_noise(4.1*q+0.11*clock))-0.5;
  q+=style.caustic_warp*(0.088*n+0.037*sin(q.yx*8.+float2(0.7,-0.54)*clock)+0.012*sin(q.yx*16.-0.56*clock));
 }
 return q;
}

float water_style_light_lines(float2 q,float clock,float pixel_footprint) {
 let drift=water_style_drift(clock);
 let cell_pixel=pixel_footprint*style.caustic_scale;
 var stripe=water_style_caustic(q*style.caustic_scale+drift,clock,cell_pixel)
  *(style.caustic_base+style.caustic_patches*water_style_noise(q*2.+0.19*clock));
 if (style.caustic_fine>0.) {
  let fine_scale=style.caustic_scale*2.63;
  let fine_pixel=pixel_footprint*fine_scale;
  let seen=1.-smoothstep(0.10,0.34,fine_pixel);
  let fine=q*fine_scale+drift+4.7;
  stripe=max(stripe,style.caustic_fine*seen*water_style_caustic(fine,clock,fine_pixel)*1.5*smoothstep(0.42,0.78,water_style_noise(q*1.7+9.)));
 }
 return stripe*style.caustic_strength;
}

float water_style_cut(float value,float pixel_footprint,float scale) {
 let soft=clamp(0.02+0.35*pixel_footprint*scale,0.02,0.25);
 return smoothstep(0.5-soft,0.5+soft,value);
}

float water_style_billow(float2 p) {
 return 0.5*water_style_noise(p)
  +0.27*water_style_noise(p*2.1+5.)
  +0.15*water_style_noise(p*4.4+9.)
  +0.08*water_style_noise(p*9.1+2.);
}

// Height-stepped inked contour stripes; x is stripe coverage, y is lit edge highlight.
float2 water_style_stripes(float2 x,float h,float slope_mag,float clock,float pixel_footprint) {
 let level=(h*1.6+0.30*x.y+0.05*x.x
  +0.42*lerp(1.,0.6,style.contour_taper)*water_style_noise(x*float2(0.75,1.5)+float2(0.05,-0.08)*clock)
  +0.09*water_style_noise(x*float2(2.7,5.1)-0.11*clock))/style.contour_step;
 let width=pixel_footprint*(1.6*slope_mag+0.85)/style.contour_step;
 let thick=lerp(0.36,-0.10+0.80*water_style_noise(x*float2(1.1,2.9)+3.),style.contour_taper);
 let side=(frac(level)-0.5)*2.;
 let edge_pad=max(0.002,1.6*width);
 let stripe=1.-smoothstep(thick,thick+edge_pad,abs(side));
 let lip=thick-0.30*smoothstep(0.05,0.5,thick);
 let lip_pad=max(0.001,0.8*width);
 let lit=stripe*smoothstep(lip-lip_pad,lip+lip_pad,side);
 return lerp(float2(stripe,lit),float2(0.4,0.12),smoothstep(0.45,1.1,width));
}

// Blinking bioluminescent point sparks that average out smoothly at distance.
float water_style_sparks(float2 x,float clock,float pixel_footprint) {
 var sum=0.;
 for(var i=0u;i<WATER_STYLE_SPARK_OCTAVES;i++){
  let freq=select(i==0u,21.,select(i==1u,43.,88.));
  let p=x*freq+float(i)*7.;
  let cell=floor(p);
  let pick=water_style_hash(cell);
  let d=length(frac(p)-0.5-0.32*(pick-0.5)*2.);
  let pulse=0.5+0.5*sin(clock*(1.5+3.*pick.x)+40.*pick.y);
  let blink=0.35+0.65*pulse*pulse;
  let size=max(0.16,1.7*pixel_footprint*freq);
  sum+=blink*step(0.45,pick.y)*lerp(3.4*exp(-d*d/(size*size*0.4)),0.42,smoothstep(0.5,1.4,size));
 }
 return sum;
}

struct WaterCover {
 float3 color;
 float alpha;
 float3 normal;
};

// Procedural floating rock plates, snow cover, or discrete duckweed pieces.
WaterCover water_style_cover(float2 x_in,float2 slope,float broken,float3 sun,float pixel_footprint) {
 var x=x_in;
 if (style.cover_stretch>0.) {
  x=float2(0.88*x.x+0.48*x.y,0.88*x.y-0.48*x.x)*float2(1.-0.6*style.cover_stretch,1.+1.2*style.cover_stretch);
 }
 let p=x*style.cover_scale;
 let body=water_style_billow(p);
 let edge=lerp(0.86,0.16,style.floating_cover);
 var hides=smoothstep(edge-0.006,edge+0.016,body+0.12*water_style_noise(p*7.)+0.05*(water_style_noise(p*41.)-0.5)-0.6*broken);
 let e=0.12;
 let rise=float2(water_style_billow(p+float2(e,0.)),water_style_billow(p+float2(0.,e)))-body;
 var grit=float2(0.);
 var pits=0.;
 var often=8.;
 var share=1.7;
 for(var i=0u;i<WATER_STYLE_GRIT_OCTAVES;i++){
  let at=p*often+3.;
  let seen=1.-smoothstep(0.16,0.5,2.*pixel_footprint*style.cover_scale*often);
  let here=water_style_noise(at);
  grit+=seen*share*(float2(water_style_noise(at+float2(0.3,0.)),water_style_noise(at+float2(0.,0.3)))-here);
  pits+=select(i<2u,0.5,0.18)*lerp(0.5,here,seen);
  often*=2.6;
  share*=0.72;
 }
 var tint=style.cover_color;
 if (style.cover_pieces>0.) {
  let q=p*24.;
  let grid=floor(q);
  let inside=frac(q);
  var off=float2(0.);
  var id=grid;
  var least=9.;
  for(var j=-WATER_STYLE_CELL_RADIUS;j<=WATER_STYLE_CELL_RADIUS;j++){
   for(var i=-WATER_STYLE_CELL_RADIUS;i<=WATER_STYLE_CELL_RADIUS;i++){
    let cell=float2(float(i),float(j));
    let pick=water_style_hash(grid+cell);
    let d=(cell+0.5+0.6*(pick-0.5)-inside)/(0.27+0.35*pick.y*pick.y+0.05*pick.x);
    let dist2=dot(d,d);
    if (dist2<least) {
     least=dist2;
     off=d;
     id=grid+cell;
    }
   }
  }
  let size=2.*pixel_footprint*style.cover_scale*24.;
  let far=smoothstep(0.32,0.95,size);
  let pick=water_style_hash(id+7.);
  let home=(id+0.5)/24.;
  let here=smoothstep(edge-0.01,edge+0.03,water_style_billow(home)+0.12*water_style_noise(home*7.)+0.16*(pick.x-0.5)-0.6*broken);
  let pad=max(0.002,size);
  let piece=here*(1.-smoothstep(1.-pad,1.+pad,sqrt(least)));
  hides=lerp(hides,lerp(piece,hides*0.86,far),style.cover_pieces);
  grit=lerp(grit,lerp(0.55*off+0.5*(pick-0.5),grit*0.4,far),style.cover_pieces);
  tint*=lerp(float3(1.),lerp(float3(0.62,0.72,0.55),float3(1.32,1.22,1.05),pick.y),style.cover_pieces*(1.-0.7*far));
 }
 let up=normalize(float3(-slope.x-style.cover_roughness*(7.*rise.x+grit.x),1.,-slope.y-style.cover_roughness*(7.*rise.y+grit.y)));
 let light=0.30+0.95*max(0.,dot(up,sun));
 let color=tint*light*lerp(1.,0.45+0.55*body+0.75*pits*pits,min(1.,style.cover_roughness));
 return WaterCover(color,hides,up);
}

// Per-cell faceted normal tilt for lava crust and cracked ice plates.
float3 water_style_plate_normal(float2 local_xz,float3 normal,float clock,float pixel_footprint) {
 if (style.cell_plates<=0.) {
  return normal;
 }
 let slope=-normal.xz/max(normal.y,0.05);
 let paint_at=local_xz+0.35*slope;
 let cell=water_style_cell_edge(water_style_meander(paint_at,clock,pixel_footprint)*style.caustic_scale+water_style_drift(clock),style.caustic_jitter,clock).xy;
 let tilted=slope+0.13*style.cell_plates*(water_style_hash(cell+3.)-0.5);
 return normalize(float3(-tilted.x,1.,-tilted.y));
}

struct WaterStyleResult {
 float3 color;
 float covered;
 float3 cover_up;
};

WaterStyleResult water_style_apply(
 float2 local_xz,
 float wave_height,
 float2 slope,
 float3 ray,
 float3 base_ref,
 float3 sun_dir,
 float clock,
 float pixel_footprint,
 float foam,
 float3 base_color,
 float3 reflected,
 float fresnel_weight,
 float3 env_diffuse) {
 var col=lerp(style.surface_color,base_color,style.transmission);
 let slope_mag=length(slope);
 let paint_at=local_xz+0.35*slope;
 let drift=water_style_drift(clock);

 // 1. Height-stepped inked contour lines across waves.
 if (style.contour_lines>0.) {
  let band=water_style_stripes(local_xz+0.2*slope,wave_height,slope_mag,clock,pixel_footprint);
  col=lerp(lerp(col,style.contour_color,style.contour_lines*band.x),style.foam_color,style.contour_lines*style.contour_highlight*band.y);
 }

 // 2. Faceted Voronoi cell plates.
 if (style.cell_plates>0.) {
  let cell=water_style_cell_edge(water_style_meander(paint_at,clock,pixel_footprint)*style.caustic_scale+drift,style.caustic_jitter,clock).xy;
  col*=lerp(1.,0.62+0.76*water_style_hash(cell).x,style.cell_plates);
 }

 // 3. Parallax crack walls descending beneath surface (ice).
 if (style.caustic_walls>0.) {
  let lean=base_ref.xz/max(0.3,-base_ref.y)*style.caustic_under_depth;
  var above=water_style_cell_edge(water_style_meander(paint_at,clock,pixel_footprint)*style.caustic_scale+drift,style.caustic_jitter,clock);
  var wall=0.;
  for(var i=1u;i<=WATER_STYLE_WALL_STEPS;i++){
   let portion=float(i)/float(WATER_STYLE_WALL_STEPS);
   let below=water_style_cell_edge(water_style_meander(paint_at+lean*portion,clock,pixel_footprint)*style.caustic_scale+drift,style.caustic_jitter,clock);
   if (any(above.xy!=below.xy)) {
    let deep=(float(i)-1.+above.z/max(1e-4,above.z+below.z))/float(WATER_STYLE_WALL_STEPS);
    let hit=paint_at+lean*deep;
    let frost=0.35+0.65*water_style_noise(float2(dot(hit,float2(23.,17.)),deep*3.))*(0.6+0.8*water_style_noise(hit*61.+deep*9.));
    wall=(1.-deep)*(1.-deep)*frost;
    break;
   }
   above=below;
  }
  col=lerp(col,style.caustic_under_color,style.caustic_walls*wall);
 }

 // 4. Second parallax caustic layer below the surface.
 if (style.caustic_under>0.) {
  let offset=paint_at+ray.xz/max(0.3,-ray.y)*style.caustic_under_depth;
  let second=water_style_light_lines(water_style_meander(offset,clock,pixel_footprint),clock,pixel_footprint);
  let shaped=lerp(min(1.,second),water_style_cut(second,pixel_footprint,style.caustic_scale),style.caustic_cutout);
  col=lerp(col,style.caustic_under_color,style.caustic_under*shaped);
 }

 // 5. Lifted surface caustics.
 var stripe=0.;
 var painted=0.;
 if (style.surface_caustics>0.) {
  let q=water_style_meander(paint_at,clock,pixel_footprint);
  let focused=water_style_light_lines(q,clock,pixel_footprint);
  stripe=focused*style.surface_caustics;
  painted=lerp(min(1.,stripe),water_style_cut(stripe,pixel_footprint,style.caustic_scale),style.caustic_cutout);
 }

 // 6. Procedural floating cover (lava crust, snow, swamp duckweed).
 var covered=0.;
 var cover_up=float3(0.,1.,0.);
 if (style.floating_cover>0.) {
  let broken=smoothstep(0.02,0.5,foam)+smoothstep(0.5,1.4,slope_mag);
  let cover_at=lerp(paint_at,local_xz,style.cover_pieces)+drift/style.caustic_scale;
  let top=water_style_cover(cover_at,slope,broken,sun_dir,pixel_footprint);
  covered=top.alpha*(1.-min(1.,1.6*painted)*style.cover_split);
  cover_up=top.normal;
  painted*=1.-covered;
  col=lerp(col,top.color,covered);
 }

 // Paint surface caustic lines and HDR core glow after cover splits them.
 if (stripe>0.) {
  let ink=lerp(style.caustic_color,style.caustic_core_color,smoothstep(0.6,2.2,stripe)*(1.-style.caustic_cutout));
  col=lerp(col,ink,painted)+0.6*ink*max(0.,stripe-1.)*(1.-style.caustic_cutout)*(1.-covered);
 }

 // 7. Reflections scaled by reflection_strength and occluded by floating cover.
 let reflect_mix=clamp(fresnel_weight*style.reflection_strength,0.,1.)*(1.-covered);
 col=lerp(col,reflected,reflect_mix);

 // 8. Slope-weighted ripple paint and emissive glow (bioluminescence, lava, neon).
 if (style.emission>0. || style.ripple_paint>0.) {
  let ramp=lerp(max(0.002,0.04*pixel_footprint),style.ripple_softness,smoothstep(0.03,0.10,style.ripple_softness));
  let least=lerp(0.14,0.025,style.ripple_reach);
  let span=max(0.002,ramp*lerp(1.,0.5,style.ripple_reach));
  var ripple=smoothstep(least,least+span,slope_mag);
  if (style.ripple_sparkle>0.) {
   ripple*=lerp(1.,0.2+water_style_sparks(local_xz,clock,pixel_footprint),style.ripple_sparkle);
  }
  col=lerp(col,style.emission_color,style.ripple_paint*min(1.,ripple))+style.emission_color*style.emission*ripple;
 }

 // 9. Styled breaker foam (tinted, optional cutout, optional bioluminescent sparkle & glow).
 if (foam>0.) {
  var styled_foam=lerp(foam,smoothstep(0.15,0.18,foam),style.foam_cutout);
  if (style.ripple_sparkle>0.) {
   styled_foam*=lerp(1.,min(1.2,0.10+0.9*water_style_sparks(local_xz*1.3+5.,clock,pixel_footprint)),0.85*style.ripple_sparkle);
  }
  let foam_lit=lerp(env_diffuse*style.foam_color,style.foam_color,style.foam_cutout);
  col=lerp(col,foam_lit,styled_foam)+style.foam_color*style.foam_emission*styled_foam;
 }

 return WaterStyleResult(max(col,float3(0.)),covered,cover_up);
}
