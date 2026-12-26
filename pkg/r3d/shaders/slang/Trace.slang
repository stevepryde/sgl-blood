// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
#include "RayCommon.slang"
#include "SceneRaysTrace.slang"
#include "SceneRaysWalk.slang"
#if defined(BASELINE) || defined(CANDIDATES)
#include "SceneRaysHardware.slang"
#include "SceneRaysQuery.slang"
#include "SceneRaysHybrid.slang"
#else
RawSceneHit scene_trace_valid(SceneRay ray,uint kinds,bool any_hit,uint2 receiver,uint sides,bool open_end) {
 return scene_walk(ray,kinds,any_hit,receiver,sides,open_end,RawSceneHit(uint4(0u),float4(0.)));
}
#endif
