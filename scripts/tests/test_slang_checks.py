# SPDX-License-Identifier: MIT OR Apache-2.0
"""Exercise the authored shader boundary with the project's local Slang compiler."""
from pathlib import Path
import tempfile
import unittest

from scripts.slang_checks import check_shader


ROOT = Path(__file__).resolve().parents[2]
PRELUDE = """
struct Surface { float value; };
float scene_value(float x) { return x; }
"""


class ShaderChecks(unittest.TestCase):
    def check(self, source, prelude=PRELUDE):
        scratch = ROOT / "out/slang-checks"
        scratch.mkdir(parents=True, exist_ok=True)
        with tempfile.TemporaryDirectory(dir=scratch) as directory:
            check_shader(source, prelude, slangc=ROOT / ".local/slang/bin/slangc",
                         directory=Path(directory))

    def reject(self, *sources):
        for source in sources:
            with self.subTest(source=source), self.assertRaises(ValueError):
                self.check(source)

    def test_isolated_contract(self):
        # A trusted renderer helper is outside the game work budget.
        self.check("""
            // #define X discard
            typedef float Scalar;
            typealias Pair = float2;
            struct Params { Pair weights; };
            static const uint N = 256u;
            Scalar style(Surface s, Params p) {
                /* [MaxIters(1)] */
                [unroll] for (uint i = 0; i < N; ++i) {
                    s.value += scene_value(p.weights[i % 2u]);
                }
                return framework(s.value);
            }
        """, PRELUDE + "float framework(float x) { while (x > 1.) x *= .5; return x; }")
        self.reject("float style(Surface s) { return s.nonexistent; }",
                    "float style(float x) { return x + ; }")

    def test_unused_helpers_are_checked(self):
        self.reject(*("float style(float x) { return x; }\n"
                      f"uint unused(uint x) {{ {loop} return x; }}" for loop in (
                          "while (x > 0u) {}",
                          "for (;;) { ++x; }",
                          "[unroll] for (uint i=0; i<x; i++) x*=2u;",
                          "for (uint i=0; i<8; ++i) { if (x>0u) --i; x*=2u; }",
                          "for (uint i=0xfffffffeu; i<0xffffffffu; i+=2u) x+=i;",
                      )))

    def test_nested_and_accumulated_work(self):
        kernel = "int kernel(int x) { for (int j=0; j<16; ++j) x+=j; return x; }\n"
        self.check(kernel + "int style(int x) { for(int i=0; i<32; i+=2) x=kernel(x); return x; }")
        self.reject(kernel + "int style(int x) { for(int i=0; i<33; i+=2) x=kernel(x); return x; }",
                    kernel + "int style(int x) { for(int i=0; i<16; ++i) x=kernel(x); return kernel(x); }",
                    "int style(int x) { for(int i=0; i<4; ++i) for(int j=0; j<65; ++j) x+=j; return x; }",
                    "int recursive(int x) { if (x>0) return recursive(x-1); return x; }")

    def test_overloads_branches_and_shared_tail(self):
        helpers = """
            int step1(int x) { for (int j=0; j<128; ++j) x+=j; return x; }
            float step1(float x) { return x; }
        """
        self.check(helpers + """
            int style(int x) {
                if (x < 0) x = step1(x);
                else x = step1(-x);
                return step1(x);
            }
        """)
        self.reject(helpers + "int style(int x) { return step1(step1(step1(x))); }",
                    "float scene_value(int i) { while (i>0) --i; return i; }")

    def test_loop_bound_cannot_be_supplied_by_the_author(self):
        self.reject("int f(int x) { [ /* bound */ MaxIters(1)] while(x>0) x--; return x; }",
                    "#define N MaxIters(2)\nint f(int x) { [N] while(x>0) x--; return x; }",
                    "int f(int x) { [Max" + "\\\n" + "Iters(1)] while(x>0) x--; return x; }")

    def test_renderer_owns_entry_points_state_and_resources(self):
        self.reject('[shader("fragment")] float4 fs() : SV_Target { return 0.; }',
                    "[[vk::binding(2, 0)]] Texture2D<float4> extra;",
                    "struct Params { Texture2D<float4> extra; };",
                    "[[vk::constant_id(1)]] const int mode = 1;",
                    "static float state = 1.;", "float uniform_input;",
                    "float f(float x) { static float a=0.; return a+=x; }",
                    "void helper() { discard; }", "void helper(float x) { clip /* cut */ (x); }",
                    "void helper(float x) { clip<float>(x); }",
                    "import anotherModule;", "#pragma once")

    def test_derivatives_after_reconvergence_and_in_plain_blocks(self):
        self.check("""
            float slope(float x) { return ddx(x) + ddy(x); }
            float style(float x) {
                { x += slope(x); }
                if (x > 0.) x *= 2.;
                for (int i = 0; i < 3; ++i) x -= .1;
                return fwidth(x);
            }
        """)

    def test_divergent_derivatives(self):
        helper = "float slope(float x) { return ddx_fine(x); }\n"
        self.reject("float f(float x) { if(x>0.) return fwidth(x); return 0.; }",
                    "float2 f(float2 x) { return x.x>0. ? ddy_coarse(x) : x; }",
                    "float f(float x) { for(int i=0; i<3; i++) x+=ddx(x); return x; }",
                    helper + "bool unused(float x) { return x>0. && slope(x)>0.; }",
                    helper + "float f(float x) { if (x<0.) return 0.; return slope(x); }",
                    helper + "float f(int x) { switch(x) { case 1: return slope(float(x)); default: return 0.; } }")
