# SPDX-License-Identifier: MIT OR Apache-2.0
"""Exercise licence refresh against local upstream files with real read failures."""
import json
from pathlib import Path
import tempfile
import unittest

from scripts.source_notices import ROOT, refresh


class SourceNotices(unittest.TestCase):
    def test_incomplete_refresh_preserves_provenance_and_existing_licences(self):
        (ROOT / "out").mkdir(exist_ok=True)
        with tempfile.TemporaryDirectory(dir=ROOT / "out") as directory:
            root = Path(directory)
            (root / "licenses").mkdir()
            first = root / "A"
            second = root / "B"
            (root / "licenses/upstreams.json").write_text(json.dumps([
                {"path": "first", "url": first.as_uri()},
                {"path": "second", "url": second.as_uri()},
            ]), encoding="utf-8")
            upstream = (ROOT / "LICENSE-MIT").read_text(encoding="utf-8").encode("utf-8")
            first.write_bytes(upstream)
            # An independently attributed adaptation accompanies the upstream terms.
            before = b"Adapted by Studio A.\n\nUpstream notice:\n\n"
            (root / "first").write_bytes(before + b"old licence\n")
            (root / "second").write_bytes(b"other licence\n")
            original = (root / "first").read_bytes()
            with self.assertRaises(OSError):
                refresh(root)
            self.assertEqual((root / "first").read_bytes(), original)

            second.write_bytes((ROOT / "LICENSE-APACHE").read_bytes())
            refresh(root)
            self.assertEqual((root / "first").read_bytes(), before + upstream)
