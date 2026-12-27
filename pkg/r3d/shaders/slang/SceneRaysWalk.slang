// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
// The portable walk: finite-interval geometry queries through the scene's
// two-level ray source, the instance BVH of each kind, static and moving,
// over the instances' posed model bounds, whose leaves name instance entries,
// then each instance's model BVH with the ray in that model's space, as DXR
// and Vulkan traverse a TLAS and its BLASes (Wald et al. 2003). Binned SAH
// model BVHs and EqualCounts instance BVHs; 64-byte quantized 4-wide QBVH4
// interior nodes (Ylitie et al. 2017) unpacked with `unpack4x8unorm` and
// slab-tested simultaneously in `vec4<f32>` by exact `t_near` distance, with
// early-out Moller-Trumbore triangle solves whose candidates the shared
// predicate decides (scene_rays_predicate.wgsl).
// `scene::rays::bvh` builds every tree, and `scene::rays::instances` the
// instance BVHs, over the instances the hardware path's TLAS does not hold
// on a frame it traces.
// Only the portable and hybrid programs compose this walk.
//
// An interior QBVH4 node's words in binding 2 (`scene::rays::bvh::Node`):
// 16 words (64 bytes, one GPU cache line) holding `base_min` (words 0..3),
// packed power-of-2 axis exponents (word 3), quantized child min bounds
// (words 4..7), `escape` (word 7), quantized child max bounds (words 8..11),
// padding (word 11), and 4 child references (words 12..16; `0` = unused,
// SCENE_BVH_LEAF_BIT = leaf whose first word is its primitive count).
static const uint SCENE_BVH_NODE_WORDS=16u;
static const uint SCENE_BVH_NODE_BASE_MIN=0u;
static const uint SCENE_BVH_NODE_EXPONENTS=3u;
static const uint SCENE_BVH_NODE_QMIN=4u;
static const uint SCENE_BVH_NODE_ESCAPE=7u;
static const uint SCENE_BVH_NODE_QMAX=8u;
static const uint SCENE_BVH_NODE_CHILDREN=12u;
static const uint SCENE_BVH_LEAF_BIT=0x80000000u;
// An instance BVH leaf's: the index of the instance entry it names.
static const uint SCENE_BVH_INSTANCE_WORDS=1u;
// The most records a leaf names, in either kind of BVH
// (`scene::rays::bvh::LEAF_PRIMITIVES`).
static const uint SCENE_BVH_LEAF_PRIMITIVES=4u;
// The most BVH nodes one ray visits across its instance walk and the model
// walks it starts (AR-12), as AMD's FidelityFX SSSR caps a ray's hierarchy
// lookups at `max_traversal_intersections` (FidelityFX SDK
// samples/hybridreflections/shaders/ffx_sssr_intersect.h, revision
// c6efa6bf7f2027b3ec94f28578bb5965eabb9e55). A ray that reaches the cap
// reports a miss.
static const uint SCENE_BVH_MOST_VISITS=65536u;
// Compact per-ray traversal stack (32 u32 entries = 128 bytes, 4x smaller
// than the prior 512-byte deferred stack) shared by the instance walk and the
// model walks it starts (AR-12). In a 4-wide QBVH4, 32 entries covers deep
// multi-million-triangle trees; if an arbitrarily deep tree ever fills it,
// traversal falls back to an exact escape-link walk so no hit is lost.
static const uint SCENE_BVH_STACK_SIZE=32u;
static const float SCENE_BVH_MISS_T=3.402823466e+38;

float3 scene_bvh_v3(uint at) {
 return asfloat(uint3(scene_instances[at],scene_instances[at+1u],scene_instances[at+2u]));
}

// Invalid links overwrite the budget with its exhaustion sentinel. Keep
// the actual number of visited nodes for the observed query in that case.
static uint scene_walk_nodes=0u;
// Counts one more node visit of a ray's `visits`, false once the ray has
// made SCENE_BVH_MOST_VISITS, after which it stays exhausted.
bool scene_bvh_visit(inout uint visits) {
 if (visits>=SCENE_BVH_MOST_VISITS) {
  visits=SCENE_BVH_MOST_VISITS+1u;
  return false;
 }
 visits+=1u;
 if (ray_observation_enabled) { scene_walk_nodes+=1u; }
 return true;
}
// Whether a ray's walks stopped at SCENE_BVH_MOST_VISITS or at a link that
// does not lead forward: either way the ray reports a miss.
bool scene_bvh_exhausted(uint visits) {
 return visits>SCENE_BVH_MOST_VISITS;
}
// Counts one query across all of its walks.
void scene_observe_walks(uint visits) {
 if (ray_observation_enabled) {
  scene_ray_work.portable_queries+=1u;
  let nodes=scene_walk_nodes;
  scene_walk_nodes=0u;
  scene_ray_work.visits+=nodes;
  scene_ray_work.most_visits=max(scene_ray_work.most_visits,nodes);
  scene_ray_work.walk_exhausted+=select(scene_bvh_exhausted(visits), 1u, 0u);
 }
}

// Leaf `leaf_ref`'s first record and how many of `words` each its count word
// names, clamped to SCENE_BVH_LEAF_PRIMITIVES and the ray instance buffer length.
uint2 scene_bvh_leaf(uint leaf_ref,uint words) {
 let addr=leaf_ref&(~SCENE_BVH_LEAF_BIT);
 let length=instance_words();
 if (addr==0u || addr>=length) {
  return uint2(0u,0u);
 }
 let first=addr+1u;
 let room=select(first<length, (max(length,first)-first)/words, 0u);
 return uint2(first,min(min(scene_instances[addr],SCENE_BVH_LEAF_PRIMITIVES),room));
}

bool scene_bvh_leaf_valid(uint leaf_ref,uint length) {
 let addr=leaf_ref&(~SCENE_BVH_LEAF_BIT);
 return addr>0u && addr<length;
}

// A ray as the walk of one BVH tests boxes with it, in that BVH's space,
// precomputing reciprocal direction once per BVH walk (Wicked Engine
// `raytracingHF.hlsli` `rcpDirection`, MIT; PBRT 4e section 6.8.2 `invDir`).
static const float SCENE_SLAB_MIN_DIR=1e-18;
struct SceneSlabRay {
 float3 origin;
 float3 direction;
 float3 inv_dir;
 bool3 along;
 bool has_along;
};
SceneSlabRay scene_slab_ray(float3 origin,float3 direction) {
 let along=abs(direction)<float3(SCENE_SLAB_MIN_DIR);
 let inv_dir=float3(1.)/select(along, float3(1.), direction);
 return SceneSlabRay(origin,direction,inv_dir,along,any(along));
}

// Conservative slab widening factor: inverse of (1 + 2^-20) covering PBRT 4e
// section 6.8.2 plus WGSL's 2.5 ULP quotient tolerance (W3C WGSL 15.7.4.1).
static const float SCENE_SLAB_INV_WIDENING=0.99999904632659;

// Tests all 4 quantized children of QBVH4 interior node `node` simultaneously
// against `ray` over `[minimum, maximum]`. Returns a 4-bit hit mask, the 4
// child references, and their `t_near` distances.
struct SceneNode4Hits {
 uint mask;
 uint4 children;
 float4 t_near;
};
SceneNode4Hits scene_node4_intersect(uint node,SceneSlabRay ray,float minimum,float maximum) {
 let base_rel=scene_bvh_v3(node+SCENE_BVH_NODE_BASE_MIN)-ray.origin;
 let exp_word=scene_instances[node+SCENE_BVH_NODE_EXPONENTS];
 let scale=float3(
  asfloat((exp_word&0xffu)<<23u),
  asfloat(((exp_word>>8u)&0xffu)<<23u),
  asfloat(((exp_word>>16u)&0xffu)<<23u),
 );
 let qmin_x=unpack4x8unorm(scene_instances[node+SCENE_BVH_NODE_QMIN]);
 let qmax_x=unpack4x8unorm(scene_instances[node+SCENE_BVH_NODE_QMAX]);
 let qmin_y=unpack4x8unorm(scene_instances[node+SCENE_BVH_NODE_QMIN+1u]);
 let qmax_y=unpack4x8unorm(scene_instances[node+SCENE_BVH_NODE_QMAX+1u]);
 let qmin_z=unpack4x8unorm(scene_instances[node+SCENE_BVH_NODE_QMIN+2u]);
 let qmax_z=unpack4x8unorm(scene_instances[node+SCENE_BVH_NODE_QMAX+2u]);
 let o_inv=base_rel*ray.inv_dir;
 let s_inv=scale*ray.inv_dir;
 let tx0=qmin_x*s_inv.x+o_inv.x;
 let tx1=qmax_x*s_inv.x+o_inv.x;
 let ty0=qmin_y*s_inv.y+o_inv.y;
 let ty1=qmax_y*s_inv.y+o_inv.y;
 let tz0=qmin_z*s_inv.z+o_inv.z;
 let tz1=qmax_z*s_inv.z+o_inv.z;
 var tmin_x=min(tx0,tx1);
 var tmax_x=max(tx0,tx1);
 var tmin_y=min(ty0,ty1);
 var tmax_y=max(ty0,ty1);
 var tmin_z=min(tz0,tz1);
 var tmax_z=max(tz0,tz1);
 var alive=bool4(true);
 if (ray.has_along) {
  let along_dir=select(ray.along, ray.direction, float3(0.));
  let s=along_dir*minimum;
  let e=along_dir*maximum;
  let lo_s=min(s,e);
  let hi_s=max(s,e);
  if (ray.along.x) {
   let dx0=qmin_x*scale.x+base_rel.x;
   let dx1=qmax_x*scale.x+base_rel.x;
   alive=alive&(float4(hi_s.x)>=dx0)&(float4(lo_s.x)<=dx1);
   tmin_x=float4(-SCENE_BVH_MISS_T);
   tmax_x=float4(SCENE_BVH_MISS_T);
  }
  if (ray.along.y) {
   let dy0=qmin_y*scale.y+base_rel.y;
   let dy1=qmax_y*scale.y+base_rel.y;
   alive=alive&(float4(hi_s.y)>=dy0)&(float4(lo_s.y)<=dy1);
   tmin_y=float4(-SCENE_BVH_MISS_T);
   tmax_y=float4(SCENE_BVH_MISS_T);
  }
  if (ray.along.z) {
   let dz0=qmin_z*scale.z+base_rel.z;
   let dz1=qmax_z*scale.z+base_rel.z;
   alive=alive&(float4(hi_s.z)>=dz0)&(float4(lo_s.z)<=dz1);
   tmin_z=float4(-SCENE_BVH_MISS_T);
   tmax_z=float4(SCENE_BVH_MISS_T);
  }
 }
 let t_near=max(max(float4(minimum),tmin_x),max(tmin_y,tmin_z));
 let t_far=min(min(float4(maximum),tmax_x),min(tmax_y,tmax_z));
 let c=uint4(
  scene_instances[node+SCENE_BVH_NODE_CHILDREN],
  scene_instances[node+SCENE_BVH_NODE_CHILDREN+1u],
  scene_instances[node+SCENE_BVH_NODE_CHILDREN+2u],
  scene_instances[node+SCENE_BVH_NODE_CHILDREN+3u],
 );
 let hit=alive&(c!=uint4(0u))&(t_near*SCENE_SLAB_INV_WIDENING<=t_far);
 let mask=select(hit.x, 1u, 0u)|select(hit.y, 2u, 0u)|select(hit.z, 4u, 0u)|select(hit.w, 8u, 0u);
 return SceneNode4Hits(mask,select(hit, c, uint4(0u)),select(hit, t_near, float4(SCENE_BVH_MISS_T)));
}

// Compact per-ray traversal stack (128 bytes of node refs).
struct SceneBvhStack {
 uint nodes[SCENE_BVH_STACK_SIZE];
 uint top;
};

// Cold-path exact escape-link state (only used if the 32-entry QBVH4 stack
// fills on an arbitrarily deep tree).
struct SceneBvhOverflow {
 uint next;
 uint stop;
 uint leaf_node;
 uint leaf_mask;
};

uint scene_bvh_overflow_step(
 inout SceneBvhOverflow ov,
 SceneSlabRay ray,
 float minimum,
 float maximum,
 inout uint visits,
 uint length) {
 if (ov.leaf_mask!=0u) {
  let slot=firstbitlow(ov.leaf_mask);
  ov.leaf_mask&=ov.leaf_mask-1u;
  let leaf=scene_instances[ov.leaf_node+SCENE_BVH_NODE_CHILDREN+slot];
  if (!scene_bvh_leaf_valid(leaf,length)) {
   visits=SCENE_BVH_MOST_VISITS+1u;
   return 0u;
  }
  return leaf;
 }
 let o=ov.next;
 let stop=ov.stop;
 if (!scene_bvh_visit(visits)) {
  return 0u;
 }
 if (o+SCENE_BVH_NODE_WORDS>stop || stop>length) {
  visits=SCENE_BVH_MOST_VISITS+1u;
  return 0u;
 }
 let escape_o=scene_instances[o+SCENE_BVH_NODE_ESCAPE];
 if (escape_o<o+SCENE_BVH_NODE_WORDS || escape_o>stop) {
  visits=SCENE_BVH_MOST_VISITS+1u;
  return 0u;
 }
 let res=scene_node4_intersect(o,ray,minimum,maximum);
 var next_o=escape_o;
 var leaf_mask=0u;
 for(var i=0u;i<4u;i++) {
  let child=res.children[i];
  if (child==0u) {
   continue;
  }
  if ((child&SCENE_BVH_LEAF_BIT)!=0u) {
   leaf_mask|=1u<<i;
  } else {
   if (child<=o || child>=escape_o) {
    visits=SCENE_BVH_MOST_VISITS+1u;
    return 0u;
   }
   if (next_o==escape_o) {
    next_o=child;
   }
  }
 }
 ov.next=select(next_o>=stop, 0u, next_o);
 if (leaf_mask!=0u) {
  let slot=firstbitlow(leaf_mask);
  ov.leaf_node=o;
  ov.leaf_mask=leaf_mask&(leaf_mask-1u);
  let leaf=res.children[slot];
  if (!scene_bvh_leaf_valid(leaf,length)) {
   visits=SCENE_BVH_MOST_VISITS+1u;
   return 0u;
  }
  return leaf;
 }
 return 0u;
}

// Processes a 3- or 4-child hit of interior node `node`, pushing deferred
// siblings onto `stack` (or entering `ov` on overflow) and returning the
// nearest child to descend into next (`0u` if overflow was entered or corrupt).
uint scene_bvh_push_many(
 uint node,
 SceneNode4Hits res,
 bool any_hit,
 inout SceneBvhStack stack,
 inout SceneBvhOverflow ov,
 inout uint visits,
 uint length) {
 var c0=res.children.x; var c1=res.children.y; var c2=res.children.z; var c3=res.children.w;
 var t0=res.t_near.x; var t1=res.t_near.y; var t2=res.t_near.z; var t3=res.t_near.w;
 if (any_hit) {
  t0=select((c0&SCENE_BVH_LEAF_BIT)!=0u, -1., t0);
  t1=select((c1&SCENE_BVH_LEAF_BIT)!=0u, -1., t1);
  t2=select((c2&SCENE_BVH_LEAF_BIT)!=0u, -1., t2);
  t3=select((c3&SCENE_BVH_LEAF_BIT)!=0u, -1., t3);
 }
 if (t1<t0) { let tc=c0; c0=c1; c1=tc; let tt=t0; t0=t1; t1=tt; }
 if (t3<t2) { let tc=c2; c2=c3; c3=tc; let tt=t2; t2=t3; t3=tt; }
 if (t2<t0) { let tc=c0; c0=c2; c2=tc; let tt=t0; t0=t2; t2=tt; }
 if (t3<t1) { let tc=c1; c1=c3; c3=tc; let tt=t1; t1=t3; t3=tt; }
 if (t2<t1) { let tc=c1; c1=c2; c2=tc; let tt=t1; t1=t2; t2=tt; }
 let push_count=select(c1!=0u, 1u, 0u)+select(c2!=0u, 1u, 0u)+select(c3!=0u, 1u, 0u);
 if (stack.top+push_count<=SCENE_BVH_STACK_SIZE) {
  if (c3!=0u) {
   stack.nodes[stack.top]=c3;
   stack.top+=1u;
  }
  if (c2!=0u) {
   stack.nodes[stack.top]=c2;
   stack.top+=1u;
  }
  if (c1!=0u) {
   stack.nodes[stack.top]=c1;
   stack.top+=1u;
  }
  return c0;
 }
 let escape=scene_instances[node+SCENE_BVH_NODE_ESCAPE];
 if (escape<node+SCENE_BVH_NODE_WORDS || escape>length) {
  visits=SCENE_BVH_MOST_VISITS+1u;
  return 0u;
 }
 ov.next=node;
 ov.stop=escape;
 ov.leaf_mask=0u;
 return 0u;
}

// Selects the nearest hit child of interior node `node`, specializing 1-child
// and 2-child hits before falling back to `scene_bvh_push_many` for 3- or
// 4-child hits. Returns `0u` if overflow was entered or the escape pointer is
// corrupt.
uint scene_bvh_select_child(
 uint node,
 SceneNode4Hits res,
 bool any_hit,
 inout SceneBvhStack stack,
 inout SceneBvhOverflow ov,
 inout uint visits,
 uint length) {
 let mask=res.mask;
 let c=res.children;
 if ((mask&(mask-1u))==0u) {
  // Fast path (~60% of nodes): exactly 1 child hit -> no sort, no push.
  return c[firstbitlow(mask)];
 }
 let low_bit=firstbitlow(mask);
 let rest=mask&(mask-1u);
 if ((rest&(rest-1u))==0u) {
  // Fast path (~25% of nodes): exactly 2 children hit -> 1 compare, 1 push.
  let hi_bit=firstbitlow(rest);
  let ca=c[low_bit];
  let cb=c[hi_bit];
  var ta=res.t_near[low_bit];
  var tb=res.t_near[hi_bit];
  if (any_hit) {
   ta=select((ca&SCENE_BVH_LEAF_BIT)!=0u, -1., ta);
   tb=select((cb&SCENE_BVH_LEAF_BIT)!=0u, -1., tb);
  }
  let swap=tb<ta;
  let near_c=select(swap, cb, ca);
  let far_c=select(swap, ca, cb);
  if (stack.top<SCENE_BVH_STACK_SIZE) {
   stack.nodes[stack.top]=far_c;
   stack.top+=1u;
   return near_c;
  }
  let escape=scene_instances[node+SCENE_BVH_NODE_ESCAPE];
  if (escape<node+SCENE_BVH_NODE_WORDS || escape>length) {
   visits=SCENE_BVH_MOST_VISITS+1u;
   return 0u;
  }
  ov.next=node;
  ov.stop=escape;
  ov.leaf_mask=0u;
  return 0u;
 }
 return scene_bvh_push_many(node,res,any_hit,stack,ov,visits,length);
}

// Near an edge, compute the same projected determinant for either winding.
// Canonical order prevents a fused multiply-subtract rounding the two
// orientations differently. Zero belongs to both triangles.
float scene_projected_edge(float2 a,float2 b) {
 let reverse=(a.x>b.x) | ((a.x==b.x) & (a.y>b.y));
 let p=select(reverse,b,a);
 let q=select(reverse,a,b);
 let area=p.x*q.y-p.y*q.x;
 return select(reverse,-area,area);
}

// Evaluate p - (origin + t*direction) where the ray crosses p's dominant
// coordinate. A distant origin can erase a narrow opening when subtracted
// from a small endpoint. In those components keep p separate until after
// rebasing the ray. Near origin, use the small relative distance instead.
float2 scene_project_point(float3 p,float3 origin,float3 direction,uint i,uint j,uint k,float2 slope) {
 let delta=p-origin;
 let t=delta[k]/direction[k];
 let residual=select(abs(p)<abs(delta),p-fma(direction,float3(t),origin),fma(-direction,float3(t),delta));
 return fma(-slope,float2(residual[k]),float2(residual[i],residual[j]));
}

// FastTwoSum recovers lo - (sum - hi). Explicit fma keeps the rounded
// sums and differences separate under Metal fast math.
float scene_sum_residual(float a,float b,float sum) {
 let larger=abs(a)>abs(b);
 let hi=select(larger,a,b);
 let lo=select(larger,b,a);
 return fma(-1.,fma(-1.,hi,sum),lo);
}

// Use the original vertices, including any private displaced stream.
// Reconstructing b and c from a + rounded edges loses shared endpoints.
bool scene_projected_hit(uint mesh,uint primitive,float3 origin,float3 direction,float3 a,out float4 hit) {
 hit=float4(0.);
 let vertices=scene_vertex_words(mesh,primitive);
 let b=scene_vertex_position(vertices.y);
 let c=scene_vertex_position(vertices.z);
 let d=abs(direction);
 let xy=select(d.x>d.y,0u,1u);
 let k=select(d.z>d[xy],2u,xy);
 let i=(k+1u)%3u;
 let j=(k+2u)%3u;
 let slope=float2(direction[i],direction[j])/direction[k];
 let pa=scene_project_point(a,origin,direction,i,j,k,slope);
 let pb=scene_project_point(b,origin,direction,i,j,k,slope);
 let pc=scene_project_point(c,origin,direction,i,j,k,slope);
 let w=float3(scene_projected_edge(pb,pc),scene_projected_edge(pc,pa),scene_projected_edge(pa,pb));
 let sum=w.x+w.y+w.z;
 if ((any(w<0.) && any(w>0.)) || !finite(sum) || sum==0.) {
  return false;
 }
 // Weighted offsets can cancel across a long edge, losing a short hit.
 // Solve the plane from the vertex with the smallest absolute dot terms.
 // Retain the rounded product's residual in the cross of nearly parallel edges.
 let bary=w/sum;
 let ab=b-a;
 let ac=c-a;
 let p=ab.yzx*ac.zxy;
 let n=fma(-ab.zxy,ac.yzx,p)+fma(ab.yzx,ac.zxy,-p);
 float t;
 let nd=dot(n,direction);
 if (abs(nd)>dot(abs(n),d)*(1./1048576.)) {
  let oa=a-origin;
  let ob=b-origin;
  let oc=c-origin;
  let best=select(dot(abs(n),abs(oa))<dot(abs(n),abs(ob)),oa,ob);
  let offset=select(dot(abs(n),abs(best))<dot(abs(n),abs(oc)),best,oc);
  // Keep the low parts of both products and sums on a tilted face.
  let terms=n*offset;
  let residual=fma(n,offset,-terms);
  let xy=fma(1.,terms.x,terms.y);
  let xyz=fma(1.,xy,terms.z);
  let lost=scene_sum_residual(terms.x,terms.y,xy)+scene_sum_residual(xy,terms.z,xyz);
  let num=fma(1.,xyz,lost+residual.x+residual.y+residual.z);
  // Correct reciprocal rounding so an exact interval endpoint stays exact.
  let q=num/nd;
  t=q+fma(-q,nd,num)/nd;
 } else {
  // At grazing angles the plane divisor can lose its sign. Recover t
  // from the projection instead, retaining the exact common offset.
  let offsets=float3(a[k],b[k],c[k])-origin[k];
  let along=select(all(offsets==offsets.xxx),offsets.x,dot(bary,offsets));
  t=along/direction[k];
 }
 hit=float4(t,bary.yz,select(direction[k]<0.,sum,-sum));
 return true;
}

// Instance `index`'s nearest accepted hit closer than `maximum_before`, or
// with `any_hit` its first: its model's QBVH4 walked with the ray in model
// space. Traversal and leaf intersection are fused to keep register pressure
// low and avoid per-leaf function call overhead.
RawSceneHit scene_trace_model(
 uint index,
 SceneRay ray,
 bool any_hit,
 uint2 receiver,
 uint sides,
 bool open_end,
 float maximum_before,
 inout uint visits,
 inout SceneBvhStack stack) {
 var closest=RawSceneHit(uint4(0u),float4(0.));
 let root=scene_instances[scene_instance_word(index)+SCENE_INSTANCE_BVH_ROOT];
 if (root==0u) {
  return closest;
 }
 // Do not normalize the transformed direction: retaining its magnitude
 // preserves WORLD t under arbitrary scale.
 let inverse_world=scene_instance_inverse(index);
 let origin=(mul(float4(ray.origin.xyz,1.),inverse_world)).xyz;
 let direction=(mul(float4(ray.direction.xyz,0.),inverse_world)).xyz;
 if (!all_finite(float4(origin,0.)) || !all_finite(float4(direction,0.))) {
  return closest;
 }
 var maximum=maximum_before;
 let t_min=ray.origin.w;
 let t_max=ray.direction.w;
 let slabs=scene_slab_ray(origin,direction);
 let base=stack.top;
 let length=instance_words();
 let mesh_word=scene_instance_mesh(index);
 var curr=root;
 var ov=SceneBvhOverflow(0u,0u,0u,0u);

 for(var turns=0u;turns<SCENE_BVH_MOST_VISITS;turns++) {
  var leaf_ref=0u;
  if (curr==0u) {
#ifdef WORLD_TRACE
   if (!ray_bvh_interiors_enabled) { break; }
#endif
   if (ov.leaf_mask!=0u || ov.next!=0u) {
    leaf_ref=scene_bvh_overflow_step(ov,slabs,t_min,maximum,visits,length);
    if (scene_bvh_exhausted(visits)) {
     break;
    }
    if (leaf_ref==0u) {
     continue;
    }
   } else if (stack.top>base) {
    stack.top-=1u;
    curr=stack.nodes[stack.top];
   } else {
    break;
   }
  }
  if (leaf_ref==0u) {
   if (!scene_bvh_visit(visits)) {
    break;
   }
   if ((curr&SCENE_BVH_LEAF_BIT)!=0u) {
    leaf_ref=curr;
    curr=0u;
    if (!scene_bvh_leaf_valid(leaf_ref,length)) {
     visits=SCENE_BVH_MOST_VISITS+1u;
     break;
    }
   } else {
    if (
#ifdef WORLD_TRACE
        !ray_bvh_interiors_enabled ||
#endif
        length<SCENE_BVH_NODE_WORDS || curr>max(length,SCENE_BVH_NODE_WORDS)-SCENE_BVH_NODE_WORDS) {
     visits=SCENE_BVH_MOST_VISITS+1u;
     break;
    }
    let res=scene_node4_intersect(curr,slabs,t_min,maximum);
    let mask=res.mask;
    if (mask==0u) {
     curr=0u;
     continue;
    }
    // Validate preorder invariant for every hit interior child.
    let c=res.children;
    if ((c.x!=0u && (c.x&SCENE_BVH_LEAF_BIT)==0u && c.x<=curr) ||
       (c.y!=0u && (c.y&SCENE_BVH_LEAF_BIT)==0u && c.y<=curr) ||
       (c.z!=0u && (c.z&SCENE_BVH_LEAF_BIT)==0u && c.z<=curr) ||
       (c.w!=0u && (c.w&SCENE_BVH_LEAF_BIT)==0u && c.w<=curr)) {
     visits=SCENE_BVH_MOST_VISITS+1u;
     break;
    }
    let next_child=scene_bvh_select_child(curr,res,any_hit,stack,ov,visits,length);
    if (scene_bvh_exhausted(visits)) {
     break;
    }
    if (next_child==0u) {
     curr=0u;
     continue;
    }
    if ((next_child&SCENE_BVH_LEAF_BIT)!=0u) {
     leaf_ref=next_child;
     curr=0u;
     if (!scene_bvh_leaf_valid(leaf_ref,length)) {
      visits=SCENE_BVH_MOST_VISITS+1u;
      break;
     }
    } else {
     curr=next_child;
     continue;
    }
   }
  }
  // Use inline geometry except for ambiguous edge signs.
  let leaf_records=scene_bvh_leaf(leaf_ref,SCENE_BVH_PRIMITIVE_WORDS);
  let leaf_count=min(leaf_records.y,SCENE_BVH_LEAF_PRIMITIVES);
  for(var primitive=0u;primitive<leaf_count;primitive++) {
   let leaf=leaf_records.x+primitive*SCENE_BVH_PRIMITIVE_WORDS;
   let a=scene_bvh_v3(leaf+SCENE_BVH_PRIMITIVE_V0);
   let e1=scene_bvh_v3(leaf+SCENE_BVH_PRIMITIVE_E1);
   let e2=scene_bvh_v3(leaf+SCENE_BVH_PRIMITIVE_E2);
   let pvec=cross(direction,e2);
   let det=dot(e1,pvec);
   // No grazing-angle epsilon: a small nonzero determinant is a valid solve.
   if (!finite(det) || det==0.) {
    continue;
   }
   let abs_det=abs(det);
   let sign_det=select(det<0., -1., 1.);
   let offset=origin-a;
   let u_s=dot(offset,pvec)*sign_det;
   let qvec=cross(offset,e1);
   let v_s=dot(direction,qvec)*sign_det;
   // Each signed weight is a sum of triple products. Bound their absolute
   // terms before cancellation, allowing 16 f32 roundings for differences,
   // cross/dot and the final sum. This selects a second solve, never a hit.
   let extent=abs(e1)+abs(e2);
   let distance=abs(offset);
   let products=extent.yzx*(extent.zxy+distance.zxy)+distance.yzx*extent.zxy;
   let error=dot(abs(direction),products)*(1./1048576.);
   let edge=min(min(u_s,v_s),abs_det-(u_s+v_s));
   if (edge < -error) {
    continue;
   }
   let mesh_id=scene_instances[leaf+SCENE_BVH_PRIMITIVE_MESH];
   let primitive_id=scene_instances[leaf+SCENE_BVH_PRIMITIVE_TRIANGLE];
   let mesh=mesh_word+mesh_id*SCENE_MESH_WORDS;
   var hit=float4(float3(dot(e2,qvec)*sign_det,u_s,v_s)/abs_det,det);
   if (edge<=error || !finite(error)) {
    if (!scene_projected_hit(mesh,primitive_id,origin,direction,a,hit)) {
     continue;
    }
   }
   let t=hit.x;
   if (!all_finite(hit) || t<t_min || t>maximum || (open_end && t>=t_max)) {
    continue;
   }
   if (!scene_accepts_triangle(index,mesh,primitive_id,receiver)) {
    continue;
   }
   // Round the accepted coordinates into the simplex only after testing
   // all three edge signs independently.
   let u=min(hit.y,1.);
   let v=min(hit.z,1.-u);
   let candidate=SceneCandidate(index,mesh_id,primitive_id,t,float2(u,v),hit.w);
   if (!scene_accepts_solved(ray,candidate,mesh,maximum,sides,open_end)) {
    continue;
   }
   maximum=t;
   closest=RawSceneHit(uint4(1u,index,mesh_id,primitive_id),float4(t,u,v,0.));
   if (any_hit) {
    stack.top=base;
    return closest;
   }
  }
 }
 stack.top=base;
 return closest;
}

// The instance BVH at `root` (a header root, zero when it bounds nothing)
// walked with the world-space ray after `nearest`: the nearest accepted hit
// closer than it, or with `any_hit` the first; else `nearest`.
RawSceneHit scene_trace_instances(
 uint root,
 SceneRay ray,
 bool any_hit,
 uint2 receiver,
 uint sides,
 bool open_end,
 RawSceneHit nearest,
 inout uint visits,
 inout SceneBvhStack stack) {
 var closest=nearest;
 if (root==0u) {
  return closest;
 }
 var maximum=select(nearest.intersection.x!=0u, nearest.coords.x, ray.direction.w);
 let length=instance_words();
 let slabs=scene_slab_ray(ray.origin.xyz,ray.direction.xyz);
 let base=stack.top;
 var curr=root;
 var ov=SceneBvhOverflow(0u,0u,0u,0u);
 for(var turns=0u;turns<SCENE_BVH_MOST_VISITS;turns++) {
  var leaf_ref=0u;
  if (curr==0u) {
#ifdef WORLD_TRACE
   if (!ray_bvh_interiors_enabled) { break; }
#endif
   if (ov.leaf_mask!=0u || ov.next!=0u) {
    leaf_ref=scene_bvh_overflow_step(ov,slabs,ray.origin.w,maximum,visits,length);
    if (scene_bvh_exhausted(visits)) {
     break;
    }
    if (leaf_ref==0u) {
     continue;
    }
   } else if (stack.top>base) {
    stack.top-=1u;
    curr=stack.nodes[stack.top];
   } else {
    break;
   }
  }
  if (leaf_ref==0u) {
   if (!scene_bvh_visit(visits)) {
    break;
   }
   if ((curr&SCENE_BVH_LEAF_BIT)!=0u) {
    leaf_ref=curr;
    curr=0u;
    if (!scene_bvh_leaf_valid(leaf_ref,length)) {
     visits=SCENE_BVH_MOST_VISITS+1u;
     break;
    }
   } else {
    if (
#ifdef WORLD_TRACE
        !ray_bvh_interiors_enabled ||
#endif
        length<SCENE_BVH_NODE_WORDS || curr>max(length,SCENE_BVH_NODE_WORDS)-SCENE_BVH_NODE_WORDS) {
     visits=SCENE_BVH_MOST_VISITS+1u;
     break;
    }
    let res=scene_node4_intersect(curr,slabs,ray.origin.w,maximum);
    let mask=res.mask;
    if (mask==0u) {
     curr=0u;
     continue;
    }
    let c=res.children;
    if ((c.x!=0u && (c.x&SCENE_BVH_LEAF_BIT)==0u && c.x<=curr) ||
       (c.y!=0u && (c.y&SCENE_BVH_LEAF_BIT)==0u && c.y<=curr) ||
       (c.z!=0u && (c.z&SCENE_BVH_LEAF_BIT)==0u && c.z<=curr) ||
       (c.w!=0u && (c.w&SCENE_BVH_LEAF_BIT)==0u && c.w<=curr)) {
     visits=SCENE_BVH_MOST_VISITS+1u;
     break;
    }
    let next_child=scene_bvh_select_child(curr,res,any_hit,stack,ov,visits,length);
    if (scene_bvh_exhausted(visits)) {
     break;
    }
    if (next_child==0u) {
     curr=0u;
     continue;
    }
    if ((next_child&SCENE_BVH_LEAF_BIT)!=0u) {
     leaf_ref=next_child;
     curr=0u;
     if (!scene_bvh_leaf_valid(leaf_ref,length)) {
      visits=SCENE_BVH_MOST_VISITS+1u;
      break;
     }
    } else {
     curr=next_child;
     continue;
    }
   }
  }
  let leaf_records=scene_bvh_leaf(leaf_ref,SCENE_BVH_INSTANCE_WORDS);
  let leaf_count=min(leaf_records.y,SCENE_BVH_LEAF_PRIMITIVES);
  for(var leaf=0u;leaf<leaf_count;leaf++) {
   let index=scene_instances[leaf_records.x+leaf*SCENE_BVH_INSTANCE_WORDS];
   let hit=scene_trace_model(index,ray,any_hit,receiver,sides,open_end,maximum,visits,stack);
   if (hit.intersection.x==0u) {
    continue;
   }
   maximum=hit.coords.x;
   closest=hit;
   if (any_hit) {
    stack.top=base;
    return closest;
   }
  }
 }
 stack.top=base;
 return closest;
}

// The walk of a valid ray over the instance BVHs of `kinds`
// (SCENE_KIND_*), the static one first, then the moving one within its
// nearest hit: the nearest accepted hit nearer than `nearest`, or with
// `any_hit` the first, leaving `receiver`, accepting `sides`, its
// interval's end excluded when `open_end`; else `nearest`. The two walks
// share one visit budget, and a ray that exhausts it reports a miss.
RawSceneHit scene_walk(SceneRay ray,uint kinds,bool any_hit,uint2 receiver,uint sides,bool open_end,RawSceneHit nearest) {
 let miss=RawSceneHit(uint4(0u),float4(0.));
 var hit=nearest;
 var visits=0u;
 SceneBvhStack stack = {};
 uint roots[2]={0u,0u};
 var count=0u;
 if ((kinds&SCENE_KIND_STATIC)!=0u) {
  let root=scene_source[SCENE_HEADER_STATIC_ROOT];
  if (root!=0u) {
   roots[count]=root;
   count+=1u;
  }
 }
 if ((kinds&SCENE_KIND_MOVING)!=0u) {
  let root=scene_source[SCENE_HEADER_MOVING_ROOT];
  if (root!=0u) {
   roots[count]=root;
   count+=1u;
  }
 }
 for (var kind=0u;kind<count;kind++) {
  hit=scene_trace_instances(roots[kind],ray,any_hit,receiver,sides,open_end,hit,visits,stack);
  if (scene_bvh_exhausted(visits)) {
   scene_observe_walks(visits);
   return miss;
  }
  if (any_hit && hit.intersection.x!=0u) {
   scene_observe_walks(visits);
   return hit;
  }
 }
 scene_observe_walks(visits);
 return hit;
}

uint instance_words() {
 __target_switch {
  case metal: return sgl_sizes[INSTANCE_SIZE_INDEX]/4u;
  default:
   uint count,stride;
   scene_instances.GetDimensions(count,stride);
   return count;
 }
}
