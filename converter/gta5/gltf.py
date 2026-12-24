"""Minimal binary glTF 2.0 (.glb) writer (Khronos glTF 2.0 specification).

Only what the converter needs: meshes with several primitives, PBR
metallic-roughness materials, embedded PNG images, nodes. Everything goes in
one binary buffer; accessors carry min/max for POSITION as the spec requires.
"""

from __future__ import annotations

import io
import json
import struct
from dataclasses import dataclass, field

import numpy as np

FLOAT, UBYTE, USHORT, UINT = 5126, 5121, 5123, 5125
ARRAY_BUFFER, ELEMENT_ARRAY_BUFFER = 34962, 34963

_COMP = {np.dtype(np.float32): FLOAT, np.dtype(np.uint8): UBYTE, np.dtype(np.uint16): USHORT,
         np.dtype(np.uint32): UINT}
_TYPE = {1: "SCALAR", 2: "VEC2", 3: "VEC3", 4: "VEC4"}


@dataclass
class GltfBuilder:
    doc: dict = field(default_factory=lambda: {
        "asset": {"version": "2.0", "generator": "QuestCity converter"},
        "scenes": [{"nodes": []}],
        "scene": 0,
        "nodes": [],
        "meshes": [],
        "materials": [],
        "textures": [],
        "images": [],
        "samplers": [],
        "accessors": [],
        "bufferViews": [],
        "buffers": [],
    })
    bin: io.BytesIO = field(default_factory=io.BytesIO)
    _images: dict = field(default_factory=dict)

    def _align(self, n: int = 4) -> None:
        pad = (-self.bin.tell()) % n
        if pad:
            self.bin.write(b"\0" * pad)

    def buffer_view(self, data: bytes, target: int | None = None, stride: int | None = None) -> int:
        self._align(4)
        off = self.bin.tell()
        self.bin.write(data)
        bv: dict = {"buffer": 0, "byteOffset": off, "byteLength": len(data)}
        if target:
            bv["target"] = target
        if stride:
            bv["byteStride"] = stride
        self.doc["bufferViews"].append(bv)
        return len(self.doc["bufferViews"]) - 1

    def accessor(self, arr: np.ndarray, target: int | None = ARRAY_BUFFER, normalized: bool = False,
                 minmax: bool = False) -> int:
        arr = np.ascontiguousarray(arr)
        n = arr.shape[0]
        k = 1 if arr.ndim == 1 else arr.shape[1]
        bv = self.buffer_view(arr.tobytes(), target)
        acc: dict = {"bufferView": bv, "componentType": _COMP[arr.dtype], "count": int(n), "type": _TYPE[k]}
        if normalized:
            acc["normalized"] = True
        if minmax and n:
            a2 = arr.reshape(n, k)
            acc["min"] = [float(x) for x in a2.min(0)]
            acc["max"] = [float(x) for x in a2.max(0)]
        self.doc["accessors"].append(acc)
        return len(self.doc["accessors"]) - 1

    def image_png(self, key: str, png: bytes, name: str) -> int:
        """Adds (once per key) an embedded PNG image + texture; returns the texture index."""
        if key in self._images:
            return self._images[key]
        if not self.doc["samplers"]:
            # LINEAR_MIPMAP_LINEAR / LINEAR, REPEAT
            self.doc["samplers"].append({"magFilter": 9729, "minFilter": 9987, "wrapS": 10497, "wrapT": 10497})
        bv = self.buffer_view(png)
        self.doc["images"].append({"bufferView": bv, "mimeType": "image/png", "name": name})
        self.doc["textures"].append({"sampler": 0, "source": len(self.doc["images"]) - 1, "name": name})
        ti = len(self.doc["textures"]) - 1
        self._images[key] = ti
        return ti

    def material(self, m: dict) -> int:
        self.doc["materials"].append(m)
        return len(self.doc["materials"]) - 1

    def mesh(self, name: str, primitives: list[dict]) -> int:
        self.doc["meshes"].append({"name": name, "primitives": primitives})
        return len(self.doc["meshes"]) - 1

    def node(self, node: dict, root: bool = True) -> int:
        self.doc["nodes"].append(node)
        i = len(self.doc["nodes"]) - 1
        if root:
            self.doc["scenes"][0]["nodes"].append(i)
        return i

    def to_glb(self) -> bytes:
        self._align(4)
        binary = self.bin.getvalue()
        doc = dict(self.doc)
        doc["buffers"] = [{"byteLength": len(binary)}]
        for k in ("materials", "textures", "images", "samplers"):
            if not doc[k]:
                del doc[k]
        js = json.dumps(doc, separators=(",", ":")).encode("utf-8")
        js += b" " * ((-len(js)) % 4)
        total = 12 + 8 + len(js) + 8 + len(binary)
        out = io.BytesIO()
        out.write(struct.pack("<4sII", b"glTF", 2, total))
        out.write(struct.pack("<I4s", len(js), b"JSON"))
        out.write(js)
        out.write(struct.pack("<I4s", len(binary), b"BIN\0"))
        out.write(binary)
        return out.getvalue()


def read_glb(data: bytes) -> tuple[dict, bytes]:
    """Parses a .glb into (json document, binary chunk) - used by tests."""
    magic, ver, total = struct.unpack_from("<4sII", data, 0)
    if magic != b"glTF" or ver != 2 or total != len(data):
        raise ValueError("not a glTF 2.0 binary")
    jl, jt = struct.unpack_from("<I4s", data, 12)
    doc = json.loads(data[20 : 20 + jl])
    o = 20 + jl
    bl, bt = struct.unpack_from("<I4s", data, o)
    return doc, data[o + 8 : o + 8 + bl]


def accessor_array(doc: dict, binary: bytes, i: int) -> np.ndarray:
    a = doc["accessors"][i]
    bv = doc["bufferViews"][a["bufferView"]]
    dt = {FLOAT: np.float32, UBYTE: np.uint8, USHORT: np.uint16, UINT: np.uint32}[a["componentType"]]
    k = {"SCALAR": 1, "VEC2": 2, "VEC3": 3, "VEC4": 4, "MAT4": 16}[a["type"]]
    arr = np.frombuffer(binary, dtype=dt, count=a["count"] * k, offset=bv["byteOffset"] + a.get("byteOffset", 0))
    return arr.reshape(a["count"], k) if k > 1 else arr
