# Screen-space ambient occlusion and temporal visibility

[`sgl.ao`](../pkg/ao/README.md) records work on the caller's encoder. Use one device and queue throughout. Keep borrowed handles alive through submission and release pass owners before the device. Sizes are physical pixels. Zero extents are invalid. Exceeding device limits reports `DeviceLimit`.

## Inputs and schedule

`AmbientOcclusionPass.new(gpu)` uploads the 64×64 Hilbert table. `.Off` yields no target. Otherwise `encode` requires nonzero, equally sized single-sample depth, normal and motion views. The projection must have nonzero X and Y scales. Supply unjittered current-minus-previous UV motion, with W positive on valid surfaces. A two-channel motion texture supplies W = 1. The camera carries current and previous NDC jitter separately.

The pass records two depth prefilters for five mips, XeGTAO evaluation, and one fused reconstruction and temporal resolve. Targets below 16 pixels on either axis use full resolution. Low uses half resolution on both axes for larger views. Other qualities use checkerboard evaluation. Low, Medium, High and Ultra respectively use 1×2, 2×2, 3×3 and 9×3 slices and steps. R16 depth storage and half-precision temporal math depend on separate device features.

## Packed output and history

The full-size R32Uint word stores visibility in bits 0–15 as UNORM16 and the world-space bent normal in bits 16–31 as two octahedral SNORM8 components. X byte 0x80 denotes no normal. Open sky is `0x0080ffff`. The relative depth Gaussian uses sigma 0.0075 and an exp2 coefficient of `-1.4426950408889634 / (2.0 * 0.0075 * 0.0075)`. The private chart stores depth in 13 bits, fast visibility and deviation in seven bits each, then count minus one in five bits.

Reset, invalid history, changed quality or radius, and resized working storage restart accumulation. Radius is clamped to 0.01–10000. `output(true)` exposes only pending work. `settle(true)` commits the ping-pong slot and settings. `settle(false)` restores displaced storage and history. `settle_sample(.Sample)` accepts submitted storage without advancing logical history. Retire borrowed views with `forget_view` or clear all input bindings with `forget_inputs`.
