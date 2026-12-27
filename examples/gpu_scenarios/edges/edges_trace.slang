// SPDX-License-Identifier: MIT OR Apache-2.0
[[vk::binding(0,3)]] RWStructuredBuffer<float> distances;

[shader("compute")] [numthreads(32,1,1)]
void probe_edges(uint3 id : SV_DispatchThreadID) {
    // The line from (-2,-2) to (3,1) and two parallel sample rows.
    // All sample positions are exactly representable.
    let p = float2(-2.) + float2(5.,3.)*((float(id.x)+0.5)/32.);
    let origin = float3(p.x,p.y+(float(id.y)-1.)/131072.,2.);
    var ray = SceneRay(float4(origin,0.),float4(0.,0.,-1.,4.));
    let openEnd = id.y == 3u && id.x == 30u;
    if (id.y == 3u && id.x >= 30u) {
        // The tilted edge midpoint is at (0,8,0). Try [0,1/8) then [1/8,1/8].
        ray = SceneRay(float4(0.,8.,0.125,select(openEnd,0.,0.125)),float4(0.,0.,-1.,0.125));
    } else if (id.y == 3u) {
        // At z=0 these rays land at x=0 (outside) or x=1/4 (inside).
        let x = select((id.x & 1u) == 0u,-128.,-127.75);
        let y = 4. + (float(id.x >> 1u)+0.5)/32.;
        ray = SceneRay(float4(x,y,32.,0.),float4(1.,0.,-0.25,160.));
    }
    distances[id.y*32u+id.x] = scene_trace(ray,SCENE_KINDS_ALL,false,uint2(0u),
        SCENE_SIDES_AS_RASTER,openEnd).coords.x;
}
