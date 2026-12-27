# SPDX-License-Identifier: MIT OR Apache-2.0
"""Exercise the Velox style generator with Slang and the real pass layouts."""
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[2]
DEFAULT = (ROOT / "pkg/velox/shaders/slang/style.slang").read_text(encoding="utf-8")


class VeloxStyles(unittest.TestCase):
    def reject(self, style, diagnostic):
        scratch = ROOT / "out/velox-slang"
        scratch.mkdir(parents=True, exist_ok=True)
        with tempfile.TemporaryDirectory(dir=scratch) as directory:
            source = Path(directory) / "game.slang"
            source.write_text(style, encoding="utf-8")
            result = subprocess.run(
                [sys.executable, ROOT / "scripts/embed-velox.py", source,
                 "--namespace", "game", "--name", "GAME", "-o", source.with_suffix(".blood")],
                capture_output=True, text=True)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn(diagnostic, result.stderr)

    def test_sky_cannot_read_material_through_a_helper(self):
        # The same uniform is legal in material callbacks, but the sky has
        # no material group. Type-checking the whole module alone permits it.
        style = DEFAULT.replace("return base;", "return base * tint();")
        self.reject(style + "\nfloat3 tint() { return mat.xyz; }", "sky cannot access mat")

    def test_style_cannot_require_optional_webgpu_features(self):
        self.reject(DEFAULT.replace("return base;", "return float3(half3(base));"),
                    "cannot enable the WebGPU feature f16")

    def test_weather_helper_work_counts_toward_the_style_budget(self):
        # 43 calls to the six-octave noise function exceed 256 iterations.
        self.reject(DEFAULT + """
            float weather_band(float2 p) {
                var total = 0.;
                for (int i = 0; i < 43; ++i) total += clouds(p + i);
                return total;
            }
        """, "weather_band: 258 loop iterations exceed")
