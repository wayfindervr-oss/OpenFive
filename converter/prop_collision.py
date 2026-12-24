"""Prop collision (user report 2026-11-15: "I'm still going through a lot of objects, including some poles and other
misc objects"), from the player's install, as a layer of the headset pack: gamedata/quest/layers/propcol.

    _tools\\py\\Scripts\\python.exe converter\\prop_collision.py [--region island] [--out DIR] [--jobs 6] [--survey]

What had no collision (FORMATS.md "Prop collision (11-15)"):
* map props: their bounds live in their own drawable (a fragment's physics LOD, a drawable's embedded bound), in the
  prop's frame; the static collision stage only takes the world-space map YBNs, so on foot no prop blocked, and in a car
  only the props layer's (prop_physics.py: road-side breakable / loose fragments and dynamic drawables) did;
* the map YBNs' sphere / capsule / cylinder polygons (posts, railings, bollards built into the map's own collision):
  the static stage converts triangles and boxes only.

Output (out, default gamedata/quest/layers/propcol):
    index.json      {"version", "tile", "archetypes": [{"name", "shapes": [shape ...]}], "stats"}
                    shape: {"kind": box|sphere|capsule|cylinder|mesh, "xf" (12: basis columns, origin; Godot axes,
                    the archetype's frame), "size" | "radius" + "half" | "o" + "n" (mesh: triangles in tris.bin),
                    "m": 1 peds collide, 2 vehicles collide}
    tris.bin        f32 x 9 a triangle (Godot axes, archetype frame), the meshes' triangles
    t/<tx>_<tz>.bin "QPC1", u32 placements, u32 primitives; placements f32 x 14: archetype index, flags (1: the props
                    layer breaks it for cars: peds only here), basis x, y, z (columns), origin (Godot); primitives
                    f32 x 9: kind (1 sphere, 2 capsule, 4 cylinder), mask (1 peds, 2 vehicles), a xyz, b xyz, radius
                    (Godot, world); TILE m tiles of the Godot x / z

Everything written is derived from the player's files (gitignored).
"""

from __future__ import annotations

import argparse
import json
import math
import struct
import sys
import time
from collections import Counter
from concurrent.futures import ProcessPoolExecutor
from pathlib import Path

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parent))

from gta5.paths import REPO_ROOT  # noqa: E402

OUT = REPO_ROOT / "gamedata" / "quest" / "layers" / "propcol"
PROPS = REPO_ROOT / "gamedata" / "quest" / "layers" / "props"
TILE = 64.0
MAGIC = b"QPC1"
PROW = 14
QROW = 9
PED = 0x200
VEH = 0x40 | 0x80 | 0x100   ## include flags VEHICLE_NOT_BVH / VEHICLE_BVH / VEHICLE_BOX (CodeWalker's public flag names)
FOLIAGE = 0x80000           ## type flag: bushes the player walks through
DOOR_FLAG = 1 << 26         ## the doors layer's (converter/doors.py)
MESH_MAX = 4000             ## triangles of one archetype's mesh shapes (larger: logged, kept)
P_FOOT_ONLY = 1
C = np.array([[1.0, 0.0, 0.0], [0.0, 0.0, 1.0], [0.0, -1.0, 0.0]])   # GTA -> Godot axes


# ---------------------------------------------------------------------------
# bounds


def child_flags(rr, p: int) -> list[tuple[int, int]]:
    """A composite's per-child (type flags, include flags); [] when it has none (0x90 null)."""
    fl = rr.u64(p + 0x90)
    n = rr.u16(p + 0xA0)
    if not fl or not rr.valid(fl, 8 * max(n, 1)):
        return []
    return [tuple(rr.unpack("<II", fl + 8 * i)) for i in range(n)]


def mask_of(type_flags: int, include: int | None) -> int:
    """1 peds collide, 2 vehicles collide (no flags: both); foliage: neither (walked / driven through)."""
    if include is None:
        return 3
    if type_flags & FOLIAGE:
        return 0
    return (1 if include & PED else 0) | (2 if include & VEH else 0)


def polygon_primitives(rr, p: int, xf: np.ndarray | None = None) -> list[tuple[int, np.ndarray, np.ndarray, float]]:
    """A geometry / BVH bound's sphere (1), capsule (2) and cylinder (4) polygons: (kind, a, b, radius), GTA axes, in
    the composite's frame when ``xf`` is given. Layout (16 bytes, read from the data: capsules' ends 0.6-3 m apart,
    radii 0.05-0.45 m on h4_h4_yacht_0): u16 at 2 the first vertex, f32 at 4 the radius, u16 at 8 the second vertex
    (a sphere: the first only)."""
    t = rr.u8(p + 0x10)
    if t not in (4, 8):
        return []
    q = np.array(rr.vec3(p + 0x90), np.float64)
    c = np.array(rr.vec3(p + 0xA0), np.float64)
    nv, npoly = rr.unpack("<II", p + 0xD0)
    vp, pp = rr.u64(p + 0xB0), rr.u64(p + 0x88)
    if not vp or not pp or nv == 0 or npoly == 0 or nv > 200000 or npoly > 400000:
        return []
    raw = rr.array(pp, "<u1", npoly * 16).reshape(npoly, 16)
    kind = raw[:, 0] & 7
    sel = np.nonzero(np.isin(kind, (1, 2, 4)))[0]
    if len(sel) == 0:
        return []
    v = rr.array(vp, "<i2", nv * 3).reshape(-1, 3).astype(np.float64) * q + c
    if xf is not None:
        v = v @ xf[:3, :3].T + xf[:3, 3]
    out = []
    for i in sel:
        b = raw[i].tobytes()
        i1 = struct.unpack_from("<H", b, 2)[0] & 0x7FFF
        r = struct.unpack_from("<f", b, 4)[0]
        i2 = struct.unpack_from("<H", b, 8)[0] & 0x7FFF
        k = int(kind[i])
        if i1 >= nv or not (0.005 < r < 20.0) or not math.isfinite(r):
            continue
        if k == 1:
            i2 = i1
        elif i2 >= nv:
            continue
        out.append((k, v[i1], v[i2], float(r)))
    return out


def _g(v: np.ndarray) -> np.ndarray:
    return np.asarray(v, np.float64) @ C.T


def _xf12(basis: np.ndarray, origin: np.ndarray) -> list[float]:
    return [round(float(x), 5) for x in (*basis[:, 0], *basis[:, 1], *basis[:, 2], *origin)]


def segment_shape(kind: int, a: np.ndarray, b: np.ndarray, r: float) -> dict:
    """A sphere / capsule / cylinder polygon (Godot axes) as a shape doc: the axis along local Y."""
    a, b = np.asarray(a, np.float64), np.asarray(b, np.float64)
    mid = (a + b) * 0.5
    ax = b - a
    ln = float(np.linalg.norm(ax))
    if kind == 1 or ln < 1e-4:
        return {"kind": "sphere", "xf": _xf12(np.eye(3), mid), "radius": round(r, 4)}
    y = ax / ln
    side = np.cross(y, [0.0, 1.0, 0.0] if abs(y[1]) < 0.9 else [1.0, 0.0, 0.0])
    side /= np.linalg.norm(side)
    z = np.cross(side, y)
    d = {"kind": "capsule" if kind == 2 else "cylinder", "xf": _xf12(np.stack([side, y, z], 1), mid),
         "radius": round(r, 4), "half": round(ln * 0.5, 4)}
    return d


## materials.dat rows of plants (the player walks through them): a bound part without composite flags whose materials
## are all of these does not collide (prop_grass_dry_02, prop_plant_fern_01b, prop_agave_01: one BUSHES sphere; the
## composite bushes carry the FOLIAGE type flag on that sphere and TREE_BARK stems that collide)
FOLIAGE_MATERIALS = frozenset({"BUSHES", "BUSHES_NOINST", "LEAVES", "TWIGS", "GRASS", "GRASS_LONG", "GRASS_SHORT"})


def part_materials(rr, p: int) -> set[int]:
    """A bound part's materials.dat rows: a primitive's byte at 0x4C, a geometry's material list (0xF0, 0x120)."""
    t = rr.u8(p + 0x10)
    if t not in (4, 8):
        return {rr.u8(p + 0x4C)}
    nm = rr.u8(p + 0x120)
    mp = rr.u64(p + 0xF0)
    if not mp or nm == 0 or not rr.valid(mp, 8 * nm):
        return set()
    return {rr.u32(mp + 8 * i) & 0xFF for i in range(nm)}


def is_foliage(mats: set[int], names: list[str]) -> bool:
    return bool(mats) and bool(names) and all(m < len(names) and names[m] in FOLIAGE_MATERIALS for m in mats)


def lone_sphere(rr, p: int, asset_type: int) -> bool:
    """INFERRED: a drawable (not a fragment) whose whole bound is one sphere without composite flags is a plant's touch
    volume (prop_cat_tail_01's DEFAULT sphere beside the grasses' BUSHES spheres); no collision. The build's stats list
    every archetype this drops ("lone_sphere")."""
    return asset_type != 1 and rr.u8(p + 0x10) == 0


def bound_shapes(rr, p: int, mat_names: list[str] | None = None) -> tuple[list[dict], list[np.ndarray], Counter]:
    """A prop's bound (composite or single) -> shape docs (Godot axes, the prop's frame) + mesh triangle arrays
    (n, 3, 3) for the docs with kind "mesh" (their "o" set by the caller) + counts."""
    from gta5.fragphys import composite_children, geometry_triangles, read_shape, shape_doc
    st: Counter = Counter()
    shapes: list[dict] = []
    tris: list[np.ndarray] = []
    names = mat_names or []
    flags = child_flags(rr, p) if rr.u8(p + 0x10) == 10 else []
    kids = composite_children(rr, p)
    # (composite_children skips null children: their flags are matched by walking the pointer table again)
    if rr.u8(p + 0x10) == 10:
        ch = rr.u64(p + 0x70)
        ptrs = [rr.u64(ch + 8 * i) if ch else 0 for i in range(rr.u16(p + 0xA0))]
    else:
        ptrs = [p]
    fl_by_ptr = {}
    for i, cp in enumerate(ptrs):
        if cp and i < len(flags):
            fl_by_ptr.setdefault(cp, flags[i])
    for cp, t, m in kids:
        tf, inc = fl_by_ptr.get(cp, (0, None))
        mk = mask_of(tf, inc)
        if mk == 0:
            st["children_no_collision"] += 1
            continue
        if inc is None and is_foliage(part_materials(rr, cp), names):
            st["children_foliage_material"] += 1
            continue
        if t in (4, 8):
            tr = geometry_triangles(rr, cp, m)
            if len(tr):
                shapes.append({"kind": "mesh", "xf": _xf12(np.eye(3), np.zeros(3)), "n": int(len(tr)), "m": mk})
                tris.append(_g(tr.reshape(-1, 3)).reshape(-1, 3, 3).astype(np.float32))
                st["mesh"] += 1
                st["mesh_tris"] += int(len(tr))
            for k, a, b, r in polygon_primitives(rr, cp, m):
                d = segment_shape(k, _g(a), _g(b), r)
                d["m"] = mk
                shapes.append(d)
                st["poly_" + d["kind"]] += 1
            continue
        s = read_shape(rr, cp, m)
        if s is None:
            st[f"type_{t}_skipped"] += 1
            continue
        d = shape_doc(s, np.eye(4))
        if d["kind"] in ("capsule", "cylinder"):
            # (as PedRagdoll._shape_xf: the axis is the doc's "axis"; a basis with Y along it, written out here)
            ax = np.array(d.pop("axis"), np.float64)
            o = np.array(d["xf"][9:12], np.float64)
            side = np.cross(ax, [0.0, 1.0, 0.0] if abs(ax[1]) < 0.9 else [1.0, 0.0, 0.0])
            side /= np.linalg.norm(side)
            d["xf"] = _xf12(np.stack([side, ax, np.cross(side, ax)], 1), o)
        d.pop("material", None)
        d["m"] = mk
        shapes.append(d)
        st[d["kind"]] += 1
    return shapes, tris, st


def arch_bound_ptr(rr, asset_type: int) -> int:
    from gta5.fragphys import frag_bound
    from gta5.rsc7 import ROOT
    if asset_type == 1:
        return frag_bound(rr)
    bp = rr.u64(ROOT + 0xC8)
    return bp if rr.valid(bp, 0x70) else 0


_AC = None
_MATS: list[str] | None = None


def material_names(ac) -> list[str]:
    """materials.dat row names (the version line skipped), as prop_physics.parse_materials_density's rows."""
    t = ac.read(("update/update.rpf", "common/data/materials/materials.dat")).decode("latin-1")
    out: list[str] = []
    first = True
    for ln in t.splitlines():
        s = ln.strip()
        if not s or s.startswith("#"):
            continue
        if first:
            first = False
            continue
        out.append(s.split()[0])
    return out


def _arch_job(job) -> tuple:
    """Worker: (hash, name, asset type, location) -> (hash, shapes, tris, counts, error)."""
    global _AC, _MATS
    h, name, at, loc = job
    from gta5.assets import ArchiveCache
    from gta5.rsc7 import ResourceReader
    if _AC is None:
        _AC = ArchiveCache()
    try:
        if _MATS is None:
            _MATS = material_names(_AC)
        rr = ResourceReader.of(_AC.read(tuple(loc)))
        bp = arch_bound_ptr(rr, at)
        if not bp:
            return h, [], [], Counter({"no_bound": 1}), ""
        if lone_sphere(rr, bp, at):
            return h, [], [], Counter({"lone_sphere": 1, "lone_sphere:" + name: 1}), ""
        shapes, tris, st = bound_shapes(rr, bp, _MATS)
        return h, shapes, tris, st, ""
    except Exception as e:  # noqa: BLE001
        return h, [], [], Counter(), f"{type(e).__name__}: {e}"


def _ybn_job(loc) -> tuple:
    """Worker: a static map YBN's primitive polygons -> [(kind, mask, a, b, r)] (Godot, world)."""
    global _AC
    from gta5.assets import ArchiveCache
    from gta5.fragphys import composite_children
    from gta5.rsc7 import ResourceReader
    if _AC is None:
        _AC = ArchiveCache()
    try:
        rr = ResourceReader.of(_AC.read(tuple(loc)))
    except Exception as e:  # noqa: BLE001
        return loc, [], f"{type(e).__name__}: {e}"
    from gta5.rsc7 import ROOT
    p = ROOT
    out = []
    flags = child_flags(rr, p) if rr.u8(p + 0x10) == 10 else []
    if rr.u8(p + 0x10) == 10:
        ch = rr.u64(p + 0x70)
        ptrs = [rr.u64(ch + 8 * i) if ch else 0 for i in range(rr.u16(p + 0xA0))]
    else:
        ptrs = [p]
    fl_by_ptr = {cp: flags[i] for i, cp in enumerate(ptrs) if cp and i < len(flags)}
    for cp, t, m in composite_children(rr, p):
        if t not in (4, 8):
            continue
        tf, inc = fl_by_ptr.get(cp, (0, None))
        mk = mask_of(tf, inc)
        if mk == 0:
            continue
        for k, a, b, r in polygon_primitives(rr, cp, m):
            out.append((k, mk, _g(a), _g(b), r))
    return loc, out, ""


# ---------------------------------------------------------------------------
# tiles


def tile_of(x: float, z: float) -> tuple[int, int]:
    return int(math.floor(x / TILE)), int(math.floor(z / TILE))


def write_tile(path: Path, placements: np.ndarray, prims: np.ndarray) -> None:
    pl = np.asarray(placements, "<f4").reshape(-1, PROW)
    pr = np.asarray(prims, "<f4").reshape(-1, QROW)
    path.write_bytes(MAGIC + struct.pack("<II", len(pl), len(pr)) + pl.tobytes() + pr.tobytes())


def read_tile(path: Path) -> tuple[np.ndarray, np.ndarray]:
    b = path.read_bytes()
    if b[:4] != MAGIC:
        raise ValueError(f"{path}: not a prop collision tile")
    n, k = struct.unpack_from("<II", b, 4)
    pl = np.frombuffer(b, "<f4", n * PROW, 12).reshape(n, PROW)
    pr = np.frombuffer(b, "<f4", k * QROW, 12 + n * PROW * 4).reshape(k, QROW)
    return pl, pr


def props_layer_keys(root: Path) -> set[tuple]:
    """The props layer's placements as (archetype name, origin rounded to 5 cm): those it breaks for cars."""
    from prop_physics import read_tile as read_props_tile
    out: set[tuple] = set()
    ip = root / "index.json"
    if not ip.is_file():
        return out
    names = json.loads(ip.read_text()).get("archetypes", [])
    for f in (root / "t").glob("*.bin"):
        for r in read_props_tile(f):
            out.add((names[int(r[0])].lower(), *(int(round(float(v) * 20)) for v in r[10:13])))
    return out


def place_key(name: str, xf) -> tuple:
    return (name.lower(), *(int(round(float(v) * 20)) for v in xf[9:12]))


# ---------------------------------------------------------------------------
# build


def build(region: str = "island", out: Path = OUT, props_root: Path = PROPS, jobs: int = 6, survey: bool = False,
          log=print) -> dict:
    import build_quest_pack as bqp
    import build_scene as bs
    import hidden_collision as hc
    t0 = time.time()
    ms = bs.MapState()
    cfg = bqp.Config(rect=bqp.REGIONS[region])
    nodes = bqp.gather(ms, cfg, log=lambda *a, **k: None)
    idx = ms.idx
    reasons: Counter = Counter()
    cand: dict[int, list] = {}
    for n in nodes:
        a = idx.archetypes.get(n.arch)
        if a is None or not cfg.in_area(0, float(n.pos[0]), float(n.pos[1])):
            continue
        if n.level != 0 or n.drop or n.story_cut or n.eset:
            continue
        if int(a["flags"]) & DOOR_FLAG:
            reasons["door (doors layer)"] += 1
            continue
        if a["asset_type"] != 1 and not a.get("physics_dictionary"):
            reasons["no prop bound (map collision)"] += 1
            continue
        cand.setdefault(n.arch, []).append(n)
    log(f"propcol: {sum(len(v) for v in cand.values())} placements of {len(cand)} archetypes with a prop bound "
        f"({time.time() - t0:.0f} s)")
    jobs_l = []
    for h, ns in cand.items():
        a = idx.archetypes[h]
        ext = "yft" if a["asset_type"] == 1 else "ydr"
        loc = idx.locate(ext, a.get("asset_name") or h) or idx.locate(ext, h)
        if loc is None:
            reasons["no drawable file"] += len(ns)
            continue
        jobs_l.append((h, idx.name(h), int(a["asset_type"]), list(loc)))
    shapes_of: dict[int, tuple] = {}
    st_all: Counter = Counter()
    lone: Counter = Counter()
    errors = 0
    with ProcessPoolExecutor(max_workers=jobs) as ex:
        for h, shapes, tris, st, err in ex.map(_arch_job, jobs_l, chunksize=16):
            if err:
                errors += 1
                reasons["bound read failed"] += len(cand[h])
                continue
            for k in [k for k in st if k.startswith("lone_sphere:")]:
                lone[k.split(":", 1)[1]] += len(cand[h])
                del st[k]
            st_all.update(st)
            if shapes:
                shapes_of[h] = (shapes, tris)
            elif st.get("lone_sphere"):
                reasons["one sphere, a plant (no collision, INFERRED)"] += len(cand[h])
            elif st.get("no_bound"):
                reasons["no bound in the drawable"] += len(cand[h])
            else:
                reasons["bound without collision (foliage flags / materials)"] += len(cand[h])
    log(f"propcol: bounds of {len(jobs_l)} archetypes read, {len(shapes_of)} collide, {errors} failed "
        f"({time.time() - t0:.0f} s)")
    layer = props_layer_keys(props_root)
    tiles: dict[tuple[int, int], list] = {}
    names: list[str] = []
    arch_docs: list[dict] = []
    ai_of: dict[int, int] = {}
    tri_parts: list[np.ndarray] = []
    tri_n = 0
    by_arch: Counter = Counter()
    scaled = 0
    for h, ns in cand.items():
        if h not in shapes_of:
            continue
        name = idx.name(h)
        shapes, tris = shapes_of[h]
        if h not in ai_of:
            ai_of[h] = len(names)
            names.append(name)
            k = 0
            docs = []
            for d in shapes:
                d = dict(d)
                if d["kind"] == "mesh":
                    d["o"] = tri_n
                    tri_parts.append(tris[k])
                    tri_n += int(d["n"])
                    k += 1
                docs.append(d)
            if sum(int(d.get("n", 0)) for d in docs) > MESH_MAX:
                log(f"propcol: {name} has {sum(int(d.get('n', 0)) for d in docs)} mesh triangles")
            arch_docs.append({"name": name, "shapes": docs})
        ai = ai_of[h]
        for n in ns:
            xf = n.xf
            sx = math.dist(xf[0:3], (0, 0, 0))
            sy = math.dist(xf[3:6], (0, 0, 0))
            if abs(sx - 1.0) > 0.01 or abs(sy - 1.0) > 0.01:
                scaled += 1
            foot = place_key(name, xf) in layer
            reasons["props layer: cars break it, peds now blocked" if foot else "blocks now (had no collision)"] += 1
            by_arch[name] += 1
            tiles.setdefault(tile_of(xf[9], xf[11]), [[], []])[0].append([float(ai), float(P_FOOT_ONLY if foot else 0)]
                                                                           + [float(v) for v in xf])
    # the map's own primitive polygons
    boxes = bqp.ybn_boxes(jobs, log)
    boxes = hc.filter_boxes(boxes, hc.hidden_for_pack(boxes, region), True)
    rect = bqp.REGIONS[region]
    locs = [b[0] for b in boxes]
    prims_n: Counter = Counter()
    with ProcessPoolExecutor(max_workers=jobs) as ex:
        for _loc, prims, err in ex.map(_ybn_job, locs, chunksize=16):
            if err:
                prims_n["ybn read failed"] += 1
                continue
            for k, mk, a, b, r in prims:
                m = (a + b) * 0.5
                # (the region's rectangle is in GTA x / y: Godot x / -z)
                if rect is not None and not (rect[0] <= m[0] <= rect[2] and rect[1] <= -m[2] <= rect[3]):
                    continue
                prims_n[{1: "sphere", 2: "capsule", 4: "cylinder"}[k]] += 1
                tiles.setdefault(tile_of(m[0], m[2]), [[], []])[1].append([float(k), float(mk), *a, *b, r])
    log(f"propcol: map primitives {dict(prims_n)} ({time.time() - t0:.0f} s)")
    stats = {"reasons": dict(reasons), "shapes": dict(st_all), "map_primitives": dict(prims_n),
             "archetypes": len(names), "tiles": len(tiles), "scaled_placements": scaled,
             "mesh_triangles": tri_n, "top_archetypes": by_arch.most_common(60),
             "lone_sphere_archetypes": lone.most_common(80)}
    if survey:
        return stats
    import shutil
    if (out / "t").is_dir():
        shutil.rmtree(out / "t")
    (out / "t").mkdir(parents=True, exist_ok=True)
    for (tx, tz), (pl, pr) in tiles.items():
        write_tile(out / "t" / f"{tx}_{tz}.bin", np.array(pl, np.float32), np.array(pr, np.float32))
    tb = np.concatenate(tri_parts).astype("<f4") if tri_parts else np.zeros((0, 3, 3), "<f4")
    (out / "tris.bin").write_bytes(tb.tobytes())
    index = {"version": 1, "tile": TILE, "archetypes": arch_docs, "region": region, "stats": stats,
             "source": "build_quest_pack.gather placements; yft physics LOD / ydr bounds; static map YBN primitives"}
    (out / "index.json").write_text(json.dumps(index, separators=(",", ":")))
    log(f"propcol: {sum(len(v[0]) for v in tiles.values())} placements of {len(names)} archetypes, "
        f"{sum(len(v[1]) for v in tiles.values())} map primitives in {len(tiles)} tiles, {tri_n} mesh triangles "
        f"({time.time() - t0:.0f} s)")
    return index


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--region", default="island")
    ap.add_argument("--out", default=str(OUT))
    ap.add_argument("--props", default=str(PROPS), help="the props layer whose placements break for cars")
    ap.add_argument("--jobs", type=int, default=6)
    ap.add_argument("--survey", action="store_true", help="counts only, nothing written")
    a = ap.parse_args(argv)
    r = build(a.region, Path(a.out), Path(a.props), a.jobs, a.survey)
    if a.survey:
        print(json.dumps(r, indent=1))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
