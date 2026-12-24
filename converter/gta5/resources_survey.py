"""Model/texture part of ``survey.py --resources``.

Per worker, ``survey_entry`` parses one YDR/YDD/YFT/YTD entry and folds its
statistics into the worker's stats dict (Counters, lists and ints only, so
survey.merge can combine workers). ``report`` turns the merged totals into
the JSON section.

Textures: every texture of every YTD and every embedded dictionary is read
(all mip levels, bounds-checked) and decoded at one small mip level
(the first level <= 64 px). The first few textures of each format per worker
are also decoded at full resolution.
"""

from __future__ import annotations

import traceback
from collections import Counter

import numpy as np

from .drawable import Drawable, check_drawable, parse_ydd, parse_ydr, parse_yft
from .rpf import ResourceEntry, RpfArchive, RpfError
from .ytd import Texture, TextureDictionary, parse_ytd

EXTS = ("ydr", "ydd", "yft", "ytd")
FULL_DECODES_PER_FORMAT = 3


def new_stats() -> dict:
    return {
        "res_ok": Counter(),
        "res_fail": [],
        "res_undecodable": [],
        "res_sanity_fail": [],
        "res_sanity_notes": [],
        "res_owner_resolved": 0,
        "res_owner_missing": 0,
        "res_box_rules": Counter(),
        "res_box_hist": Counter(),
        "res_box_large": [],
        "res_skin_far": [],
        "res_drawables": Counter(),
        "res_lod_verts": Counter(),
        "res_lod_tris": Counter(),
        "res_lod_geoms": Counter(),
        "res_decls": Counter(),
        "res_decl_types": Counter(),
        "res_shaders": Counter(),
        "res_skeletons": 0,
        "res_bones": 0,
        "tex_count": 0,
        "tex_embedded": 0,
        "tex_formats": Counter(),
        "tex_formats_decoded": Counter(),
        "tex_formats_full_decoded": Counter(),
        "tex_fail": [],
        "tex_bytes": 0,
    }


def _err(ex: BaseException) -> str:
    return f"{type(ex).__name__}: {ex}"


def _decode_level(t: Texture) -> int:
    for i in range(t.levels):
        w, h = t.level_dims(i)
        if max(w, h) <= 64:
            return i
    return t.levels - 1


def _textures(txd: TextureDictionary, where: str, out: dict, embedded: bool) -> None:
    for t in txd.textures:
        out["tex_count"] += 1
        out["tex_embedded"] += embedded
        fn = t.format_name
        out["tex_formats"][fn] += 1
        out["tex_bytes"] += sum(len(m) for m in t.mips)
        try:
            lv = _decode_level(t)
            img = t.decode(lv)
            w, h = t.level_dims(lv)
            if img.shape != (h, w, 4) or img.dtype != np.uint8:
                raise ValueError(f"decoded shape {img.shape} for {w}x{h}")
            out["tex_formats_decoded"][fn] += 1
            if out["tex_formats_full_decoded"][fn] < FULL_DECODES_PER_FORMAT:
                img = t.decode(0)
                if img.shape != (t.height, t.width, 4):
                    raise ValueError(f"full decode shape {img.shape}")
                out["tex_formats_full_decoded"][fn] += 1
        except Exception as ex:  # noqa: BLE001
            out["tex_fail"].append(f"{where}/{t.name}: {fn} decode: {_err(ex)}")


_BINS = (0.0, 0.01, 0.05, 0.1, 0.2, 0.5, 1.0, 2.0, 5.0, 10.0, 50.0)


def _bin(v: float) -> str:
    """Histogram bin label for an overhang / distance in metres."""
    for lo, hi in zip(_BINS, _BINS[1:]):
        if v < hi:
            return f"<{hi:g}"
    return f">={_BINS[-1]:g}"


_ARCH_BOUNDS: dict | None = None


def _arch_bounds() -> dict:
    global _ARCH_BOUNDS
    if _ARCH_BOUNDS is None:
        from .assets import load_archetype_bounds

        try:
            _ARCH_BOUNDS = load_archetype_bounds()
        except Exception:  # noqa: BLE001 - no index: check against drawable boxes only
            _ARCH_BOUNDS = {}
    return _ARCH_BOUNDS


_OWNER: dict = {}  # per worker: asset index, archive cache, name -> Skeleton | None


def _owner_skeleton(where: str):
    """Skeleton of the fragment that owns the drawable at ``where`` (ped or
    vehicle), resolved through the asset index; None if there is none."""
    from .assets import ArchiveCache, AssetIndex, owner_candidates
    from .drawable import parse_yft

    if "idx" not in _OWNER:
        try:
            _OWNER["idx"] = AssetIndex.load_or_build()
            _OWNER["ac"] = ArchiveCache()
        except Exception:  # noqa: BLE001 - no index: no owner skeletons
            _OWNER["idx"] = None
        _OWNER["sk"] = {}
    idx = _OWNER["idx"]
    if idx is None:
        return None
    cache = _OWNER["sk"]
    for name in owner_candidates(where.split("[", 1)[0]):
        if name not in cache:
            sk = None
            loc = idx.locate("yft", name)
            if loc is not None:
                try:
                    fr = parse_yft(_OWNER["ac"].read(loc))
                    if fr.drawable is not None and fr.drawable.skeleton is not None and len(fr.drawable.skeleton.bones) > 1:
                        sk = fr.drawable.skeleton
                except Exception:  # noqa: BLE001
                    sk = None
            cache[name] = sk
        if cache[name] is not None:
            return cache[name]
    return None


def _drawable(d: Drawable, where: str, out: dict) -> None:
    out["res_drawables"]["total"] += 1
    if d.skeleton is not None:
        out["res_skeletons"] += 1
        out["res_bones"] += len(d.skeleton.bones)
    for s in d.shaders:
        out["res_shaders"][s.name] += 1
    for lod, models in d.lods.items():
        for m in models:
            for g in m.geometries:
                out["res_lod_verts"][lod] += g.vertex_count
                out["res_lod_tris"][lod] += g.triangle_count
                out["res_lod_geoms"][lod] += 1
                out["res_decls"][g.decl.signature] += 1
                out["res_decl_types"][f"0x{g.decl.flags:08X}/0x{g.decl.types:016X}"] += 1
    alt = _arch_bounds().get(d.name_hash)
    chk = check_drawable(d, alt_box=alt)
    # an owner skeleton can explain a LOD more strictly than the sphere rules
    needs_owner = any(e.startswith("vertices outside drawable") for e in chk.errors) or any(
        m[0] in ("sphere", "sphere-translated") for m in chk.measures) or (
        (d.skeleton is None or len(d.skeleton.bones) < 2)
        and any(m.has_skin for ms in d.lods.values() for m in ms))
    if needs_owner:
        owner = _owner_skeleton(where)
        if owner is not None:
            out["res_owner_resolved"] += 1
            chk = check_drawable(d, alt_box=alt, owner=owner)
        else:
            out["res_owner_missing"] += 1
    for rule, lod, v in chk.measures:
        out["res_box_rules"][(rule, lod)] += 1
        out["res_box_hist"][(rule, lod, _bin(v))] += 1
        if rule == "skinned" and v > 1.0:
            out["res_box_large"].append(f"{where}[{d.name}] {lod} overhang {v:.2f} m")
        if rule == "skin-bone-distance" and v > 5.0:
            out["res_skin_far"].append(f"{where}[{d.name}] {v:.2f} m")
    for msg in chk.errors:
        out["res_sanity_fail"].append(f"{where}[{d.name or hex(d.name_hash)}]: SanityError: {msg}")
    for msg in chk.notes:
        out["res_sanity_notes"].append(f"{where}[{d.name or hex(d.name_hash)}]: Note: {msg}")
    if d.embedded_textures is not None:
        _textures(d.embedded_textures, f"{where}[{d.name}]", out, True)


def survey_entry(a: RpfArchive, e: ResourceEntry, out: dict) -> None:
    where = f"{a.path}/{a.entry_path(e)}"
    ext = e.ext
    try:
        res = a.read_resource(e)
        if ext == "ytd":
            _textures(parse_ytd(res), where, out, False)
        elif ext == "ydr":
            _drawable(parse_ydr(res), where, out)
        elif ext == "ydd":
            dd = parse_ydd(res)
            out["res_drawables"]["in_ydd"] += len(dd.drawables)
            for d in dd.drawables:
                _drawable(d, where, out)
        elif ext == "yft":
            fr = parse_yft(res)
            if fr.drawable is None:
                raise ValueError("fragment without drawable")
            _drawable(fr.drawable, where, out)
            for d in fr.extra_drawables:
                out["res_drawables"]["yft_extra"] += 1
                _drawable(d, where, out)
        out["res_ok"][ext] += 1
    except RpfError as ex:
        if "inflate failed" not in str(ex):
            out["res_fail"].append(f"{where}: [{ext}] {_err(ex)}")
            return
        # The stored bytes are not a deflate stream under any known cipher
        # (checked: plain, AES, NG with every key); the parser never sees them.
        out["res_undecodable"].append(f"{where}: [{ext}] {_err(ex)}")
    except Exception as ex:  # noqa: BLE001
        tb = traceback.extract_tb(ex.__traceback__)
        loc = f" @{tb[-1].name}" if tb else ""
        out["res_fail"].append(f"{where}: [{ext}] {_err(ex)}{loc}")


def _hist(c: Counter) -> dict:
    out: dict = {}
    order = [f"<{b:g}" for b in _BINS[1:]] + [f">={_BINS[-1]:g}"]
    for (rule, lod, b), n in c.items():
        out.setdefault(f"{rule}/{lod}", {})[b] = n
    return {k: {b: v[b] for b in order if b in v} for k, v in sorted(out.items())}


def report(total: dict, group_failures) -> dict:
    fails = total.get("res_fail", [])
    undec = total.get("res_undecodable", [])
    sanity = total.get("res_sanity_fail", [])
    tfail = total.get("tex_fail", [])
    ok: Counter = total.get("res_ok", Counter())
    by_ext_fail = Counter()
    for f in fails:
        for x in EXTS:
            if f"[{x}]" in f:
                by_ext_fail[x] += 1
    lods = ("high", "med", "low", "vlow")
    fmts: Counter = total.get("tex_formats", Counter())
    dec: Counter = total.get("tex_formats_decoded", Counter())
    return {
        "files": {x: {"parsed": ok.get(x, 0), "failed": by_ext_fail.get(x, 0),
                      "undecodable_stored_data": sum(1 for f in undec if f"[{x}]" in f)} for x in EXTS},
        "undecodable_stored_data": sorted(undec),
        "parse_failures_by_kind": group_failures(fails),
        "sanity_violations": len(sanity),
        "sanity_violation_list": sorted(sanity)[:5000],
        "sanity_failures_by_kind": group_failures(sanity),
        "sanity_notes": len(total.get("res_sanity_notes", [])),
        "owner_skeletons": {"resolved": total.get("res_owner_resolved", 0), "missing": total.get("res_owner_missing", 0)},
        "box_rules": {f"{k[0]}/{k[1]}": v for k, v in sorted(total.get("res_box_rules", Counter()).items())},
        "box_rule_overhang_histogram_m": _hist(total.get("res_box_hist", Counter())),
        "skinned_overhang_over_1m": sorted(total.get("res_box_large", [])),
        "skin_vertex_bone_distance_over_5m": sorted(total.get("res_skin_far", []))[:500],
        "sanity_notes_by_kind": group_failures(total.get("res_sanity_notes", [])),
        "drawables": dict(total.get("res_drawables", Counter())),
        "skeletons": total.get("res_skeletons", 0),
        "bones": total.get("res_bones", 0),
        "per_lod": {
            l: {
                "geometries": total.get("res_lod_geoms", Counter()).get(l, 0),
                "vertices": total.get("res_lod_verts", Counter()).get(l, 0),
                "triangles": total.get("res_lod_tris", Counter()).get(l, 0),
            }
            for l in lods
        },
        "vertex_declarations": dict(total.get("res_decls", Counter()).most_common()),
        "vertex_declaration_codes": dict(total.get("res_decl_types", Counter()).most_common()),
        "shaders": dict(total.get("res_shaders", Counter()).most_common()),
        "textures": {
            "count": total.get("tex_count", 0),
            "embedded_in_drawables": total.get("tex_embedded", 0),
            "bytes": total.get("tex_bytes", 0),
            "formats": dict(fmts.most_common()),
            "decoded": dict(dec.most_common()),
            "formats_all_decoded": all(dec.get(k, 0) == v for k, v in fmts.items()),
            "full_res_decoded": dict(total.get("tex_formats_full_decoded", Counter())),
            "failed": len(tfail),
            "failures_by_kind": group_failures(tfail),
        },
    }


def summary(r: dict) -> dict:
    return {
        "files": r["files"],
        "parse_failures": sum(f["failed"] for f in r["files"].values()),
        "sanity_violations": r["sanity_violations"],
        "sanity_notes": r["sanity_notes"],
        "texture_failures": r["textures"]["failed"],
        "texture_formats": r["textures"]["formats"],
        "per_lod": r["per_lod"],
        "drawables": r["drawables"],
        "vertex_declaration_count": len(r["vertex_declarations"]),
        "top_failure_kinds": [(g["kind"], g["count"]) for g in
                              (r["parse_failures_by_kind"] + r["sanity_failures_by_kind"]
                               + r["textures"]["failures_by_kind"])[:15]],
    }
