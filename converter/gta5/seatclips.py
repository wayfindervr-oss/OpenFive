"""Every seat's sitting clip, per vehicle layout, as the game picks it.

``vehicles.meta`` gives a model's ``layout``; ``common/data/ai/vehiclelayouts.meta`` has the layout's
``Seats`` (each ``SeatAnimInfo`` -> ``CVehicleSeatAnimInfo`` -> ``InsideClipSetMap`` ->
``CClipSetMap``'s first ``ClipSetId``) and the clip set resolves through ``clip_sets.ymt`` to a clip
dictionary, whose ``sit`` clip is the seated pose (the popexport driver lookup, for all seats).

``python -m gta5.seatclips [model ...]`` (default: the exported vehicles, gamedata/vehicles) writes
``gamedata/ai/seat_clips.json`` ``{"layouts": {layout: [{"seat": i, "dict": d, "clip": "sit",
"clip_set": s}]}, "models": {model: layout}}`` and exports the dictionaries to gamedata/anims.
"""

from __future__ import annotations

import json
import os
import sys
import xml.etree.ElementTree as ET
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[2]


def layout_seat_clipsets(*meta_texts: str) -> dict[str, list[str]]:
    """layout name -> the clip set id of each seat (in seat order; "" when a seat has none). Several
    vehiclelayouts files (the base one, then the DLC packs' in mount order) are merged by item name first:
    a pack's layout refers to the base file's seat infos and clip set maps."""
    items = {}
    for meta_text in meta_texts:
        root = ET.fromstring(meta_text)
        for lst in root:
            for it in lst:
                n = it.findtext("Name")
                if n:
                    items[n.strip()] = it
    out = {}
    for name, it in items.items():
        seats = it.findall("Seats/Item")
        if not seats or it.find("Seats") is None:
            continue
        ids = []
        for s in seats:
            sai = s.find("SeatAnimInfo")
            sa = items.get(sai.get("ref", "")) if sai is not None else None
            icm = sa.find("InsideClipSetMap") if sa is not None else None
            cm = items.get(icm.get("ref", "")) if icm is not None else None
            cs = cm.findtext("Maps/Item/ClipSetId") if cm is not None else None
            ids.append(cs.strip() if cs else "")
        out[name] = ids
    return out


def _map_first_clipset(items: dict, ref: str | None) -> str:
    cm = items.get(ref or "")
    cs = cm.findtext("Maps/Item/ClipSetId") if cm is not None else None
    return cs.strip() if cs else ""


def layout_entry_clipsets(*meta_texts: str, seat: int = 0) -> dict[str, dict]:
    """layout name -> the driver seat's entry point (vehicles round 10-26, the animated entry / exit for every class):
    the first of the layout's ``EntryPoints`` whose ``CVehicleEntryPointInfo`` lists the layout's first seat in
    ``AccessableSeats``, its anim info (``CVehicleEntryPointAnimInfo``): ``EntryClipSetMap`` / ``ExitClipSetMap`` /
    ``CommonClipSetMap`` -> each ``CClipSetMap``'s first ``ClipSetId``; the door bone and the side.
    ``{"entry": clip set, "exit": ..., "common": ..., "door": bone ("" none), "side": "SIDE_LEFT" ...}``.
    ``seat``: the layout's seat whose entry point is wanted (police arrival round 11-04: 1, the front passenger's, for
    the officers getting out on that side); a layout with fewer seats is left out."""
    items = {}
    for meta_text in meta_texts:
        root = ET.fromstring(meta_text)
        for lst in root:
            for it in lst:
                n = it.findtext("Name")
                if n:
                    items[n.strip()] = it
    out = {}
    for name, it in items.items():
        seats = it.findall("Seats/Item")
        eps = it.findall("EntryPoints/Item")
        if len(seats) <= seat or not eps:
            continue
        seat0 = (seats[seat].find("SeatInfo").get("ref", "") if seats[seat].find("SeatInfo") is not None else "")
        for ep in eps:
            epi = items.get(ep.find("EntryPointInfo").get("ref", "")) if ep.find("EntryPointInfo") is not None else None
            epa = items.get(ep.find("EntryPointAnimInfo").get("ref", "")) if ep.find("EntryPointAnimInfo") is not None else None
            if epi is None or epa is None:
                continue
            acc = [s.get("ref", "") for s in epi.findall("AccessableSeats/Item")]
            if seat0 and seat0 not in acc:
                continue
            out[name] = {
                "entry": _map_first_clipset(items, (epa.find("EntryClipSetMap").get("ref") if epa.find("EntryClipSetMap") is not None else "")),
                "exit": _map_first_clipset(items, (epa.find("ExitClipSetMap").get("ref") if epa.find("ExitClipSetMap") is not None else "")),
                "common": _map_first_clipset(items, (epa.find("CommonClipSetMap").get("ref") if epa.find("CommonClipSetMap") is not None else "")),
                "door": (epi.findtext("DoorBoneName") or "").strip(),
                "side": (epi.findtext("VehicleSide") or "").strip(),
            }
            break
    return out


def _items_of(*meta_texts: str) -> dict:
    items = {}
    for meta_text in meta_texts:
        root = ET.fromstring(meta_text)
        for lst in root:
            for it in lst:
                n = it.findtext("Name")
                if n:
                    items[n.strip()] = it
    return items


def layout_entry_points(*meta_texts: str) -> dict[str, list[dict]]:
    """Boats round 2 (11-05): every entry point of every layout, in the layout's order (the driver's alone was read
    before, so a boat's right side had no clips): ``[{"name", "side", "seats": [seat indexes it reaches],
    "flags": EntryPointFlags (the anim info's), "entry_set" / "exit_set" / "common_set": the clip set maps' first ids,
    "translation": EntryTranslation (x, y, z) or None}]``. ``AccessableSeats`` children are ``Item`` or ``Seat``
    (both appear in the base file: ENTRY_POINT_BOAT_JETMAX_FRONTCLIMB_LEFT lists two ``Seat``s)."""
    items = _items_of(*meta_texts)
    out: dict[str, list[dict]] = {}
    for name, it in items.items():
        seats = it.findall("Seats/Item")
        eps = it.findall("EntryPoints/Item")
        if not seats or not eps:
            continue
        seat_refs = [(s.find("SeatInfo").get("ref", "") if s.find("SeatInfo") is not None else "") for s in seats]
        lst = []
        for ep in eps:
            epi = items.get(ep.find("EntryPointInfo").get("ref", "")) if ep.find("EntryPointInfo") is not None else None
            epa = items.get(ep.find("EntryPointAnimInfo").get("ref", "")) if ep.find("EntryPointAnimInfo") is not None else None
            if epi is None or epa is None:
                continue
            acc = [s.get("ref", "") for s in epi.findall("AccessableSeats/*")]
            tr = epa.find("EntryTranslation")
            lst.append({
                "name": (epi.findtext("Name") or "").strip(),
                "side": (epi.findtext("VehicleSide") or "").strip(),
                "seats": [seat_refs.index(a) for a in acc if a in seat_refs],
                "flags": (epa.findtext("EntryPointFlags") or "").split(),
                "entry_set": _map_first_clipset(items, epa.find("EntryClipSetMap").get("ref") if epa.find("EntryClipSetMap") is not None else ""),
                "exit_set": _map_first_clipset(items, epa.find("ExitClipSetMap").get("ref") if epa.find("ExitClipSetMap") is not None else ""),
                "common_set": _map_first_clipset(items, epa.find("CommonClipSetMap").get("ref") if epa.find("CommonClipSetMap") is not None else ""),
                "translation": [float(tr.get(k, "0")) for k in ("x", "y", "z")] if tr is not None else None,
            })
        out[name] = lst
    return out


def is_boat_layout(name: str) -> bool:
    """The layouts whose every entry point is exported (boats round 2): the boats' (LAYOUT_BOAT_*, the DLC boats'
    LAYOUT_BOAT_DINGHY5 ...), not the submersibles' (their hatch is one entry point already exported)."""
    return name.startswith("LAYOUT_BOAT_") and "SUBMERSIBLE" not in name


def dict_fallbacks(clipsets: dict, dict_names: dict[int, str], set_names: list[str],
                   joaat_fn=None, max_hops: int = 8) -> dict[str, list[str]]:
    """Boats round 11-04: each clip set's dictionary -> the dictionaries of its fallbackId chain (clip_sets.ymt), in
    the game's search order (a clip missing from a set is looked up in its fallback: veh@boat@tropic@fds@base holds no
    sit clip and falls back to veh@boat@speed@fds@base). ``clipsets``: hash -> object with ``dictionary`` and
    ``fallback`` hashes; ``dict_names``: dictionary hash -> name. Only sets with a non-empty chain are listed."""
    if joaat_fn is None:
        from .hashes import joaat as joaat_fn  # type: ignore
    out: dict[str, list[str]] = {}
    for name in set_names:
        cs = clipsets.get(joaat_fn(name))
        if cs is None or cs.dictionary not in dict_names:
            continue
        own = dict_names[cs.dictionary]
        chain: list[str] = []
        h, hops = cs.fallback, 0
        while h and h in clipsets and hops < max_hops:
            d = dict_names.get(clipsets[h].dictionary)
            if d and d != own and d not in chain:
                chain.append(d)
            h, hops = clipsets[h].fallback, hops + 1
        if chain:
            out[own] = chain
    return out


def main(argv: list[str]) -> int:
    from .paths import cache_dir
    os.environ.setdefault("QUESTCITY_CACHE", str(cache_dir()))
    sys.path.insert(0, str(REPO_ROOT / "converter"))
    from pop_listing import load_listing  # type: ignore

    from .assets import ArchiveCache
    from .popexport import PopData

    ac = ArchiveCache()
    pd = PopData(ac, load_listing())
    # the base vehiclelayouts.meta and every active pack's (LAYOUT_STD_BLISTA2, LAYOUT_LOW_FURORE, LAYOUT_BIKE_CHOPPER
    # ... of the DLC models: before 10-26 only the base file, so those models had no seat clips)
    from vehicles import active_files  # type: ignore
    from vehicles_listing import load_listing as veh_listing  # type: ignore

    files, _st = active_files(ac, veh_listing())
    texts = [ac.read(loc).decode("utf-8", "replace") for kind, loc, _p in files if kind == "layouts"]
    layouts = layout_seat_clipsets(*texts)
    entries = layout_entry_clipsets(*texts)
    entries_ps = layout_entry_clipsets(*texts, seat=1)
    vdir = REPO_ROOT / "gamedata" / "vehicles"
    models = argv or sorted(p.name for p in vdir.iterdir() if (p / "vehicle.json").is_file())
    used: dict[str, list] = {}
    model_layout = {}
    for m in models:
        vj = vdir / m / "vehicle.json"
        if not vj.is_file():
            continue
        lay = json.loads(vj.read_text()).get("vehicle", {}).get("layout", "")
        if not lay or lay not in layouts:
            continue
        model_layout[m] = lay
        if lay in used:
            continue
        seats = []
        for i, cs in enumerate(layouts[lay]):
            r = pd.clip_of_set(cs) if cs else None
            if r:
                seats.append({"seat": i, "dict": r[0], "clip": "sit", "clip_set": cs})
        used[lay] = seats
    # the driver's entry point's clip dictionaries (vehicles round 10-26); the front passenger's (police arrival round
    # 11-04: the officers in the passenger seat get out through their own door with their own clips)
    def resolve(src: dict[str, dict]) -> dict[str, dict]:
        res: dict[str, dict] = {}
        for lay in used:
            e = src.get(lay)
            if not e:
                continue
            d = {"door": e["door"], "side": e["side"]}
            for k in ("entry", "exit", "common"):
                r = pd.clip_of_set(e[k]) if e[k] else None
                if r:
                    d[k] = r[0]
                    d[k + "_set"] = e[k]
            res[lay] = d
        return res

    entry_out = resolve(entries)
    entry_ps_out = resolve(entries_ps)
    all_entries = list(entry_out.values()) + list(entry_ps_out.values())
    # boats round 2 (11-05): every entry point of the boat layouts (the right side's @ps sets, the passenger seats,
    # the rear / climb points), each clip set resolved to its dictionary
    all_eps = layout_entry_points(*texts)
    eps_out: dict[str, list[dict]] = {}
    for lay in used:
        if not is_boat_layout(lay):
            continue
        lst = []
        for ep in all_eps.get(lay, []):
            d = dict(ep)
            for k in ("entry", "exit", "common"):
                r = pd.clip_of_set(ep[k + "_set"]) if ep[k + "_set"] else None
                if r:
                    d[k] = r[0]
            lst.append(d)
        eps_out[lay] = lst
    # the clip sets' fallback chains (boats round 11-04: VehicleDriver.dict_chain)
    set_names = sorted({s["clip_set"] for seats in used.values() for s in seats}
                       | {e[k + "_set"] for e in all_entries for k in ("entry", "exit", "common") if k + "_set" in e}
                       | {ep[k + "_set"] for lst in eps_out.values() for ep in lst for k in ("entry", "exit", "common") if ep[k + "_set"]})
    fallbacks = dict_fallbacks(pd.clipsets, {h: v[2] for h, v in pd.ycd.items()}, set_names)
    out = Path(os.environ.get("QC_SEAT_CLIPS_OUT", str(REPO_ROOT / "gamedata" / "ai" / "seat_clips.json")))
    out.parent.mkdir(parents=True, exist_ok=True)
    out.write_text(json.dumps({"layouts": used, "models": model_layout, "entry": entry_out, "entry_ps": entry_ps_out,
                               "fallbacks": fallbacks, "entry_points": eps_out}, indent=1))
    dicts = sorted({s["dict"] for seats in used.values() for s in seats}
                   | {e[k] for e in all_entries for k in ("entry", "exit", "common") if k in e}
                   | {ep[k] for lst in eps_out.values() for ep in lst for k in ("entry", "exit", "common") if k in ep}
                   | {d for ch in fallbacks.values() for d in ch})
    print(f"  driver entry points: {len(entry_out)} layouts, "
          f"{len({e[k] for e in entry_out.values() for k in ('entry', 'exit', 'common') if k in e})} entry / exit dictionaries")
    print(f"{len(model_layout)} models, {len(used)} layouts, {len(dicts)} seat clip dictionaries -> {out}")
    # the dictionaries' clips (export_mission's clip export: names -> locations from the ycd listing)
    import export_mission as em  # type: ignore

    locs = {}
    for d in dicts:
        hit = [v for v in pd.ycd.values() if v[2] == d]
        if hit:
            a, e = hit[0][1]
            locs[d] = f"{a}/{e}"
    em.export_clips(locs)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
