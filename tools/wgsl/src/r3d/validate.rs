//! Validate the isolated game contract, then all tier-specific programs
//! supplied by the Blood composer. Renderer declarations are reserved but
//! inaccessible to game code outside the narrow contract prefix.
use super::calls::reaches;
use super::contracts::{self, Contract, Type};
use super::derivatives;
use super::resources::{self, Input, Kind, Usage};
use super::tokens::{declared_names, leading_directive, tokens};
use super::{ForbiddenItem, ShaderError, ShaderParamField, ShaderParamsLayout};

use std::collections::HashSet;

/// What validation learns of an accepted module.
#[derive(Clone, Debug)]
pub(crate) struct ValidatedShader {
    pub layout: ShaderParamsLayout,
    pub inputs: Vec<Input>,
    pub may_coat: bool,
    /// `material_surface` reaches `scene_volume_path`, itself or through a
    /// function it calls: the shader reads its volume path, so its blended
    /// materials' meshes are drawn into the volume layers.
    pub reads_volume_path: bool,
    /// One of its functions reads the frame's time from a context
    /// (`reads_time`), so what it does may change from frame to frame.
    pub reads_time: bool,
    pub vertex_reads_time: bool,
    /// `material_surface` reads `SurfaceContext::sun_dir` or
    /// `SurfaceContext::sun_color`, itself or through a helper it calls.
    pub reads_sun: bool,
}

/// The four fragment-only depth functions followed by the pure filter.
pub(super) const CONTRACT_FUNCTIONS: [&str; 5] = [
    "scene_depth_available",
    "scene_depth",
    "scene_depth_behind",
    VOLUME_PATH,
    "sgl_filter_roughness",
];

/// The predeclared types naga 30 resolves (`front::wgsl::parse::conv`,
/// `map_predeclared_type`) that its `keywords::wgsl::BUILTIN_IDENTIFIERS`
/// leaves out: WGSL's vector and matrix aliases, and naga's 16-bit integers
/// and ray query types.
const PREDECLARED_TYPES: [&str; 34] = [
    "i16",
    "u16",
    "vec2i",
    "vec3i",
    "vec4i",
    "vec2u",
    "vec3u",
    "vec4u",
    "vec2f",
    "vec3f",
    "vec4f",
    "vec2h",
    "vec3h",
    "vec4h",
    "mat2x2f",
    "mat2x3f",
    "mat2x4f",
    "mat3x2f",
    "mat3x3f",
    "mat3x4f",
    "mat4x2f",
    "mat4x3f",
    "mat4x4f",
    "mat2x2h",
    "mat2x3h",
    "mat2x4h",
    "mat3x2h",
    "mat3x3h",
    "mat3x4h",
    "mat4x2h",
    "mat4x3h",
    "mat4x4h",
    "RayDesc",
    "RayIntersection",
];

/// The scene depth function that measures a volume's path.
const VOLUME_PATH: &str = "scene_volume_path";

/// The validator wgpu creates modules with (`ValidationFlags::all()`), with
/// the capabilities SGL3D's programs need and nothing more, so a game's
/// module reaches no feature a device may lack: cube array textures, and
/// WGSL's core `pack2x16float` and `unpack2x16float`, which the G-buffer's
/// ambient split packs with (`gbuffer.wgsl`) and which wgpu grants every
/// WebGPU-compliant adapter (`DownlevelFlags::SHADER_F16_IN_F32`).
pub(crate) fn validator() -> naga::valid::Validator {
    naga::valid::Validator::new(
        naga::valid::ValidationFlags::all(),
        naga::valid::Capabilities::CUBE_ARRAY_TEXTURES
            | naga::valid::Capabilities::SHADER_FLOAT16_IN_FLOAT32,
    )
}

/// What the checks common to both contracts learn of a module that passed
/// those before its parameter block's layout and its programs.
struct Parsed {
    module: naga::Module,
    info: naga::valid::ModuleInfo,
    params: naga::Handle<naga::Type>,
}

// Blood supplies trusted contract text and program templates. The game
// source stays separate until all isolated checks have passed.
pub(super) fn validate(
    kind: u32,
    extended: bool,
    prefix: &str,
    source: &mut String,
    programs: &str,
    kinds: &[Kind],
) -> Result<ValidatedShader, ShaderError> {
    let (contract, usage) = match kind {
        0 => (&contracts::MATERIAL, Some(Usage::Material)),
        1 => (&contracts::GLOW, Some(Usage::Glow)),
        2 => (&contracts::SKY_LAYER, None),
        3 => (&contracts::HDR_EFFECT, Some(Usage::Effect)),
        4 => (&contracts::EMISSION, None),
        5 => (&contracts::DISPLACEMENT, None),
        _ => {
            return Err(ShaderError::Validate {
                message: "unknown contract".into(),
            });
        }
    };
    if usage.is_none() && !kinds.is_empty() {
        return Err(ShaderError::Input {
            slot: 0,
            reason: "this contract has no resource inputs",
        });
    }
    let signatures = usage
        .map(|u| resources::signatures(kinds, u))
        .unwrap_or_default();
    let mut reserved = HashSet::new();
    // Tokenize one template at a time to bound peak Wasm memory.
    let templates = programs.split("\n// SGL next program\n");
    for part in [prefix, signatures.as_str()]
        .into_iter()
        .chain(templates.clone())
    {
        reserved.extend(declared_names(&tokens(part)));
    }
    // The public surface spellings lower to the entry names used by the
    // existing render programs. Keep the wrapper in the accepted source.
    let alias = match kind {
        1 => Some((
            "glow_surface",
            "glow_fragment",
            "fn glow_fragment(c:vec4f,x:GlowContext,p:GlowParams)->vec4f{return glow_surface(c,x,p);}",
        )),
        4 => Some((
            "emission_surface",
            "ray_emission",
            "fn ray_emission(u:vec2f,c:RayEmissionContext,p:RayEmissionParams)->vec3f{return emission_surface(u,c,p);}",
        )),
        5 => Some((
            "displace_vertex",
            "material_vertex",
            "fn material_vertex(v:MaterialVertex,c:VertexContext,p:ShaderParams)->MaterialVertex{return displace_vertex(v,c,p);}",
        )),
        _ => None,
    };
    if let Some((name, target, wrapper)) = alias {
        let names = declared_names(&tokens(source));
        if names.iter().any(|n| n == name) && !names.iter().any(|n| n == target) {
            source.push('\n');
            source.push_str(wrapper);
        }
    }
    let Parsed {
        module,
        info,
        params,
    } = parse_checked(contract, source, &signatures, prefix, &reserved)?;
    if matches!(kind, 0 | 5)
        && let Some(function) = reaches(&module, "material_vertex", &CONTRACT_FUNCTIONS[..4])
    {
        return Err(ShaderError::SceneDepthInVertex { function });
    }
    if kind == 2 {
        if module.types.iter().any(|(_, ty)| {
            matches!(
                ty.inner,
                naga::TypeInner::Image { .. } | naga::TypeInner::Sampler { .. }
            )
        }) {
            return Err(ShaderError::Validate {
                message: "sky layers cannot use textures or samplers".into(),
            });
        }
        for (_, f) in module.functions.iter() {
            if f.expressions
                .iter()
                .any(|(_, e)| matches!(e, naga::Expression::Derivative { .. }))
            {
                return Err(ShaderError::Validate {
                    message: "sky layers cannot take derivatives".into(),
                });
            }
        }
    }
    let inputs = if let Some(usage) = usage {
        resources::compose(&module, &info, source, kinds, usage, extended)?
    } else {
        Vec::new()
    };
    let mut layout = params_layout(&module, params, contract.max_params)?;
    if source.contains('@') {
        let program = format!("{prefix}{signatures}\n{source}\n");
        if let Some(span) = module.types.get_span(params).to_range() {
            member_attributes(&program, &program[span], &mut layout)?;
        }
    }
    let mut count = 0;
    for template in templates {
        if template.starts_with("// SGL names only\n") {
            continue;
        }
        let Some((head, tail)) = template.split_once("// SGL game module here") else {
            return Err(ShaderError::Validate {
                message: "missing game module slot".into(),
            });
        };
        let program = format!("{head}\n{source}\n{tail}");
        let full = naga::front::wgsl::parse_str(&program).map_err(|e| ShaderError::Validate {
            message: format!("program {count}: {}", e.message()),
        })?;
        validator()
            .validate(&full)
            .map_err(|error| validation(&error))?;
        count += 1;
    }
    if count == 0 {
        return Err(ShaderError::Validate {
            message: "missing program".into(),
        });
    }
    let animated = match kind {
        0 | 5 => reads_time(&module, &info, None),
        2 => reads_context(&module, &info, Some("sky_layer"), |c, m| {
            c == "SkyLayerContext" && matches!(m, "time" | "phase")
        }),
        4 => reads_context(&module, &info, None, |c, _| c == "RayEmissionContext"),
        _ => false,
    };
    Ok(ValidatedShader {
        layout,
        inputs,
        may_coat: kind == 0
            && changes_output(&module, "material_surface", |field| field == "clearcoat"),
        reads_volume_path: kind == 0
            && reaches(&module, "material_surface", &[VOLUME_PATH]).is_some(),
        reads_time: animated,
        vertex_reads_time: matches!(kind, 0 | 5)
            && reads_time(&module, &info, Some("material_vertex")),
        reads_sun: kind == 0 && reads_sun(&module, &info),
    })
}

/// The checks of `contract` on `source` up to its parameter block's layout
/// and its programs.
fn parse_checked(
    contract: &Contract,
    source: &str,
    signatures_wgsl: &str,
    prefix: &str,
    reserved: &HashSet<String>,
) -> Result<Parsed, ShaderError> {
    let tokens = tokens(source);
    if let Some(directive) = leading_directive(&tokens) {
        return Err(ShaderError::Forbidden {
            item: ForbiddenItem::Directive,
            name: directive,
        });
    }

    // Naga folds const_assert away, so it has no module item to inspect later.
    if super::tokens::has_module_assertion(&tokens) {
        return Err(ShaderError::Forbidden {
            item: ForbiddenItem::Assertion,
            name: "const_assert".into(),
        });
    }
    let declared = declared_names(&tokens);
    // WGSL lets a module-scope declaration shadow a predeclared type,
    // enumerant or built-in function, and naga resolves the module's own
    // first, so a game's `smoothstep` would replace the one SGL3D's
    // programs call: those names are SGL3D's too.
    let builtin = |name: &String| {
        naga::keywords::wgsl::BUILTIN_IDENTIFIERS.contains(&name.as_str())
            || PREDECLARED_TYPES.contains(&name.as_str())
    };
    if let Some(name) = declared
        .iter()
        .find(|name| reserved.contains(*name) || builtin(name))
    {
        return Err(ShaderError::NameTaken { name: name.clone() });
    }
    // Missing before parsing, where an undeclared parameter block the
    // functions name would read as an unknown name.
    if let Some(&name) = contract
        .names
        .iter()
        .find(|&&name| !declared.iter().any(|declared| declared == name))
    {
        return Err(ShaderError::MissingFunction { name });
    }
    let module = parse_against_contract(prefix, source, signatures_wgsl)?;
    let info = validator()
        .validate(&module)
        .map_err(|error| validation(&error))?;
    forbidden(&module)?;
    let params = signatures(contract, &module)?;
    let game = |name: &str| !contract.provided.contains(&name);
    for (_, function) in module.functions.iter() {
        let name = function.name.clone().unwrap_or_default();
        if !game(&name) {
            continue;
        }
        if any_statement(&function.body, &|stmt| {
            matches!(stmt, naga::Statement::Kill)
        }) {
            return Err(ShaderError::Discard { function: name });
        }
    }
    crate::loops::check_loops(&module, |name, _| game(name)).map_err(|error| match error {
        crate::loops::LoopError::Unbounded { function } => ShaderError::UnboundedLoop { function },
        crate::loops::LoopError::OverBudget {
            function,
            iterations,
        } => ShaderError::LoopBudget {
            function,
            iterations,
        },
    })?;
    derivatives::check(&module, game)?;
    Ok(Parsed {
        module,
        info,
        params,
    })
}

/// Whether a function of `module`, the game's or the contract's, reads the
/// `time` or `phase` member of a `VertexContext` or `SurfaceContext`, by
/// value or through a pointer. Displacement restricts the search to the
/// vertex call graph. Raster keeps the conservative test, as Godot b130438
/// marks a material animated where
/// its code reads TIME (`is_animated()`, scene_shader_forward_clustered.cpp
/// 250–252). Every read of a struct member is an access by constant index.
fn reads_time(module: &naga::Module, info: &naga::valid::ModuleInfo, root: Option<&str>) -> bool {
    reads_context(module, info, root, |context, member| {
        matches!(context, "VertexContext" | "SurfaceContext") && matches!(member, "time" | "phase")
    })
}

/// Whether `material_surface`, itself or through a function it calls, reads
/// `sun_dir` or `sun_color` of a `SurfaceContext`, by value or through a
/// pointer.
fn reads_sun(module: &naga::Module, info: &naga::valid::ModuleInfo) -> bool {
    reads_context(module, info, Some("material_surface"), |context, member| {
        context == "SurfaceContext" && matches!(member, "sun_dir" | "sun_color")
    })
}

/// Resolve member reads through local copies, pointers and helper calls,
/// ignoring write-only pointer accesses such as `var copy = ctx; copy.sun_color = ...;`.
/// With a root, ignore reads in functions the entry point cannot reach.
pub(super) fn reads_context(
    module: &naga::Module,
    info: &naga::valid::ModuleInfo,
    root: Option<&str>,
    reads: impl Fn(&str, &str) -> bool,
) -> bool {
    let matches_member = |ty: naga::Handle<naga::Type>, index: u32| {
        let ty = match module.types[ty].inner {
            naga::TypeInner::Pointer { base, .. } => base,
            _ => ty,
        };
        let naga::TypeInner::Struct { members, .. } = &module.types[ty].inner else {
            return false;
        };
        let Some(context) = module.types[ty].name.as_deref() else {
            return false;
        };
        members
            .get(index as usize)
            .and_then(|member| member.name.as_deref())
            .is_some_and(|member| reads(context, member))
    };
    module.functions.iter().any(|(handle, function)| {
        let info = &info[handle];
        function
            .expressions
            .iter()
            .any(|(expr_handle, expression)| {
                let naga::Expression::AccessIndex { base, index } = *expression else {
                    return false;
                };
                let (matched, is_pointer) = match &info[base].ty {
                    naga::proc::TypeResolution::Handle(ty) => (
                        matches_member(*ty, index),
                        matches!(module.types[*ty].inner, naga::TypeInner::Pointer { .. }),
                    ),
                    naga::proc::TypeResolution::Value(naga::TypeInner::Pointer {
                        base, ..
                    }) => (matches_member(*base, index), true),
                    naga::proc::TypeResolution::Value(_) => (false, false),
                };
                matched
                    && (!is_pointer
                        || pointer_access_is_read(module, function, expr_handle, &mut Vec::new()))
            })
            && root.is_none_or(|root| {
                let name = function.name.as_deref().unwrap_or_default();
                name == root || reaches(module, root, &[name]).is_some()
            })
    })
}

/// Whether a pointer `AccessIndex` (or pointer `FunctionArgument`) handle is
/// ever read (loaded, used in an atomic/uniform load, or passed to a callee
/// that reads that parameter) rather than only written through
/// `Statement::Store`.
fn pointer_access_is_read(
    module: &naga::Module,
    function: &naga::Function,
    root: naga::Handle<naga::Expression>,
    visited: &mut Vec<(naga::Handle<naga::Function>, u32)>,
) -> bool {
    let mut derived = vec![root];
    for (handle, expr) in function.expressions.iter() {
        match *expr {
            naga::Expression::Access { base, index } => {
                if derived.contains(&index) {
                    return true;
                }
                if derived.contains(&base) {
                    derived.push(handle);
                }
            }
            naga::Expression::AccessIndex { base, .. } => {
                if derived.contains(&base) {
                    derived.push(handle);
                }
            }
            _ if expression_uses_any(expr, &derived) => return true,
            _ => {}
        }
    }
    block_reads_any(module, &function.body, &derived, visited)
}

fn function_arg_is_read(
    module: &naga::Module,
    callee: naga::Handle<naga::Function>,
    arg_index: u32,
    visited: &mut Vec<(naga::Handle<naga::Function>, u32)>,
) -> bool {
    if visited.contains(&(callee, arg_index)) {
        return true;
    }
    visited.push((callee, arg_index));
    let func = &module.functions[callee];
    let read = func.expressions.iter().any(|(handle, expr)| {
        matches!(*expr, naga::Expression::FunctionArgument(index) if index == arg_index)
            && pointer_access_is_read(module, func, handle, visited)
    });
    visited.pop();
    read
}

fn expression_uses_any(
    expr: &naga::Expression,
    handles: &[naga::Handle<naga::Expression>],
) -> bool {
    let has = |h: naga::Handle<naga::Expression>| handles.contains(&h);
    match expr {
        naga::Expression::Load { pointer } => has(*pointer),
        naga::Expression::ArrayLength(h)
        | naga::Expression::Unary { expr: h, .. }
        | naga::Expression::Splat { value: h, .. }
        | naga::Expression::Swizzle { vector: h, .. }
        | naga::Expression::As { expr: h, .. }
        | naga::Expression::Relational { argument: h, .. }
        | naga::Expression::Derivative { expr: h, .. }
        | naga::Expression::RayQueryGetIntersection { query: h, .. } => has(*h),
        naga::Expression::Compose { components, .. } => components.iter().any(|&c| has(c)),
        naga::Expression::Binary { left, right, .. } => has(*left) || has(*right),
        naga::Expression::Select {
            condition,
            accept,
            reject,
        } => has(*condition) || has(*accept) || has(*reject),
        naga::Expression::Math {
            arg,
            arg1,
            arg2,
            arg3,
            ..
        } => has(*arg) || arg1.is_some_and(has) || arg2.is_some_and(has) || arg3.is_some_and(has),
        naga::Expression::ImageSample {
            image,
            sampler,
            coordinate,
            array_index,
            offset,
            depth_ref,
            ..
        } => {
            has(*image)
                || has(*sampler)
                || has(*coordinate)
                || array_index.is_some_and(has)
                || offset.is_some_and(has)
                || depth_ref.is_some_and(has)
        }
        naga::Expression::ImageLoad {
            image,
            coordinate,
            array_index,
            sample,
            level,
        } => {
            has(*image)
                || has(*coordinate)
                || array_index.is_some_and(has)
                || sample.is_some_and(has)
                || level.is_some_and(has)
        }
        naga::Expression::ImageQuery { image, .. } => has(*image),
        _ => false,
    }
}

fn block_reads_any(
    module: &naga::Module,
    block: &naga::Block,
    handles: &[naga::Handle<naga::Expression>],
    visited: &mut Vec<(naga::Handle<naga::Function>, u32)>,
) -> bool {
    let has = |h: naga::Handle<naga::Expression>| handles.contains(&h);
    block.iter().any(|stmt| match stmt {
        naga::Statement::Emit(_)
        | naga::Statement::Break
        | naga::Statement::Continue
        | naga::Statement::Kill
        | naga::Statement::ControlBarrier(_)
        | naga::Statement::MemoryBarrier(_) => false,
        naga::Statement::Block(inner) => block_reads_any(module, inner, handles, visited),
        naga::Statement::If {
            condition,
            accept,
            reject,
        } => {
            has(*condition)
                || block_reads_any(module, accept, handles, visited)
                || block_reads_any(module, reject, handles, visited)
        }
        naga::Statement::Switch { selector, cases } => {
            has(*selector)
                || cases
                    .iter()
                    .any(|c| block_reads_any(module, &c.body, handles, visited))
        }
        naga::Statement::Loop {
            body,
            continuing,
            break_if,
        } => {
            break_if.is_some_and(has)
                || block_reads_any(module, body, handles, visited)
                || block_reads_any(module, continuing, handles, visited)
        }
        naga::Statement::Return { value } => value.is_some_and(has),
        naga::Statement::Store { value, .. } => has(*value),
        naga::Statement::Call {
            function: callee,
            arguments,
            ..
        } => arguments.iter().enumerate().any(|(idx, &arg)| {
            has(arg) && function_arg_is_read(module, *callee, idx as u32, visited)
        }),
        naga::Statement::Atomic { pointer, value, .. } => has(*pointer) || has(*value),
        naga::Statement::WorkGroupUniformLoad { pointer, .. } => has(*pointer),
        naga::Statement::ImageStore {
            image,
            coordinate,
            array_index,
            value,
        } => has(*image) || has(*coordinate) || array_index.is_some_and(has) || has(*value),
        naga::Statement::ImageAtomic {
            image,
            coordinate,
            array_index,
            value,
            ..
        } => has(*image) || has(*coordinate) || array_index.is_some_and(has) || has(*value),
        naga::Statement::RayQuery { query, .. } => has(*query),
        naga::Statement::RayPipelineFunction(_) => false,
        naga::Statement::SubgroupBallot { predicate, .. } => predicate.is_some_and(has),
        naga::Statement::SubgroupCollectiveOperation { argument, .. } => has(*argument),
        naga::Statement::SubgroupGather { argument, .. } => has(*argument),
        naga::Statement::CooperativeStore { target, .. } => has(*target),
    })
}

/// A validation error with what it holds, outermost first.
fn validation(error: &dyn std::error::Error) -> ShaderError {
    let mut message = error.to_string();
    let mut source = error.source();
    while let Some(inner) = source {
        message.push_str(": ");
        message.push_str(&inner.to_string());
        source = inner.source();
    }
    ShaderError::Validate { message }
}

/// `source` composed after `contract`'s modules and the functions it may
/// call, parsed: a parse error placed in the game's source.
fn parse_against_contract(
    prefix: &str,
    source: &str,
    signatures: &str,
) -> Result<naga::Module, ShaderError> {
    let mut program = prefix.to_owned();
    program.push_str(signatures);
    program.push('\n');
    let before = program.matches('\n').count() as u32;
    program.push_str(source);
    program.push('\n');
    naga::front::wgsl::parse_str(&program).map_err(|error| {
        let (line, column) = error
            .location(&program)
            .filter(|location| location.line_number > before)
            .map_or((0, 0), |location| {
                (location.line_number - before, location.line_position)
            });
        ShaderError::Parse {
            message: error.message().to_owned(),
            line,
            column,
        }
    })
}

/// Refuses a module-scope variable, binding, override or entry point.
fn forbidden(module: &naga::Module) -> Result<(), ShaderError> {
    let named = |name: &Option<String>| name.clone().unwrap_or_default();
    if let Some(entry) = module.entry_points.first() {
        return Err(ShaderError::Forbidden {
            item: ForbiddenItem::EntryPoint,
            name: entry.name.clone(),
        });
    }
    if let Some((_, variable)) = module.global_variables.iter().next() {
        let item = if variable.binding.is_some() {
            ForbiddenItem::Binding
        } else {
            ForbiddenItem::Variable
        };
        return Err(ShaderError::Forbidden {
            item,
            name: named(&variable.name),
        });
    }
    if let Some((_, constant)) = module.overrides.iter().next() {
        return Err(ShaderError::Forbidden {
            item: ForbiddenItem::Override,
            name: named(&constant.name),
        });
    }
    Ok(())
}

/// The named type `name`.
fn named_type(module: &naga::Module, name: &str) -> Option<naga::Handle<naga::Type>> {
    module
        .types
        .iter()
        .find(|(_, ty)| ty.name.as_deref() == Some(name))
        .map(|(handle, _)| handle)
}

/// `contract`'s parameter block a struct, and its functions with the
/// contract's signatures. Returns the parameter block.
fn signatures(
    contract: &Contract,
    module: &naga::Module,
) -> Result<naga::Handle<naga::Type>, ShaderError> {
    let name = contract.names[0];
    let params = named_type(module, name).ok_or(ShaderError::MissingFunction { name })?;
    if !matches!(module.types[params].inner, naga::TypeInner::Struct { .. }) {
        return Err(ShaderError::Signature {
            name,
            expected: contract.params_expected,
        });
    }
    let of = |ty: Type| match ty {
        Type::Named(name) => named_type(module, name),
        Type::Params => Some(params),
        vector @ (Type::Vec2F32 | Type::Vec3F32 | Type::Vec4F32) => module
            .types
            .iter()
            .find(|(_, ty)| {
                ty.name.is_none()
                    && ty.inner
                        == naga::TypeInner::Vector {
                            size: if matches!(vector, Type::Vec2F32) {
                                naga::VectorSize::Bi
                            } else if matches!(vector, Type::Vec4F32) {
                                naga::VectorSize::Quad
                            } else {
                                naga::VectorSize::Tri
                            },
                            scalar: naga::Scalar::F32,
                        }
            })
            .map(|(handle, _)| handle),
    };
    for function in contract.functions {
        let name = function.name;
        let (_, declared) = module
            .functions
            .iter()
            .find(|(_, declared)| declared.name.as_deref() == Some(name))
            .ok_or(ShaderError::MissingFunction { name })?;
        let arguments: Vec<_> = declared
            .arguments
            .iter()
            .map(|argument| Some(argument.ty))
            .collect();
        let expected: Vec<_> = function.arguments.iter().map(|&ty| of(ty)).collect();
        let result = declared.result.as_ref().map(|result| result.ty);
        if expected.iter().any(Option::is_none)
            || arguments != expected
            || result.is_none()
            || result != of(function.result)
        {
            return Err(ShaderError::Signature {
                name,
                expected: function.expected,
            });
        }
    }
    Ok(params)
}

fn any_statement(block: &naga::Block, test: &impl Fn(&naga::Statement) -> bool) -> bool {
    use naga::Statement as S;
    block.iter().any(|stmt| {
        test(stmt)
            || match stmt {
                S::Block(inner) => any_statement(inner, test),
                S::If { accept, reject, .. } => {
                    any_statement(accept, test) || any_statement(reject, test)
                }
                S::Switch { cases, .. } => cases.iter().any(|case| any_statement(&case.body, test)),
                S::Loop {
                    body, continuing, ..
                } => any_statement(body, test) || any_statement(continuing, test),
                _ => false,
            }
    })
}

/// Recognise the contract's pass-through and copy-and-edit idioms. A
/// reconstructed result, a returned helper result or an escaping pointer
/// may change any field. Never infer preservation from spelling alone.
pub(super) fn changes_output(
    module: &naga::Module,
    entry: &str,
    relevant: impl Fn(&str) -> bool,
) -> bool {
    use naga::{Expression as E, Statement as S};
    let Some((_, f)) = module
        .functions
        .iter()
        .find(|(_, f)| f.name.as_deref() == Some(entry))
    else {
        return true;
    };
    let naga::TypeInner::Struct { members, .. } = &module.types[f.arguments[0].ty].inner else {
        return true;
    };
    let expr = &f.expressions;
    let argument = |id| matches!(expr[id], E::FunctionArgument(0));
    let loaded_local = |id| {
        if let E::Load { pointer } = expr[id]
            && let E::LocalVariable(local) = expr[pointer]
            && f.local_variables[local].ty == f.arguments[0].ty
        {
            Some(local)
        } else {
            None
        }
    };
    // A direct copy must dominate every read. Track only unconditional
    // initialisers before control flow or a load of the whole result.
    let mut copies = HashSet::new();
    for stmt in f.body.iter() {
        match *stmt {
            S::Store { pointer, value } if argument(value) => {
                if let E::LocalVariable(local) = expr[pointer] {
                    copies.insert(local);
                }
            }
            S::Emit(ref range) if range.clone().any(|id| loaded_local(id).is_some()) => break,
            S::Block(_) | S::If { .. } | S::Switch { .. } | S::Loop { .. } | S::Return { .. } => {
                break;
            }
            _ => {}
        }
    }
    // Strip vector component and array accesses down to the field of
    // the returned struct. Passing a pointer can write through a helper.
    let touches = |mut id| {
        let mut field = None;
        loop {
            match expr[id] {
                E::AccessIndex { base, index } => {
                    id = base;
                    field = Some(index as usize);
                }
                E::Access { base, .. } => id = base,
                E::LocalVariable(local) if copies.contains(&local) => {
                    return field.is_none_or(|i| {
                        members
                            .get(i)
                            .and_then(|m| m.name.as_deref())
                            .is_none_or(&relevant)
                    });
                }
                _ => return false,
            }
        }
    };
    any_statement(&f.body, &|stmt| match *stmt {
        S::Return { value: Some(id) } => {
            !argument(id) && !loaded_local(id).is_some_and(|local| copies.contains(&local))
        }
        S::Store { pointer, value } => !argument(value) && touches(pointer),
        S::Call { ref arguments, .. } => arguments.iter().copied().any(touches),
        _ => false,
    })
}

/// `params`' layout as naga lays out WGSL's host-shareable structs, which a
/// uniform block takes when it meets the uniform rules the programs'
/// validation checks; within `max` bytes.
fn params_layout(
    module: &naga::Module,
    params: naga::Handle<naga::Type>,
    max: u32,
) -> Result<ShaderParamsLayout, ShaderError> {
    let mut layouter = naga::proc::Layouter::default();
    layouter
        .update(module.to_ctx())
        .map_err(|error| validation(&error))?;
    let naga::TypeInner::Struct { members, span } = &module.types[params].inner else {
        return Err(ShaderError::Validate {
            message: "expected parameter struct".into(),
        });
    };
    if *span > max {
        return Err(ShaderError::ParamsTooLarge { size: *span, max });
    }
    Ok(ShaderParamsLayout {
        size: *span,
        alignment: layouter[params].alignment * 1,
        fields: members
            .iter()
            .map(|member| ShaderParamField {
                name: member.name.clone().unwrap_or_default(),
                offset: member.offset,
                size: layouter[member.ty].size,
            })
            .collect(),
    })
}

// Naga retains member offsets and the final span, but its IR discards the
// explicit constraints. Padding before the next field is not part of SizeOfMember.
// Evaluate all attribute expressions together in their original constant scope.
fn member_attributes(
    program: &str,
    declaration: &str,
    layout: &mut ShaderParamsLayout,
) -> Result<(), ShaderError> {
    use super::tokens::{
        Token::{Mark, Word},
        lex,
    };
    use std::fmt::Write;
    let mut parts = Vec::new();
    lex(declaration, |at, token| parts.push((at, token)));
    let mut field = 0;
    let mut attributes = Vec::new();
    for (i, pair) in parts.windows(2).enumerate() {
        match (&pair[0].1, &pair[1].1) {
            (_, Mark(':')) => field += 1,
            (Mark('@'), Word(name)) if name == "align" || name == "size" => {
                let start = parts[i + 2].0 + 1;
                let mut depth = 1;
                for (at, token) in &parts[i + 3..] {
                    match token {
                        Mark('(') => depth += 1,
                        Mark(')') => depth -= 1,
                        _ => continue,
                    }
                    if depth == 0 {
                        attributes.push((field, name == "align", &declaration[start..*at]));
                        break;
                    }
                }
            }
            _ => {}
        }
    }
    if attributes.is_empty() {
        return Ok(());
    }
    // Pick a fresh namespace without repeatedly scanning arbitrary user text.
    let occupied: HashSet<_> = program
        .split("sglLayoutValue")
        .skip(1)
        .filter_map(|s| s.split_once('_')?.0.parse::<usize>().ok())
        .collect();
    let suffix = (0..).find(|i| !occupied.contains(i)).unwrap();
    let prefix = format!("sglLayoutValue{suffix}_");
    let mut probe = program.to_owned();
    for (i, (_, _, expr)) in attributes.iter().enumerate() {
        writeln!(probe, "const {prefix}{i} = u32({expr});").unwrap();
    }
    let evaluated = naga::front::wgsl::parse_str(&probe).map_err(|e| validation(&e))?;
    for (_, c) in evaluated.constants.iter() {
        let Some(index) = c.name.as_deref().and_then(|n| n.strip_prefix(&prefix)) else {
            continue;
        };
        let (field, align, _) = attributes[index.parse::<usize>().unwrap()];
        let naga::Expression::Literal(naga::Literal::U32(value)) =
            evaluated.global_expressions[c.init]
        else {
            return Err(ShaderError::Validate {
                message: "invalid member layout constraint".into(),
            });
        };
        if align {
            layout.alignment = layout.alignment.max(value);
        } else {
            layout.fields[field].size = value;
        }
    }
    Ok(())
}
