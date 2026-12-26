// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
// A light as it reaches one receiver point, as Filament's Light: the unit
// direction toward the light, the radiance it brings, the fraction of it
// that is unoccluded at the receiver's side and at its other side, which a
// surface that passes diffuse light through takes it on (its transmitted
// lobe, surface_transmitted_brdf; 0 for every other receiver and light), the
// scale of its specular lobes (Godot's light_specular; 1 is physical), and
// its size: the radius of the sphere it shines from over the distance to
// its centre, or a directional light's disc radius, which widens its
// highlights (pbr_sized_light), 0 for a point. Each light builds one for
// the point, and surface_direct_light (surface.wgsl) shades it. A sample
// with zero visibility on both sides does not reach the point. A
// rectangle's names its scene light, whose face surface_direct_light
// integrates, and its radiance is the face's luminance; any other light's
// is NO_RECT_LIGHT.
struct LightSample {
 float3 direction;
 float3 radiance;
 float visibility;
 float transmitted_visibility;
 float specular;
 uint rect;
 float size;
};
static const uint NO_RECT_LIGHT=0xffffffffu;
