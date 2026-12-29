# SPDX-License-Identifier: MIT OR Apache-2.0
"""Exercise release selection with the real Blood package graph and upstream notices."""
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[2]
SMAA = (ROOT / "pkg/r3d/LICENSE-smaa.txt").read_text(encoding="utf-8").strip()


@unittest.skipUnless(shutil.which("blood"), "distribution tests require the Blood package resolver")
class DistributionNotices(unittest.TestCase):
    def setUp(self):
        (ROOT / "out").mkdir(exist_ok=True)
        scratch = tempfile.TemporaryDirectory(dir=ROOT / "out")
        self.addCleanup(scratch.cleanup)
        self.output = Path(scratch.name) / "notices.txt"

    def generate(self, package, target, *args):
        return subprocess.run(
            [sys.executable, ROOT / "scripts/distribution_notices.py", self.output,
             "--package", package, "--target", target, *args],
            cwd=ROOT, capture_output=True, text=True)

    def test_cpu_importer_retains_transitive_animation_licence_without_renderer(self):
        result = self.generate("sgl.r3d.asset", "native")
        self.assertEqual(result.returncode, 0, result.stderr)
        notices = self.output.read_text(encoding="utf-8")
        self.assertIn("Copyright (c) 2021 Daniel Holden", notices)
        self.assertNotIn(SMAA, notices)

    def test_native_velox_embeds_shared_shader_archive_while_web_serves_velox_only(self):
        for target in ("metal", "web"):
            result = self.generate("sgl.velox", target)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(SMAA in self.output.read_text(encoding="utf-8"), target == "metal")

    def test_missing_asset_notice_preserves_previous_distribution(self):
        result = self.generate("sgl.physics", "native")
        self.assertEqual(result.returncode, 0, result.stderr)
        previous = self.output.read_bytes()
        result = self.generate("sgl.audio", "native", "--notice", self.output.with_name("missing.txt"))
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(self.output.read_bytes(), previous)
