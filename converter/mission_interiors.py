"""The rooms of the interiors the story scripts test the player against (missions round 23).

    _tools\\py\\Scripts\\python.exe converter\\mission_interiors.py v_faceoffice [v_other ...]
        -> gamedata/script_brains/mission_interiors.json

Missions ask GET_INTERIOR_FROM_ENTITY(player) == GET_INTERIOR_AT_COORDS_WITH_TYPE(x, y, z, "<mlo>") to know whether the
player is inside a building (lester1: Lifeinvader's office, v_faceoffice, "cover blown" when inside too early, a fail
when outside later). An interior the world pack does not carry (v_faceoffice is placed by a script-requested IPL, not
in the baked map) left the host guessing (headless: within 30 m of the named point, which takes in the street outside
the door). This writes each named MLO's placements (every YMAP, active or not: CMloInstanceDef position and stored
rotation) and its rooms' boxes (CMloRoomDef bbMin / bbMax in the interior's frame, limbo room 0 marked) so the host can
test a point against the rooms themselves (ScriptHost.interior_at, scripts/script_vm/mission_interiors.gd).

Everything written is derived from the player's files and stays in the gitignored gamedata/.
"""

from __future__ import annotations

import json
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

from gta5.hashes import joaat  # noqa: E402
from gta5.paths import REPO_ROOT  # noqa: E402

OUT = REPO_ROOT / "gamedata" / "script_brains" / "mission_interiors.json"


def placements(ms, arch_hash: int) -> list[dict]:
    """Every placement of an MLO archetype in any YMAP (the map index's entities; mlo flag)."""
    import numpy as np
    out = []
    sel = np.nonzero((ms.ents["archetype"] == arch_hash) & ms.ents["mlo"])[0]
    for k in sel:
        e = ms.ents[k]
        yi = int(e["ymap"])
        if any(abs(p["pos"][0] - float(e["pos"][0])) < 0.01 and abs(p["pos"][1] - float(e["pos"][1])) < 0.01 for p in out):
            continue   # the same placement listed again (the map index keeps a YMAP's copies)
        out.append({"ymap": ms.ymaps[yi]["name"] if 0 <= yi < len(ms.ymaps) else "",
                    "pos": [round(float(x), 3) for x in e["pos"]], "rot": [float(x) for x in e["rot"]]})
    return out


def portal_corners(ms, arch_hash: int) -> list[tuple[int, int, list, int]]:
    """(room from, room to, four corners, flags) of each portal of an MLO archetype (CMloPortalDef, interior frame)."""
    from gta5.meta import ArrayRef, Meta, Pso, is_pso
    from interiors import _f
    a = ms.idx.archetypes.get(arch_hash)
    r = ms.ac.read(tuple(a["ytyp"]))
    c = Pso(r) if isinstance(r, (bytes, bytearray)) and is_pso(r) else Meta(r.system, r.graphics)
    out = []
    for sv in c.array(c.root().values["archetypes"]):
        nm = sv.values.get("name")
        if (joaat(nm) if isinstance(nm, str) else nm) != arch_hash:
            continue
        pv = _f(sv, "portals")
        for pt in (c.array(pv) if isinstance(pv, ArrayRef) else []):
            cs = _f(pt, "corners")
            cs = c.array(cs) if isinstance(cs, ArrayRef) else cs
            out.append((int(_f(pt, "roomFrom", -1)), int(_f(pt, "roomTo", -1)),
                        [[float(v) for v in list(p)[:3]] for p in (cs or [])], int(_f(pt, "flags", 0))))
    return out


def room_boxes(rooms: list[dict], portals: list) -> list[dict]:
    """Each room's box: its bbMin / bbMax (when valid) joined with the corners of its portals. The game places an
    entity in a room by the portals it crosses, not by the boxes; some rooms' boxes are empty (FLT_MAX: v_faceoffice's
    GtaMloRoom012) or leave out the corridor a portal opens into (its rear door's corridor, room 7, has portals at
    x 14 / 26 / 34.8 and a box ending at 12.7), so the doorways bound the room too (INFERRED stand-in). One-way portals
    (flags bit 0: v_faceoffice's windows onto the street, flags 1 / 9) are not doorways and are left out."""
    out = []
    for i, r in enumerate(rooms):
        lo = [float(x) for x in r["bb_min"]]
        hi = [float(x) for x in r["bb_max"]]
        if any(lo[k] > hi[k] for k in range(3)):
            lo, hi = [1e30] * 3, [-1e30] * 3
        if i != 0:
            for fr, to, cs, *fl in portals:
                if i in (fr, to) and not (fl and fl[0] & 1):
                    for p in cs:
                        lo = [min(lo[k], p[k]) for k in range(3)]
                        hi = [max(hi[k], p[k]) for k in range(3)]
        if lo[0] > hi[0]:
            continue
        out.append({"name": r["name"], "bb_min": [round(x, 3) for x in lo], "bb_max": [round(x, 3) for x in hi],
                    "limbo": i == 0})
    return out


def entry(ms, name: str) -> dict | None:
    from interiors import mlo_details
    h = joaat(name.lower())
    d = mlo_details(ms.ac, ms.idx, h)
    if d is None:
        return None
    rooms = room_boxes(d["rooms"], portal_corners(ms, h))
    return {"name": name.lower(), "rooms": rooms, "placements": placements(ms, h)}


def main(argv: list[str]) -> int:
    import build_scene as bs
    names = [a for a in argv if not a.startswith("-")]
    if not names:
        raise SystemExit(__doc__)
    ms = bs.MapState()
    doc = json.loads(OUT.read_text()) if OUT.is_file() else {"interiors": {}}
    for nm in names:
        e = entry(ms, nm)
        if e is None:
            print(f"  {nm}: no MLO archetype of that name")
            continue
        doc["interiors"][e["name"]] = e
        print(f"  {nm}: {len(e['rooms'])} rooms, {len(e['placements'])} placements "
              + ", ".join(f"{p['ymap']} {p['pos']}" for p in e["placements"][:4]))
    OUT.parent.mkdir(parents=True, exist_ok=True)
    OUT.write_text(json.dumps(doc, indent=1))
    print(f"-> {OUT}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
