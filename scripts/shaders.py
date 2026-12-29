#!/usr/bin/env python3
# SPDX-License-Identifier: MIT OR Apache-2.0
"""Build or reuse the shader archive matching this checkout's shader inputs."""
import argparse
import gzip
from hashlib import sha256
import json
import os
from pathlib import Path
import re
import shutil
import sys
import zlib
from tempfile import TemporaryDirectory
from zipfile import BadZipFile, ZipFile, ZipInfo, ZIP_DEFLATED

if not __package__:
    sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from scripts import effect_shaders, r3d_shaders, velox_shaders
from scripts.shader_compiler import Compiler, Metal, ROOT, SHADERS
from scripts.slang_source import native_parts

ARCHIVE_ERRORS = (BadZipFile, zlib.error, EOFError, KeyError, ValueError, IndexError, TypeError)


def archive_name(target, examples):
    # Git dependencies can be exported without .git, and many revisions share
    # exactly the same shaders. Include the lowering code and its toolchain pin.
    files = [path for path in ROOT.glob("pkg/*/shaders/slang/**/*")
             if path.suffix in (".slang", ".slangh")]
    files.extend(ROOT / "scripts" / (name + ".py") for name in (
        "shaders", "shader_compiler", "slang_source", "slang_checks", "effect_shaders",
        "r3d_passes", "r3d_shaders", "velox_shaders"))
    if target == "web":
        files.extend(ROOT / "scripts" / file for file in ("r3d_web.py", "r3d_game.py", "r3d_web_shader.py"))
    if target == "metal":
        files.append(ROOT / "scripts/r3d_raster.py")
    if examples:
        files.append(ROOT / "examples/velox/thalassa.slang")
        if target != "web":
            files.extend(ROOT.glob("examples/gpu_scenarios/**/*.slang"))
            files.extend(ROOT / "scripts" / file for file in (
                "r3d_game.py", "r3d_web_shader.py", "r3d_ocean.slang"))
    key = sha256()
    for path in sorted(files, key=lambda p: p.relative_to(ROOT).as_posix()):
        key.update(path.relative_to(ROOT).as_posix().encode() + b"\0")
        key.update(path.read_bytes().replace(b"\r\n", b"\n") + b"\0")
    suffix = "-examples" if examples else ""
    return f"sgl-shaders-{target}{suffix}-{key.hexdigest()}.zip"


class Pack:
    def __init__(self, target, examples):
        self.target = target
        self.examples = examples
        sdk = Path(os.getenv("SGL_SLANG_ROOT", ROOT / ".local/slang"))
        self.slangc = (sdk / "bin" / ("slangc.exe" if os.name == "nt" else "slangc")).resolve()
        self.parts = {}
        self.assets = {}
        self.libraries = {}
        self.compiler = None
        self.metal_tool = None

    def add(self, key, source):
        if key in self.assets:
            raise ValueError(f"duplicate shader asset {key}")
        pieces = [source] if isinstance(source, str) else source
        self.assets[key] = [self.parts.setdefault(text, len(self.parts)) for text in pieces if text]

    def compile(self, path, target, *args):
        return self.compiler.compile(path, target, *args)

    def metal(self, key, source, *, descriptor=True):
        # Keep driver metadata outside the compiled library. Split-stage
        # raster pipelines supply their own descriptor and constant values.
        header = re.match(r"//sgl:msl\n((?://sgl:[^\n]*\n)*)", source)
        if not header or key in self.libraries:
            raise ValueError(f"invalid Metal library {key}")
        self.libraries[key] = (self.metal_tool.submit(source[header.end():]), header[1])
        if descriptor:
            self.add(key, f"//sgl:library {key}\n")

    def build(self, path):
        if not self.slangc.is_file():
            raise ValueError(f"no matching cached {path.name}. Supply SGL_SHADER_PACK "
                             "or install Slang under SGL_SLANG_ROOT")
        self.compiler = Compiler(self.slangc)
        if self.target == "metal":
            self.metal_tool = Metal()
        try:
            r3d_shaders.build(self)
            effect_shaders.build(self)
            velox_shaders.build(self)
            if self.examples and self.target != "web":
                native_scenarios(self)
        finally:
            if self.metal_tool:
                self.metal_tool.close()

        with ZipFile(path, "w") as archive:
            def write(name, data):
                # Keep build paths and wall-clock times out of the archive.
                info = ZipInfo(name)
                info.create_system = 3
                archive.writestr(info, data, compress_type=ZIP_DEFLATED)

            libraries = {}
            members = {}
            for key, (job, metadata) in self.libraries.items():
                if job not in members:
                    members[job] = f"{len(members)}.metallib"
                    write(members[job], job.result())
                libraries[key] = (members[job], metadata)
            write("index.json", json.dumps(dict(name=path.name, assets=self.assets,
                                           parts=list(self.parts), libraries=libraries)))
        print(f"Packed {len(self.assets)} assets and {len(members)} Metal libraries", file=sys.stderr)


def native_scenarios(pack):
    from scripts.r3d_game import compile_shader

    root = ROOT / "examples/gpu_scenarios"
    # Resource kinds follow the authored slot order, as for compile-r3d-shader.py.
    for name, kind, inputs in (
        ("color_shader", "material", []),
        ("gauge", "material", ["ocean"]),
        ("capture/capture_square", "hdr", []),
        ("custom/custom_cut", "material", ["buffer"]),
        ("custom/custom_disc", "sky", []),
        ("custom/custom_effect", "hdr", []),
        ("custom/custom_height", "material", ["buffer"]),
        ("custom/custom_mix", "material", []),
        ("custom/custom_ramp", "material", ["texture2d", "buffer", "buffer"]),
        ("custom/custom_sample", "hdr", ["texture2d-array", "texture3d", "buffer"]),
        ("custom/custom_shift", "material", ["buffer"]),
        ("custom/custom_sun", "material", []),
        ("custom/custom_vary", "material", ["buffer"]),
        ("gi/gi_blue", "emission", []),
        ("planar/planar_wave", "material", ["buffer"]),
        ("rays/rays_field", "emission", []),
        ("rays/rays_shift", "material", []),
        ("scatter/scatter_wind", "material", ["buffer"]),
        ("submerged/submerged_gauge", "material", ["buffer"]),
        ("submerged/submerged_lagoon", "material", ["buffer", "ocean", "texture2d"]),
        ("temporal/temporal_cut", "material", []),
        ("temporal/temporal_depart", "material", []),
        ("water/water_displace", "material", ["ocean"]),
        ("water/water_mode", "material", ["buffer"]),
        ("water/water_probe", "material", ["buffer", "buffer"]),
        ("water/water_sea", "material", ["ocean", "buffer"]),
        ("water/water_shore", "material", ["texture2d"]),
        ("water/water_spectrum", "material", ["ocean"]),
        ("water/water_surface", "material", ["buffer"]),
    ):
        path = root / (name + ".slang")
        asset = compile_shader(kind, path.read_text(encoding="utf-8"), inputs, slangc=pack.slangc)
        pack.add("scenario_" + path.stem, asset.slang)

    parts = native_parts(root / "edges/edges_trace.slang")
    next(parts)  # TracePaths supplies the device-specific header.
    pack.add("scenario_edges_trace", parts)


def web_files(index, output):
    # Keep renderer downloads independent. An SSR preset references shared
    # chunks instead of duplicating the whole body or parsing it into Wasm.
    for group in ("r3d", "fidelity", "post_fx", "r2d", "velox"):
        parts = {}
        assets = {}
        for key, indices in index["assets"].items():
            if key.startswith(group + "_") or (group == "post_fx" and key.startswith("wgsl_post_fx_")):
                assets[key] = [parts.setdefault(i, len(parts)) for i in indices]
        content = json.dumps([[index["parts"][i] for i in parts], assets], separators=(",", ":"))
        (output / f"{group}.shaders.gz").write_bytes(gzip.compress(content.encode(), mtime=0))


def native_files(index, archive, output, msvc):
    # Generate only a small C index locally. Treat all archive payloads as
    # data, including metadata, and derive byte ranges from the actual data.
    data = bytearray()
    def append(blob):
        offset = len(data)
        data.extend(blob)
        return offset, len(blob)

    fragments = [append(text.encode("utf-8")) for text in index["parts"]]
    ranges = []
    shared = {}
    libraries = {}
    table = []
    for key in sorted(index["assets"].keys() | index["libraries"].keys()):
        if not re.fullmatch("[a-zA-Z0-9_]+", key):
            raise ValueError(f"invalid asset key {key!r}")
        indices = tuple(index["assets"].get(key, ()))
        if indices not in shared:
            shared[indices] = len(ranges)
            ranges.extend(fragments[i] for i in indices)
        offset = size = metadata = 0
        if key in index["libraries"]:
            member, info = index["libraries"][key]
            if member not in libraries:
                data.extend(bytes(-len(data) % 16))
                libraries[member] = append(archive.read(member))
            offset, size = libraries[member]
            metadata, _ = append(info.encode("utf-8") + b"\0")
        table.append(f'    {{"{key}", {shared[indices]}, {len(indices)}, {offset}, {size}, {metadata}}},')
    with (output / "shader_index.h").open("w", encoding="ascii") as header:
        print("static const Range ranges[] = {", file=header)
        for offset, size in ranges:
            print(f"    {{{offset}, {size}}},", file=header)
        print("};\nstatic const Asset assets[] = {", file=header)
        print(*table, sep="\n", file=header)
        print("};", file=header)
    if msvc:
        # MSVC's C compiler has neither #embed nor .incbin.
        with (output / "shader_bytes.inc").open("w", encoding="ascii") as stream:
            for start in range(0, len(data), 64):
                print(",".join(map(str, data[start:start + 64])) + ",", file=stream)
    else:
        (output / "shaders.bin").write_bytes(data)


def use_pack(path, name, args):
    with ZipFile(path) as archive:
        index = json.loads(archive.read("index.json"))
        if index["name"] != name:
            raise ValueError(f"shader archive does not match this checkout, expected {name}")
        if args.output:
            args.output.mkdir(parents=True, exist_ok=True)
            if args.target == "web":
                web_files(index, args.output)
            else:
                native_files(index, archive, args.output, args.msvc)
        elif args.target == "metal":
            # Without linker output there is no other read to catch a missing
            # library or bad ZIP checksum before promoting the archive.
            for member in {file for file, _ in index["libraries"].values()}:
                archive.read(member)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("target", choices=["web", "metal", "spirv"])
    parser.add_argument("--examples", action="store_true", default=os.getenv("SGL_SHADER_EXAMPLES") == "1",
                        help="include the engine demos' own shaders")
    parser.add_argument("--output", type=Path, help="also prepare the native linker or browser files")
    parser.add_argument("--msvc", action="store_true", help="use the MSVC C embed fallback")
    parser.add_argument("--name", action="store_true", help="print the expected archive name and exit")
    parser.add_argument("--archive", type=Path, default=os.getenv("SGL_SHADER_PACK"),
                        help="import a local prebuilt archive")
    args = parser.parse_args()
    name = archive_name(args.target, args.examples)
    if args.name:
        print(name)
        return
    SHADERS.mkdir(parents=True, exist_ok=True)
    cached = SHADERS / name
    if cached.exists() and not args.archive:
        try:
            use_pack(cached, name, args)
            print(cached)
            return
        except ARCHIVE_ERRORS as error:
            print(f"Ignoring damaged {cached}: {error}", file=sys.stderr)
    with TemporaryDirectory(dir=SHADERS) as tmp:
        path = Path(tmp) / name
        if args.archive:
            shutil.copyfile(args.archive, path)
        else:
            Pack(args.target, args.examples).build(path)
        use_pack(path, name, args)
        path.replace(cached)
    print(cached)


if __name__ == "__main__":
    try:
        main()
    except (*ARCHIVE_ERRORS, OSError) as error:
        raise SystemExit(f"shaders: {error}") from error
