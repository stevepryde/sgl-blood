# SPDX-License-Identifier: MIT OR Apache-2.0
"""Exercise the game shader library boundary with the project's Slang compiler."""
from collections import Counter
import re
import unittest

from scripts import r3d_web
from scripts.r3d_game import compile_shader
from scripts.r3d_web_shader import strip_non_io_attributes
from scripts.shader_compiler import Compiler
from scripts.shaders import Pack


MATERIAL = """
struct ShaderParams { float gain; };
struct Fragment { float3 color; };
struct Surface { Fragment pixel; };
float luminance(float3 c) { return dot(c, float3(.2, .7, .1)); }
MaterialVertex material_vertex(MaterialVertex v, VertexContext ctx, ShaderParams p) {
    return MaterialVertex(v.position, v.normal, v.tangent, v.uv, v.color, v.shader_data, v.custom);
}
MaterialSurface material_surface(MaterialSurface s, SurfaceContext ctx, ShaderParams p) {
    Surface surface = Surface(Fragment(s.base_color.xyz));
    s.clearcoat = luminance(surface.pixel.color) * p.gain + scene_volume_path(ctx).length;
    return s;
}
"""


class BrowserCallbacks(unittest.TestCase):
    def test_joined_material_has_one_definition_per_symbol(self):
        # Both halves compile alone. WGSL has one module namespace after
        # linking, including constructors synthesized by Slang on both sides.
        game = compile_shader("material", MATERIAL).web
        pack = Pack("web", False)
        pack.compiler = Compiler(pack.slangc)
        r3d_web.raster(pack, scatter=False, extended=True, game=True, pull=False, depth=True)
        parts = list(pack.parts)

        def asset(key):
            return "".join(parts[i] for i in pack.assets[key])

        module = (asset("r3d_Raster_extended_scene_depth_before") + game + "\n"
                  + asset("r3d_Raster_extended_scene_depth_after"))
        # Declarations inside function bodies are local to their scopes.
        globals_only = re.sub(r"^\{.*?^\}", "", module, flags=re.M | re.S)
        symbols = Counter(re.findall(r"\b(?:fn|struct|alias|const|override|var(?:<[^>]+>)?)\s+(\w+)", globals_only))
        self.assertEqual([name for name, count in symbols.items() if count > 1], [])

    def test_stage_attributes_follow_entry_point_signatures(self):
        stages = """struct Vertex { @location(1) xyz : vec3f, };
struct Caster { @invariant @builtin(position) clip : vec4f, @location(0) @interpolate(flat) id : u32, };
struct Pixel { @location(0) @interpolate(flat) id : u32, };
struct Color { @location(0) rgb : vec4f, };
@vertex
fn vs(v : Vertex, @builtin(vertex_index) i : u32) -> Caster { return Caster(vec4f(v.xyz, 1), i); }
@fragment fn fs(p : Pixel) -> Color { return Color(vec4f(f32(p.id))); }
fn local(p : Fragment) -> u32 { return p.id; }
"""
        helper = """struct Fragment {
    @invariant @builtin(position) clip : vec4f,
    @location(0) @interpolate(flat) id : u32,
    @align(16) @location(0) uv : vec2f,
};"""
        self.assertEqual(strip_non_io_attributes(stages + helper), stages + """struct Fragment {
    clip : vec4f,
    id : u32,
    @align(16) uv : vec2f,
};""")

    def test_unsupported_emitted_types(self):
        # Slang emits these types without any feature directive.
        for fields, expression, ty in [
            ("float gain;", "float(uint64_t(p.gain) >> 8)", "u64"),
            ("float gain;", "float(int64_t(p.gain) >> 8)", "i64"),
            ("matrix<float,5,4> x;", "p.x[4].xyz", "mat5x4"),
        ]:
            source = f"""
                struct RayEmissionParams {{ {fields} }};
                float3 ray_emission(float2 uv, RayEmissionContext ctx, RayEmissionParams p) {{
                    return float3({expression});
                }}
            """
            with self.subTest(ty=ty), self.assertRaisesRegex(ValueError, ty):
                compile_shader("emission", source)

    def test_ordinary_names_are_not_types(self):
        compile_shader("emission", """
            struct RayEmissionParams { float u64; float i64; float mat5x4; };
            float3 ray_emission(float2 uv, RayEmissionContext ctx, RayEmissionParams p) {
                return float3(p.u64, p.i64, p.mat5x4);
            }
        """)

    def test_game_cannot_enable_optional_webgpu_features(self):
        # Both compile in isolation. Appending their directives after the
        # renderer declarations would invalidate the whole module in WebGPU.
        for expression in ("float3(half3(uv, ctx.time))", "WaveActiveSum(float3(uv, ctx.time))"):
            source = f"""
                struct RayEmissionParams {{ float4 tint; }};
                float3 ray_emission(float2 uv, RayEmissionContext ctx, RayEmissionParams p) {{
                    return p.tint.xyz * {expression};
                }}
            """
            with self.subTest(expression=expression), self.assertRaisesRegex(ValueError, "cannot enable"):
                compile_shader("emission", source)
