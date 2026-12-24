"""The game's radar / pause map: the vector map in ``x64e.rpf/levels/gta5/minimap.rpf``
(``minimap_<i>_<j>.ydd``, 65 tiles) and the raster pages in the scaleform archives
(``minimap_<row>_<col>.ytd`` 2x3 x 512 px, ``minimap_sea_<row>_<col>.ytd`` 2x3 x 1024 px,
``minimap_lod_128.ytd``).

Vector map: drawables of the ``minimap`` shader with ``position`` (world metres; z is
a draw layer, -12 sea depth bands, 0 land, 6 / 8 / 12 detail and roads) and
``colour0`` (the final map colours). Drawn bottom-up by z with vertex colours this
reproduces the radar image; the raster pages are the same map pre-rendered for the
zoomed-out pause map (0.1133 px per metre, world (0, 0) at sheet pixel (470.4,
956.4) measured by matching the land mask, see ``raster_transform``).

Output ``gamedata/ui/map/minimap_vector.bin`` (little endian)::

    'QMAP' u32 version=1, u32 tiles
    per tile: f32 xmin, ymin, xmax, ymax, u32 groups
      per group: f32 z, u32 vertices, f32[2 n] xy, u8[4 n] rgba   (triangle list)
"""

from __future__ import annotations

import json
import struct
from pathlib import Path

import numpy as np

MINIMAP_RPF = "x64e.rpf/levels/gta5/minimap.rpf"


def vector_tiles(ac) -> list[dict]:
    from .drawable import parse_ydd
    a = ac.get(MINIMAP_RPF)
    tiles = []
    for e in sorted(a.files(), key=lambda e: e.name):
        if not e.name.lower().endswith(".ydd"):
            continue
        dd = parse_ydd(ac.read((MINIMAP_RPF, e.name)))
        groups: dict[float, list[tuple[np.ndarray, np.ndarray]]] = {}
        for d in dd.drawables:
            for g in d.geometries("high"):
                p = g.positions
                c = g.attribute("colour0")
                idx = g.indices.astype(np.int64)
                if c is None:
                    c = np.ones((len(p), 4), np.float32)
                z = round(float(np.median(p[:, 2])), 2)
                xy = p[idx, :2].astype(np.float32)
                rgba = np.clip(np.round(c[idx] * 255.0), 0, 255).astype(np.uint8)
                groups.setdefault(z, []).append((xy, rgba))
        allxy = np.concatenate([xy for v in groups.values() for xy, _ in v]) if groups else np.zeros((0, 2))
        tiles.append({
            "name": e.name.rsplit(".", 1)[0],
            "bbox": [float(v) for v in (*allxy.min(0), *allxy.max(0))] if len(allxy) else [0, 0, 0, 0],
            "groups": [(z, np.concatenate([a for a, _ in v]), np.concatenate([b for _, b in v]))
                       for z, v in sorted(groups.items())],
        })
    return tiles


def write_vector_map(tiles: list[dict], path: Path) -> int:
    path.parent.mkdir(parents=True, exist_ok=True)
    n = 0
    with open(path, "wb") as f:
        f.write(b"QMAP" + struct.pack("<II", 1, len(tiles)))
        for t in tiles:
            f.write(struct.pack("<4fI", *t["bbox"], len(t["groups"])))
            for z, xy, rgba in t["groups"]:
                f.write(struct.pack("<fI", z, len(xy)))
                f.write(np.ascontiguousarray(xy, np.float32).tobytes())
                f.write(np.ascontiguousarray(rgba, np.uint8).tobytes())
                n += len(xy) // 3
    return n


def read_vector_map(path: Path) -> list[dict]:
    b = path.read_bytes()
    assert b[:4] == b"QMAP"
    _ver, nt = struct.unpack_from("<II", b, 4)
    p = 12
    tiles = []
    for _ in range(nt):
        x0, y0, x1, y1, ng = struct.unpack_from("<4fI", b, p)
        p += 20
        groups = []
        for _ in range(ng):
            z, nv = struct.unpack_from("<fI", b, p)
            p += 8
            xy = np.frombuffer(b, np.float32, nv * 2, p).reshape(-1, 2)
            p += nv * 8
            rgba = np.frombuffer(b, np.uint8, nv * 4, p).reshape(-1, 4)
            p += nv * 4
            groups.append((z, xy, rgba))
        tiles.append({"bbox": [x0, y0, x1, y1], "groups": groups})
    return tiles


# Raster pages (minimap_<row>_<col>, 512 px each, 2 columns x 3 rows) relative to world metres,
# measured by fitting the sheet's land mask to the vector land layer (IoU 0.74 on a coarse mask).
RASTER_PX_PER_M = 0.11327
RASTER_ORIGIN_PX = (470.4, 956.4)


def raster_transform() -> dict:
    return {"px_per_m": RASTER_PX_PER_M, "origin_px": list(RASTER_ORIGIN_PX), "tile_px": 512,
            "cols": 2, "rows": 3, "names": "minimap_{row}_{col}"}


def export_map(out_root: Path, ac, log=print) -> dict:
    tiles = vector_tiles(ac)
    n = write_vector_map(tiles, out_root / "map" / "minimap_vector.bin")
    info = {"tiles": len(tiles), "triangles": n, "raster": raster_transform(),
            "layers": sorted({z for t in tiles for z, _, _ in t["groups"]})}
    (out_root / "map" / "map.json").write_text(json.dumps(info, indent=1))
    log(f"map: {len(tiles)} vector tiles, {n} triangles, layers {info['layers'][:8]}")
    return info
