"""GTA V's own occluders: ``CMapData.boxOccluders`` and ``CMapData.occludeModels``.

Formats (CodeWalker's public source, ``YmapFile.cs``: ``BoxOccluder`` / ``OccludeModel`` and
``YmapBoxOccluder`` / ``YmapOccludeModel``; checked against the install's own schemas, FORMATS.md
"Frame rate: occluders and LOD budget"):

* ``BoxOccluder`` (16 B, inline array): int16 iCenterX, iCenterY, iCenterZ, iCosZ, iLength, iWidth,
  iHeight, iSinZ. Centre and size in quarter metres (x 0.25); (iCosZ, iSinZ) is the box's heading
  as a direction scaled by 16384 on this install (|v| = 16384 within rounding). The box is
  ``length`` along its local x, ``width`` along local y, ``height`` along z, centred on the centre.
* ``OccludeModel`` (64 B, inline array): vec3 bmin 0, vec3 bmax 16, u32 dataSize 32, data-block
  pointer verts 40, u16 numVertsInBytes 48, u16 numTris 50, u32 flags 52. The data block holds
  ``numVertsInBytes / 12`` float3 world-space vertices, then ``numTris & 0x7FFF`` x 3 uint8
  vertex indices (dataSize = numVertsInBytes + 3 x tris). Bit 15 of numTris is set on most
  models (meaning not documented; ignored).

Only reads the player's own files; nothing of it is committed.
"""

from __future__ import annotations

import math
import struct
from dataclasses import dataclass

import numpy as np

from .meta import ArrayRef, MetaError, split_pointer

BOX_SIZE = 16
MODEL_SIZE = 64
BOX_Q = 0.25            # quarter metres
BOX_DIR_SCALE = 16384.0  # |(iCosZ, iSinZ)| on this install
TRIS_MASK = 0x7FFF


@dataclass
class Box:
    centre: tuple[float, float, float]   # GTA world space (z up)
    size: tuple[float, float, float]     # length (local x), width (local y), height (z)
    yaw: float                           # radians, local x = (cos yaw, sin yaw, 0)

    def corners(self) -> np.ndarray:
        """(8, 3) world-space corners."""
        c, s = math.cos(self.yaw), math.sin(self.yaw)
        hx, hy, hz = (0.5 * v for v in self.size)
        out = []
        for sx in (-1, 1):
            for sy in (-1, 1):
                for sz in (-1, 1):
                    lx, ly = sx * hx, sy * hy
                    out.append((self.centre[0] + c * lx - s * ly, self.centre[1] + s * lx + c * ly, self.centre[2] + sz * hz))
        return np.array(out, dtype=np.float64)


@dataclass
class Model:
    bmin: tuple[float, float, float]
    bmax: tuple[float, float, float]
    verts: np.ndarray   # (V, 3) float32, GTA world space
    tris: np.ndarray    # (T, 3) uint8 indices into verts
    flags: int = 0


def decode_box(raw: tuple[int, ...]) -> Box:
    cx, cy, cz, cosz, ln, wd, ht, sinz = raw
    return Box(centre=(cx * BOX_Q, cy * BOX_Q, cz * BOX_Q), size=(ln * BOX_Q, wd * BOX_Q, ht * BOX_Q),
               yaw=math.atan2(sinz, cosz))


def boxes_from_bytes(data: bytes, endian: str = "<") -> list[Box]:
    n = len(data) // BOX_SIZE
    return [decode_box(struct.unpack_from(endian + "8h", data, k * BOX_SIZE)) for k in range(n)]


def model_from_parts(bmin, bmax, verts_in_bytes: int, num_tris: int, flags: int, blob: bytes) -> Model:
    nv = verts_in_bytes // 12
    nt = num_tris & TRIS_MASK
    need = verts_in_bytes + 3 * nt
    if len(blob) < need:
        raise MetaError(f"occlude model data {len(blob)} B < {need} B")
    v = np.frombuffer(blob, dtype="<f4", count=nv * 3).reshape(nv, 3).copy()
    t = np.frombuffer(blob, dtype=np.uint8, count=nt * 3, offset=verts_in_bytes).reshape(nt, 3).copy()
    if nt and int(t.max()) >= nv:
        raise MetaError("occlude model index out of range")
    return Model(bmin=tuple(bmin[:3]), bmax=tuple(bmax[:3]), verts=v, tris=t, flags=flags)


def parse_occluders(c) -> tuple[list[Box], list[Model]]:
    """Box and mesh occluders of an RSC7 meta YMAP (``gta5.meta.Meta``)."""
    v = c.root().values
    boxes: list[Box] = []
    models: list[Model] = []
    bo = v.get("boxOccluders")
    if isinstance(bo, ArrayRef) and bo.count:
        boxes = boxes_from_bytes(c.array_bytes(bo, BOX_SIZE), c.endian)
    om = v.get("occludeModels")
    if isinstance(om, ArrayRef) and om.count:
        raw = c.array_bytes(om, MODEL_SIZE)
        for k in range(om.count):
            o = k * MODEL_SIZE
            bmin = struct.unpack_from("<3f", raw, o)
            bmax = struct.unpack_from("<3f", raw, o + 16)
            (size,) = struct.unpack_from("<I", raw, o + 32)
            (ptr,) = struct.unpack_from("<I", raw, o + 40)
            nvb, ntr, flags = struct.unpack_from("<HHI", raw, o + 48)
            bid, off = split_pointer(ptr)
            blk = c.block(bid)
            if blk is None:
                raise MetaError(f"occlude model data block {bid} missing")
            models.append(model_from_parts(bmin, bmax, nvb, ntr, flags, bytes(blk.data[off : off + size])))
    return boxes, models
