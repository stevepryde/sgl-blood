//! Isolated contract types, signatures, and parameter limits. The renderer
//! supplies its own WGSL and full program templates via the ABI.
use super::validate::CONTRACT_FUNCTIONS;
const CONTRACT_NAMES: [&str; 3] = ["ShaderParams", "material_vertex", "material_surface"];
const SHADER_PARAMS_MAX_BYTES: u32 = 4096;
/// A function a contract has a game's module define: its name, its
/// arguments' and result's types, and how the contract writes it.
pub(super) struct Function {
    pub name: &'static str,
    pub arguments: [Type; 3],
    pub result: Type,
    pub expected: &'static str,
}

/// A type a contract's function takes or returns.
#[derive(Clone, Copy)]
pub(super) enum Type {
    /// A struct the contract declares.
    Named(&'static str),
    /// The module's parameter block.
    Params,
    Vec2F32,
    Vec3F32,
    Vec4F32,
}

/// What a contract asks of a game's module and composes it into.
pub(super) struct Contract {
    /// What the module defines, its parameter block first.
    pub names: &'static [&'static str],
    /// How the contract writes the parameter block.
    pub params_expected: &'static str,
    /// The contract's functions, which the module calls and does not define.
    pub provided: &'static [&'static str],
    pub functions: &'static [Function],
    /// The most bytes its parameter block may take.
    pub max_params: u32,
}
/// A material shader's contract (the shader contract).
pub(super) static MATERIAL: Contract = Contract {
    names: &CONTRACT_NAMES,
    params_expected: "struct ShaderParams { ... }",
    provided: &CONTRACT_FUNCTIONS,
    functions: &[
        Function {
            name: "material_vertex",
            arguments: [
                Type::Named("MaterialVertex"),
                Type::Named("VertexContext"),
                Type::Params,
            ],
            result: Type::Named("MaterialVertex"),
            expected: VERTEX_EXPECTED,
        },
        Function {
            name: "material_surface",
            arguments: [
                Type::Named("MaterialSurface"),
                Type::Named("SurfaceContext"),
                Type::Params,
            ],
            result: Type::Named("MaterialSurface"),
            expected: SURFACE_EXPECTED,
        },
    ],
    max_params: SHADER_PARAMS_MAX_BYTES,
};

pub(super) static GLOW: Contract = Contract {
    names: &["GlowParams", "glow_fragment"],
    params_expected: "struct GlowParams { ... }",
    provided: &[],
    functions: &[Function {
        name: "glow_fragment",
        arguments: [Type::Vec4F32, Type::Named("GlowContext"), Type::Params],
        result: Type::Vec4F32,
        expected: "fn glow_fragment(color:vec4f,ctx:GlowContext,params:GlowParams)->vec4f",
    }],
    max_params: SHADER_PARAMS_MAX_BYTES,
};

/// An HDR effect's contract.
pub(super) static HDR_EFFECT: Contract = Contract {
    names: &["EffectParams", "hdr_effect"],
    params_expected: "struct EffectParams { ... }",
    provided: &[
        "effect_color",
        "effect_view_depth",
        "effect_distance",
        "effect_normal",
        "effect_mask",
    ],
    functions: &[Function {
        name: "hdr_effect",
        arguments: [Type::Vec3F32, Type::Named("EffectContext"), Type::Params],
        result: Type::Vec3F32,
        expected: EFFECT_EXPECTED,
    }],
    max_params: 256,
};

const VERTEX_EXPECTED: &str = "fn material_vertex(v: MaterialVertex, ctx: VertexContext, params: ShaderParams) -> MaterialVertex";
const SURFACE_EXPECTED: &str = "fn material_surface(s: MaterialSurface, ctx: SurfaceContext, params: ShaderParams) -> MaterialSurface";
const EFFECT_EXPECTED: &str =
    "fn hdr_effect(color: vec3<f32>, ctx: EffectContext, params: EffectParams) -> vec3<f32>";

pub(super) static EMISSION: Contract = Contract {
    names: &["RayEmissionParams", "ray_emission"],
    params_expected: "struct RayEmissionParams { ... }",
    provided: &[],
    functions: &[Function {
        name: "ray_emission",
        arguments: [
            Type::Vec2F32,
            Type::Named("RayEmissionContext"),
            Type::Params,
        ],
        result: Type::Vec3F32,
        expected: "fn ray_emission(uv: vec2<f32>, ctx: RayEmissionContext, params: RayEmissionParams) -> vec3<f32>",
    }],
    max_params: SHADER_PARAMS_MAX_BYTES,
};
pub(super) static SKY_LAYER: Contract = Contract {
    names: &["SkyLayerParams", "sky_layer"],
    params_expected: "struct SkyLayerParams { ... }",
    provided: &[],
    functions: &[Function {
        name: "sky_layer",
        arguments: [Type::Vec3F32, Type::Named("SkyLayerContext"), Type::Params],
        result: Type::Vec3F32,
        expected: "fn sky_layer(base_sky: vec3f, ctx: SkyLayerContext, params: SkyLayerParams) -> vec3f",
    }],
    max_params: 96,
};
pub(super) static DISPLACEMENT: Contract = Contract {
    names: &["ShaderParams", "material_vertex"],
    params_expected: "struct ShaderParams { ... }",
    provided: &CONTRACT_FUNCTIONS,
    functions: &[Function {
        name: "material_vertex",
        arguments: [
            Type::Named("MaterialVertex"),
            Type::Named("VertexContext"),
            Type::Params,
        ],
        result: Type::Named("MaterialVertex"),
        expected: VERTEX_EXPECTED,
    }],
    max_params: SHADER_PARAMS_MAX_BYTES,
};
