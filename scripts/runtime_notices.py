# SPDX-License-Identifier: MIT OR Apache-2.0
"""Notices for code outside Blood's package dependency graph."""

import json
import os
from pathlib import Path
import shutil
import subprocess
from typing import Optional


# The package source and the std/runtime selections below were reviewed together.
BLOOD_VERSION = "0.0.26"
BLOOD_COMMIT = "5e39bf1df33b6f948a10ad29dc8060682bf0233d"


def is_blood(info: dict) -> bool:
    source = info["source"]
    return (info["name"] in ("image", "math")
            and source.get("url") == "https://github.com/anomalyco/blood.git"
            and source.get("commit") == BLOOD_COMMIT
            and source.get("path") == "pkg/" + info["name"])


def read(path: Path) -> str:
    text = path.read_text(encoding="utf-8-sig").strip()
    if not text:
        raise ValueError(f"Empty notice: {path}")
    return text


def toolchain() -> Path:
    version = json.loads(subprocess.check_output(["blood", "--version", "--json"]))["version"]
    if version != BLOOD_VERSION:
        raise ValueError(f"Blood {version}: review the runtime notices for this release "
                         f"(currently mapped for {BLOOD_VERSION})")
    # The Blood launcher can select a workspace pin different from its default.
    binary = Path(shutil.which("blood")).resolve()
    if os.name == "nt":
        # The Windows release places bin/blood.exe below its notice files.
        return binary.parent.parent
    home = Path(os.getenv("BLOOD_HOME", Path.home() / ".blood"))
    pinned = home / "toolchains" / ("v" + version)
    if pinned.is_dir():
        return pinned
    return binary.parent


def blood_sections(directory: Path, image: bool, wasm: bool):
    yield f"Anomaly Blood {BLOOD_VERSION} — compiler runtime, std and Blood packages", read(directory / "LICENSE")
    yield "Unicode data", read(directory / "UNICODE-LICENSE.txt")

    # Retain the upstream sections verbatim, including their copyright lines.
    # Do not pass through Blood's compiler tools, unrelated packages or test data.
    notices = read(directory / "THIRD-PARTY-NOTICES.md")
    entries = {}
    for section in notices.split("\n## ")[1:]:
        title, _, body = section.partition("\n")
        entries[title.split(" — ")[0]] = (title, body.strip())
    names = ["Unicode License V3", "Zstandard", "libdeflate", "FDLIBM", "Żmij", "Dragonbox"]
    if image:
        names.append("image-rs")
    if wasm:
        names.append("musl")
    # The complete Apache 2.0 terms are already included with SGL.
    names.extend(["MIT License", "LLVM Exceptions to the Apache 2.0 License",
                  "BSD License (Zstandard)"])
    for name in names:
        if name not in entries or not entries[name][1]:
            raise ValueError(f"Missing Blood notice for {name} in {directory}/THIRD-PARTY-NOTICES.md")
        title, text = entries[name]
        yield "Blood — " + title, text


def slang_sections(sdk: Path, target: str):
    # The 2026.24.2 archives have a common core and platform-specific additions.
    # Read the core even in a partially unpacked SDK so missing files surface.
    files = {sdk / "LICENSE"}
    files.update(sdk / "LICENSES" / name for name in (
        "Apache-2.0.txt", "LLVM-exception.txt", "MIT.txt", "BSL-1.0.txt",
        "CC-BY-4.0.txt", "LicenseRef-UOI-NCSA.txt", "Unlicense.txt"))
    files.update(sdk / "third-party-notices" / name for name in (
        "cmark-COPYING", "glslang-LICENSE.txt", "lz4-LICENSE", "miniz-LICENSE",
        "spirv-tools-LICENSE", "unordered_dense-LICENSE"))
    if target == "d3d12":
        files.add(sdk / "third-party-notices/mimalloc-LICENSE")
    for directory in ("LICENSES", "third-party-notices"):
        files.update(p for p in (sdk / directory).rglob("*") if p.is_file() and not p.name.startswith("."))
    for path in sorted(files):
        yield "Slang compiler — " + path.relative_to(sdk).as_posix(), read(path)


def dxc_files(paths: list[Path]):
    if not paths:
        raise ValueError("Supply --dxc-notice for the matching dxcompiler.dll and dxil.dll "
                         "redistribution notices. Repeat for multiple files.")
    for path in paths:
        if path.is_dir():
            # Standalone Microsoft DXC distribution. The Windows SDK has
            # separate terms and can supply its own documents as files.
            for name in ("LICENCE-MIT.txt", "LICENSE-LLVM.txt", "LICENSE-MS.txt"):
                yield path / name
        else:
            yield path


def sections(root: Path, packages: dict, target: str, slang_root: Optional[Path], dxc_notice: list[Path]):
    if dxc_notice and target != "d3d12":
        raise ValueError("--dxc-notice requires --target d3d12")
    if slang_root and target in ("native", "web"):
        raise ValueError("--slang-root is for the metal, vulkan and d3d12 targets")
    image = "image" in packages and is_blood(packages["image"])
    yield from blood_sections(toolchain(), image, target == "web")

    # Metal has precompiled libraries. Only custom Slang passes need the compiler.
    if target in ("vulkan", "d3d12") or (target == "metal" and slang_root is not None):
        sdk = slang_root or Path(os.getenv("SGL_SLANG_ROOT", root / ".local/slang"))
        yield from slang_sections(sdk, target)
    if target == "d3d12":
        yield "SPIRV-Cross", read(root / "licenses/native/SPIRV-Cross.txt")
        for path in dxc_files(dxc_notice):
            yield "DirectX Shader Compiler and validator — " + path.name, read(path)
