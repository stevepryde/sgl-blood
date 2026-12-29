# Custom scene-ray passes

Use `sgl.r3d.low_level.TracePaths.new` with a
`sgl.r3d.low_level.TraceStage` compiled from trusted Slang.
The stage owns its compute entry points and group 3 resources. The renderer
provides the [scene traversal functions](../pkg/r3d/shaders/slang/SceneRaysTrace.slang)
and [observation counters](../pkg/r3d/shaders/slang/SceneRayCosts.slang).

## Compile a stage

Save this example as `shoot.slang`. Each workgroup shoots four rays down
the negative Z axis. It writes distance and two barycentric coordinates for
each hit and zero for a miss.

```slang
[[vk::binding(0, 3)]] [format("rgba16f")] WTexture2D<float4> results;

void shoot(uint i) {
    let ray = SceneRay(float4(float(i), 0., 2., 0.), float4(0., 0., -1., 10.));
    results.Store(uint2(i, 0), scene_trace_nearest(ray, SCENE_SIDES_BOTH).coords);
}

[shader("compute")] [numthreads(4, 1, 1)]
void trace(uint3 id : SV_DispatchThreadID) {
    shoot(id.x);
}

[shader("compute")] [numthreads(4, 1, 1)]
void observed(uint3 id : SV_DispatchThreadID, uint3 group : SV_GroupID, uint lane : SV_GroupIndex) {
    shoot(id.x);
    scene_store_costs(group.x, lane, 0u, scene_ray_work, 4u);
}
```

Generate the factory inside your Blood package. Set `--namespace` to the
package namespace. The [Blood shader tool](getting-started.md#shader-cache-and-authoring) uses `.local/slang/bin/slangc`
from the SGL checkout. Pass `--slangc` to select a different SDK path.

```sh
out/sgl-shaders trace shoot.slang --namespace demo \
    --name shoot_stage -o shoot_stage.blood
```

The generated file includes one portable WebGPU module for all entries.
Native devices compile the Slang entries against the renderer's shared
traversal code, selecting packed materials or texture arrays and, when
a TLAS is bound, the device's hardware query mode. Rebuild the asset
after changing the stage or updating the renderer's ray providers.

Declare the format of each storage texture, as in the example above. For
an `RWTexture2D<uint>` backed by R32Uint, use `[format("r32ui")]` so
Vulkan devices can use it without support for unformatted storage access.

Pass group 3 storage buffer counts in a uniform. Slang 2026.24.2 cannot
translate a storage buffer's `GetDimensions` call to Metal.

## Dispatch

Create the paths once per device and layout. Here `layouts` is a borrowed
`sgl.r3d.low_level.BindLayouts` from `scene.layouts()` and binding 0 is a writable RGBA16F texture.

```blood
let paths = sgl.r3d.low_level.TracePaths.new(device,layouts,shoot_stage(),[0,4,13,5])?
```

After [preparing the scene and encoding ray updates](r3d-pipeline.md#layer-3c--portable-scene-rays),
record a dispatch into the host's open compute pass. This example needs
a storage texture at least eight pixels wide.

```blood
let request = sgl.r3d.low_level.TraceDispatch {
    entry:"trace",lit,scene:scene.scene_group(),maps,
    resources:[0,3,results_view,0,0],grid:[2,1]
}
paths.dispatch(pass,request)?
```

Pass the lit frame group at 0, scene group at 1 and material table group
at 2 (`maps = 0` for packed materials). Leave group 3 bindings 16 and 17
free for `TraceDispatch.tlas` and `TraceDispatch.costs`. A zero TLAS
selects portable traversal. The path cache distinguishes the entry name,
pipeline constants, observation and hardware traversal.

For counters, create `sgl.r3d.low_level.RayObservation.new()` once and
call `observation.begin()` each frame. Set
`request.entry = "observed"` and `request.costs = observation.prepare(device,request.grid)?`
before dispatch. The renderer supplies the `ray_observation_enabled`
override. Every lane must call `scene_store_costs` together, including
lanes that skipped tracing. Pass a unique linear workgroup index, the
local lane index, slot zero, the per-lane counters and the number of
threads in the group (at most 64).

End the pass before `observation.reduce(device,encoder)?`. Use
`observation.copy_totals(encoder,staging,0)` to stage `RAY_TOTAL_BYTES`
and `RayWork.read` after GPU completion. The host owns submission.
Call `paths.forget_inputs()` when retiring cached inputs and
`sgl.r3d.low_level.TracePaths.release(move paths)` and `observation.release()`
when done.
