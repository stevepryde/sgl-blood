# SPDX-License-Identifier: MIT OR Apache-2.0
"""Cache compiler outputs by sources, compilation options and tool version."""
from concurrent.futures import ThreadPoolExecutor
from functools import lru_cache
from hashlib import sha256
import os
from pathlib import Path
import sys
import re
import subprocess
from tempfile import TemporaryDirectory
import threading


SLANG_VERSION = "2026.24.2"
ROOT = Path(__file__).resolve().parents[1]
SHADERS = Path(os.getenv("SGL_SHADER_CACHE", ROOT / "out/shaders"))
CACHE = SHADERS / "cache"


def digest(*values):
    result = sha256()
    for value in values:
        result.update(str(value).encode("utf-8") + b"\0")
    return result.hexdigest()


@lru_cache(None)
def source_hash(file, includes=()):
    text = file.read_text(encoding="utf-8")
    dependencies = []
    for name in re.findall(r'^\s*#include\s+"([^"]+)"', text, re.M):
        for directory in (file.parent, *includes):
            child = directory / name
            if child.exists():
                dependencies.append(source_hash(child, includes))
                break
    return digest(file.name, text, *dependencies)


def run(args):
    proc = subprocess.run(args, stderr=subprocess.PIPE, encoding="utf-8", errors="replace")
    for line in proc.stderr.splitlines():
        # Serialized modules are private to this compiler version.
        if not line.startswith("note[E00088]"):
            print(line, file=sys.stderr)
    proc.check_returncode()


class Compiler:
    def __init__(self, slangc):
        self.slangc = slangc
        version = subprocess.check_output([slangc, "-version"], stderr=subprocess.STDOUT, text=True).strip()
        if version != SLANG_VERSION:
            raise ValueError(f"Slang {SLANG_VERSION} required for shader generation, found {version}")
        CACHE.mkdir(parents=True, exist_ok=True)
        self.locks = {}

    def compile(self, path, target, *arguments):
        # An IR module contains every entry for one structural configuration.
        # Select entries and lower to WGSL or MSL from the same cached module.
        args = iter(map(str, arguments))
        common, lowering, includes = [], [], []
        for flag in args:
            if flag in ("-entry", "-capability"):
                lowering.extend([flag, next(args)])
            elif flag == "-I":
                includes.append(Path(next(args)))
            else:
                common.append(flag)
        key = digest(SLANG_VERSION, source_hash(path, tuple(includes)), *common)
        output = CACHE / (digest(key, target, *lowering) + "." + target)
        if output.exists():
            return output.read_text(encoding="utf-8")
        flags = common + [arg for directory in includes for arg in ("-I", directory)]
        with TemporaryDirectory(dir=CACHE) as temp:
            module = path
            if "-entry" in lowering:
                # Whole-program effects that only need a single target can go
                # straight to code. R3D stages reuse the module across entries.
                module = CACHE / (key + ".slang-module")
                with self.locks.setdefault(key, threading.Lock()):
                    if not module.exists():
                        tmp = Path(temp) / module.name
                        run([self.slangc, path, *flags, "-o", tmp])
                        tmp.replace(module)
            tmp = Path(temp) / output.name
            if target == "reflection":
                run([self.slangc, module, *flags, "-target", "wgsl", *lowering,
                     "-reflection-json", tmp, "-o", Path(temp) / "entry.wgsl"])
            else:
                run([self.slangc, module, *flags, "-target", target, *lowering, "-o", tmp])
            tmp.replace(output)
        return output.read_text(encoding="utf-8")


class Metal:
    def __init__(self):
        self.tool = subprocess.check_output(["xcrun", "--sdk", "macosx", "-f", "metal"], text=True).strip()
        self.version = subprocess.check_output([self.tool, "--version"], text=True)
        self.flags = ["-std=metal3.1", "-mmacosx-version-min=15.0", "-fpreserve-invariance",
                      "-Wno-unused-variable"]
        self.jobs = {}
        self.pool = ThreadPoolExecutor(4)

    def submit(self, msl):
        key = digest(self.version, *self.flags, msl)
        if key not in self.jobs:
            self.jobs[key] = self.pool.submit(self.compile, key, msl)
        return self.jobs[key]

    def compile(self, key, msl):
        output = CACHE / (key + ".metallib")
        if not output.exists():
            with TemporaryDirectory(dir=CACHE) as temp:
                source = Path(temp) / (key + ".metal")
                source.write_text(msl, encoding="utf-8")
                tmp = Path(temp) / output.name
                run([self.tool, *self.flags, source, "-o", tmp])
                tmp.replace(output)
        return output.read_bytes()

    def close(self):
        self.pool.shutdown()
