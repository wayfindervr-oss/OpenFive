"""Breakable and movable map props (world physics round, part C), from the player's install, as a layer of the
headset pack: gamedata/quest/layers/props (build_quest_layers' layout; packed with the other layers).

    _tools\\py\\Scripts\\python.exe converter\\prop_physics.py [--region island] [--no-road-filter] [--limit N]
    (also: converter\\physics_data.py --props)

What the game has (FORMATS.md "World physics"):
* fragment props (archetype assetType 1, ``.yft``): the physics LOD's groups (Strength, ForceTransmission, Mass,
  MinDamageForce, DamageHealth, the break tree), children (mass, group, bone tag, bound) and the archetype's mass
  (gta5/fragphys.py). The root group's strength: -1 = the root never breaks loose (a hydrant's pipe, a lamppost's
  base plate: its child groups break off), 0 = loose (a bin: moved by any push), > 0 = breaks loose at that strength.
* dynamic drawables (assetType 2 with a physics dictionary and archetype flag bit 17, 0x20000: INFERRED meaning,
  set on every fragment archetype and on the cones / barrels / chairs): one body, its bound embedded in the YDR
  (+0xC8 -> phBound), mass from common/data/tunableobjects.meta objectMass when listed, else the bound's volume x
  its material's materials.dat density (INFERRED rule).

Placements: the island's active map (build_quest_pack.gather, as the pack), HD orphans only (lodLevel HD /
ORPHANHD without a LOD parent: their merged vertices carry their own position in CUSTOM2, the distance-fade pivot,
which is what the map shaders hide a knocked-over prop by), drawn (not dropped), with a fade code, within
ROAD_REACH m of a vehicle path node (nodes*.ynd; INFERRED filter: the props a car can reach).

Output (out, default gamedata/quest/layers/props):
    index.json        {"version", "tile", "archetypes": [name ...], "stats"}
    a/<name>.json     per archetype: prop_doc (Godot axes, the fragment's frame) + "class", "meshes" {group: record},
                      "tex", "layers", "lights", "fx"
    meshes.bin        QLM1 (build_quest_layers.write_meshes): per archetype per group "<name>|<group>", the group's
                      high-LOD geometry in the fragment frame (Godot axes, Godot winding), colour0 (AO), custom1 r =
                      texture layer
    tex/<name>.png    the archetype's diffuse textures as a 2D-array strip (TEX px layers, VRAM-compressed import)
    t/<tx>_<tz>.bin   "QPR1", u32 count, per placement f32 x 13: archetype index, basis x, y, z (columns), origin
                      (Godot; build_scene.godot_transform), per TILE m tile of the Godot x / z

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

OUT = REPO_ROOT / "gamedata" / "quest" / "layers" / "props"
TILE = 128.0
ROAD_REACH = 14.0
ROAD_DZ = 6.0
TEX = 256
TILE_MAGIC = b"QPR1"
ROW = 13
## the class of a prop by its root group (FORMATS.md "World physics")
FIXED, ANCHORED, BREAKABLE, LOOSE = "fixed", "anchored", "breakable", "loose"
## INFERRED: the break effects of a few prop families, by name (the game links them through the archetypes'
## particle-effect extensions, unread here; the effect names are common/data/effects/entityfx.dat's)
FX_BY_NAME = (("hydrant", "ent_dst_gen_water_spray"), ("postbox", "ent_dst_mail"), ("mailbox", "ent_dst_mail"),
              ("streetlight", "ent_brk_lamppost_base"), ("lamppost", "ent_brk_lamppost_base"))
MASS_MIN, MASS_MAX = 0.5, 5000.0
## left static: the traffic signals (their lamps are WorldTrafficLamps' / the population's lights, which would stay lit
## in the air over a knocked pole: not wired yet)
SKIP_PREFIXES = ("prop_traffic_",)
DOOR_FLAG = 1 << 26   ## archetype flag "door" (converter/doors.py)
HOLLOW_DENSITY = 50.0   ## INFERRED (kg/m3 of the archetype box) for dynamic drawables without a tunableobjects mass


# ---------------------------------------------------------------------------
# game tables


def parse_materials_density(text: str) -> list[float]:
    """materials.dat rows (in order, the version line skipped) -> density (kg/m3; column 9: name, filter, fx group,
    ..., friction, elasticity, density)."""
    rows: list[float] = []
    first = True
    for ln in text.splitlines():
        s = ln.strip()
        if not s or s.startswith("#"):
            continue
        if first:
            first = False   # the version number
            continue
        t = s.split()
        try:
            rows.append(float(t[8]))
        except (IndexError, ValueError):
            rows.append(1000.0)
    return rows


def parse_tunable_masses(text: str) -> dict[str, float]:
    """tunableobjects.meta: objectName -> objectMass (items without a mass left out)."""
    out: dict[str, float] = {}
    for m in re.finditer(r"<Item[^>]*>(.*?)</Item>", text, re.S):
        body = m.group(1)
        n = re.search(r"<objectName>\s*([^<\s]+)\s*</objectName>", body)
        w = re.search(r'<objectMass\s+value="([-0-9.eE]+)"', body)
        if n and w and float(w.group(1)) > 0:
            out[n.group(1).lower()] = float(w.group(1))
    return out


def classify(doc: dict) -> str:
    """fixed (nothing breaks or moves), anchored (the root stays, child groups break off), breakable (the whole
    prop breaks loose past the root's strength), loose (moved by any push)."""
    groups = doc.get("groups", [])
    if doc.get("kind") == "drawable":
        return LOOSE
    root = float(doc.get("root_strength", -1.0))
    if groups:
        root = float(groups[0].get("strength", root))
    if root == 0.0:
        return LOOSE
    if root > 0.0:
        return BREAKABLE
    if any(float(g.get("strength", -1.0)) >= 0.0 for g in groups[1:]):
        return ANCHORED
    return FIXED


def fx_for(name: str) -> str:
    n = name.lower()
    for k, fx in FX_BY_NAME:
        if k in n:
            return fx
    return ""


# ---------------------------------------------------------------------------
# meshes


def bone_groups(skeleton, fp) -> list[int]:
    """Per skeleton bone the fragment group it moves with: the group of the child bound to it, else its nearest
    ancestor's (the root group 0 at the top)."""
    if skeleton is None or not skeleton.bones:
        return []
    by_tag = {}
    for ch in (fp.children if fp is not None else []):
        by_tag.setdefault(int(ch.bone_tag), int(ch.group))
    out = [-1] * len(skeleton.bones)
    for i, b in enumerate(skeleton.bones):
        out[i] = by_tag.get(int(b.tag), -1)
    for i in range(len(out)):
        j = i
        depth = 0
        while out[j] < 0 and depth < 256:
            p = skeleton.bones[j].parent
            if p < 0 or p == j or p >= len(out):
                break
            j = p
            depth += 1
        if out[i] < 0:
            out[i] = out[j] if out[j] >= 0 else 0
    return out


def split_by_group(d, fp, lookup, tex_size: int = TEX) -> tuple[dict, list, list]:
    """The drawable's high LOD by fragment group: {group: (pos, nrm, uv, col, idx, layer)} in the fragment frame
    (Godot axes, Godot winding) + the diffuse layers (RGBA) and their opacity."""
    from build_quest_layers import godot_winding
    from gta5.export import BASE_PARAMS, gta_to_gltf, geometry_arrays, pick_lod

    lod = pick_lod(d, "high")
    bg = bone_groups(d.skeleton, fp)
    layers: list[np.ndarray] = []
    opaque: list[bool] = []
    layer_of: dict[str, int] = {}
    acc: dict[int, list] = {}
    for m in d.lods.get(lod, []):
        if not m.is_visible:
            continue
        xf = d.model_transform(m)
        for geom in m.geometries:
            if geom.vertex_count == 0 or geom.index_count == 0:
                continue
            a = geometry_arrays(d, xf, geom)
            n = len(a["POSITION"])
            # the group of each vertex: a bone-bound model's bone, a skinned one's heaviest blend bone
            grp = np.zeros(n, np.int64)
            if m.has_skin:
                w = geom.attribute("blendweights")
                bi = geom.attribute("blendindices")
                if w is not None and bi is not None and bg:
                    ids = np.asarray(geom.bone_ids, np.int64) if geom.bone_ids else np.arange(len(bg), dtype=np.int64)
                    k = np.argmax(np.asarray(w)[:, :4], axis=1)
                    b = np.asarray(bi)[np.arange(n), k].astype(np.int64)
                    b = ids[np.clip(b, 0, len(ids) - 1)]
                    grp = np.asarray(bg, np.int64)[np.clip(b, 0, len(bg) - 1)]
            elif bg and 0 <= m.bone_index < len(bg):
                grp[:] = bg[m.bone_index]
            sh = d.shaders[geom.shader_index] if geom.shader_index < len(d.shaders) else None
            layer = 0
            if sh is not None:
                texs = sh.textures()
                tname = next((texs[p] for p in BASE_PARAMS if p in texs), None)
                if tname is not None and tname not in layer_of:
                    t = lookup(tname) if lookup is not None else None
                    if t is not None:
                        layer_of[tname] = len(layers)
                        layers.append(t.decode(0))
                        opaque.append("alpha" not in sh.name.lower() and "cutout" not in sh.name.lower()
                                      and "decal" not in sh.name.lower())
                layer = layer_of.get(tname, 0) if tname is not None else 0
            pos = gta_to_gltf(a["POSITION"]).astype(np.float32)
            nrm = gta_to_gltf(a["NORMAL"]).astype(np.float32) if "NORMAL" in a else np.tile(np.float32([0, 1, 0]), (n, 1))
            uv = a.get("TEXCOORD_0", np.zeros((n, 2))).astype(np.float32)
            c0 = a.get("_COLOR0")
            col = _col_u8(c0) if c0 is not None else np.full((n, 4), 255, np.uint8)
            tri = geom.indices.astype(np.int64).reshape(-1, 3)
            # a triangle goes with its first corner's group
            tg = grp[tri[:, 0]]
            for g in np.unique(tg):
                sel = tri[tg == g]
                used, inv = np.unique(sel.reshape(-1), return_inverse=True)
                li = godot_winding(inv.astype(np.int64))
                acc.setdefault(int(g), []).append((pos[used], nrm[used], uv[used], col[used], li,
                                                    np.full(len(used), layer, np.uint8)))
    out = {}
    for g, parts in acc.items():
        base = 0
        P, N, U, Cc, I, L = [], [], [], [], [], []
        for p, nn, u, c, i, ly in parts:
            P.append(p); N.append(nn); U.append(u); Cc.append(c); I.append(i + base); L.append(ly)
            base += len(p)
        out[g] = (np.concatenate(P), np.concatenate(N), np.concatenate(U), np.concatenate(Cc),
                  np.concatenate(I).astype(np.uint32), np.concatenate(L))
    return out, layers, opaque


def light_positions(d) -> list[list[float]]:
    """The fragment's lamps (fragType 0x110 CLightAttr) in the fragment frame, Godot axes: each light's position is in
    its bone's frame (boneTag), placed by the bone's bind pose."""
    from gta5.charexport import to_y_up
    out = []
    sk = d.skeleton
    A = sk.absolute() if sk is not None and sk.bones else []
    by_tag = {b.tag: i for i, b in enumerate(sk.bones)} if A else {}
    for la in (getattr(d, "lights", None) or []):
        p = np.array(la.position, np.float64)
        bi = by_tag.get(int(la.bone_id), -1)
        if bi >= 0:
            p = (A[bi] @ np.r_[p, 1.0])[:3]
        out.append([round(float(v), 4) for v in to_y_up(p)])
    return out


def _col_u8(a: np.ndarray) -> np.ndarray:
    a = np.asarray(a)
    if a.dtype == np.uint8:
        c = a
    else:
        c = np.clip(np.rint(a.astype(np.float64) * 255.0), 0, 255).astype(np.uint8)
    if c.shape[1] == 3:
        c = np.concatenate([c, np.full((len(c), 1), 255, np.uint8)], 1)
    return c[:, :4]


# ---------------------------------------------------------------------------
# placements


def write_tile(path: Path, rows: np.ndarray) -> None:
    rows = np.asarray(rows, "<f4").reshape(-1, ROW)
    path.write_bytes(TILE_MAGIC + struct.pack("<I", len(rows)) + rows.tobytes())


def read_tile(path: Path) -> np.ndarray:
    b = path.read_bytes()
    if b[:4] != TILE_MAGIC:
        raise ValueError(f"{path}: not a prop tile")
    n = struct.unpack_from("<I", b, 4)[0]
    return np.frombuffer(b, "<f4", n * ROW, 8).reshape(n, ROW)


def tile_of(x: float, z: float) -> tuple[int, int]:
    return int(math.floor(x / TILE)), int(math.floor(z / TILE))


class PointGrid:
    """2D points (GTA x, y) with their z on a CELL m grid: is anything within r?"""
    CELL = 16.0

    def __init__(self, pts: np.ndarray) -> None:
        self.cells: dict[tuple[int, int], list] = {}
        for p in np.asarray(pts, np.float64).reshape(-1, 3):
            self.cells.setdefault((int(p[0] // self.CELL), int(p[1] // self.CELL)), []).append(p)
        self.cells = {k: np.array(v) for k, v in self.cells.items()}

    def near(self, x: float, y: float, z: float, r: float, dz: float) -> bool:
        c = int(math.ceil(r / self.CELL))
        cx, cy = int(x // self.CELL), int(y // self.CELL)
        for i in range(cx - c, cx + c + 1):
            for j in range(cy - c, cy + c + 1):
                a = self.cells.get((i, j))
                if a is None:
                    continue
                d2 = (a[:, 0] - x) ** 2 + (a[:, 1] - y) ** 2
                if np.any((d2 <= r * r) & (np.abs(a[:, 2] - z) <= dz)):
                    return True
        return False


def road_points(ac, step: float = 4.0) -> np.ndarray:
    """Every vehicle path node of the island and points every `step` m along their links (GTA axes)."""
    from gta5.popexport import _load_ynds
    from pop_listing import load_listing  # type: ignore
    nodes = _load_ynds(ac, load_listing(), 0.0, 0.0, 9000.0)
    pts = []
    for n in nodes.values():
        if not n.vehicle:
            continue
        pts.append(n.pos)
        for la, ln, _l in n.links:
            m = nodes.get((la, ln))
            if m is None or not m.vehicle:
                continue
            d = math.dist(n.pos, m.pos)
            k = int(d // step)
            for i in range(1, k):
                f = i / k
                pts.append(tuple(n.pos[t] + (m.pos[t] - n.pos[t]) * f for t in range(3)))
    return np.array(pts, np.float64)


def selectable(n, fade_code: float) -> bool:
    """A gathered node the runtime may break: HD (level 0), drawn, an orphan, with its own fade pivot."""
    return n.level == 0 and not n.drop and n.parent == -1 and abs(fade_code) >= 2.0 and not n.eset and n.hours == 0


# ---------------------------------------------------------------------------
# export


def attached_orphans(ms, cfg, nodes: list, log=print, jobs: int = 8) -> set[int]:
    """The orphans the pack moves into a LOD family (build_quest_pack.attach_orphans: pieces touching a family child,
    drawn and faded with the family): their merged vertices carry the family's fade pivot, not their own, so the
    shaders cannot hide one alone; they stay static. Runs the pack plan's own steps (cells, the archetype info of the
    cached exports, lod_families, attach_orphans)."""
    import build_quest_pack as bqp
    import build_scene as bs
    cells, subs = bqp.build_cells(nodes)
    need = sorted({n.arch for n in nodes if n.included and not n.drop})
    exp = bs.export_all(need, jobs)
    names = {h: (v.get("name") or bs.arch_name(h, ms.idx)) for h, v in exp.items() if "error" not in v}
    info = bqp.load_arch_info(names)
    fams = bqp.lod_families(nodes, cells, subs, info, max(cfg.hd_variants), log)

    def _aabb(n):
        a = ms.idx.archetypes.get(n.arch)
        return bqp.entity_aabb(n.xf, a["bb_min"], a["bb_max"]) if a else None

    bqp.attach_orphans(fams, nodes, subs, info, _aabb, log)
    return {k for f in fams.values() for k in f.attached}


@dataclass
class Stats:
    placements: int = 0
    skipped_attached: int = 0
    archetypes: int = 0
    skipped_fixed: int = 0
    skipped_road: int = 0
    failed: int = 0
    tiles: int = 0
    mesh_bytes: int = 0


def frag_doc(name: str, res, arch: dict, d_lights) -> dict | None:
    from gta5.fragphys import prop_doc, read_frag_physics
    from gta5.rsc7 import ResourceReader
    fp = read_frag_physics(ResourceReader.of(res))
    if fp is None:
        return None
    doc = prop_doc(fp, name, int(arch.get("flags", 0)), float(arch.get("lod_dist", 100.0)))
    doc["kind"] = "frag"
    return doc, fp


def drawable_doc(name: str, res, arch: dict, density: list[float], tunables: dict[str, float]) -> dict | None:
    from gta5.fragphys import read_composite, shape_doc
    from gta5.rsc7 import ROOT, ResourceReader
    rr = ResourceReader.of(res)
    bp = rr.u64(ROOT + 0xC8)
    if not rr.valid(bp, 0x70):
        return None
    shapes = [s for s in read_composite(rr, bp) if s is not None]
    if not shapes:
        return None
    mass = tunables.get(name.lower())
    if mass is None:
        # INFERRED: the archetype box x HOLLOW_DENSITY (the game's mass for these is in its code / physics data not
        # read here; the bound's volume x the materials.dat density gave a road cone 69 kg)
        bmin, bmax = np.array(arch.get("bb_min", [0, 0, 0])), np.array(arch.get("bb_max", [0, 0, 0]))
        mass = float(np.prod(np.maximum(bmax - bmin, 0.05))) * HOLLOW_DENSITY
    mass = float(min(max(mass, MASS_MIN), MASS_MAX))
    each = mass / len(shapes)
    return {"name": name, "kind": "drawable", "mass": round(mass, 3), "cg": [0.0, 0.0, 0.0],
            "flags": int(arch.get("flags", 0)), "lod_dist": float(arch.get("lod_dist", 100.0)), "root_strength": 0.0,
            "groups": [{"name": name, "strength": 0.0, "ft_up": 1.0, "ft_down": 1.0, "mass": round(mass, 3), "parent": 255,
                        "first_child": 0, "child_count": len(shapes), "min_damage": 0.0, "damage_health": 0.0, "glass": 255}],
            "children": [{"mass": round(each, 4), "group": 0, "bone_tag": 0, "drawable": True,
                          "shape": shape_doc(s, np.eye(4))} for s in shapes],
            "mass_source": "tunableobjects.meta" if name.lower() in tunables else "INFERRED archetype box x HOLLOW_DENSITY"}


def export_props(ac, region: str = "island", out: Path = OUT, road_filter: bool = True, limit: int | None = None,
                 log=print) -> dict:
    import build_quest_pack as bqp
    import build_scene as bs
    from build_quest_layers import mesh_record, write_array, write_meshes
    from export_gltf import Resolver
    t0 = time.time()
    st = Stats()
    ms = bs.MapState()
    cfg = bqp.Config(rect=bqp.REGIONS[region])
    quiet = lambda *a, **k: None  # noqa: E731
    nodes = bqp.gather(ms, cfg, log=quiet)
    idx = ms.idx
    attached = attached_orphans(ms, cfg, nodes, quiet)
    cand: dict[int, list] = {}
    for n in nodes:
        a = idx.archetypes.get(n.arch)
        if a is None or not cfg.in_area(0, float(n.pos[0]), float(n.pos[1])):
            continue
        dyn = a["asset_type"] == 2 and a.get("physics_dictionary") and (int(a["flags"]) >> 17) & 1
        if a["asset_type"] != 1 and not dyn:
            continue
        if int(a["flags"]) & DOOR_FLAG:
            continue   # doors (barrier arms, gates) are the doors layer's (converter/doors.py)
        if not selectable(n, bqp.fade_far(n)):
            continue
        if n.id in attached:
            st.skipped_attached += 1
            continue
        cand.setdefault(n.arch, []).append(n)
    log(f"props: {sum(len(v) for v in cand.values())} candidate placements of {len(cand)} archetypes "
        f"({time.time() - t0:.0f} s)")
    grid = PointGrid(road_points(ac)) if road_filter else None
    density = parse_materials_density(ac.read(("update/update.rpf", "common/data/materials/materials.dat")).decode("latin-1"))
    tunables = {}
    for loc in (("update/update.rpf", "common/data/tunableobjects.meta"), ("common.rpf", "data/tunableobjects.meta")):
        try:
            tunables = parse_tunable_masses(ac.read(loc).decode("utf-8", "replace"))
            break
        except FileNotFoundError:
            continue
    res = Resolver(idx)
    # (a fresh layer: a tile or archetype the filters drop now must not stay from an earlier run)
    import shutil
    for sub in ("a", "tex", "t"):
        if (out / sub).is_dir():
            shutil.rmtree(out / sub)
    (out / "a").mkdir(parents=True, exist_ok=True)
    (out / "tex").mkdir(parents=True, exist_ok=True)
    (out / "t").mkdir(parents=True, exist_ok=True)
    names: list[str] = []
    records: list[bytes] = []
    tiles: dict[tuple[int, int], list] = {}
    for h, ns in sorted(cand.items(), key=lambda kv: -len(kv[1])):
        if limit is not None and len(names) >= limit:
            break
        if grid is not None:
            keep = [n for n in ns if grid.near(float(n.pos[0]), float(n.pos[1]), float(n.pos[2]), ROAD_REACH, ROAD_DZ)]
            st.skipped_road += len(ns) - len(keep)
            ns = keep
        if not ns:
            continue
        name = idx.name(h)
        a = idx.archetypes[h]
        if name.lower().startswith(SKIP_PREFIXES):
            st.skipped_fixed += len(ns)
            continue
        try:
            d, ainfo, notes = res.drawable(name)
            lookup = res.texture_lookup(d, ainfo, notes)
            fp = None
            if a["asset_type"] == 1:
                loc = idx.locate("yft", a.get("asset_name") or h) or idx.locate("yft", h)
                r = frag_doc(name, ac.read(loc), a, None) if loc else None
                if r is None:
                    st.failed += 1
                    continue
                doc, fp = r
            else:
                loc = idx.locate("ydr", a.get("asset_name") or h) or idx.locate("ydr", h)
                doc = drawable_doc(name, ac.read(loc), a, density, tunables) if loc else None
                if doc is None:
                    st.failed += 1
                    continue
            cls = classify(doc)
            if cls == FIXED:
                st.skipped_fixed += len(ns)
                continue
            groups, layers, opaque = split_by_group(d, fp, lookup)
        except Exception as e:  # noqa: BLE001
            log(f"props: {name} failed: {e}")
            st.failed += 1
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
        doc["class"] = cls
        doc["meshes"] = meshes
        doc["tex"] = f"tex/{name}.png" if layers else ""
        doc["layers"] = len(layers)
        doc["fx"] = fx_for(name)
        doc["lights"] = light_positions(d)
        (out / "a" / f"{name}.json").write_text(json.dumps(doc, separators=(",", ":")))
        for n in ns:
            xf = n.xf
            tiles.setdefault(tile_of(xf[9], xf[11]), []).append([float(ai)] + [float(v) for v in xf])
        st.placements += len(ns)
    for (tx, tz), rows in tiles.items():
        write_tile(out / "t" / f"{tx}_{tz}.bin", np.array(rows, np.float32))
    st.tiles = len(tiles)
    st.archetypes = len(names)
    st.mesh_bytes = write_meshes(out / "meshes.bin", records)
    index = {"version": 1, "tile": TILE, "archetypes": names, "region": region, "road_filter": road_filter,
             "stats": st.__dict__, "source": "build_quest_pack.gather placements; yft physics LODs; ydr bounds"}
    (out / "index.json").write_text(json.dumps(index, indent=1))
    log(f"props: {st.placements} placements of {st.archetypes} archetypes in {st.tiles} tiles, {st.skipped_fixed} fixed, "
        f"{st.skipped_attached} family-attached and {st.skipped_road} off-road placements left out, {st.failed} failed, meshes {st.mesh_bytes / 1e6:.1f} MB "
        f"({time.time() - t0:.0f} s)")
    return index


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--region", default="island")
    ap.add_argument("--out", default=str(OUT))
    ap.add_argument("--no-road-filter", action="store_true")
    ap.add_argument("--limit", type=int, default=None, help="at most N archetypes (previews)")
    a = ap.parse_args(argv)
    from gta5.assets import ArchiveCache
    export_props(ArchiveCache(), a.region, Path(a.out), not a.no_road_filter, a.limit)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
