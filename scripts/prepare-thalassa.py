#!/usr/bin/env python3
# SPDX-License-Identifier: MIT OR Apache-2.0
# Thalassa asset profile adapted from SGL's Velox example, Steve Pryde.
# See examples/velox/LICENSE-Thalassa.
"""Prepare the tour's tightly packed GLBs for a little-endian native build."""
import io
import json
from pathlib import Path
import struct
import sys

import numpy as np
from PIL import Image


MODELS = ("sanctum", "falls", "anemone", "chalice", "crozier", "drape", "fan",
          "feather", "honey", "ice", "kelp", "orchid", "pagoda", "palm", "rosette",
          "sedge", "wistaria")
VARIANTS = dict(basalt=1, stone=2, bed=3, bark=4, wax=5, paddle=6, honey=7, ice=8,
                polyps=9, opal=10, falls=11, vine=13, moss=14, pinna=15, fern=16, sprig=17)
SILK = dict(kelp=12, feather=15, orchid=18, wistaria=18)

# Match the Rust example's linear-light mip filter and 12-bit sRGB lookup.
x = np.arange(256, dtype=np.float32) / 255
LINEAR = np.where(x <= .04045, x / 12.92, ((x + .055) / 1.055) ** 2.4)
x = np.arange(4097, dtype=np.float32) / 4096
ENCODED = (255 * np.where(x <= .0031308, 12.92*x, 1.055*x**(1/2.4)-.055) + .5).astype('u1')


def write_texture(out, png, srgb):
    with Image.open(io.BytesIO(png)) as image:
        pixels = np.asarray(image.convert("RGBA"))
    n = pixels.shape[0]
    if pixels.shape[1] != n or n & (n-1):
        raise ValueError("Expected square power-of-two Thalassa maps")
    out.write(struct.pack("<II", n, srgb))
    pixels.tofile(out)
    while n > 1:
        a, b, c, d = (pixels[i::2, j::2] for i in range(2) for j in range(2))
        pixels = ((a.astype('u2') + b + c + d + 2) // 4).astype('u1')
        if srgb:
            sums = sum(LINEAR[p[:, :, :3]] for p in (a, b, c, d))
            pixels[:, :, :3] = ENCODED[(sums * 1024 + .5).astype('u2')]
        pixels.tofile(out)
        n //= 2


def prepare(path, model, first_image, textures, vertices, indices, meshes):
    data = path.read_bytes()
    magic, version, length, size, tag = struct.unpack_from("<4sIII4s", data)
    if (magic, version, length, tag) != (b"glTF", 2, len(data), b"JSON"):
        raise ValueError(f"Invalid GLB header in {path}")
    doc = json.loads(data[20:20+size])
    binary = memoryview(data)[28+size:]

    def view(index):
        v = doc["bufferViews"][index]
        start = v.get("byteOffset", 0)
        return binary[start:start+v["byteLength"]]

    def attribute(index, component, dtype, dim):
        accessor = doc["accessors"][index]
        if accessor["componentType"] != component or accessor.get("byteOffset", 0):
            raise ValueError(f"Unsupported accessor in {path}")
        return np.frombuffer(view(accessor["bufferView"]), dtype).reshape(accessor["count"], dim)

    def source(ref):
        return doc["textures"][ref["index"]]["source"]

    colors = {source(m["pbrMetallicRoughness"]["baseColorTexture"]) for m in doc["materials"]}
    for i, image in enumerate(doc["images"]):
        write_texture(textures, view(image["bufferView"]), i in colors)

    for prim in doc["meshes"][0]["primitives"]:
        attrs = prim["attributes"]
        pos = attribute(attrs["POSITION"], 5126, "<f4", 3)
        # sgl.velox.Vertex, interleaved with the original UNORM16 colors.
        vertex = np.empty((len(pos), 56), dtype="u1")
        vertex[:, :12] = pos.view("u1")
        vertex[:, 12:24] = attribute(attrs["NORMAL"], 5126, "<f4", 3).view("u1")
        vertex[:, 24:32] = attribute(attrs["TEXCOORD_0"], 5126, "<f4", 2).view("u1")
        vertex[:, 32:48] = attribute(attrs["TANGENT"], 5126, "<f4", 4).view("u1")
        vertex[:, 48:] = attribute(attrs["COLOR_0"], 5123, "<u2", 4).view("u1")
        vertex.tofile(vertices)
        idx = prim["indices"]
        component = doc["accessors"][idx]["componentType"]
        tri = attribute(idx, component, {5123: "<u2", 5125: "<u4"}[component], 1)
        if len(tri) % 3 or tri.max() >= len(pos):
            raise ValueError(f"Invalid triangle indices in {path}")
        tri.astype("<u4", copy=False).tofile(indices)
        mat = doc["materials"][prim["material"]]
        pbr = mat["pbrMetallicRoughness"]
        maps = (pbr["baseColorTexture"], mat["normalTexture"], pbr["metallicRoughnessTexture"])
        variant = SILK.get(path.stem, 0) if mat["name"] == "silk" else VARIANTS.get(mat["name"], 0)
        meshes.write(struct.pack("<7If", model, len(pos), len(tri),
                                 *(first_image + source(ref) for ref in maps),
                                 variant, mat.get("alphaCutoff", 0)))
    return len(doc["images"])


def main(src, dst):
    dst.mkdir(parents=True, exist_ok=True)
    with (dst / "textures.bin").open("wb") as textures, (dst / "vertices.bin").open("wb") as vertices, \
         (dst / "indices.bin").open("wb") as indices, (dst / "meshes.bin").open("wb") as meshes:
        image = 0
        for model, name in enumerate(MODELS):
            image += prepare(src / (name + ".glb"), model, image, textures, vertices, indices, meshes)


if __name__ == "__main__":
    main(Path(sys.argv[1]), Path(sys.argv[2]))
