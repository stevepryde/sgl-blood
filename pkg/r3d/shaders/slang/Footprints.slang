// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
#include "Fog.slang"
#include "DynamicGi.slang"
#include "ViewDepth.slang"
#include "PrimarySun.slang"
#include "Uniforms.slang"
#include "BindUnlit.slang"
#include "DrawInstance.slang"
#include "BindScene.slang"
#include "SceneSource.slang"
#include "PackedVertex.slang"
#include "Deformation.slang"
#include "SceneRays.slang"
#include "VertexPull.slang"
#include "TemporalMasks.slang"

// Instance footprints (stages/transparent/footprints.rs, the register's
// M-23): a changed live instance's opaque and masked meshes where it stands,
// marking transparency and composition 1 in the temporal composition pass.
// Each draw instance names the instance's object record in group 1 and a mesh
// in the scene source, whose triangles the draw pulls whole, at the record's
// pose and, where it names deformed positions, at those (scene_shown_position):
// the base level of detail, without the material's vertex function or alpha
// test, so a masked mesh's cut-out texels are marked too.
[shader("vertex")]
float4 footprint_vs(uint vertex : SV_VertexID,DrawInstance drawn) : SV_Position {
 let index=scene_pulled_vertex(drawn.mesh,drawn_index(drawn,vertex));
 let position=scene_shown_position(drawn.object,drawn.mesh,index);
 return mul(mul(float4(position,1.), objects[drawn.object].model),view.view_projection);
}
// Transparency and composition 1; the reactive target is not written
// (view::targets::composition_targets).
[shader("fragment")]
CompositionMask footprint_fs() SGL_COMPOSITION_SEMANTIC {
 return CompositionMask(1.);
}

// A full triangle in the projected viewport. Its farthest viewport
// coordinate (z=1) maps to the vacated mesh's nearest reversed depth.
[shader("vertex")]
float4 departed_vs(uint i : SV_VertexID) : SV_Position {
 return float4(select(i==1u, 3., -1.),select(i==2u, 3., -1.),1.,1.);
}
struct Departed { float4 reactive : SV_Target0;float composition : SV_Target1;};
[shader("fragment")]
Departed departed_fs() { return Departed(temporal_reactive(1.),1.); }
