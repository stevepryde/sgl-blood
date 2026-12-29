# SPDX-License-Identifier: MIT OR Apache-2.0
"""Compile a Velox Slang style into a Blood module for all GPU backends."""
import argparse
from pathlib import Path
import re
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from scripts.velox_shaders import ROOT, compile_style


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("style", type=Path)
    parser.add_argument("--namespace", required=True)
    parser.add_argument("--name", required=True)
    parser.add_argument("--public", action="store_true")
    parser.add_argument("-o", "--output", type=Path, required=True)
    parser.add_argument("--slangc", type=Path, default=ROOT / ".local/slang/bin/slangc")
    args = parser.parse_args()
    scratch = ROOT / "out/velox-slang"
    scratch.mkdir(parents=True, exist_ok=True)
    try:
        with tempfile.TemporaryDirectory(dir=scratch) as tmp:
            parts = compile_style(args.style, args.slangc, Path(tmp))
    except (ValueError, OSError, subprocess.CalledProcessError) as error:
        raise SystemExit(f"{args.style}: {error}") from error

    access = "pub" if args.public else "priv"
    style = "Style" if args.namespace == "sgl.velox" else "sgl.velox.Style"
    with args.output.open("w", encoding="utf-8") as out:
        print(f"// Generated from {args.style.name} by scripts/embed-velox.py.", file=out)
        print(f"namespace {args.namespace}\n", file=out)
        print(f"{access} const {args.name}: {style} = {style} {{", file=out)
        for key, text in parts.items():
            text = re.sub(r"[ \t]+$", "", text, flags=re.M)
            print(f'    {key}: r#"{text}"#', file=out)
        print("}", file=out)


if __name__ == "__main__":
    main()
