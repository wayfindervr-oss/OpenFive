"""Any ped model by name, exported for on-demand streaming (mission scripts).

    _tools\\py\\Scripts\\python.exe converter\\export_mission.py prologue1 [--only peds]

Output (derived from the player's files, gitignored): ``gamedata/peds/<model>/``

* ``ped.json``: the model's skeleton (bone names, tags, parents), its root
  height, ped metadata (movement clip set, expression dictionary, ped type),
  and **every component slot with every drawable and texture variation the
  model's YMT declares** (so GET_NUMBER_OF_PED_DRAWABLE / TEXTURE_VARIATIONS
  answer from the game's own counts), each drawable with its part file,
  materials and the diffuse PNG of each texture variation;
* ``parts/<drawable>.glb``: one glTF per component drawable, every one
  skinned to the full ped skeleton (the same bone nodes in the same order),
  so the runtime assembles any outfit by moving the parts' meshes onto one
  skeleton (scripts/chars/script_ped.gd);
* ``parts/<drawable>@med.glb`` / ``@low.glb``: the drawable's medium and low
  LODs (a drawable entry's ``lods``: glb + materials, ``empty`` for a stub LOD,
  absent when the drawable has no such LOD), and ``lod_distances`` in ped.json:
  the game's ped LOD switch distances (visualsettings.dat ``ped.lod.distance.*``:
  high to 25 m, medium to 50 m, low to 80 m). The drawables' own LOD distances
  are 9998 (unused for peds);
* ``tex/*.png`` (+ Godot import settings): diffuse per texture variation,
  normal and spec maps.

Two file layouts, both handled (FORMATS.md "Component peds"):

* packed peds (``componentpeds_*.rpf``, patch packs): ``<ped>.yft``,
  ``<ped>.ymt``, every drawable in ``<ped>.ydd`` and every texture in
  ``<ped>.ytd``;
* streamed peds (players, ``streamedpeds_*``, ``cutspeds``): ``<ped>.yft``,
  ``<ped>.ymt`` and a ``<ped>/`` folder of per-drawable YDDs and
  per-texture YTDs.

The winning copy of each file follows the game's override order (update
and patch packs over the base game): the asset index for the top-level
files (patchday3ng replaces e.g. ``s_m_m_snowcop_01``), the ped listings
(dlclist rank) for the folder files.

Players have hundreds of drawables (player_zero: 754 files); for them only
the default outfit plus the drawables asked for (the mission's own
SET_PED_COMPONENT_VARIATION calls, from a headless run) are exported, the
rest are listed with ``exported: false``.
"""

from __future__ import annotations

import json
import re
from dataclasses import dataclass, field
from pathlib import Path

from .hashes import joaat
from .meta import Meta, Pso, is_pso
from .paths import REPO_ROOT, cache_dir
from .peds import COMPONENTS, PLACEHOLDER_MAX_VERTS, Ped, PedComponent, PedFiles, dlc_rank, parse_ped_variation, ped_files

OUT = REPO_ROOT / "gamedata" / "peds"
PLAYERS = ("player_zero", "player_one", "player_two")
LOWER_LODS = ("med", "low")


def ped_lod_distances(ac) -> dict[str, float]:
    """visualsettings.dat's ped LOD distances (``ped.lod.distance.high`` / ``medium`` / ``low``, metres):
    the distance up to which each LOD is drawn."""
    out: dict[str, float] = {}
    try:
        text = ac.read(("update/update.rpf", "common/data/visualsettings.dat")).decode("latin-1")
    except Exception:  # noqa: BLE001
        return out
    for line in text.splitlines():
        parts = line.split()
        if len(parts) == 2 and parts[0].startswith("ped.lod.distance."):
            key = {"high": "high", "medium": "med", "low": "low"}.get(parts[0].rsplit(".", 1)[-1])
            if key:
                try:
                    out[key] = float(parts[1])
                except ValueError:
                    pass
    return out


@dataclass
class PedContext:
    """Everything locating a ped needs (built once per export run)."""

    ac: object  # assets.ArchiveCache
    idx: object  # assets.AssetIndex
    ped_listing: list
    player_listing: list
    dlc: list[str]
    peds_meta: dict = field(default_factory=dict)  # lower name -> InitData values (peds.ymt)
    yeds: dict[int, tuple[str, str]] = field(default_factory=dict)  # joaat(stem) -> winning .yed

    @classmethod
    def create(cls) -> "PedContext":
        import sys

        here = Path(__file__).resolve().parents[1]
        if str(here) not in sys.path:
            sys.path.insert(0, str(here))
        from chars_listing import load_listing as chars_listing  # type: ignore
        from pop_listing import load_listing as pop_listing  # type: ignore

        from .assets import ArchiveCache, AssetIndex

        ac = ArchiveCache()
        dl_text = ac.read(("update/update.rpf", "common/data/dlclist.xml")).decode("utf-8", "replace")
        dlc = [x.lower() for x in re.findall(r"dlcpacks:/([^/<]+)/", dl_text, re.I)]
        ctx = cls(ac, AssetIndex.load_or_build(), pop_listing()["pedmodels"], chars_listing()["player"], dlc)
        from .population import _arr

        p = Pso(ac.read(("update/update.rpf", "x64/data/peds.ymt")))
        for it in _arr(p, p.root().get("InitDatas")):
            n = it.values.get("Name")
            if isinstance(n, str) and n:
                ctx.peds_meta[n.lower()] = it.values
        yl = cache_dir() / "chars" / "yed_listing.json"
        if yl.is_file():
            best: dict[int, tuple[int, tuple[str, str]]] = {}
            for a, e, _v in json.loads(yl.read_text()):
                stem = e.lower().rsplit("/", 1)[-1]
                if not stem.endswith(".yed"):
                    continue
                h = joaat(stem[:-4])
                r = dlc_rank(a, dlc) + (500000 if "/patch/" in a.lower() else 0)
                if h not in best or r > best[h][0]:
                    best[h] = (r, (a, e))
            ctx.yeds = {h: v[1] for h, v in best.items()}
        return ctx


def locate_ped(model: str, ctx: PedContext) -> PedFiles:
    low = model.lower()
    pf = ped_files(ctx.player_listing if low in PLAYERS else ctx.ped_listing, low, ctx.dlc)
    for ext in ("yft", "ydd", "ytd"):
        loc = ctx.idx.locate(ext, low)
        if loc is not None:
            pf.files[f"{low}.{ext}"] = tuple(loc)
    y = pf.files.get(f"{low}.yft")
    if y is not None:
        ymt_entry = y[1][:-4] + ".ymt"
        try:
            if ctx.ac.get(y[0]).find(ymt_entry) is not None:
                pf.files[f"{low}.ymt"] = (y[0], ymt_entry)
        except FileNotFoundError:
            pass
    return pf


def _variation(raw):
    return parse_ped_variation(Pso(raw) if isinstance(raw, (bytes, bytearray)) and is_pso(raw)
                               else Meta(raw.system, raw.graphics))


@dataclass
class LoadedPed:
    name: str
    files: PedFiles
    skeleton: object
    variation: object
    packed: bool
    ydd: object = None  # packed: DrawableDictionary
    ytd: object = None  # packed: TextureDictionary

    def drawable(self, name: str):
        from .drawable import parse_ydd

        if self.packed:
            return self.ydd.get(name)
        loc = self.files.get(f"{self.name}/{name}.ydd")
        if loc is None:
            return None
        dd = parse_ydd(self.ctx_read(loc))
        return dd.drawables[0] if dd.drawables else None

    def texture(self, tname: str):
        from .ytd import parse_ytd

        if self.packed:
            return self.ytd.get(tname)
        loc = self.files.get(f"{self.name}/{tname}.ytd")
        if loc is None:
            return None
        txd = parse_ytd(self.ctx_read(loc))
        return txd.textures[0] if txd.textures else None

    def source_of(self, name: str) -> tuple[str, str] | None:
        return self.files.get(f"{self.name}.ydd") if self.packed else self.files.get(f"{self.name}/{name}.ydd")


def load_model(model: str, ctx: PedContext) -> LoadedPed:
    from .drawable import parse_ydd, parse_yft
    from .ytd import parse_ytd

    pf = locate_ped(model, ctx)
    low = model.lower()
    if pf.get(f"{low}.yft") is None or pf.get(f"{low}.ymt") is None:
        raise FileNotFoundError(f"{model}: no .yft / .ymt in the install")
    fr = parse_yft(ctx.ac.read(pf.get(f"{low}.yft")))
    if fr.drawable is None or fr.drawable.skeleton is None:
        raise ValueError(f"{model}.yft has no skeleton")
    var = _variation(ctx.ac.read(pf.get(f"{low}.ymt")))
    packed = pf.get(f"{low}.ydd") is not None
    lp = LoadedPed(low, pf, fr.drawable.skeleton, var, packed)
    lp.ctx_read = ctx.ac.read  # type: ignore[attr-defined]
    if packed:
        lp.ydd = parse_ydd(ctx.ac.read(pf.get(f"{low}.ydd")))
        lp.ytd = parse_ytd(ctx.ac.read(pf.get(f"{low}.ytd"))) if pf.get(f"{low}.ytd") else None
        if lp.ytd is None:
            from .ytd import TextureDictionary

            lp.ytd = TextureDictionary([])
    return lp


def wanted_drawables(lp: LoadedPed, extra: dict[int, set[int]] | None, everything: bool) -> dict[int, set[int]]:
    """component -> drawable indices to export."""
    out: dict[int, set[int]] = {}
    for c, dvs in lp.variation.components.items():
        if not dvs:
            continue
        out[c] = set(range(len(dvs))) if everything else {0}
        for d in (extra or {}).get(c, set()):
            if 0 <= d < len(dvs):
                out[c].add(d)
    return out


def _ped_meta(model: str, ctx: PedContext) -> dict:
    from .hashes import as_hash

    v = ctx.peds_meta.get(model.lower(), {})
    return {k: as_hash(v.get(k)) for k in ("MovementClipSet", "ClipDictionaryName", "ExpressionDictionaryName",
                                           "ExpressionName", "FacialClipsetGroupName", "Pedtype",
                                           "DefaultGestureClipSet") if v.get(k) is not None} | (
        {"PropsName": str(v.get("PropsName"))} if v.get("PropsName") else {})


def export_ped(model: str, ctx: PedContext, out_root: Path = OUT, extra: dict[int, set[int]] | None = None,
               everything: bool | None = None, lods: bool = True) -> dict:
    """Exports one ped model; returns a summary (counts, sizes). ``lods``: also the medium and low LODs."""
    from .charexport import ped_to_gltf, unique_bone_names, write_json, write_png, write_texture_import

    low = model.lower()
    lp = load_model(low, ctx)
    if everything is None:
        everything = low not in PLAYERS
    want = wanted_drawables(lp, extra, everything)
    d_out = out_root / low
    (d_out / "parts").mkdir(parents=True, exist_ok=True)
    sk = lp.skeleton
    names = unique_bone_names(sk)
    man: dict = {"name": low, "packed": lp.packed, "files": {k: list(v) for k, v in sorted(lp.files.files.items())
                                                             if "/" not in k},
                 "bones": [{"name": names[i], "tag": b.tag, "parent": b.parent} for i, b in enumerate(sk.bones)],
                 "meta": _ped_meta(low, ctx), "components": {}, "skipped": []}
    textures_written: set[str] = set()
    stats = {"drawables": 0, "exported": 0, "placeholders": 0, "missing": 0, "textures": 0, "vertices": 0,
             "triangles": 0, "bytes": 0, "lod_parts": 0, "triangles_med": 0, "triangles_low": 0}
    root_heights: dict[int, float] = {}
    for ci, dvs in sorted(lp.variation.components.items()):
        slot = COMPONENTS[ci]
        cdoc = {"slot": slot, "drawables": []}
        for di, dv in enumerate(dvs):
            stats["drawables"] += 1
            dname = lp.variation.drawable_name(ci, di, 0)
            entry: dict = {"name": dname, "textures": [None] * len(dv.textures), "alternatives": dv.alternatives,
                           "exported": False, "cloth": dv.owns_cloth}
            cdoc["drawables"].append(entry)
            if di not in want.get(ci, set()):
                continue
            d = lp.drawable(dname)
            if d is None:
                stats["missing"] += 1
                entry["missing"] = True
                man["skipped"].append(f"{dname}: no drawable")
                continue
            nverts = sum(g.vertex_count for g in d.geometries("high"))
            if nverts <= PLACEHOLDER_MAX_VERTS:
                stats["placeholders"] += 1
                entry["empty"] = True  # a stub: the slot shows nothing
                entry["exported"] = True
                continue
            t0name = lp.variation.texture_name(ci, di, 0)
            tex0 = lp.texture(t0name)
            comp = PedComponent(ci, di, 0, dname, d, tex0, t0name, lp.source_of(dname))
            ex = ped_to_gltf(Ped(low, sk, lp.variation, [comp]),
                             embedded_lookup=lp.ytd.get if lp.packed else None, material_prefix=dname)
            if ex.manifest["stats"]["vertices"] == 0:
                entry["empty"] = True
                entry["exported"] = True
                continue
            (d_out / "parts" / f"{dname}.glb").write_bytes(ex.glb)
            stats["bytes"] += len(ex.glb)
            for fn, img in ex.textures.items():
                if fn not in textures_written:
                    write_png(d_out / "tex" / fn, img)
                    write_texture_import(d_out / "tex" / fn)
                    textures_written.add(fn)
            diffuse0 = f"{tex0.name.lower()}.png" if tex0 is not None else None
            # every texture variation's diffuse (the drawable's materials take it at runtime)
            for ti in range(len(dv.textures)):
                tn = lp.variation.texture_name(ci, di, ti)
                t = tex0 if ti == 0 else lp.texture(tn)
                if t is None:
                    continue
                fn = f"{t.name.lower()}.png"
                if fn not in textures_written:
                    write_png(d_out / "tex" / fn, t.decode(0))
                    write_texture_import(d_out / "tex" / fn)
                    textures_written.add(fn)
                entry["textures"][ti] = fn
            entry.update({"exported": True, "glb": f"parts/{dname}.glb", "materials": ex.manifest["materials"],
                          "diffuse_slot": [k for k, m in ex.manifest["materials"].items()
                                           if diffuse0 is not None and m.get("diffuse") == diffuse0],
                          "stats": ex.manifest["stats"], "root_height": ex.manifest["root_height"],
                          "source": list(lp.source_of(dname) or ())})
            if di == 0:
                root_heights[ci] = ex.manifest["root_height"]
            stats["exported"] += 1
            stats["vertices"] += ex.manifest["stats"]["vertices"]
            stats["triangles"] += ex.manifest["stats"]["triangles"]
            if lods:
                entry["lods"] = _lower_lods(lp, low, sk, comp, d, dname, diffuse0, d_out, textures_written, stats)
        man["components"][str(ci)] = cdoc
    stats["textures"] = len(textures_written)
    # the root sits above the lowest point of the default outfit (the feet)
    man["root_height"] = max(root_heights.values()) if root_heights else 1.0
    man["lod_distances"] = ped_lod_distances(ctx.ac)
    man["default_outfit"] = {str(c): [0, 0] for c, dvs in lp.variation.components.items() if dvs}
    man["expressions"] = _expressions(lp, ctx, man)
    man["stats"] = stats
    write_json(d_out / "ped.json", man)
    return {"model": low, **stats, "packed": lp.packed}


def _lower_lods(lp: LoadedPed, model: str, sk, comp: PedComponent, d, dname: str, diffuse0: str | None,
                d_out: Path, textures_written: set[str], stats: dict) -> dict:
    """The drawable's medium / low LODs -> parts/<drawable>@<lod>.glb; {lod: {glb, materials, diffuse_slot,
    stats} | {empty: true}}. A LOD the drawable lacks is left out (the runtime keeps the next higher one)."""
    from .charexport import ped_to_gltf, write_png, write_texture_import

    out: dict = {}
    have = d.lod_stats()
    for lod in LOWER_LODS:
        if lod not in have:
            continue
        if have[lod][0] <= PLACEHOLDER_MAX_VERTS:
            out[lod] = {"empty": True}  # a stub: at this distance the drawable shows nothing
            continue
        ex = ped_to_gltf(Ped(model, sk, lp.variation, [comp]), embedded_lookup=lp.ytd.get if lp.packed else None,
                         lod=lod, material_prefix=dname)
        if ex.manifest["stats"]["vertices"] == 0:
            out[lod] = {"empty": True}
            continue
        fn = f"{dname}@{lod}.glb"
        (d_out / "parts" / fn).write_bytes(ex.glb)
        for tf, img in ex.textures.items():
            if tf not in textures_written:
                write_png(d_out / "tex" / tf, img)
                write_texture_import(d_out / "tex" / tf)
                textures_written.add(tf)
        out[lod] = {"glb": f"parts/{fn}", "materials": ex.manifest["materials"],
                    "diffuse_slot": [k for k, m in ex.manifest["materials"].items()
                                     if diffuse0 is not None and m.get("diffuse") == diffuse0],
                    "stats": ex.manifest["stats"]}
        stats["bytes"] += len(ex.glb)
        stats["lod_parts"] += 1
        stats[f"triangles_{lod}"] += ex.manifest["stats"]["triangles"]
    return out


def _expressions(lp: LoadedPed, ctx: PedContext, man: dict) -> dict:
    """The ped's expression dictionary (peds.ymt ExpressionDictionaryName ->
    .yed) and, for the default outfit, the expressions named after its
    drawables plus the gaze rig they give (gta5/facial.py)."""
    from .charexport import gaze_rig_to_y_up
    from .facial import gaze_rig
    from .yed import parse_yed

    h = man["meta"].get("ExpressionDictionaryName")
    loc = ctx.yeds.get(h) if h else None
    if loc is None:
        return {"dictionary": h, "found": False}
    try:
        exprs = parse_yed(ctx.ac.read(loc))
    except Exception as ex:  # noqa: BLE001
        return {"dictionary": h, "found": False, "error": f"{type(ex).__name__}: {ex}"}
    by_name = {e.name.rsplit("/", 1)[-1].split(".")[0].lower(): e for e in exprs.values()}
    out: dict = {"dictionary": h, "file": list(loc), "found": True, "count": len(exprs), "by_drawable": {}}
    for cdoc in man["components"].values():
        for dd in cdoc["drawables"]:
            if dd["name"] in by_name:
                out["by_drawable"][dd["name"]] = by_name[dd["name"]].name
    default = [by_name[cdoc["drawables"][0]["name"]] for cdoc in man["components"].values()
               if cdoc["drawables"] and cdoc["drawables"][0]["name"] in by_name]
    if default:
        try:
            out["gaze"] = gaze_rig_to_y_up(gaze_rig(lp.skeleton, default))
        except Exception as ex:  # noqa: BLE001
            out["gaze_error"] = f"{type(ex).__name__}: {ex}"
    return out
