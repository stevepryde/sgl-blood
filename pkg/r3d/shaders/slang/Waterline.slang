// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
#include "FogParameters.slang"
#include <sgl/dimensions.slang>
#include "BasinGrid.slang"
#include <sgl/fullscreen.slang>
#include "FullscreenVs.slang"
#include "Fog.slang"
#include "DynamicGi.slang"
#include "ViewDepth.slang"
#include "PrimarySun.slang"
#include "Uniforms.slang"
#include "Pbr.slang"
#include "LookupTables.slang"
#include <sgl/packing.slang>
#include "Gbuffer.slang"
#include <sgl/color_space.slang>
#include "WaterOptics.slang"
#include "WaterStyle.slang"
#include "TemporalMasks.slang"
#include "ProbeSampling.slang"

// Adapted from WebGL Water, renderer.js (intersectCube and the two
// water shaders), 73eda8be832b649367b25ea5690c1f0181bb56ad.
// Copyright 2011 Evan Wallace
// Released under the MIT license. See LICENSE-webgl-water.txt.
// Changed: finite scene bounds, receiver/opaque depth, clipped top,
// dielectric Fresnel and SGL's fog, volume and temporal composition.
[[vk::binding(0, 0)]] ConstantBuffer<View> view;
[[vk::binding(1, 0)]] ConstantBuffer<Frame> frame;
[[vk::binding(2, 0)]] ConstantBuffer<Basin> basin;
[[vk::binding(3, 0)]] StructuredBuffer<float4> waves;
[[vk::binding(4, 0)]] DepthTexture2D opaque;
[[vk::binding(5, 0)]] DepthTexture2D nearest;
[[vk::binding(6, 0)]] Texture2D<float4> receivers;
[[vk::binding(7, 0)]] Texture2D<float4> background;
[[vk::binding(8, 0)]] Texture2D<float4> picture;
[[vk::binding(9, 0)]] Texture3D<float4> fog_volume;
[[vk::binding(10, 0)]] SamplerState fog_sampler;
[[vk::binding(11, 0)]] Texture2DArray<float4> sky;
[[vk::binding(12, 0)]] Texture2D<uint4> previous_path;
[[vk::binding(13, 0)]] Texture2D<float4> motion;

float above(float3 pointValue) {
 return pointValue.y-basin.high.y-wave_at(pointValue).height;
}
// Clip against XZ and the floor. The receiver, not a flat box lid,
// supplies the top. An axis-parallel ray on a wall stays finite.
float2 bounds(float3 start,float3 ray,float hit) {
 let parallel=ray==float3(0.);
 if (any(parallel & (start<basin.low)) || any(parallel.xz & (start.xz>basin.high.xz))) {
  return float2(0.);
 }
 let inv=1./select(parallel, float3(1.), ray);
 let a=(basin.low-start)*inv;
 let b=(basin.high-start)*inv;
 let lo=select(parallel, float3(0.), min(a,b));
 let hi=select(parallel, float3(hit), max(a,b));
 let floor_entry=select(ray.y>0., a.y, 0.);
 let floor_exit=select(ray.y<0., a.y, hit);
 return float2(max(max(0.,floor_entry),max(lo.x,lo.z)),min(min(hit,floor_exit),min(hi.x,hi.z)));
}

struct Path {
 float2 span;
 float surface;
 float3 normal;
 uint kind;
};
// Water capillary length sqrt(surface tension / (density * gravity))
// in metres. The near plane represents the front of the lens.
static const float CAPILLARY_LENGTH = 0.0027;
static const uint WET=1u;
static const uint NEAR_WET=2u;
static const uint ENTER=4u;
static const uint EXIT=8u;
static const uint INTERNAL=16u;
// Each triangle is affine. Visit its endpoints in order, including
// crossings of the cell diagonal x+z = integer. Clamped rim strips
// are affine too. At most 4N+1 spans across an N by N field, plus
// simultaneous edge ties. Cover 1024 cells per axis. If a larger
// grazing walk exhausts the budget, only keep proven wet distance.
// The straight and secondary rays share one invocation budget. Each
// vertex fetch has a fixed, unrolled maximum of four ocean bands.
static const uint WAVE_SPANS=4100u;
struct FieldSpan {
 float2 span;
 bool crossed_exit;
};
FieldSpan field_interval(float3 start,float3 ray,float2 limits,bool from_surface,inout uint remaining) {
 let dry=FieldSpan(float2(0.),false);
 let height=start.y-basin.high.y;
 if (basin.spacing==0.) {
  if (from_surface) {return FieldSpan(select(ray.y<0., limits, float2(0.)),false);}
  if (ray.y==0.) {return FieldSpan(select(height<0., limits, float2(0.)),false);}
  let t=clamp(-height/ray.y,limits.x,limits.y);
  return FieldSpan(select(ray.y>0., float2(limits.x,t), float2(t,limits.y)),ray.y>0. && t<limits.y);
 }
 // Skip everything strictly above or below the displacement band.
 let heights=height+limits*ray.y;
 if (min(heights.x,heights.y)>=basin.bound) {return dry;}
 if (max(heights.x,heights.y)<= -basin.bound && min(heights.x,heights.y)< -basin.bound) {
  return FieldSpan(limits,false);
 }
 var band=limits;
 if (ray.y!=0.) {
  let edges=(float2(-basin.bound,basin.bound)-height)/ray.y;
  band=clamp(float2(min(edges.x,edges.y),max(edges.x,edges.y)),limits.xx,limits.yy);
 }
 let cell=grid_cell(start.xz+ray.xz*band.x);
 let velocity=ray.xz/basin.spacing;
 let v=float3(velocity,velocity.x+velocity.y);
 let u=float3(cell,cell.x+cell.y)*sign(v);
 let stride=1./select(v==float3(0.), float3(1.), abs(v));
 var next=select(v==float3(0.), float3(SCENE_DEPTH_FAR), float3(band.x)+(floor(u)+1.-u)*stride);
 var t=band.x;
 // A secondary ray starts exactly at the measured interface. Ignore
 // depth quantization there and stop even at an immediate exit.
 var h=select(from_surface, 0., above(start+t*ray));
 var entry=select(heights.x< -basin.bound, limits.x, t);
 var wet=from_surface || h<0. || heights.x< -basin.bound;
 for(var i=0u;i<WAVE_SPANS;i++){
  if (remaining==0u) {break;}
  remaining-=1u;
  let stop=min(band.y,min(next.x,min(next.y,next.z)));
  let end=above(start+stop*ray);
  let end_wet=end<0. || (stop>=band.y && heights.y< -basin.bound && end<=0.);
  if (wet!=end_wet) {
   let crossing=lerp(t,stop,select(h!=end, saturate(h/(h-end)), 0.));
   if (wet) {return FieldSpan(float2(entry,crossing),crossing<limits.y);}
   entry=crossing;
   wet=true;
  }
  if (stop>=band.y) {
   if (wet) {return FieldSpan(float2(entry,limits.y),false);}
   // At a clamped trough the last triangle ends exactly on the
   // surface. Only the tail below the displacement band is wet.
   if (heights.y< -basin.bound) {return FieldSpan(float2(stop,limits.y),false);}
   return dry;
  }
  next+=select(next<=float3(stop), stride, float3(0.));
  t=stop;
  h=end;
 }
 return FieldSpan(select(wet, float2(entry,t), float2(0.)),false);
}
float wet_reach(float3 pointValue,float3 direction,float reach,inout uint remaining) {
 if (reach<=0.) {return 0.;}
 let wet=field_interval(pointValue,direction,float2(0.,reach),true,remaining);
 return wet.span.y-wet.span.x;
}
Path classify(float3 start,float3 ray,float near,float hit,float receiver,float4 record,inout uint remaining) {
 let limits=bounds(start,ray,hit);
 let dry=Path(float2(0.),0.,float3(0.),0u);
 if (limits.y<=limits.x) {return dry;}
 let field=field_interval(start,ray,limits,false,remaining);
 var span=field.span;
 var side=0u;
 var cross_at=0.;
 var normal=float3(0.,1.,0.);
 let entering=span.x>limits.x || (span.x==limits.x && above(start+limits.x*ray)==0. && ray.y<0.);
 if (entering) {side=ENTER;cross_at=span.x;}
 else if (field.crossed_exit) {side=EXIT;cross_at=span.y;}
 // Raster owns an exposed top, including custom vertex displacement.
 // A clipped crest or a crossing in the rim can precede that record.
 let exposed=record.a!=0. && receiver>=limits.x && receiver<=limits.y;
 let xz=start.xz+cross_at*ray.xz;
 let edge=min(xz-basin.low.xz,basin.high.xz-xz);
 let rim=any(edge<float2(.5*basin.spacing));
 let earlier=span.y>span.x && side!=0u && (cross_at<near ||
     (basin.spacing>0. && cross_at<receiver && (rim || span.y<=receiver)));
 if (exposed && !earlier) {
  cross_at=receiver;
  side=select(record.a<0., EXIT, ENTER);
  normal=gbuffer_receiver_lobe(record).normal;
  if (side==EXIT) {span=float2(limits.x,receiver);}
  else {span=float2(receiver,select(span.y>receiver, span.y, limits.y));}
 } else if (side!=0u) {
  normal=wave_at(start+ray*cross_at).normal;
 }
 if (span.y<=span.x) {return dry;}
 if (dot(ray,normal)>0.) {normal=-normal;}
 let at_near=near>=span.x && near<span.y;
 return Path(span,cross_at,normal,WET|side|select(at_near, NEAR_WET, 0u));
}
float fresnel(float ci,float ct,float eta) {
 if (eta==1.) {return 0.;}
 let s=(eta*ci-ct)/(eta*ci+ct);
 let p=(eta*ct-ci)/(eta*ct+ci);
 return .5*(s*s+p*p);
}

// Intersect a bent ray with the current sample's depth plane. Only
// accept a visible hit past the boundary. A miss has zero depth.
float obliqueness(float2 uv) {
 return view_oblique_depth(view.projection,fog_froxel_ndc(uv)-2.*view.jitter);
}
float3 project_hit(float3 pointValue,float3 direction,float axial,float from_depth,float depth) {
 if (axial<=0.) {return float3(0.);}
 let projected=mul(float4(pointValue+direction*((depth-from_depth)/axial),1.), view.view_projection);
 if (projected.w<=0.) {return float3(0.);}
 let offset=projected.xy/projected.w*float2(.5,-.5)+.5;
 if (any(offset<float2(0.)) || any(offset>=float2(1.))) {return float3(0.);}
 let pixel=int2(offset*view.viewport);
 let uv=(float2(pixel)+.5)/view.viewport;
 let d=projected_view_depth(view.projection,opaque[pixel],obliqueness(uv));
 return select(d>from_depth, float3(uv,d), float3(0.));
}
float3 radiance(float2 uv) {
 return finite_scene_color(background[int2(uv*view.viewport)]).rgb;
}
struct Beauty {
 float4 light;
 uint kind;
 float2 span;
};
Beauty resolve_water(int2 pixel) {
 let uv=(float2(pixel)+.5)/view.viewport;
 let h=mul(float4(uv*float2(2.,-2.)+float2(-1.,1.),1.,1.), view.inverse_view_projection);
 let front=h.xyz/h.w;
 let forward=-float3(view.view[0].z,view.view[1].z,view.view[2].z);
 let ray=select(projection_perspective(view.projection), normalize(front-view.eye_mip_bias.xyz), forward);
 let cosine=dot(forward,ray);
 let oblique=obliqueness(uv);
 let near=projected_view_depth(view.projection,1.,oblique)/cosine;
 let start=select(projection_perspective(view.projection), view.eye_mip_bias.xyz, front-ray*near);
 let z=opaque[pixel];
 let zs=nearest[pixel];
 let depth=projected_view_depth(view.projection,z,oblique);
 let hit=depth/cosine;
 let receiver=projected_view_depth(view.projection,zs,oblique)/cosine;
 let record=select(gbuffer_under_receiver(zs,z), receivers[pixel], float4(0.));
 var remaining=WAVE_SPANS;
 let path=classify(start,ray,near,hit,receiver,record,remaining);
 let base=finite_scene_color(background[pixel]);
 if (path.kind==0u) {
  return Beauty(float4(fog_composite(base.rgb,air_segment(uv,0.,depth,z==0.)),base.a),0u,float2(0.));
 }
 var id=path.kind;
 let top=(id&(ENTER|EXIT))!=0u;
 let up=(id&EXIT)!=0u;
 let stylized=(basin.flags&BASIN_STYLIZED)!=0u;
 var reflected=float3(0.);
 var weight=0.;
 var sample_uv=uv;
 var sample_depth=depth;
 var background_light=base.rgb;
 // In a shallow basin the entire wet segment can precede the near plane.
 let submerged_miss=!top && (path.span.x==0. || (id&NEAR_WET)!=0u) && z==0. && basin.ior>1. && ray.y<0.;
 var distance=path.span.y-path.span.x;
 var bent_confidence=select(submerged_miss, 0., 1.);
 var miss_distance=distance;
 var film=0.;
 var foam=0.;
 var end_depth=path.span.y*cosine;
 var surface_point=float3(0.);
 var surface_pixel=0.;
 if (top) {
  let pointValue=start+ray*path.surface;
  surface_point=pointValue;
  let surface_depth=path.surface*cosine;
  if (!up && (basin.flags&12u)!=0u) {
   foam=wave_at(pointValue).foam;
  }
  var surface_normal=path.normal;
  if (stylized && !up) {
   let pixel_world=2.*select(projection_perspective(view.projection),surface_depth,1.)/(view.viewport.y*abs(view.projection[1].y));
   surface_pixel=pixel_world/max(0.08,abs(dot(ray,path.normal)));
   if (style.cell_plates>0.) {
    surface_normal=water_style_plate_normal(pointValue.xz-basin.low.xz,path.normal,frame.elapsed_seconds*style.flow_speed,surface_pixel);
    if (dot(ray,surface_normal)>0.) {surface_normal=-surface_normal;}
   }
  }
  let eta=select(up, basin.ior, 1./basin.ior);
  let outgoing=refract(ray,surface_normal,eta);
  let bounce=reflect(ray,surface_normal);
  let internal=dot(outgoing,outgoing)==0.;
  if (internal) {
   weight=1.;
   id|=INTERNAL;
  } else {
   weight=fresnel(saturate(-dot(ray,surface_normal)),saturate(-dot(outgoing,surface_normal)),eta);
   let axial=dot(forward,outgoing);
   let project=(basin.flags&1u)!=0u && eta!=1.;
   var reaches_wall=false;
   if (!up && eta!=1. && (z==0. || project)) {
    // One connected segment bounds both a projected hit and its fallback.
    bent_confidence=0.;
    let wall=bounds(pointValue,outgoing,SCENE_DEPTH_FAR).y;
    miss_distance=wet_reach(pointValue,outgoing,wall,remaining);
    reaches_wall=miss_distance==wall;
   }
   if (project && (up || z!=0.)) {
    let sampleValue=project_hit(pointValue,outgoing,axial,surface_depth,depth);
    if (!up && sampleValue.z>surface_depth && sampleValue.z<SCENE_DEPTH_FAR) {
     // Confidence vanishes as the projected footprint leaves the screen,
     // intersects foreground geometry or crosses a depth discontinuity.
     let target_clip=mul(float4(pointValue+outgoing*((depth-surface_depth)/axial),1.), view.view_projection);
     let target_uv=target_clip.xy/target_clip.w*float2(.5,-.5)+.5;
     let margin=min(target_uv,1.-target_uv)*view.viewport;
     let footprint=2.*select(projection_perspective(view.projection), sampleValue.z, 1.)/(view.viewport.y*abs(view.projection[1].y));
     let travel=(sampleValue.z-surface_depth)/axial;
     let projected=mul(float4(pointValue+travel*outgoing,1.), view.view_projection);
     let error=length((projected.xy/projected.w-fog_froxel_ndc(sampleValue.xy))*.5*view.viewport);
     // A floor or wall may itself be the opaque target. At an exit
     // through the top, fade fully before the footprint reaches air.
     let margin_depth=miss_distance-travel+select(reaches_wall, footprint, 0.);
     bent_confidence=smoothstep(0.,1.,min(margin.x,margin.y))
      *smoothstep(0.,footprint,margin_depth)
      *smoothstep(0.,footprint,sampleValue.z-surface_depth)
      *(1.-smoothstep(1.,2.,error));
    }
    if (sampleValue.z>0. && (up || bent_confidence>0.)) {
     sample_uv=sampleValue.xy;
     sample_depth=sampleValue.z;
     background_light=radiance(sample_uv);
     if (!up) {
      distance=min(miss_distance,(sample_depth-surface_depth)/axial);
      end_depth=surface_depth+distance*axial;
     }
    }
   }
  }
  var traced=float4(0.);
  if (!up && record.a!=0. && path.surface==receiver && all(textureDimensions(picture)==uint2(view.viewport))) {
   traced=finite_scene_color(picture[pixel]);
  }
  if (up) {
   // A missing underwater reflection stops at the first exit or wall.
   // Never leak the above-water environment through Snell's window.
   let wall=bounds(pointValue,bounce,SCENE_DEPTH_FAR).y;
   var reach=wet_reach(pointValue,bounce,wall,remaining);
   let axial=dot(forward,bounce);
   let sampleValue=project_hit(pointValue,bounce,axial,surface_depth,depth);
   var fallback=float3(0.);
   if (sampleValue.z>0. && sampleValue.z<SCENE_DEPTH_FAR) {
    let travel=(sampleValue.z-surface_depth)/axial;
    // Validate the actual texel centre and depth. Reprojecting the
    // bounce at that depth must still land in the sampled pixel.
    let coord=int2(sampleValue.xy*view.viewport);
    let world=mul(float4(fog_froxel_ndc(sampleValue.xy),opaque[coord],1.), view.inverse_view_projection);
    let actual=world.xyz/world.w;
    let projected=mul(float4(pointValue+travel*bounce,1.), view.view_projection);
    let error=abs((projected.xy/projected.w-fog_froxel_ndc(sampleValue.xy))*view.viewport);
    if (travel>0. && travel<=reach && all(error<=float2(1.))
       && all(actual>=basin.low) && all(actual.xz<=basin.high.xz)
       && above(actual)<0. && dot(actual-pointValue,bounce)>0.) {
     reach=travel;
     fallback=radiance(sampleValue.xy);
    }
   }
   // SSR and planar pictures store colour and confidence only.
   // Without a hit position they cannot certify a submerged bounce.
   reflected=through_water(fallback,float3(1.),reach);
  } else {
   let direction=pmrem_direction(bounce,frame.reflection_yaw);
   let environment=pmrem_sample(sky,fog_sampler,direction,record.z)*frame.reflection_intensity;
   reflected=traced.rgb+(1.-traced.a)*environment;
   // Resolve the meniscus in normal distance around the lens. At
   // grazing angles the same film spans more of the near-plane rays.
   if (eta!=1. && path.span.x==path.surface) {
    let incidence=saturate(-dot(ray,path.normal));
    let clearance=(path.surface-near)*incidence;
    film=1.-smoothstep(0.,CAPILLARY_LENGTH,clearance);
   }
  }
 }
 let sky_hit=sample_depth==SCENE_DEPTH_FAR;
 var color=fog_composite(background_light,air_segment(sample_uv,end_depth,sample_depth,sky_hit));
 if (up) {color=lerp(color,reflected,weight);}
 if (stylized && top && !up && style.depth_bands>0.) {
  distance=(floor(distance/style.depth_bands)+0.5)*style.depth_bands;
  miss_distance=(floor(miss_distance/style.depth_bands)+0.5)*style.depth_bands;
 }
 color=through_water(color,float3(1.),distance);
 if (!up) {
  if (bent_confidence<1.) {
   color=lerp(through_water(float3(0.),float3(1.),miss_distance),color,bent_confidence);
  }
  if (stylized && top) {
   let local_xz=surface_point.xz-basin.low.xz;
   let wave_height=surface_point.y-basin.high.y;
   let slope=-path.normal.xz/max(path.normal.y,0.05);
   let clock=frame.elapsed_seconds*style.flow_speed;
   let base_ref=select(basin.ior>1.,refract(ray,float3(0.,1.,0.),1./basin.ior),ray);
   let sun_len=dot(frame.primary_sun.sun_dir,frame.primary_sun.sun_dir);
   let sun_dir=select(sun_len>0.,frame.primary_sun.sun_dir,normalize(float3(0.3,1.,0.5)));
   let env_diffuse=pmrem_sample(sky,fog_sampler,float3(0.,1.,0.),1.)*frame.reflection_intensity;
   let styled=water_style_apply(local_xz,wave_height,slope,ray,base_ref,sun_dir,clock,surface_pixel,foam,color,reflected,weight,env_diffuse);
   color=styled.color;
   if (style.cover_sheen>0. && styled.covered>0.) {
    let cover_bounce=reflect(ray,styled.cover_up);
    let grazing=1.-saturate(-dot(ray,styled.cover_up));
    let sheen_dir=pmrem_direction(cover_bounce,frame.reflection_yaw);
    let sheen_env=pmrem_sample(sky,fog_sampler,sheen_dir,0.15)*frame.reflection_intensity;
    color+=styled.covered*style.cover_sheen*sheen_env*(0.06+0.94*grazing*grazing*grazing)*smoothstep(-0.05,0.2,cover_bounce.y);
   }
  } else {
   color=lerp(color,reflected,weight);
   if (foam>0.) {
    // A diffuse white breaker takes the broad sky lobe instead of
    // transmitting the bottom or mirroring the sun.
    let diffuse=pmrem_sample(sky,fog_sampler,float3(0.,1.,0.),1.)*frame.reflection_intensity;
    color=lerp(color,diffuse,foam);
   }
  }
  if (film>0.) {
   // At contact the transmitted ray continues through the wet lens.
   // Match the submerged view, including geometry before the bent hit.
   let straight=fog_composite(base.rgb,air_segment(uv,path.span.y*cosine,depth,z==0.));
   let wet=through_water(select(z==0., float3(0.), straight),float3(1.),path.span.y-path.span.x+CAPILLARY_LENGTH);
   color=lerp(color,wet,film);
  }
 }
 let fog=air_segment(uv,0.,path.span.x*cosine,sky_hit);
 // A negative exit blocks later draws beyond a totally reflecting top.
 let span=float2(path.span.x,select((id&INTERNAL)!=0u, -path.span.y, path.span.y));
 return Beauty(float4(fog_composite(color,fog),base.a),id,span*cosine);
}
struct Water {
 float4 light : SV_Target0;
 float2 span : SV_Target1;
};
[shader("fragment")]
Water water_fs(float4 p : SV_Position) {
 let result=resolve_water(int2(p.xy));
 return Water(result.light,result.span);
}
struct TemporalWater {
 float4 light : SV_Target0;
 float2 span : SV_Target1;
 float4 reactive : SV_Target2;
 float composition : SV_Target3;
 uint path : SV_Target4;
};
[shader("fragment")]
TemporalWater water_temporal_fs(float4 p : SV_Position) {
 let pixel=int2(p.xy);
 let result=resolve_water(pixel);
 let old=p.xy-motion[pixel].xy*view.viewport;
 var previous=0u;
 if ((basin.flags&2u)!=0u && all(old>=float2(0.)) && all(old<view.viewport)) {
  previous=previous_path[int2(old)].r;
 }
 let style_changed=(basin.flags&BASIN_STYLE_CHANGED)!=0u && (result.kind&ENTER)!=0u;
 let change=select(previous!=result.kind || style_changed, 1., 0.);
 return TemporalWater(result.light,result.span,temporal_reactive(change),change,result.kind);
}
