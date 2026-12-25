// SPDX-License-Identifier: MIT OR Apache-2.0
use super::*;
use validate::{ValidatedShader, validate};

const SLOT: &str = "// SGL game module here";
const PREFIX: &str = "
struct MaterialVertex { position:vec3f }
struct MaterialSurface { clearcoat:f32 }
struct VertexContext { previous:bool, time:f32 }
struct SurfaceContext { sun_dir:vec3f, time:f32 }
fn scene_volume_path(c:SurfaceContext)->f32 {return 0.;}
";
const GAME: &str = "
struct ShaderParams { value:f32, tint:vec3f, scale:f32 }
fn material_vertex(v:MaterialVertex,c:VertexContext,p:ShaderParams)->MaterialVertex{return v;}
fn material_surface(s:MaterialSurface,c:SurfaceContext,p:ShaderParams)->MaterialSurface{return s;}
";
fn material(source: &str) -> Result<ValidatedShader, ShaderError> {
    validate(
        0,
        false,
        PREFIX,
        &mut source.to_owned(),
        &format!("{PREFIX}{SLOT}\nfn renderer_only(){{}}"),
        &[],
    )
}

#[test]
fn material_layout_and_call_graph() {
    let plain = material(GAME).unwrap();
    assert!(!plain.may_coat && !plain.reads_sun && !plain.reads_time);
    assert_eq!((plain.layout.size, plain.layout.alignment), (32, 16));
    assert_eq!(
        plain.layout.fields[1],
        ShaderParamField {
            name: "tint".into(),
            offset: 16,
            size: 12
        }
    );
    assert_eq!(plain.layout.fields[2].offset, 28);
    let source = GAME
        .replace("return v;", "var r=v; r.position.x+=c.time;return r;")
        .replace("return s;", "var r=s; r.clearcoat=shade(c); return r;");
    let shader = material(&format!(
        "{source} fn shade(c:SurfaceContext)->f32{{return c.sun_dir.x+scene_volume_path(c);}}"
    ))
    .unwrap();
    assert!(
        shader.may_coat
            && shader.reads_volume_path
            && shader.reads_sun
            && shader.reads_time
            && shader.vertex_reads_time
    );
}

#[test]
fn glow_sky_hdr_emission_and_displacement() {
    for (kind, ctx, source, animated) in [
        (
            1,
            "struct GlowContext{uv:vec2f}",
            "struct GlowParams{x:f32} fn glow_surface(c:vec4f,x:GlowContext,p:GlowParams)->vec4f{return c;}",
            false,
        ),
        (
            2,
            "struct SkyLayerContext{phase:f32}",
            "struct SkyLayerParams{x:f32} fn sky_layer(c:vec3f,x:SkyLayerContext,p:SkyLayerParams)->vec3f{return c*x.phase;}",
            true,
        ),
        (
            3,
            "struct EffectContext{uv:vec2f}",
            "struct EffectParams{x:f32} fn hdr_effect(c:vec3f,x:EffectContext,p:EffectParams)->vec3f{return c;}",
            false,
        ),
        (
            4,
            "struct RayEmissionContext{time:f32}",
            "struct RayEmissionParams{x:f32} fn emission_surface(u:vec2f,x:RayEmissionContext,p:RayEmissionParams)->vec3f{return vec3f(x.time);}",
            true,
        ),
        (
            5,
            PREFIX,
            "struct ShaderParams{x:f32} fn displace_vertex(v:MaterialVertex,c:VertexContext,p:ShaderParams)->MaterialVertex{return v;}",
            false,
        ),
    ] {
        let shader = validate(
            kind,
            false,
            ctx,
            &mut source.to_owned(),
            &format!("{ctx}\n{SLOT}"),
            &[],
        )
        .unwrap();
        assert_eq!(shader.layout.size, 4);
        assert_eq!(shader.reads_time, animated);
    }
}

#[test]
fn forbids_injections_and_shadowing() {
    use ShaderError::*;
    for (extra, expected) in [
        ("const_assert true;", ForbiddenItem::Assertion),
        ("/* a /*nested*/ b */ enable f16;", ForbiddenItem::Directive),
        ("var<private> state:u32;", ForbiddenItem::Variable),
        ("override state:u32=1;", ForbiddenItem::Override),
        (
            "@group(1) @binding(5) var x:texture_2d<f32>;",
            ForbiddenItem::Binding,
        ),
        (
            "@compute @workgroup_size(1) fn extra(){}",
            ForbiddenItem::EntryPoint,
        ),
    ] {
        assert!(
            matches!(material(&format!("{extra}\n{GAME}")),Err(Forbidden{item,..}) if item==expected)
        );
    }
    for name in ["smoothstep", "vec3f", "renderer_only"] {
        assert!(matches!(
            material(&format!("{GAME} fn {name}(){{}}")),
            Err(NameTaken { .. })
        ));
    }
    assert!(matches!(
        material(&format!("{GAME} fn unused(){{discard;}}")),
        Err(Discard { .. })
    ));
    assert!(matches!(
        material(&format!("{GAME} fn unused(){{renderer_only();}}")),
        Err(Parse { .. })
    ));
}

#[test]
fn loops_and_nonuniform_derivatives_in_uncalled_helpers() {
    use ShaderError::*;
    let check = |body| material(&format!("{GAME} fn extra(n:u32){{{body}}}"));
    check("for(var i=0u;i<256u;i++){}").unwrap();
    assert!(matches!(
        check("for(var i=0u;i<257u;i++){}"),
        Err(LoopBudget { .. })
    ));
    assert!(matches!(
        check("for(var i=0u;i<n;i++){}"),
        Err(UnboundedLoop { .. })
    ));
    assert!(matches!(
        check("if n>0u {let x=dpdx(f32(n));}"),
        Err(NonUniformDerivative { .. })
    ));
}

#[test]
fn signatures_limits_and_late_program_failures() {
    use ShaderError::*;
    assert!(matches!(
        material(&GAME.replace("c:VertexContext", "c:SurfaceContext")),
        Err(Signature { .. })
    ));
    assert!(matches!(
        material(&GAME.replace("value:f32", "value:array<vec4f,257>")),
        Err(ParamsTooLarge { .. })
    ));
    let programs = format!(
        "{PREFIX}{SLOT}\n// SGL next program\n{PREFIX}{SLOT}\n@compute @workgroup_size(1) fn broken(){{discard;}}"
    );
    assert!(matches!(
        validate(0, true, PREFIX, &mut GAME.into(), &programs, &[]),
        Err(Validate { .. })
    ));
    let sky = "struct SkyLayerContext{time:f32}";
    for extra in [
        "fn f(t:texture_2d<f32>){}",
        "fn unused(n:f32)->f32{return dpdx(n);}",
    ] {
        let mut source = format!(
            "struct SkyLayerParams{{x:f32}} fn sky_layer(c:vec3f,x:SkyLayerContext,p:SkyLayerParams)->vec3f{{return c;}} {extra}"
        );
        assert!(matches!(
            validate(2, false, sky, &mut source, &format!("{sky}\n{SLOT}"), &[]),
            Err(Validate { .. })
        ));
    }
}

#[test]
fn extracts_stage_bindings_and_synthesizes_previous_input() {
    let mut game = GAME
        .replace(
            "return v;",
            "var r=v;r.position=shader_vertex_0(c,0u).xyz;return r;",
        )
        .replace(
            "return s;",
            "var r=s;r.clearcoat=shader_input_1(vec2u()).x;return r;",
        );
    let inputs = [Kind::Buffer, Kind::Texture(Dim::D2)];
    let shader = validate(
        0,
        true,
        PREFIX,
        &mut game,
        &format!("{PREFIX}{SLOT}"),
        &inputs,
    )
    .unwrap();
    assert_eq!((shader.inputs[0].binding, shader.inputs[0].stages), (4, 1));
    assert_eq!((shader.inputs[1].binding, shader.inputs[1].stages), (6, 2));
    let module = naga::front::wgsl::parse_str(&format!("{PREFIX}{game}")).unwrap();
    assert!(module.global_variables.iter().any(|(_, v)| v.binding
        == Some(naga::ResourceBinding {
            group: 1,
            binding: 5
        })));
    assert!(matches!(
        validate(0, false, PREFIX, &mut GAME.into(), SLOT, &inputs),
        Err(ShaderError::Input { slot: 0, .. })
    ));
}

#[test]
fn abi_rejects_invalid_utf8_and_never_truncates() {
    let mut data = [0xab; 4];
    let invoke = |src: &[u8], out: &mut [u8]| unsafe {
        sgl_r3d_validate(
            0,
            0,
            PREFIX.as_ptr(),
            PREFIX.len(),
            src.as_ptr(),
            src.len(),
            SLOT.as_ptr(),
            SLOT.len(),
            std::ptr::null(),
            0,
            out.as_mut_ptr(),
            out.len(),
        )
    };
    assert_eq!(invoke(&[0xff], &mut data), 0);
    let n = invoke(b"enable f16;", &mut data);
    assert!(n > 4);
    assert_eq!(data, [0xab; 4]);
    let mut result = vec![0; n as usize];
    invoke(b"enable f16;", &mut result);
    assert_eq!(&result[8..12], &10u32.to_le_bytes());
    assert_eq!(&result[12..], b"enable f16");
}

#[test]
fn checks_resources_against_the_selected_tier_and_entry_stage() {
    let inputs = [Kind::Texture(Dim::D2), Kind::Texture(Dim::D3)];
    let source = GAME.replace(
        "return s;",
        "var r=s; r.clearcoat=shader_input_0(vec2u()).x+shader_input_1(vec3u()).x;return r;",
    );
    let programs = format!("{PREFIX}{SLOT}");
    assert!(matches!(
        validate(0, false, PREFIX, &mut source.clone(), &programs, &inputs),
        Err(ShaderError::Limit {
            required: 17,
            limit: 16,
            ..
        })
    ));
    validate(0, true, PREFIX, &mut source.clone(), &programs, &inputs).unwrap();
    let mut wrong = GAME.replace("return v;", "let field=shader_input_0(vec2u());return v;");
    assert!(matches!(
        validate(0, true, PREFIX, &mut wrong, &programs, &inputs[..1]),
        Err(ShaderError::Input { slot: 0, .. })
    ));
    let mut depth = GAME.replace(
        "return v;",
        "let path=scene_volume_path(SurfaceContext());return v;",
    );
    assert!(matches!(
        validate(0, false, PREFIX, &mut depth, &programs, &[]),
        Err(ShaderError::SceneDepthInVertex { .. })
    ));
}

#[test]
fn explicit_member_layout() {
    for fields in [
        "@align(32) @size(16) a: f32, b: f32",
        "@align(1u << 5u) @size(/* padding */ (8 * 2)) a: f32, b: f32",
    ] {
        let layout = material(&GAME.replace("value:f32, tint:vec3f, scale:f32", fields))
            .unwrap()
            .layout;
        assert_eq!((layout.alignment, layout.size), (32, 32));
        assert_eq!(
            layout.fields,
            [
                ShaderParamField {
                    name: "a".into(),
                    offset: 0,
                    size: 16
                },
                ShaderParamField {
                    name: "b".into(),
                    offset: 16,
                    size: 4
                },
            ]
        );
    }
    let unicode = material(&GAME.replace(
        "value:f32, tint:vec3f, scale:f32",
        "a\u{0301}: f32, @size(16) b: f32",
    ))
    .unwrap()
    .layout;
    assert_eq!((unicode.fields[0].size, unicode.fields[1].size), (4, 16));
}
