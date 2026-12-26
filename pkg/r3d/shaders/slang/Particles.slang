// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
// Particle parameters and dense state (shading/particles.rs).
struct ParticleParams {
 float3 origin;
 float size;
 float3 extent;
 float lifetime;
 float3 gravity;
 float drag;
 float4 color;
 float2 size_scale;
 float fade_in;
 float fade_out;
 float size_jitter;
 float brightness_jitter;
 float max_size;
 float dt;
 uint count;
 uint seed;
 float soft_distance;
 uint burst_count;
};
struct Burst {
 float3 position;
 float spread;
 float3 velocity;
 uint end;
};
struct Particle {
 float3 position;
 float age;
 float3 velocity;
 float size_factor;
 float3 previous;
 uint appearance;
};

struct ParticleAppearance {
 float rotation;
 float rotation_jitter;
 float angular_velocity;
 float angular_velocity_jitter;
 float3 color_end;
 uint atlas_mode;
 uint columns;
 uint rows;
};

static const uint RANDOM_CELL = 1u;

// PCG RXS-M-XS. Preserve the five original inputs per birth.
uint particle_random(uint word) {
 let state=word*747796405u+2891336453u;
 let mixed=((state>>((state>>28u)+4u))^state)*277803737u;
 return (mixed>>22u)^mixed;
}
float variation(uint word) {
 return float(particle_random(word))*(2./4294967296.)-1.;
}
uint particle_words(uint birth_word) {
 return birth_word*5u;
}
float particle_brightness(uint birth_word,float jitter) {
 return 1.+variation(particle_words(birth_word)+4u)*jitter;
}

// One count lane precedes three 16-byte lanes per particle.
Particle readParticle(uint index) {
 uint i = 1u + 3u*index;
 float4 a = asfloat(live[i]), b = asfloat(live[i+1]);
 uint4 c = live[i+2];
 return Particle(a.xyz, a.w, b.xyz, b.w, asfloat(c.xyz), c.w);
}
