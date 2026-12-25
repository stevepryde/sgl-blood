#[derive(Clone, Debug, PartialEq, Eq)]
pub struct ShaderParamsLayout {
    pub size: u32,
    pub alignment: u32,
    pub fields: Vec<ShaderParamField>,
}

/// One member of a shader parameter block.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct ShaderParamField {
    pub name: String,
    pub offset: u32,
    pub size: u32,
}

/// What a game's module may not declare.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum ForbiddenItem {
    /// A module-scope `var` (`var<private>`, `var<workgroup>`).
    Variable,
    /// A pipeline-overridable constant.
    Override,
    /// A resource binding (`@group`/`@binding`).
    Binding,
    /// An entry point (`@vertex`, `@fragment`, `@compute`).
    EntryPoint,
    /// An `enable`, `requires` or `diagnostic` directive.
    Directive,
    Assertion,
}

/// Why a game shader, sky layer or HDR effect failed validation.
/// Nothing is added.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum ShaderError {
    /// A declared resource is unused, incompatible or accessed from the wrong stage.
    Input { slot: usize, reason: &'static str },
    /// The complete pipeline layout would exceed a device limit.
    Limit {
        resource: &'static str,
        required: u32,
        limit: u32,
    },
    /// The module does not parse against the contract: a syntax error, an
    /// unknown name (SGL3D's declarations beyond the contract are not the
    /// game's to read) or a type error. `line` and `column` count from 1 in
    /// the game's source; 0 where the error has no place in it.
    Parse {
        message: String,
        line: u32,
        column: u32,
    },
    /// naga refused a program the module is composed into, such as a
    /// derivative reached from `material_vertex`, or `ShaderParams` breaking
    /// the uniform layout's rules.
    Validate { message: String },
    /// A required function or parameter block is missing.
    MissingFunction { name: &'static str },
    /// `name` is declared, but not as `expected`.
    Signature {
        name: &'static str,
        expected: &'static str,
    },
    /// A declaration the module may not make.
    Forbidden { item: ForbiddenItem, name: String },
    /// `discard` in `function`: a fragment's coverage has one owner, its
    /// surface's base colour alpha.
    Discard { function: String },
    /// A loop in `function` that is not a counted loop: a counter of `i32`
    /// or `u32` that starts at a literal or `const`, is compared with `<` or
    /// `<=` against a literal or `const` limit (or tested with `>=` or `>`
    /// in `break if`), and is changed only in the loop's `continuing` block,
    /// by adding a positive literal or `const` step, as `for` writes it.
    UnboundedLoop { function: String },
    /// One call of `function` makes more than `SHADER_LOOP_BUDGET` loop
    /// iterations.
    LoopBudget { function: String, iterations: u64 },
    /// `function`, which `material_vertex` is or calls, calls a scene depth
    /// function (`scene_depth_available`, `scene_depth`,
    /// `scene_depth_behind`, `scene_volume_path`): scene depth is
    /// `material_surface`'s.
    SceneDepthInVertex { function: String },
    /// `function` takes a derivative (`dpdx`, `dpdy`, `fwidth` and their
    /// forms), or calls a function that takes one, within an `if`, a
    /// `switch` or a loop (the right of `&&` and `||` among them), or after
    /// a `return` within one: WGSL allows derivatives only in uniform
    /// control flow, and a browser refuses a program that may take one
    /// elsewhere. Take it in the function's top-level statements and
    /// `select` on its value.
    NonUniformDerivative { function: String },
    /// A declaration whose name SGL3D's programs on either binding tier
    /// already use, or a WGSL predeclared type, enumerant or built-in
    /// function, which it would replace in SGL3D's calls.
    NameTaken { name: String },
    /// The parameter block takes more than its contract's limit
    /// (`SHADER_PARAMS_MAX_BYTES`, `HDR_EFFECT_PARAMS_MAX_BYTES` or `SKY_LAYER_PARAMS_MAX_BYTES`).
    ParamsTooLarge { size: u32, max: u32 },
}
