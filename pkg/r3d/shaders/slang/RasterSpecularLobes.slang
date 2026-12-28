// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
// What a screen-space method returned for a surface's traced lobe at its
// pixel: radiance premultiplied by the confidence in it (rgb) and that
// confidence (a), with the method's cutoff and fade in perceptual roughness
// (specular_trace_fade). A cutoff of 0 is no result: the lobe takes its
// environment specular alone.
struct TracedReflection {
 float4 bounce;
 float4 reflected;
 float cutoff;
 float fade;
};
TracedReflection untraced_reflection() {
 return TracedReflection(float4(-1.),float4(0.),0.,0.);
}
// The traced lobe's specular: its response times the method's radiance
// (`reflected.rgb`, premultiplied by its confidence `reflected.a`) where the
// lobe takes it (`fade`, specular_trace_fade), and its `fallback` radiance
// for the rest, so the lobe counts once whatever share of it the method
// resolved. Bevy composites its SSR this way, and AMD's SSSR blends the
// environment into each missed ray.
float3 specular_traced(SpecularLobe lobe,float4 reflected,float fade,float3 fallback) {
 return lobe.response*(reflected.rgb*fade+fallback*specular_fallback_share(reflected.a,fade));
}
