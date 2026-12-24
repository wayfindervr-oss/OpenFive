"""The map's doors (doors round 10-27), from the player's install, as a layer of the headset pack:
gamedata/quest/layers/doors (build_quest_layers' layout, packed with the other layers by quest_bake).

    _tools\\py\\Scripts\\python.exe converter\\doors.py [--region island] [--limit N]

What the game has (FORMATS.md "Doors round 10-27"):
* door archetypes: CBaseArchetypeDef flags bit 26 (0x4000000). INFERRED meaning from the data: all 88 doortuning models
  found in the index carry it, 826 of the 1,713 archetypes named *door* / *gate* and only 897 of 159,020 archetypes
  overall (the rest: garages, shutters, barrier arms, sliding gates, vault bars). The game makes door objects of
  them; only dynamic archetypes (bit 17, as the props layer) become doors here (a few map buildings carry bit 26).
* common data: update.rpf common/data/levels/gta5/doortuning.meta (CDoorTuningFile): named tunings (auto-open
  volume and rate, flags, latch, rotation limit and direction, mass multiplier...) and a model -> tuning map; the
  door types' defaults are the tunings DefaultStandard / DefaultSlidingHorizontal / DefaultSlidingVertical /
  DefaultGarage / DefaultBarrierArm.
* the door's own bound (embedded in the .ydr at +0xC8, or the fragment's physics LOD) and its drawable.

The door's type (hinged, sliding, garage, barrier arm) is not in the data read here: from its tuning's name, else from
its name and its bound's shape (INFERRED, `door_type`). A hinged door turns about its model's vertical axis through
its origin (every hinged door's bound starts at x = 0: the hinge edge).

Placements: build_quest_pack.gather's (the pack's own selection, interiors included) HD door placements; per
placement whether the merged map can hide it (an orphan with its own fade pivot: gta_knock.gdshaderinc) and whether
it is an interior entity. Doors in entity sets or clock / weather ymap groups are left out (switched units).

Output (out, default gamedata/quest/layers/doors):
    index.json        {"version", "tile", "archetypes": [name ...], "stats"}
    a/<name>.json     per archetype: prop_doc (bounds, mass: prop_physics) + "door" {type, tuning, panel}, "hash",
                      "meshes" {group: record}, "tex", "layers"
    meshes.bin        QLM1 records "<name>|<group>" (prop_physics.split_by_group)
    tex/<name>.png    diffuse layers, TEX px
    t/<tx>_<tz>.bin   "QDR1", u32 count, per placement f32 x ROW: archetype index, basis x, y, z (columns), origin
                      (Godot), flags (1 hideable, 2 interior)

Everything written is derived from the player's files (gitignored).
"""

from __future__ import annotations

import argparse
import json
import math
import re
import struct
import sys
import time
from dataclasses import dataclass
from pathlib import Path

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parent))

from gta5.paths import REPO_ROOT  # noqa: E402

OUT = REPO_ROOT / "gamedata" / "quest" / "layers" / "doors"
TUNING_LOC = ("update/update.rpf", "common/data/levels/gta5/doortuning.meta")
DOOR_FLAG = 1 << 26        ## INFERRED: archetype flag "door" (see the module doc)
DYNAMIC_FLAG = 1 << 17     ## INFERRED "dynamic" (prop_physics)
TILE = 128.0
TEX = 512
ROW = 14
TILE_MAGIC = b"QDR1"
F_HIDEABLE, F_INTERIOR = 1, 2
STANDARD, SLIDE_H, SLIDE_V, GARAGE, BARRIER, RAIL = "standard", "slide_h", "slide_v", "garage", "barrier", "rail"
TYPE_DEFAULT = {STANDARD: "DefaultStandard", SLIDE_H: "DefaultSlidingHorizontal", SLIDE_V: "DefaultSlidingVertical",
                GARAGE: "DefaultGarage", BARRIER: "DefaultBarrierArm", RAIL: "DefaultBarrierArm"}
## INFERRED name rules (the type is the game's code's, from the model): rail crossing barriers (lowered by the
## trains: left static here), barrier arms, garage / roller doors, sliding doors and lift doors
RAIL_RE = re.compile(r"railway_barrier|rail_?cross")
BARRIER_RE = re.compile(r"barrier|boomgate|_arm_barrier")
GARAGE_RE = re.compile(r"gar(age)?_?d(oo)?r|garage|_gar$|_gar\d|shutter|roller|_gd_|_g_door|gardoor|garaged")
SLIDE_RE = re.compile(r"slid|doorsl|_sl_|liftdoor|doorlift|lift_door|elev")
## the big security gates of the airport, the docks, the prison and the army base slide in the game (seen in play);
## their models carry no sliding tuning (INFERRED by name)
SLIDING_GATE_RE = re.compile(r"gate_(airport|docks|prison|military)")
GARAGE_MIN_W = 2.4         ## INFERRED: a centred door at least this wide (m) is a garage door, else a sliding door


# ---------------------------------------------------------------------------
# doortuning.meta


_NUM = re.compile(r"[-+]?(\d+\.?\d*|\.\d+)([eE][-+]?\d+)?")


def lenient_float(s: str) -> float:
    """The longest leading number (strtod's reading: the data has "-3.5.000000" in a tuning, read as -3.5)."""
    m = _NUM.match(s.strip())
    return float(m.group(0)) if m else 0.0


def _attr(body: str, tag: str, default: float = 0.0) -> float:
    m = re.search(rf'<{tag}\s+value="([-0-9.eE]+)"', body)
    return lenient_float(m.group(1)) if m else default


def _bool(body: str, tag: str, default: bool = False) -> bool:
    m = re.search(rf'<{tag}\s+value="(true|false)"', body)
    return (m.group(1) == "true") if m else default


def _vec(body: str, tag: str) -> list[float]:
    m = re.search(rf'<{tag}\s+x="([-0-9.eE]+)"\s+y="([-0-9.eE]+)"\s+z="([-0-9.eE]+)"', body)
    return [lenient_float(m.group(i)) for i in (1, 2, 3)] if m else [0.0, 0.0, 0.0]


def parse_tuning_body(body: str) -> dict:
    """One CDoorTuning (GTA axes, the door's local frame)."""
    fl = re.search(r"<Flags>([^<]*)</Flags>", body)
    box = re.search(r"<TriggerBoxMinMax>(.*?)</TriggerBoxMinMax>", body, re.S)
    bmin = bmax = [0.0, 0.0, 0.0]
    if box:
        bmin = _vec(box.group(1), "min")
        bmax = _vec(box.group(1), "max")
    rd = re.search(r"<StdDoorRotDir>([^<]*)</StdDoorRotDir>", body)
    return {
        "volume_offset": _vec(body, "AutoOpenVolumeOffset"),
        "flags": fl.group(1).split() if fl else [],
        "radius_mod": _attr(body, "AutoOpenRadiusModifier", 1.0),
        "rate": _attr(body, "AutoOpenRate", 0.5),
        "cos_threshold": _attr(body, "AutoOpenCosineAngleBetweenThreshold", -1.0),
        "close_taper": _bool(body, "AutoOpenCloseRateTaper"),
        "use_box": _bool(body, "UseAutoOpenTriggerBox"),
        "custom_box": _bool(body, "CustomTriggerBox"),
        "box": [bmin, bmax],
        "breakable_by_vehicle": _bool(body, "BreakableByVehicle"),
        "breaking_impulse": _attr(body, "BreakingImpulse"),
        "latch": _bool(body, "ShouldLatchShut"),
        "mass_mult": _attr(body, "MassMultiplier", 1.0),
        "weapon_impulse": _attr(body, "WeaponImpulseMultiplier", 1.0),
        "rot_limit": _attr(body, "RotationLimitAngle"),
        "torque_vel_limit": _attr(body, "TorqueAngularVelocityLimit", 5.0),
        "rot_dir": rd.group(1).strip() if rd else "StdDoorOpenBothDir",
    }


def parse_door_tuning(text: str) -> tuple[dict[str, dict], dict[str, str]]:
    """doortuning.meta -> (tuning name -> tuning, model name (lower) -> tuning name)."""
    named: dict[str, dict] = {}
    arr = re.search(r"<NamedTuningArray>(.*?)</NamedTuningArray>", text, re.S)
    for m in re.finditer(r"<Item>\s*<Name>([^<]+)</Name>\s*<Tuning>(.*?)</Tuning>\s*</Item>", arr.group(1) if arr else "", re.S):
        named[m.group(1).strip()] = parse_tuning_body(m.group(2))
    models: dict[str, str] = {}
    for m in re.finditer(r"<ModelName>([^<]+)</ModelName>\s*<TuningName>([^<]+)</TuningName>", text):
        models[m.group(1).strip().lower()] = m.group(2).strip()
    return named, models


# ---------------------------------------------------------------------------
# geometry (Godot axes: x, y up, z = -GTA y)


def gta_to_godot(v) -> list[float]:
    return [float(v[0]), float(v[2]), -float(v[1])]


def box_to_godot(bmin, bmax) -> list[list[float]]:
    a, b = gta_to_godot(bmin), gta_to_godot(bmax)
    return [[min(a[i], b[i]) for i in range(3)], [max(a[i], b[i]) for i in range(3)]]


def shape_aabb(sd: dict) -> tuple[np.ndarray, np.ndarray]:
    """A prop_doc shape's box in the doc's frame (Godot axes)."""
    x = np.array(sd["xf"], np.float64)
    basis = np.stack([x[0:3], x[3:6], x[6:9]], 1)
    o = x[9:12]
    kind = sd.get("kind", "")
    if kind == "hull" and sd.get("points"):
        p = np.array(sd["points"], np.float64).reshape(-1, 3)
        p = p @ basis.T + o
        return p.min(0), p.max(0)
    if kind in ("box", "hull"):
        h = np.array(sd.get("size", [0.2, 0.2, 0.2]), np.float64) * 0.5
    elif kind in ("capsule", "cylinder"):
        r = float(sd.get("radius", 0.1))
        hh = float(sd.get("half", 0.1)) + (r if kind == "capsule" else 0.0)
        ax = np.abs(np.array(sd.get("axis", [0, 1, 0]), np.float64))
        h = ax * hh + r
        return o - h, o + h
    else:
        r = float(sd.get("radius", 0.1))
        return o - r, o + r
    corners = np.array([[sx, sy, sz] for sx in (-1, 1) for sy in (-1, 1) for sz in (-1, 1)], np.float64) * h
    p = corners @ basis.T + o
    return p.min(0), p.max(0)


def doc_aabb(doc: dict) -> tuple[np.ndarray, np.ndarray] | None:
    mn = mx = None
    for ch in doc.get("children", []):
        sd = ch.get("shape")
        if not sd:
            continue
        a, b = shape_aabb(sd)
        mn = a if mn is None else np.minimum(mn, a)
        mx = b if mx is None else np.maximum(mx, b)
    return None if mn is None else (mn, mx)


def door_type(name: str, tuning_name: str, mn, mx) -> str:
    """The door's motion (INFERRED rules, module doc): the tuning's name when it names a type, else the model's name,
    else the bound: a door whose bound starts at its origin (along its long horizontal axis) is hinged there, a
    centred one a garage (wide) or sliding door."""
    t = tuning_name.lower()
    n = name.lower()
    if RAIL_RE.search(n):
        return RAIL
    if "slidingvertical" in t:
        return SLIDE_V
    if "sliding" in t:
        return SLIDE_H
    if "garage" in t:
        return GARAGE
    if "barrierarm" in t:
        return BARRIER
    if BARRIER_RE.search(n):
        return BARRIER
    p = panel(STANDARD, mn, mx)
    w = max(p["length"], 1e-3)
    centred = abs(p["lo"] + p["hi"]) * 0.5 < 0.25 * w
    outside = p["lo"] > 0.15 * w or p["hi"] < -0.15 * w   # the origin beyond the panel: no hinge there
    if GARAGE_RE.search(n) and centred:
        return GARAGE
    if SLIDE_RE.search(n) or SLIDING_GATE_RE.search(n) or outside:
        return SLIDE_H
    if centred and w >= GARAGE_MIN_W:
        return GARAGE
    if centred:
        return SLIDE_H
    return STANDARD


def panel(kind: str, mn, mx) -> dict:
    """The panel in the door's frame (Godot): its long horizontal axis ("x" or "z"), the extent along it [lo, hi],
    the far edge (signed: the edge away from the origin, the hinge of a hinged door), its height [y0, y1], the
    thickness axis' extent."""
    mn = [float(v) for v in mn]
    mx = [float(v) for v in mx]
    ax = 0 if (mx[0] - mn[0]) >= (mx[2] - mn[2]) else 2
    other = 2 - ax
    lo, hi = mn[ax], mx[ax]
    far = hi if abs(hi) >= abs(lo) else lo
    return {"axis": "xz"[ax // 2], "lo": round(lo, 4), "hi": round(hi, 4), "far": round(far, 4),
            "length": round(hi - lo, 4), "y": [round(mn[1], 4), round(mx[1], 4)],
            "thick": [round(mn[other], 4), round(mx[other], 4)], "kind": kind}


def tuning_godot(t: dict) -> dict:
    """A tuning's vectors in Godot axes."""
    out = dict(t)
    out["volume_offset"] = gta_to_godot(t["volume_offset"])
    out["box"] = box_to_godot(t["box"][0], t["box"][1])
    return out


def door_doc(name: str, doc: dict, named: dict[str, dict], models: dict[str, str]) -> dict | None:
    """The "door" part of an archetype's doc (None: no bound to make a door of)."""
    bb = doc_aabb(doc)
    if bb is None:
        return None
    tname = models.get(name.lower(), "")
    kind = door_type(name, tname, bb[0], bb[1])
    if not tname or tname not in named:
        tname = TYPE_DEFAULT[kind]
    tun = named.get(tname) or named.get(TYPE_DEFAULT[kind]) or parse_tuning_body("")
    return {"type": kind, "tuning_name": tname, "tuning": tuning_godot(tun), "panel": panel(kind, bb[0], bb[1]),
            "tuned": name.lower() in models}


# ---------------------------------------------------------------------------
# placements


def write_tile(path: Path, rows: np.ndarray) -> None:
    rows = np.asarray(rows, "<f4").reshape(-1, ROW)
    path.write_bytes(TILE_MAGIC + struct.pack("<I", len(rows)) + rows.tobytes())


def read_tile(path: Path) -> np.ndarray:
    b = path.read_bytes()
    if b[:4] != TILE_MAGIC:
        raise ValueError(f"{path}: not a door tile")
    n = struct.unpack_from("<I", b, 4)[0]
    return np.frombuffer(b, "<f4", n * ROW, 8).reshape(n, ROW)


def tile_of(x: float, z: float) -> tuple[int, int]:
    return int(math.floor(x / TILE)), int(math.floor(z / TILE))


def placement_flags(n, fade_code: float) -> int:
    f = 0
    if n.parent == -1 and abs(fade_code) >= 2.0:
        f |= F_HIDEABLE
    if n.yi < 0:
        f |= F_INTERIOR
    return f


def is_door_archetype(a: dict) -> bool:
    fl = int(a.get("flags", 0))
    return bool(fl & DOOR_FLAG) and bool(fl & DYNAMIC_FLAG) and a.get("kind", "base") in ("base", "time", None)


@dataclass
class Stats:
    placements: int = 0
    archetypes: int = 0
    skipped_static: int = 0
    skipped_set: int = 0
    skipped_rail: int = 0
    no_bound: int = 0
    failed: int = 0
    hideable: int = 0
    interior: int = 0
    tiles: int = 0
    mesh_bytes: int = 0


def export_doors(ac, region: str = "island", out: Path = OUT, limit: int | None = None, log=print) -> dict:
    import shutil

    import build_quest_pack as bqp
    import build_scene as bs
    import prop_physics as pp
    from build_quest_layers import mesh_record, write_array, write_meshes
    from export_gltf import Resolver
    from gta5.hashes import joaat
    t0 = time.time()
    st = Stats()
    named, models = parse_door_tuning(ac.read(TUNING_LOC).decode("utf-8", "replace"))
    ms = bs.MapState()
    cfg = bqp.Config(rect=bqp.REGIONS[region])
    cfg.interiors = bqp.ISLAND_INTERIORS
    nodes = bqp.gather(ms, cfg, log=lambda *a, **k: None)
    idx = ms.idx
    cand: dict[int, list] = {}
    for n in nodes:
        a = idx.archetypes.get(n.arch)
        if a is None or not (int(a.get("flags", 0)) & DOOR_FLAG) or n.level != 0 or n.drop:
            continue
        if not cfg.in_area(0, float(n.pos[0]), float(n.pos[1])):
            continue
        if not is_door_archetype(a):
            st.skipped_static += 1
            continue
        if n.eset and not n.eset.startswith("@"):
            st.skipped_set += 1
            continue
        cand.setdefault(n.arch, []).append(n)
    log(f"doors: {sum(len(v) for v in cand.values())} placements of {len(cand)} archetypes ({time.time() - t0:.0f} s)")
    tunables = {}
    for loc in (("update/update.rpf", "common/data/tunableobjects.meta"), ("common.rpf", "data/tunableobjects.meta")):
        try:
            tunables = pp.parse_tunable_masses(ac.read(loc).decode("utf-8", "replace"))
            break
        except FileNotFoundError:
            continue
    res = Resolver(idx)
    for sub in ("a", "tex", "t"):
        if (out / sub).is_dir():
            shutil.rmtree(out / sub)
        (out / sub).mkdir(parents=True, exist_ok=True)
    names: list[str] = []
    records: list[bytes] = []
    tiles: dict[tuple[int, int], list] = {}
    types: dict[str, int] = {}
    for h, ns in sorted(cand.items(), key=lambda kv: -len(kv[1])):
        if limit is not None and len(names) >= limit:
            break
        name = idx.name(h)
        a = idx.archetypes[h]
        try:
            d, ainfo, notes = res.drawable(name)
            lookup = res.texture_lookup(d, ainfo, notes)
            fp = None
            if a["asset_type"] == 1:
                loc = idx.locate("yft", a.get("asset_name") or h) or idx.locate("yft", h)
                r = pp.frag_doc(name, ac.read(loc), a, None) if loc else None
                doc, fp = (r if r else (None, None))
            else:
                loc = idx.locate("ydr", a.get("asset_name") or h) or idx.locate("ydr", h)
                doc = pp.drawable_doc(name, ac.read(loc), a, [], tunables) if loc else None
            if doc is None:
                st.no_bound += len(ns)
                continue
            dd = door_doc(name, doc, named, models)
            if dd is None:
                st.no_bound += len(ns)
                continue
            if dd["type"] == RAIL:
                st.skipped_rail += len(ns)
                continue
            groups, layers, opaque = pp.split_by_group(d, fp, lookup, TEX)
        except Exception as e:  # noqa: BLE001
            log(f"doors: {name} failed: {e}")
            st.failed += len(ns)
            continue
        ai = len(names)
        names.append(name)
        meshes = {}
        for g, (p, nn, u, c, i, ly) in sorted(groups.items()):
            rec = f"{name}|{g}"
            cu = np.zeros((len(p), 4), np.uint8)
            cu[:, 0] = ly
            records.append(mesh_record(rec, p, nn, u, i, c, None, cu))
            meshes[str(g)] = rec
        if layers:
            write_array(out / "tex" / f"{name}.png", layers, TEX, opaque)
        doc["door"] = dd
        doc["hash"] = joaat(name)
        doc["meshes"] = meshes
        doc["tex"] = f"tex/{name}.png" if layers else ""
        doc["layers"] = len(layers)
        (out / "a" / f"{name}.json").write_text(json.dumps(doc, separators=(",", ":")))
        types[dd["type"]] = types.get(dd["type"], 0) + len(ns)
        for n in ns:
            f = placement_flags(n, bqp.fade_far(n))
            st.hideable += f & F_HIDEABLE
            st.interior += (f & F_INTERIOR) >> 1
            xf = n.xf
            tiles.setdefault(tile_of(xf[9], xf[11]), []).append([float(ai)] + [float(v) for v in xf] + [float(f)])
        st.placements += len(ns)
    for (tx, tz), rows in tiles.items():
        write_tile(out / "t" / f"{tx}_{tz}.bin", np.array(rows, np.float32))
    st.tiles = len(tiles)
    st.archetypes = len(names)
    st.mesh_bytes = write_meshes(out / "meshes.bin", records)
    index = {"version": 1, "tile": TILE, "archetypes": names, "region": region, "types": types, "stats": st.__dict__,
             "source": "build_quest_pack.gather door placements (interiors included); doortuning.meta; yft / ydr bounds"}
    (out / "index.json").write_text(json.dumps(index, indent=1))
    log(f"doors: {st.placements} placements of {st.archetypes} archetypes in {st.tiles} tiles ({types}); "
        f"{st.hideable} hideable, {st.interior} interior; left out: {st.skipped_static} static, {st.skipped_set} in "
        f"switched sets, {st.skipped_rail} rail barriers, {st.no_bound} without a bound, {st.failed} failed; "
        f"meshes {st.mesh_bytes / 1e6:.1f} MB ({time.time() - t0:.0f} s)")
    return index


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--region", default="island")
    ap.add_argument("--out", default=str(OUT))
    ap.add_argument("--limit", type=int, default=None, help="at most N archetypes (previews)")
    a = ap.parse_args(argv)
    from gta5.assets import ArchiveCache
    export_doors(ArchiveCache(), a.region, Path(a.out), a.limit)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
