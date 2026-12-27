// SPDX-License-Identifier: MIT OR Apache-2.0
#pragma once
#define SGL_RASTER
// Depth equality across passes requires invariant clip positions. Slang's
// vk::invariant applies to fields, so wrap even the position-only outputs.
// The offline compilers apply the equivalent annotation after translation.
#ifdef SGL_NATIVE_SPIRV
#define SGL_INVARIANT [[vk::invariant]]
struct RasterPosition { SGL_INVARIANT float4 clip : SV_Position; };
#define SGL_POSITION_SEMANTIC
#else
#define SGL_INVARIANT
typedef float4 RasterPosition;
#define SGL_POSITION_SEMANTIC : SV_Position
#endif
// Include the shared ambient lighting helpers. deferred_gi_enabled selects the path.
#define DEFERRED_GI
#include "FogParameters.slang"
#include "Dimensions.slang"
#include "Packing.slang"
#include "Fog.slang"
#include "DynamicGi.slang"
#include "ViewDepth.slang"
#include "PrimarySun.slang"
#include "Uniforms.slang"
#include "ProbeSampling.slang"
#include "LightRecords.slang"
#include "Clusters.slang"
#include "DecalRecords.slang"
#include "BindLit.slang"
#include "RasterBindLit.slang"
#include "DrawInstance.slang"
#include "MapUv.slang"
#include "Material.slang"
#include "BindMaterial.slang"
#ifndef SGL_PULL
#include "BindBlended.slang"
#endif
#include "Pbr.slang"
#include "RasterPbr.slang"
#include "Anisotropy.slang"
#include "RasterAnisotropy.slang"
#include "LookupTables.slang"
#include "RasterLookupTables.slang"
#include "SpecularLobes.slang"
#include "RasterSpecularLobes.slang"
#include "Luminance.slang"
#include "Octahedral.slang"
#include "Gbuffer.slang"
#include "RasterGbuffer.slang"
#include "NormalTransform.slang"
#include "Vertex.slang"
#include "SceneSource.slang"
#include "Srgb.slang"
#include "PackedVertex.slang"
#include "RasterPackedVertex.slang"
#include "Deformation.slang"
#include "SamplerState.slang"
#include "SceneRays.slang"
#include "RasterSceneRays.slang"
#include "VertexPull.slang"
#include "RasterVertexPull.slang"
#include "SurfaceOptions.slang"
#include "Iridescence.slang"
#include "Sheen.slang"
#include "Dfg.slang"
#include "Occlusion.slang"
#include "RasterOcclusion.slang"
#include "LightSample.slang"
#include "RectLight.slang"
#include "RasterRectLight.slang"
#include "Environment.slang"
#include "SpecularProbeLevels.slang"
#include "ProbeCollection.slang"
#include "ProbeGrid.slang"
#include "VolumeShare.slang"
#include "LightGrid.slang"
#include "VoxelCones.slang"
#include "DynamicGiSample.slang"
#include "RasterDynamicGiSample.slang"
#include "Noise.slang"
#include "ShadowSampling.slang"
#include "ShadowMaskSlots.slang"
#include "DirectionalShadow.slang"
#include "LightReach.slang"
#include "DecalAtlas.slang"
#include "LightCookie.slang"
#include "LocalShadow.slang"
#include "Lights.slang"
#include "Decals.slang"
#include "Surface.slang"
#include "MaterialSampling.slang"
#include "ShaderTypes.slang"
#include "MaterialRaster.slang"
#include "MaterialShader.slang"
#include "ObjectOverride.slang"
#include "MaterialSurfaceRaster.slang"
#include "SurfaceRaster.slang"
#include "TemporalMasks.slang"
#ifndef SGL_PULL
#include "Transmission.slang"
#include "Geometry.slang"
#include "OutlineProjection.slang"
#include "Outline.slang"
#endif

#ifdef SGL_SCATTER
#include "Scatter.slang"
#include "ScatterFade.slang"
#include "ScatterRaster.slang"
#ifdef SGL_PULL
#include "ScatterLocal.slang"
#endif
#else
#include "BindScene.slang"
#endif
#ifdef SGL_EXTENDED
#include "BindMaterialExtended.slang"
#include "MaterialMapsExtended.slang"
#ifndef SGL_PULL
#include "BindBlendedExtended.slang"
#include "TransmissionExtended.slang"
#endif
#else
#include "MaterialMapsBasic.slang"
#ifndef SGL_PULL
#include "TransmissionBasic.slang"
#endif
#endif

// These constants gate providers whose resource arguments are optional in Metal.
// Both the argument slots and these values are selected from the same layout profile.
[[vk::constant_id(131)]] const bool SGL_DETAIL = false;
[[vk::constant_id(132)]] const bool SGL_SHADOW_MASK = false;
[[vk::constant_id(133)]] const bool SGL_CONTACT = false;
[[vk::constant_id(134)]] const bool SGL_CAUSTICS = false;
[[vk::constant_id(135)]] const bool SGL_WATER_FOG = false;
[[vk::constant_id(136)]] const bool occlusion_specular_maps_enabled = true;
#ifdef SGL_EXTENDED
#include "MaterialOcclusionSpecular.slang"
#else
#include "MaterialOcclusionSpecularNone.slang"
#endif
#include "Modifiers.slang"
#include "Detail.slang"
#include "Wetness.slang"
#include "BindShadowMask.slang"
#include "ShadowMaskSlotKey.slang"
#include "ShadowMask.slang"
#include "BindContactShadow.slang"
#include "ContactShadow.slang"
#include "WaterParams.slang"
#include "Caustics.slang"
#include "SceneColor.slang"
#include "WaterOptics.slang"
#include "WaterFog.slang"
#ifdef SGL_GAME
#include "Game.slang"
#include "ShaderInputsBound.slang"
#else
#include "ShaderDefault.slang"
#include "ShaderInputsNone.slang"
#endif

#ifdef SGL_PULL
#include "BindCasterPositions.slang"
#include "PulledCasterPosition.slang"
#include "Caster.slang"
#ifdef SGL_GAME
#include "ShadedCaster.slang"
#endif
#include "DepthPrepass.slang"
#endif
