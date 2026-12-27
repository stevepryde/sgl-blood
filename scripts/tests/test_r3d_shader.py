# SPDX-License-Identifier: MIT OR Apache-2.0
"""Compile game modules and exercise the renderer's shader ABI through Slang."""
import json
from pathlib import Path
import subprocess
import tempfile
import unittest

from scripts.r3d_game import ROOT, compile_shader, prelude


def material(vertex="", surface="", helpers="", fields="float gain;"):
    return f"""
        struct ShaderParams {{ {fields} }};
        {helpers}
        MaterialVertex material_vertex(MaterialVertex v, VertexContext ctx, ShaderParams p) {{
            {vertex}
            return v;
        }}
        MaterialSurface material_surface(MaterialSurface s, SurfaceContext ctx, ShaderParams p) {{
            {surface}
            return s;
        }}
    """


class GameShaders(unittest.TestCase):
    def test_layout_and_reachable_callbacks(self):
        shader = compile_shader("material", material(
            vertex="v.position.y += animate(ctx);",
            surface="s.clearcoat = shade(ctx);",
            helpers="""
                float animate(VertexContext c) { return c.phase; }
                float shade(SurfaceContext c) {
                    return c.sun_dir.x + scene_volume_path(c).length;
                }
            """,
            fields="float weight; float3 tint; uint mode;"))
        self.assertEqual((shader.layout.size, shader.layout.alignment), (32, 16))
        self.assertEqual(shader.layout.fields, [("weight", 0, 4), ("tint", 16, 12), ("mode", 28, 4)])
        self.assertTrue(shader.flags["reads_time"])
        self.assertTrue(shader.flags["vertex_reads_time"])
        self.assertTrue(shader.flags["reads_sun"])
        self.assertTrue(shader.flags["may_coat"])
        self.assertTrue(shader.flags["reads_volume_path"])

    def test_overloads_and_write_only_members_do_not_invalidate_history(self):
        source = material(
            helpers="""
                float shade(SurfaceContext c) {
                    return c.sun_color.x + c.phase + scene_volume_path(c).length;
                }
                float shade(float x) { return x; }
                void reset(out float v) { v = 0.; }
            """,
            surface="""
                SurfaceContext copy = ctx;
                copy.sun_color.x = 0.;
                reset(copy.time);
                s.metallic = shade(p.gain);
            """)
        self.assertFalse(any(compile_shader("material", source).flags.values()))

    def test_stage_access_and_previous_snapshot(self):
        source = material(
            helpers="float3 offset(VertexContext c) { return shader_vertex_0(c, 2u).xyz; }",
            vertex="v.position += offset(ctx);",
            surface="s.emission = shader_input_0(0u).xyz + shader_input_1(uint3(0)).xyz;")
        shader = compile_shader("material", source, ["buffer", "texture2d-array"])
        self.assertEqual([(r.binding, r.stages) for r in shader.inputs], [(4, 3), (6, 2)])
        # Reflect the compiler's actual used resources at each stage. Rendering
        # the previous position must not expose its binding to the fragment.
        program = prelude("material") + shader.slang + """
            [shader("vertex")] float4 vs(float4 x : POSITION) : SV_Position {
                VertexContext c = (VertexContext)0;
                c.previous = x.y > 0.;
                return float4(material_vertex((MaterialVertex)0, c, (ShaderParams)0).position, 1.);
            }
            [shader("fragment")] float4 fs() : SV_Target {
                return float4(material_surface((MaterialSurface)0, (SurfaceContext)0,
                                              (ShaderParams)0).emission, 1.);
            }
        """
        with tempfile.TemporaryDirectory(dir=ROOT / "out/r3d-author") as directory:
            path = Path(directory)
            (path / "shader.slang").write_text(program, encoding="utf-8")
            for entry, expected in [("vs", {(1, 4), (1, 5)}), ("fs", {(1, 4), (1, 6)})]:
                subprocess.run([ROOT / ".local/slang/bin/slangc", "shader.slang", "-entry", entry,
                                "-target", "spirv", "-reflection-json", "bindings.json", "-o", "test.spv"],
                               cwd=path, check=True)
                data = json.loads((path / "bindings.json").read_text(encoding="utf-8"))
                bindings = [row["binding"] for row in data["entryPoints"][0]["bindings"]]
                self.assertEqual({(b.get("space", 0), b["index"]) for b in bindings if b["used"]},
                                 expected)

    def test_motion_recovers_only_position_changes(self):
        vertex = "v.position.y += shader_vertex_0(ctx, float3(0), 0.).displacement.y;"
        for surface, shades in [("", False), ("s.emission = ctx.position;", True)]:
            with self.subTest(surface=surface):
                shader = compile_shader("material", material(vertex, surface), ["ocean"])
                self.assertEqual(shader.inputs[0].shades, shades)
        shader = compile_shader("material", material(
            vertex="v.custom.xy = shader_vertex_0(ctx, uint2(0)).xy;"), ["texture2d"])
        self.assertTrue(shader.inputs[0].shades)

    def test_invalid_entry_and_stage_access(self):
        for source, kinds, error in [
            (material().replace("VertexContext ctx", "SurfaceContext ctx"), [], "expected MaterialVertex"),
            (material().replace("material_surface", "other"), [], "expected MaterialSurface"),
            (material("v.position.y += depth();", helpers="float depth(){return scene_depth(0.);}"),
             [], "scene depth"),
            (material("v.position.y += ddx(ctx.time);"), [], "cannot take derivatives"),
            (material("v.position += shader_input_0(0u).xyz;"), ["buffer"], "use shader_vertex_0"),
            (material(surface="s.emission = shader_vertex_0((VertexContext)0, 0u).xyz;"),
             ["buffer"], "use shader_vertex_0"),
            (material(helpers="float4 unused(){return shader_input_0(0u);}"),
             ["buffer"], "no callback reads"),
            (material(helpers="export float helper(){return 0.;}"), [], "unsupported"),
            (material(helpers="float helper(){return sgl_field_4[0].x;}"), ["buffer"], "sgl_field_4"),
        ]:
            with self.subTest(error=error), self.assertRaisesRegex(ValueError, error):
                compile_shader("material", source, kinds)

    def test_parameter_limits_and_nonportable_offsets(self):
        for fields, error in [("float4 data[257];", "limit 4096"),
                              ("float a[2];", "stride"),
                              ("bool enabled;", "32-bit"),
                              ("float first; Nested n;", "nonportable uniform offset")]:
            source = material(fields=fields, helpers="")
            with self.subTest(fields=fields), self.assertRaisesRegex(ValueError, error):
                compile_shader("material", "struct Nested {float value;};\n" + source)
        for kind, source, limit in [
            ("sky", """struct SkyLayerParams {float4 data[7];};
                       float3 sky_layer(float3 v, SkyLayerContext c, SkyLayerParams p) {return v;}""", 96),
            ("hdr", """struct EffectParams {float4 data[17];};
                       float3 hdr_effect(float3 v, EffectContext c, EffectParams p) {return v;}""", 256),
        ]:
            with self.subTest(kind=kind), self.assertRaisesRegex(ValueError, f"limit {limit}"):
                compile_shader(kind, source)

    def test_matrix_parameter_layout(self):
        # Four float3 rows occupy four 16-byte slots, followed by gain.
        for matrix in ("float4x3", "row_major float4x3"):
            with self.subTest(matrix=matrix):
                shader = compile_shader("material", material(
                    fields=f"{matrix} m; float gain;", surface="s.emission = p.m[1] * p.gain;"))
                self.assertEqual(shader.layout.fields, [("m", 0, 64), ("gain", 64, 4)])
                self.assertEqual(shader.layout.size, 80)
        # A square matrix fits but silently transposes on WebGPU. Slang
        # accepts both a modifier and a layout argument for the same type.
        for matrix in ("column_major float4x3", "column_major float3x3",
                       "matrix<float,4,3,MatrixLayoutMode::ColumnMajor>"):
            with self.subTest(matrix=matrix), self.assertRaisesRegex(ValueError, "column_major"):
                compile_shader("material", material(
                    fields=f"{matrix} m; float gain;", surface="s.emission = p.m[1] * p.gain;"))

    def test_nonmaterial_contracts(self):
        for kind, source in [
            ("sky", """struct SkyLayerParams {float gain;};
                       float3 sky_layer(float3 v, SkyLayerContext c, SkyLayerParams p) {
                           return v * c.phase;
                       }"""),
            ("emission", """struct RayEmissionParams {float gain;};
                            float3 emission_surface(float2 uv, RayEmissionContext c, RayEmissionParams p) {
                                return float3(uv, c.time);
                            }"""),
            ("displacement", """struct ShaderParams {float gain;};
                                MaterialVertex displace_vertex(MaterialVertex v, VertexContext c, ShaderParams p) {
                                    v.position.x += p.gain * c.time;
                                    return v;
                                }"""),
        ]:
            with self.subTest(kind=kind):
                shader = compile_shader(kind, source)
                self.assertTrue(shader.flags["reads_time"])
                self.assertEqual(shader.layout.size, 4)
                with self.assertRaisesRegex(ValueError, "do not accept resource"):
                    compile_shader(kind, source, ["buffer"])
        glow = compile_shader("glow", """
            struct GlowParams {float gain;};
            float4 glow_surface(float4 v, GlowContext c, GlowParams p) {
                return v * shader_input_0(uint3(0));
            }""", ["texture3d"])
        hdr = compile_shader("hdr", """
            struct EffectParams {float gain;};
            float3 hdr_effect(float3 v, EffectContext c, EffectParams p) {
                if (effect_view_depth(c.uv) == SCENE_DEPTH_FAR) return v;
                return effect_color(c.uv) + shader_input_0(uint2(c.pixel)).rgb;
            }""", ["texture2d"])
        for shader in (glow, hdr):
            self.assertEqual([(i.binding, i.stages) for i in shader.inputs], [(0, 2)])

    def test_compute_callbacks_cannot_use_derivatives(self):
        sky = """struct SkyLayerParams {float x;};
            float unused(float x){return fwidth(x);}
            float3 sky_layer(float3 v, SkyLayerContext c, SkyLayerParams p){return v;}"""
        emission = """struct RayEmissionParams {float x;};
            float3 ray_emission(float2 u, RayEmissionContext c, RayEmissionParams p){
                return float3(ddx(u.x));
            }"""
        for kind, source in [("sky", sky), ("emission", emission)]:
            with self.subTest(kind=kind), self.assertRaisesRegex(ValueError, "cannot take derivatives"):
                compile_shader(kind, source)
