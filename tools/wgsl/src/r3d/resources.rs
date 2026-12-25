//! Game inputs in group 1 (material and HDR) or 3 (glow). The isolated contract has functions alone.
//! Only after the game's call graph passes validation do their bodies get
//! actual bindings. Thus no game code can reach the underlying globals.
use super::{ShaderError, calls::reaches};
use std::fmt::Write;
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(super) enum Dim {
    D2,
    D2Array,
    D3,
}
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(super) enum Kind {
    Texture(Dim),
    Buffer,
    Ocean,
}

impl Kind {
    fn parameters(self) -> &'static str {
        match self {
            Self::Texture(Dim::D2) => "p:vec2<u32>",
            Self::Texture(_) => "p:vec3<u32>",
            Self::Buffer => "p:u32",
            Self::Ocean => "p:vec3f, spacing:f32",
        }
    }

    fn declaration(self) -> &'static str {
        match self {
            Self::Texture(Dim::D2) => "var $:texture_2d<f32>",
            Self::Texture(Dim::D2Array) => "var $:texture_2d_array<f32>",
            Self::Texture(Dim::D3) => "var $:texture_3d<f32>",
            Self::Buffer => "var<storage,read> $:array<vec4<f32>>",
            Self::Ocean => "var<storage,read> $:OceanSurface",
        }
    }

    fn read(self, field: &str) -> String {
        match self {
            Self::Ocean => format!("{field}_sample(p,spacing)"),
            Self::Buffer => format!("{field}[min(p,arrayLength(&{field})-1u)]"),
            Self::Texture(Dim::D2Array) => format!(
                "textureLoad({field},min(p.xy,textureDimensions({field})-1u),min(p.z,textureNumLayers({field})-1u),0)"
            ),
            Self::Texture(_) => {
                format!("textureLoad({field},min(p,textureDimensions({field})-1u),0)")
            }
        }
    }
}

#[derive(Clone, Copy, Debug)]
pub(super) struct Input {
    pub kind: Kind,
    pub stages: u32,
    /// The field may change shading or coverage even with intact motion.
    pub shades: bool,
    pub binding: u32,
}

impl Input {
    pub fn vertex(self) -> bool {
        self.stages & 1 != 0
    }
}
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(super) enum Usage {
    Material,
    Effect,
    Glow,
}

fn result(kind: Kind) -> &'static str {
    if kind == Kind::Ocean {
        "OceanSample"
    } else {
        "vec4<f32>"
    }
}

pub(super) const WATER_WAVE: &str = include_str!("water_wave.wgsl");
pub(super) fn ocean_type(kinds: &[Kind]) -> String {
    if kinds.contains(&Kind::Ocean) {
        "struct OceanSample { displacement:vec3f, normal:vec3f, slope:vec2f, folding:f32, foam:f32 }\n".into()
    } else {
        String::new()
    }
}

pub(super) const OCEAN_SURFACE: &str = "
struct OceanHeader { tile:vec4f, eye:vec4f, options:vec4u }
struct OceanCell { displacement:vec4f, gradient:vec4f }
struct OceanSurface { header:OceanHeader, cells:array<OceanCell> }
";

pub(super) fn ocean_accessor(field: &str) -> String {
    let (bands_count, side, modes, ratio) = (4, 64, 16, 4);
    let bands = (0..bands_count)
        .map(|i| include_str!("ocean_band.wgsl").replace("$INDEX", &i.to_string()))
        .collect::<String>();
    include_str!("ocean.wgsl")
        .replace("$ACCUMULATE", &bands)
        .replace("$FIELD", field)
        .replace("$SIDE", &side.to_string())
        .replace("$RADIUS", &(modes / 2).to_string())
        .replace("$RATIO", &ratio.to_string())
}

fn signature(slot: usize, kind: Kind, vertex: bool) -> String {
    let parameters = kind.parameters();
    let result = result(kind);
    if vertex {
        format!("fn shader_vertex_{slot}(ctx:VertexContext,{parameters})->{result}")
    } else {
        format!("fn shader_input_{slot}({parameters})->{result}")
    }
}

pub(super) fn signatures(kinds: &[Kind], usage: Usage) -> String {
    let mut text = ocean_type(kinds);
    if kinds.contains(&Kind::Buffer) {
        text.push_str(WATER_WAVE);
    }
    for (slot, &kind) in kinds.iter().enumerate() {
        for vertex in [false, true] {
            if vertex && !matches!(usage, Usage::Material) {
                continue;
            }
            writeln!(
                text,
                "{} {{ return {}(); }}",
                signature(slot, kind, vertex),
                result(kind)
            )
            .unwrap();
        }
    }
    text
}

/// Emit only the stages found in the validated call graph. The previous
/// slot is vertex-only even for a field shared with masked coverage.
pub(super) fn compose(
    module: &naga::Module,
    info: &naga::valid::ModuleInfo,
    source: &mut String,
    kinds: &[Kind],
    usage: Usage,
    extended: bool,
) -> Result<Vec<Input>, ShaderError> {
    if kinds.is_empty() && !matches!(usage, Usage::Glow) {
        return Ok(Vec::new());
    }
    let (group, surface, mut binding) = match usage {
        Usage::Glow => (3, "glow_fragment", 0),
        Usage::Effect => (1, "hdr_effect", 0),
        Usage::Material => (1, "material_surface", 4),
    };
    // material_context derives these fields from the displaced world point.
    // Motion cannot recover a colour or coverage change at that point.
    let vertex_shades = matches!(usage, Usage::Material)
        && (super::validate::changes_output(module, "material_vertex", |field| {
            field != "position"
        }) || super::validate::reads_context(
            module,
            info,
            Some(surface),
            |context, member| {
                context == "SurfaceContext"
                    && matches!(
                        member,
                        "position"
                            | "view_depth"
                            | "position_dx"
                            | "position_dy"
                            | "world_pixel_size"
                    )
            },
        ));
    let mut inputs = Vec::new();
    let mut text = ocean_type(kinds);
    if kinds.contains(&Kind::Buffer) {
        text.push_str(WATER_WAVE);
    }
    if kinds.contains(&Kind::Ocean) {
        text.push_str(OCEAN_SURFACE);
    }
    for (slot, &kind) in kinds.iter().enumerate() {
        let current = format!("shader_input_{slot}");
        let prior = format!("shader_vertex_{slot}");
        let calls = |root, name: &str| reaches(module, root, &[name]).is_some();
        let mut stages = 0;
        if matches!(usage, Usage::Material) {
            if calls("material_vertex", &current) || calls(surface, &prior) {
                return Err(ShaderError::Input {
                    slot,
                    reason: "use shader_vertex_N(ctx,p) in vertices and shader_input_N(p) in surfaces",
                });
            }
            if calls("material_vertex", &prior) {
                stages |= 1;
            }
        }
        if calls(surface, &current) {
            stages |= 2;
        }
        if stages == 0 {
            return Err(ShaderError::Input {
                slot,
                reason: "no entry function reads this field",
            });
        }
        let input = Input {
            kind,
            stages,
            shades: stages & 2 != 0 || vertex_shades,
            binding,
        };
        let name = |index| format!("sgl_field_{index}");
        for index in binding..=binding + u32::from(input.vertex()) {
            writeln!(
                text,
                "@group({group}) @binding({index}) {};",
                kind.declaration().replace('$', &name(index))
            )
            .unwrap();
        }
        if kind == Kind::Ocean {
            for index in binding..=binding + u32::from(input.vertex()) {
                text.push_str(&ocean_accessor(&name(index)));
            }
        }
        let read = kind.read(&name(binding));
        if input.vertex() {
            writeln!(
                text,
                "{} {{\n if ctx.previous {{\n  return {};\n }}\n return {read};\n}}",
                signature(slot, kind, true),
                kind.read(&name(binding + 1))
            )
            .unwrap();
        }
        if stages & 2 != 0 {
            writeln!(
                text,
                "{} {{\n return {read};\n}}",
                signature(slot, kind, false)
            )
            .unwrap();
        }
        inputs.push(input);
        binding += 1 + u32::from(input.vertex());
    }

    if binding > 64 {
        return Err(ShaderError::Limit {
            resource: "input bindings",
            required: binding,
            limit: 64,
        });
    }
    // Use conservative tier floors even on devices advertising more: Basic
    // guarantees 16 sampled textures per stage, Extended 48, both 8 storage buffers.
    // Per-stage reservations for the largest frame + material + blended
    // layout, or glow frame + depth pair, or HDR frame respectively.
    for stage in [1, 2] {
        let (mut sampled, mut storage) = match (usage, stage) {
            (Usage::Material, 1) => (0, 4),
            (Usage::Material, _) => (if extended { 35 } else { 15 }, 6),
            (Usage::Glow, 2) => (5, 0),
            (Usage::Effect, 2) => (7, 0),
            _ => (0, 0),
        };
        for input in &inputs {
            if input.stages & stage != 0 {
                let count = if stage == 1 { 2 } else { 1 };
                if matches!(input.kind, Kind::Texture(_)) {
                    sampled += count;
                } else {
                    storage += count;
                }
            }
        }
        for (resource, required, limit) in [
            (
                "sampled textures per stage",
                sampled,
                if extended { 48 } else { 16 },
            ),
            ("storage buffers per stage", storage, 8),
        ] {
            if required > limit {
                return Err(ShaderError::Limit {
                    resource,
                    required,
                    limit,
                });
            }
        }
    }
    text.push_str(source);
    *source = text;
    Ok(inputs)
}
