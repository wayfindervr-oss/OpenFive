"""Cable (power line) layer for the Quest world: the map's `cable` shader
surfaces, which the Quest pack leaves out of its merged meshes
(build_quest_pack.SKIP_SHADERS), written per 256 m tile for
scripts/world/quest_cables.gd.

    _tools\\py\\Scripts\\python.exe converter\\build_quest_cables.py [--out DIR]

Source: the placed entities of the island's active map (the same ymap
selection as build_quest_pack.gather: story-mode IPLs, no interiors, no
reflection- or shadow-only placements) whose archetype has `cable` surfaces
(the exported model's json lists its shaders), their drawable's `high` LOD from
gamedata/models/map/<name>.glb. Cable vertices (FORMATS.md, "Cables"): a
ribbon of zero width, NORMAL = the wire direction, UV.x = the signed half
width (m), UV.y = the distance along the wire.

The game shows a placement while the camera is within its lodDist (the
entity's own, else the archetype's); the runtime applies the same rule per
placement, so no cables past their lodDist (the round-3 critic: distant
cables the game does not draw).

Output (DIR, default gamedata/quest_cables): index.json (tile size, tiles,
counts, material values) and <tx>_<ty>.bin per tile, little-endian:
    "QCB1", u32 placements
    per placement: f32 x, y, z (Godot world position), f32 lodDist,
                   u32 vertices, u32 indices,
                   vertices x 8 f32 (position relative to x, y, z in world
                   axes; wire direction xyz; half width, along),
                   indices x u32
"""

from __future__ import annotations

import argparse
import json
import math
import struct
import sys
import time
from dataclasses import dataclass, field
from pathlib import Path

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parent))

from gta5.gltf import accessor_array, read_glb  # noqa: E402
from gta5.paths import REPO_ROOT  # noqa: E402

TILE = 256.0
MAGIC = b"QCB1"
# cable shader parameters by name hash (joaat of the public parameter names)
P_DIFFUSE = "0x6AE0586A"     # shader_cableDiffuse
P_AMBIENT = "0x974C6F03"     # shader_cableAmbient
P_FADE = "0x8FF24649"        # shader_fadeExponent
P_RADIUS = "0x84A43FBB"      # shader_radiusScale
YANKTON_PREFIXES = ("prologue", "des_protree_start")


@dataclass
class Placement:
    pos: np.ndarray            # Godot world position (3)
    lod_dist: float
    verts: np.ndarray          # (n, 8) float32
    idx: np.ndarray            # (m,) uint32


@dataclass
class Stats:
    placements: int = 0
    vertices: int = 0
    triangles: int = 0
    archetypes: int = 0
    missing_models: int = 0
    params: dict = field(default_factory=dict)


def _param(params: dict, key: str, default: float) -> float:
    v = params.get(key) or params.get(key.lower())
    return float(v[0]) if isinstance(v, list) and v else default


def cable_mesh(path: Path, st: Stats) -> np.ndarray | None:
    """(vertices (n, 8) in the model's frame, indices) of a model's cable
    surfaces at its `high` LOD, or None."""
    try:
        doc, binary = read_glb(path.read_bytes())
    except (OSError, ValueError):
        return None
    mats = doc.get("materials", [])
    vs: list[np.ndarray] = []
    ids: list[np.ndarray] = []
    base = 0
    for mesh in doc.get("meshes", []):
        if mesh.get("name", "").partition(":")[0] != "high":
            continue
        for prim in mesh["primitives"]:
            ex = mats[prim["material"]].get("extras", {}) if "material" in prim else {}
            if ex.get("shader") != "cable":
                continue
            at = prim["attributes"]
            if "NORMAL" not in at or "TEXCOORD_0" not in at:
                continue
            pos = accessor_array(doc, binary, at["POSITION"]).astype(np.float32)
            nrm = accessor_array(doc, binary, at["NORMAL"]).astype(np.float32)
            uv = accessor_array(doc, binary, at["TEXCOORD_0"]).astype(np.float32)
            idx = accessor_array(doc, binary, prim["indices"]).astype(np.uint32)
            if not len(pos) or not len(idx) or not (np.isfinite(pos).all() and np.isfinite(nrm).all() and np.isfinite(uv).all()):
                continue
            params = ex.get("params", {})
            rs = _param(params, P_RADIUS, 1.0)
            key = (round(_param(params, P_DIFFUSE, 0.0), 3), round(_param(params, P_AMBIENT, 0.0), 3),
                   round(_param(params, P_FADE, 1.0), 3), round(rs, 3))
            st.params[str(key)] = st.params.get(str(key), 0) + 1
            v = np.concatenate([pos, nrm, uv * np.array([rs, 1.0], np.float32)], axis=1)
            vs.append(v)
            ids.append(idx + base)
            base += len(pos)
    if not vs:
        return None
    return np.concatenate(vs), np.concatenate(ids)


def gather(ms, model_dir: Path, st: Stats, log=print) -> dict[tuple[int, int], list[Placement]]:
    import build_scene as bs

    act = [i for i in ms.active
           if not ((ms.ymaps[i]["flags"] & 1) and ms.ymaps[i]["name"] not in bs.STORY_IPLS)
           and not ms.ymaps[i]["name"].startswith(YANKTON_PREFIXES)]
    has: dict[int, bool] = {}
    meshes: dict[int, tuple | None] = {}

    def is_cable(h: int) -> bool:
        if h not in has:
            nm = bs.arch_name(h, ms.idx)
            p = model_dir / f"{nm}.json"
            ok = False
            if p.is_file():
                try:
                    ok = "cable" in json.loads(p.read_text()).get("shaders", [])
                except (OSError, ValueError):
                    ok = False
            has[h] = ok
        return has[h]

    tiles: dict[tuple[int, int], list[Placement]] = {}
    for yi in act:
        if ms.ymaps[yi]["n_entities"] == 0:
            continue
        ents = ms.entities(yi)
        for k in range(len(ents)):
            e = ents[k]
            if int(e["mlo"]) != 0:
                continue
            h = int(e["archetype"])
            if not is_cable(h):
                continue
            fl = int(e["flags"])
            if fl & bs.ONLY_REFLECTIONS or fl & bs.FLAG_ONLY_RENDER_IN_SHADOWS:
                continue
            if h not in meshes:
                nm = bs.arch_name(h, ms.idx)
                p = model_dir / f"{nm}.glb"
                meshes[h] = cable_mesh(p, st) if p.is_file() else None
                if meshes[h] is None:
                    st.missing_models += 1
                else:
                    st.archetypes += 1
            m = meshes[h]
            if m is None:
                continue
            verts, idx = m
            xf = bs.godot_transform(e)
            B = np.array([xf[0:3], xf[3:6], xf[6:9]], dtype=np.float64)
            o = np.array(xf[9:12], dtype=np.float64)
            local = verts[:, 0:3].astype(np.float64) @ B
            # wire directions through the basis (rotation and scale), renormalised;
            # half widths scale with the placement's horizontal scale
            d = verts[:, 3:6].astype(np.float64) @ B
            ln = np.linalg.norm(d, axis=1, keepdims=True)
            ln[ln < 1e-8] = 1.0
            d /= ln
            sxy = float(e["scale_xy"])
            out = np.empty_like(verts)
            out[:, 0:3] = local
            out[:, 3:6] = d
            out[:, 6] = verts[:, 6] * sxy
            out[:, 7] = verts[:, 7]
            # mirrored placements keep their winding: the ribbon is drawn two-sided
            ld = float(e["lod_dist"])
            if ld <= 0:
                a = ms.idx.archetypes.get(h)
                ld = float(a["lod_dist"]) if a else 100.0
            gx, gy = float(e["pos"][0]), float(e["pos"][1])
            key = (math.floor(gx / TILE), math.floor(gy / TILE))
            tiles.setdefault(key, []).append(Placement(pos=o.astype(np.float32), lod_dist=ld, verts=out.astype(np.float32),
                                                       idx=idx.astype(np.uint32)))
            st.placements += 1
            st.vertices += len(verts)
            st.triangles += len(idx) // 3
    log(f"cables: {st.placements} placements of {st.archetypes} archetypes in {len(tiles)} tiles, "
        f"{st.vertices} vertices, {st.triangles} triangles ({st.missing_models} without a model)")
    return tiles


def write_tile(path: Path, rows: list[Placement]) -> int:
    parts = [MAGIC, struct.pack("<I", len(rows))]
    for r in rows:
        parts.append(struct.pack("<4f2I", float(r.pos[0]), float(r.pos[1]), float(r.pos[2]), r.lod_dist, len(r.verts), len(r.idx)))
        parts.append(np.ascontiguousarray(r.verts, dtype="<f4").tobytes())
        parts.append(np.ascontiguousarray(r.idx, dtype="<u4").tobytes())
    data = b"".join(parts)
    path.write_bytes(data)
    return len(data)


def read_tile(path: Path) -> list[tuple[tuple[float, float, float], float, np.ndarray, np.ndarray]]:
    """Inverse of write_tile (tests, tools)."""
    data = path.read_bytes()
    if data[:4] != MAGIC:
        raise ValueError(f"{path}: not a cable tile")
    (n,) = struct.unpack_from("<I", data, 4)
    off = 8
    out = []
    for _ in range(n):
        x, y, z, ld, nv, ni = struct.unpack_from("<4f2I", data, off)
        off += 24
        v = np.frombuffer(data, "<f4", nv * 8, off).reshape(nv, 8)
        off += nv * 32
        i = np.frombuffer(data, "<u4", ni, off)
        off += ni * 4
        out.append(((x, y, z), ld, v, i))
    return out


def write_all(tiles: dict[tuple[int, int], list[Placement]], out: Path, st: Stats) -> dict:
    out.mkdir(parents=True, exist_ok=True)
    for f in out.glob("*.bin"):
        f.unlink()
    total = 0
    for (tx, ty), rows in tiles.items():
        total += write_tile(out / f"{tx}_{ty}.bin", rows)
    max_ld = max((r.lod_dist for rows in tiles.values() for r in rows), default=0.0)
    idx = {"version": 1, "tile": TILE, "space": "gta tiles, godot positions",
           "tiles": sorted(f"{tx}_{ty}" for tx, ty in tiles), "placements": st.placements,
           "vertices": st.vertices, "triangles": st.triangles, "max_lod_dist": max_ld, "bytes": total,
           "params": st.params}
    (out / "index.json").write_text(json.dumps(idx, indent=1))
    return idx


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--out", type=Path, default=REPO_ROOT / "gamedata" / "quest_cables")
    ap.add_argument("--models", type=Path, default=REPO_ROOT / "gamedata" / "models" / "map")
    a = ap.parse_args()
    import build_scene as bs

    t0 = time.time()
    ms = bs.MapState()
    st = Stats()
    tiles = gather(ms, a.models, st)
    idx = write_all(tiles, a.out, st)
    print(f"wrote {len(idx['tiles'])} tiles, {idx['bytes'] / 1e6:.1f} MB, max lodDist {idx['max_lod_dist']:.0f} m "
          f"to {a.out} in {time.time() - t0:.0f}s; material values {idx['params']}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
