# Shared shader library contract

[`sgl.shaders`](../pkg/shaders/README.md) supplies [Slang headers](../pkg/shaders/slang/sgl/)
and a Blood `Module` for standalone programs. The headers take their inputs
from the caller. They require no renderer, scene layout or implicit bindings.
Use finite inputs, unit normals and directions, and linear RGB unless a
function explicitly takes encoded data. View and light vectors point away
from the surface.

## Compilation and ownership

Include a standard header with `#include <sgl/brdf.slang>`. Quoted includes
search the including file's directory first. Both forms search `-I`
directories in order before the library. Use `-D NAME=VALUE` for definitions.
Declare uniforms in constant buffers and give resources explicit bindings.
Call functions that take screen derivatives in uniform fragment control
flow. Use explicit gradients or filter widths in other stages.

`sgl-shaders compile` accepts vertex, fragment and compute entries. Repeated
`--entry` options select stages. The compiler checks the WGSL and the flattened
native sources for Metal and SPIR-V before writing the Blood module. The
constant is private unless exported with `--public`.

`Module.source_for_backend` selects WGSL for backend 0, Metal Slang for 1
and SPIR-V input Slang for Vulkan and D3D12. `source(device)` and
`compile(device)` use device limit 30. Compilation returns zero on failure.
The caller owns each successful shader handle and releases it through
`sgl.gpu.Driver.release(sgl.gpu.SHADER, handle)` on the same device.

## Coordinates, depth and motion

- World space is right-handed with Y up. The camera looks down negative Z.
  UV starts at the top left. NDC XY is `(2u − 1, 1 − 2v)`. Device depth is
  reversed, with 1 at the near plane and 0 at the far boundary.
- Upload a Blood `math.Mat4` by columns in either compiler layout. Element
  (row, column) starts at byte `16 * column + 4 * row`. The default is
  column-major. `--row-major` sets `SGL_MATRIX_ROW_MAJOR=1`. Use
  `sgl_mul_mat4`, `sgl_mat4_elem` and `sgl_mat4_row` to preserve the same
  mathematical transform without changing the upload.
- In [packing.slang](../pkg/shaders/slang/sgl/packing.slang), infinite
  reversed depth linearizes to `near / max(z, 1e-30)`. For projection P,
  positive view distance is `(z P33 − P23) / (z P32 − P22)`, clamped to
  [0, 1e30]. Nonpositive depth or a denominator of magnitude at most 1e-30
  returns 1e30. World reconstruction divides inverse-projected XYZ by W,
  returning zero for |W| at most 1e-30.
- Velocity is unjittered current UV minus previous UV. Equal visible clip
  positions give exactly zero. Limit the largest absolute component to 2,
  preserving direction. A previous W at or behind zero uses the limiting
  direction at that bound, or (2, 0) if the direction vanishes.

Octahedral normals use signed XY in [−1, 1] and fold the negative Z
hemisphere. Half pairs and signed normalized bytes pack the first component
in the least significant bits. Interleaved gradient noise repeats after 64
frames. Blue noise wraps integer coordinates at the supplied texture size.

Triplanar weights normalize `abs(N)^max(sharpness, 1)` with a denominator
floor of 1e-12. The default fourth power uses two squarings. The X, Y and Z
projections use UV pairs (−sign(X)z, −y), (x, sign(Y)z) and (sign(Z)x, −y),
taking a zero normal component as positive. Tangent +Y follows decreasing V.
UDN projects the weighted perturbation onto the base tangent plane. Whiteout
scales the normal component of each projection by its nonnegative map Z.
Both preserve the base normal for a flat (0, 0, 1) map.

## Reflectance and filtering

[brdf.slang](../pkg/shaders/slang/sgl/brdf.slang) uses perceptual roughness
r and GGX alpha `r²`. `sgl_ggx_specular` takes r, while `sgl_ggx_lobe`
takes alpha. The lobe combines Schlick Fresnel, the GGX distribution and
height-correlated Smith visibility. Apply the incident cosine and any
multiple-scattering gain separately. Use the surface normal when the squared
length of V + L is at most 1e-12.

For anisotropy strength s in [0, 1], the bitangent alpha is r² and the
tangent alpha interpolates from r² to 1 by s². A disabled axis or
`|N × T|² <= 1e-12` uses the isotropic lobe at the bitangent alpha. For
the other cases, with B the normalized cross product and H the half vector,
form `f = (ab T·H, at B·H, at ab saturate(N·H))`. Divide `at ab` by
`max(dot(f,f), 1e-12)` before squaring the quotient in the distribution.
The Smith denominator is at least 1e-6. The raw lobe stays finite even for
H = −N, before the caller multiplies it by zero.

`sgl_dfg_approx` evaluates the analytic split-sum fit with N·V clamped to
[0, 1] and r to [0.045, 1]. Its scale A is in [0, 1] and bias B in
[0, 1 − A]. Single scattering is `F0 A + F90 B`. The per-channel gain is
the reciprocal of `max(1 − (1 − A − B) (F0 + (1 − F0)/21), 1e-4)`.
A white reflector with F0 = F90 = 1 returns unit energy. The environment
weights mix the dielectric and metal lobes and reserve the unscattered
dielectric share for diffuse light.

Lambert diffuse is albedo divided by π. For wrap w clamped to [0, 1],
`sgl_wrap_ndl(u,w) = max(0, u + w) / (1 + w)²`. Its integral over the
whole sphere is π, including the back-lit band. Volume transmission is
`exp(−coefficient * distance)` with nonnegative coefficients and distance.

[specular_aa.slang](../pkg/shaders/slang/sgl/specular_aa.slang) adds
nonnegative variance to r⁴, saturates and takes the fourth root. Clamp r to
[0.045, 1] first. Geometric variance defaults to 0.3 times the sum of
squared normal derivatives, capped at 0.2. Toksvig filtering takes the
decoded tangent normal before normalization or scaling. Lengths at least
0.994 contribute zero. Variance is capped at 0.5. The water filter caps
geometric variance at 0.12 and respects the supplied roughness ceiling.

## Stylized lighting and shadows

[stylized.slang](../pkg/shaders/slang/sgl/stylized.slang) smooths a toon
threshold over the largest of softness, the Euclidean derivative width and
1e-6. Rim lighting optionally gates the grazing term by light visibility
and upward orientation. Foliage transmission attenuates with thickness
and falls back to the opposite light direction if distortion cancels it.

For `sgl_shadow_tint`, clamp albedo to nonnegative values and tint to [0, 1].
An albedo peak at most 1e-6 gives black. Multiply albedo by tint and raise
the product's peak, preserving channel ratios, to at least the albedo peak
times the greater of Rec. 709 tint luminance and the clamped shadow floor.
If the product peak is at most 1e-6, scale the original albedo by that
luminance factor. Interpolate back to albedo by the saturated lit band.

[shadows_sample.slang](../pkg/shaders/slang/sgl/shadows_sample.slang) takes
up to four orthographic reversed-Z cascades in increasing positive view
distance. Select the first far bound strictly beyond the receiver and blend
into the next over the last 20% by default. Outside all cascades or outside
a valid projection, visibility is one. Scale directional normal bias by
world texel size and sin θ, then add depth bias toward the light. Use 2×2
comparison filtering for zero softness. Soft shadows use nine weighted
samples or a rotated 16-tap Vogel filter for wide penumbras. Blocker search
caps each depth at the physical near plane before averaging.

## Atmosphere and fog

[atmosphere_sample.slang](../pkg/shaders/slang/sgl/atmosphere_sample.slang)
uses metres, radius measured from the planet centre and azimuth
`atan2(x, −z)`. At the zenith the zero pair gives angle zero. Sky mapping
clamps radius to the ground before computing the horizon. Default ground
and top radii are 6,360,000 and 6,460,000 m. Aerial slice i ends at
`reach * ((i + 1) / slices)²`, with 32 slices over 32 km by default.
Fade the nearest slice from transparent air.

For exponential height fog, start at the nonnegative start distance and
clamp the remaining length L to [0, 1e12]. Zero length or nonpositive base
density gives (0, 0, 0, 1). For nonnegative falloff k and unit ray direction
D, use the denser endpoint so both ray directions integrate the same layer.

```text
a = k * (start_y − base_height)
b = a + k * D.y * L
d = abs(b − a)
peak = min(base_density * exp(clamp(−min(a,b), −80, 40)), 1e20)
factor = 1 − d/2 + d²/6                  when d <= 1e-4
         (1 − exp(−min(d,80))) / d       otherwise
T = exp(−clamp(peak * L * factor, 0, 80))
```

The result is (tint × (1 − T), T). Tint adds sun inscattering weighted by
`saturate(dot(D, toward_sun))^max(sun_exponent, 1)`. Composite as
`scene * T + fog.rgb`. For premultiplied input, scale the fog contribution
by coverage as well.

## Shared screen helpers

`color_space.slang` supplies linear Rec. 709 luminance, sRGB transfer and
exponent-bit finite checks that work under fast math. The finite scene
reader bounds half-float overflow at 65,504. `dimensions.slang` provides
texture extents, array layer counts and the native SPIR-V dispatch grid.
`fullscreen.slang` constructs a screen-covering triangle from vertex IDs.
