# SPDX-License-Identifier: MIT OR Apache-2.0
"""Exercise portable trace-stage layouts through the Slang compiler."""
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[2]


class TraceStages(unittest.TestCase):
    def compile(self, declarations, expression):
        scratch = ROOT / "out/r3d-trace"
        scratch.mkdir(parents=True, exist_ok=True)
        with tempfile.TemporaryDirectory(dir=scratch) as directory:
            source = Path(directory) / "stage.slang"
            source.write_text(f"""
                {declarations}
                [[vk::binding(1, 3)]] RWStructuredBuffer<float> result;
                [shader("compute")][numthreads(1, 1, 1)]
                void trace(uint3 id : SV_DispatchThreadID) {{
                    result[id.x] = {expression};
                }}
            """, encoding="utf-8")
            return subprocess.run(
                [sys.executable, ROOT / "scripts/compile-r3d-trace.py", source, "--namespace",
                 "game", "--name", "trace_stage", "-o", source.with_suffix(".blood")],
                capture_output=True, text=True)

    def test_uniform_array_stride_must_match_metal(self):
        result = self.compile("""
            struct Weights { float gain[2]; };
            [[vk::binding(0, 3)]] ConstantBuffer<Weights> weights;
        """, "weights.gain[1]")
        self.assertNotEqual(result.returncode, 0)
        self.assertRegex(result.stderr, r"weights\.gain: .*stride")

    def test_uniform_matrix_must_fit_spirv(self):
        # WebGPU accepts this as five float4 rows. The native SPIR-V
        # compiler emits an invalid five-column OpTypeMatrix.
        result = self.compile("""
            struct Params { matrix<float,5,4> m; float x; };
            [[vk::binding(0, 3)]] ConstantBuffer<Params> params;
        """, "params.m[2][0] + params.x")
        self.assertNotEqual(result.returncode, 0)
        self.assertRegex(result.stderr, r"params\.m: .*rows and columns")

    def test_packed_triples_and_storage_arrays_remain_portable(self):
        # A float3 plus a scalar uses one slot after Metal's packing fix.
        # Scalar arrays need padding in uniforms only, not storage buffers.
        result = self.compile("""
            struct Weight { float3 color; float gain; };
            struct Weights { Weight rows[2]; };
            [[vk::binding(0, 3)]] ConstantBuffer<Weights> weights;
            struct Values { float data[2]; };
            [[vk::binding(2, 3)]] StructuredBuffer<Values> values;
        """, "weights.rows[1].gain * values[id.x].data[1]")
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_compute_cannot_emit_64_bit_types(self):
        result = self.compile("", "float(uint64_t(id.x) >> 8)")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("u64", result.stderr)
