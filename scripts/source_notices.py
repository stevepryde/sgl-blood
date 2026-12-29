#!/usr/bin/env python3
# SPDX-License-Identifier: MIT OR Apache-2.0
"""Collect the upstream notices for code and data copied into SGL for Blood."""
import argparse
from concurrent.futures import ThreadPoolExecutor
import json
from pathlib import Path
import sys
from typing import Optional
from urllib.request import urlopen

ROOT = Path(__file__).resolve().parents[1]
HEADER = """SGL FOR BLOOD — THIRD-PARTY NOTICES

These notices cover code and assets copied, adapted or bundled in this
repository. Source headers and package provenance files describe the changes.
For a game, use scripts/distribution_notices.py to include the relevant
Blood packages, runtime and native components (Slang, SPIRV-Cross and DXC).
See docs/licensing.md for release instructions.

Regenerate with python3 scripts/source_notices.py generate"""
SEPARATOR = "\n\nUpstream notice:\n\n"


def upstreams(root):
    return json.loads((root / "licenses/upstreams.json").read_text(encoding="utf-8"))


def normalize(text):
    return "\n".join(line.rstrip() for line in text.splitlines()).rstrip()


def sections(root: Path, packages: Optional[set[str]] = None):
    """Share identical terms, preserving each port's provenance and source path."""
    grouped = {}
    for item in upstreams(root):
        if packages is not None and packages.isdisjoint(item["packages"]):
            continue
        path = root / item["path"]
        note, _, body = path.read_text(encoding="utf-8").rpartition(SEPARATOR)
        # Exclude unrelated products and Apache application instructions.
        # Filament's appendix copyright is also in the local provenance header.
        if "until" in item:
            body, sep, _ = body.partition(item["until"])
            if not sep:
                raise ValueError(f"Review the licence excerpt in {path}")
        body = normalize(body).lstrip("\n")
        if not body:
            raise ValueError(f"Empty upstream notice in {path}")
        label = f'{item["component"]} ({item["path"]})'
        if note:
            label += "\n" + note
        grouped.setdefault(body, []).append(label)
    for text, labels in grouped.items():
        yield "\n\n".join(labels), text


def download(url):
    with urlopen(url, timeout=30) as response:
        text = normalize(response.read().decode("utf-8"))
    if not text:
        raise ValueError(f"Empty upstream response from {url}")
    return text


def refresh(root):
    """Fetch each pinned licence once before changing any local file."""
    entries = [item for item in upstreams(root) if "manual" not in item]
    urls = sorted({item["url"] for item in entries})
    with ThreadPoolExecutor(max_workers=6) as pool:
        sources = dict(zip(urls, pool.map(download, urls)))
    updates = {}
    for item in entries:
        path = root / item["path"]
        note, separator, body = path.read_text(encoding="utf-8").rpartition(SEPARATOR)
        fresh = sources[item["url"]]
        if "until" in item and item["until"] not in fresh:
            raise ValueError(f"Review the licence excerpt in {path} before refreshing")
        if normalize(body) != fresh:
            updates[path] = note + separator + fresh + "\n"
    for path, text in updates.items():
        path.write_bytes(text.encode("utf-8"))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action", choices=["generate", "check", "refresh"])
    args = parser.parse_args()
    if args.action == "refresh":
        refresh(ROOT)
    output = ROOT / "THIRD_PARTY_NOTICES.txt"
    text = HEADER + "".join(f"\n\n--- {label}\n\n{body}" for label, body in sections(ROOT)) + "\n"
    if args.action == "check":
        if output.read_text(encoding="utf-8") != text:
            sys.exit(f"{output.name} is stale. Run python3 scripts/source_notices.py generate")
    else:
        output.write_bytes(text.encode("utf-8"))


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError) as error:
        sys.exit(f"source_notices: {error}")
