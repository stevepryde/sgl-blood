// SPDX-License-Identifier: MIT OR Apache-2.0
// Dense alive list inspired by Wicked Engine wiEmittedParticle.cpp (../../LICENSE-wicked.txt).
struct ParticleSimUniform {
    float4 rebase_dt;
    float4 gravity_drag;
    float4 wind_time;
    float4 turb;
    float4 jitter;
    uint4 counts;
    uint4 flags;
};
struct GpuBurst {
    float4 pos_spread;
    float4 prev_radius;
    float4 vel_size;
    uint4 end_color;
};
[[vk::binding(0,0)]] ConstantBuffer<ParticleSimUniform> sim;
[[vk::binding(1,0)]] StructuredBuffer<uint4> src_state;
[[vk::binding(2,0)]] RWStructuredBuffer<Atomic<uint>> dst_state;
[[vk::binding(3,0)]] RWStructuredBuffer<uint> dst_indirect;
[[vk::binding(4,0)]] StructuredBuffer<GpuBurst> bursts;

void write_args(uint n) {
    dst_indirect[0]=(n+63u)>>6u;
    dst_indirect[1]=1u;
    dst_indirect[2]=1u;
    dst_indirect[3]=0u;
    dst_indirect[4]=6u;
    dst_indirect[5]=n;
    dst_indirect[6]=0u;
    dst_indirect[7]=0u;
}

[shader("compute")]
[numthreads(1,1,1)]
void vfx_particle_prepare() {
    for(uint i=0;i<4;++i) dst_state[i].store(0u);
    write_args(0u);
}

float3 abc_curl(float3 q) {
    return float3(sin(q.y) - cos(q.z), sin(q.z) - cos(q.x), sin(q.x) - cos(q.y));
}
float3 sample_turbulence(float3 pos, float time, float strength, float freq, float speed) {
    if (abs(strength) <= 1e-6 || freq <= 0.0) return float3(0.0);
    let q = pos * freq + float3(1.0, 1.318034, 0.8660254) * (time * speed);
    return (abc_curl(q) + 0.5 * abc_curl(q * 2.03 + float3(1.7, 2.3, 3.1))) * (0.5 * strength);
}
void integrate(float3 pos,float3 v,float age,float lifetime,float dt,uint4 appearance) {
    if(age>=lifetime) return;
    let ambient=sim.wind_time.xyz+sample_turbulence(pos,sim.wind_time.w,sim.turb.x,sim.turb.y,sim.turb.z);
    let d=exp(-min(sim.gravity_drag.w*dt,80.0));
    let next_v=ambient+(v-ambient+sim.gravity_drag.xyz*dt)*d;
    let next_p=pos+0.5*(v+next_v)*dt;
    let slot=dst_state[0].add(1u);
    if(slot>=sim.counts.x) return;
    let base=4u+12u*slot;
    let a=asuint(float4(next_p,age));
    let b=asuint(float4(next_v,lifetime));
    for(uint i=0;i<4;++i) {
        dst_state[base+i].store(a[i]);
        dst_state[base+4u+i].store(b[i]);
        dst_state[base+8u+i].store(appearance[i]);
    }
}

[shader("compute")]
[numthreads(64,1,1)]
void vfx_particle_simulate(uint3 id:SV_DispatchThreadID) {
    let prev_n=min(src_state[0].x,sim.counts.x);
    if(sim.flags.x!=0u || id.x>=prev_n) return;
    let base=1u+3u*id.x;
    let p=asfloat(src_state[base]);
    let v=asfloat(src_state[base+1u]);
    let dt=sim.rebase_dt.w;
    integrate(p.xyz+sim.rebase_dt.xyz,v.xyz,p.w+dt,v.w,dt,src_state[base+2u]);
}

// PCG RXS-M-XS. The upper 24 bits produce exactly representable fractions below one.
float random01(uint seed) {
    let state=seed*747796405u+2891336453u;
    let mixed=((state>>((state>>28u)+4u))^state)*277803737u;
    return float(((mixed>>22u)^mixed)>>8u)*(1.0/16777216.0);
}
float3 ball(uint seed) {
    let y=2.0*random01(seed)-1.0;
    let a=6.28318530718*random01(seed+1u);
    let r=sqrt(max(0.0,1.0-y*y));
    return float3(r*cos(a),y,r*sin(a))*pow(max(random01(seed+2u),1e-12),1.0/3.0);
}

[shader("compute")]
[numthreads(64,1,1)]
void vfx_particle_emit(uint3 id:SV_DispatchThreadID) {
    if(id.x>=sim.counts.y) return;
    var lo=0u;
    var hi=sim.counts.z;
    for(uint i=0;i<32u;++i) {
        if(lo>=hi) break;
        let mid=lo+(hi-lo)/2u;
        if(id.x<bursts[mid].end_color.x) hi=mid;
        else lo=mid+1u;
    }
    if(lo>=sim.counts.z) return;
    let b=bursts[lo];
    let seed=sim.counts.w+id.x;
    let u=random01(seed);
    let word=seed*8u+0x80000000u;
    let pos=lerp(b.pos_spread.xyz,b.prev_radius.xyz,u)+ball(word)*b.prev_radius.w;
    let v=b.vel_size.xyz+ball(word+3u)*b.pos_spread.w;
    let lifetime=sim.turb.w*(1.0+(2.0*random01(word+6u)-1.0)*sim.jitter.x);
    let size=b.vel_size.w*(1.0+(2.0*random01(word+7u)-1.0)*sim.jitter.y);
    let age=u*sim.rebase_dt.w;
    integrate(pos,v,age,lifetime,age,uint4(asuint(size),seed,0u,b.end_color.y));
}

[shader("compute")]
[numthreads(1,1,1)]
void vfx_particle_finalize() {
    let n=min(dst_state[0].load(),sim.counts.x);
    dst_state[0].store(n);
    write_args(n);
}
