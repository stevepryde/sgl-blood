# SPDX-License-Identifier: MIT OR Apache-2.0
"""Exercise the game shader library boundary with the project's Slang compiler."""
import unittest

from scripts.r3d_game import compile_shader


class BrowserCallbacks(unittest.TestCase):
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
