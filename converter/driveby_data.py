"""Drive-by data (combat round 10-27: "real drive-by") from the player's install.

    _tools\\py\\Scripts\\python.exe converter\\driveby_data.py   -> gamedata/weapons/driveby.json

``common/data/ai/vehiclelayouts.meta`` (update.rpf, and every active DLC pack's, merged by item name as
gta5.seatclips does):

* ``DrivebyWeaponGroups`` (CDrivebyWeaponGroup): the weapons a drive-by allows, as weapon groups
  (``WeaponGroupNames``: GROUP_PISTOL ...) and single weapons (``WeaponTypeNames``: WEAPON_MICROSMG ...).
* ``VehicleDriveByAnimInfos`` (CVehicleDriveByAnimInfo): a weapon group's clip sets for one seat kind
  (``DriveByClipSet`` third person, ``FirstPersonDriveByClipSet``, ``AltFirstPersonDriveByClipSets`` per weapon,
  ``RestrictedDriveByClipSet``).
* ``VehicleDriveByInfos`` (CVehicleDriveByInfo): a seat's aim limits (Min / MaxAimSweepHeadingAngleDegs, the
  FirstPerson and FirstPersonUnarmed variants, the restricted ones, Min / MaxSmashWindowAngle[FirstPerson]Degs), its
  anim infos and DriveByFlags.
* Each layout's seats (``Seats/Item/SeatAnimInfo`` -> CVehicleSeatAnimInfo ``DriveByInfo``): the drive-by info per seat
  (in seat order; "" when the seat has none).

The models' layouts come from gamedata/ai/seat_clips.json (gta5.seatclips: vehicles.meta ``layout``).
Everything written is derived from the player's files (gitignored).
"""

from __future__ import annotations

import json
import re
import sys
import xml.etree.ElementTree as ET
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

from gta5.paths import REPO_ROOT  # noqa: E402

OUT = REPO_ROOT / "gamedata" / "weapons" / "driveby.json"
ANGLES = ["MinAimSweepHeadingAngleDegs", "MaxAimSweepHeadingAngleDegs",
          "FirstPersonMinAimSweepHeadingAngleDegs", "FirstPersonMaxAimSweepHeadingAngleDegs",
          "FirstPersonUnarmedMinAimSweepHeadingAngleDegs", "FirstPersonUnarmedMaxAimSweepHeadingAngleDegs",
          "MinRestrictedAimSweepHeadingAngleDegs", "MaxRestrictedAimSweepHeadingAngleDegs",
          "MinSmashWindowAngleDegs", "MaxSmashWindowAngleDegs",
          "MinSmashWindowAngleFirstPersonDegs", "MaxSmashWindowAngleFirstPersonDegs"]


def _items(roots: list[ET.Element]) -> dict[str, ET.Element]:
    """Every named item of every top-level list, later files replacing earlier ones."""
    out: dict[str, ET.Element] = {}
    for root in roots:
        for lst in root:
            for it in lst:
                n = it.findtext("Name")
                if n:
                    out[n.strip()] = it
    return out


def _texts(e: ET.Element | None) -> list[str]:
    return [(x.text or "").strip() for x in (e if e is not None else []) if (x.text or "").strip()]


def _num(s: str) -> float:
    """A value as the game's parser reads it (atof: the longest number at the start; one layout has "17.5.000000")."""
    m = re.match(r"\s*[-+]?(\d+(\.\d*)?|\.\d+)([eE][-+]?\d+)?", s)
    return float(m.group(0)) if m else 0.0


def parse(*meta_texts: str) -> dict:
    roots = [ET.fromstring(t) for t in meta_texts]
    groups: dict[str, dict] = {}
    anims: dict[str, dict] = {}
    infos: dict[str, dict] = {}
    for root in roots:
        for it in root.iter("Item"):
            t = it.get("type", "")
            name = (it.findtext("Name") or "").strip()
            if not name:
                continue
            if t == "CDrivebyWeaponGroup":
                groups[name] = {"groups": _texts(it.find("WeaponGroupNames")), "weapons": _texts(it.find("WeaponTypeNames"))}
            elif t == "CVehicleDriveByAnimInfo":
                wg = it.find("WeaponGroup")
                alt = []
                for a in it.find("AltFirstPersonDriveByClipSets") if it.find("AltFirstPersonDriveByClipSets") is not None else []:
                    alt.append({"weapons": _texts(a.find("Weapons")), "clip_set": (a.findtext("ClipSet") or "").strip()})
                anims[name] = {"group": wg.get("ref", "") if wg is not None else "",
                               "clip_set": (it.findtext("DriveByClipSet") or "").strip(),
                               "fp_clip_set": (it.findtext("FirstPersonDriveByClipSet") or "").strip(),
                               "fp_alt": alt,
                               "restricted_clip_set": (it.findtext("RestrictedDriveByClipSet") or "").strip(),
                               "network": (it.findtext("Network") or "").strip()}
            elif t == "CVehicleDriveByInfo":
                d: dict = {}
                for a in ANGLES:
                    e = it.find(a)
                    if e is not None and e.get("value") is not None:
                        d[a] = _num(e.get("value", ""))
                dai = it.find("DriveByAnimInfos")
                d["anim_infos"] = [x.get("ref", "") for x in (dai if dai is not None else []) if x.get("ref")]
                d["flags"] = (it.findtext("DriveByFlags") or "").split()
                infos[name] = d
    items = _items(roots)
    layouts: dict[str, list[str]] = {}
    for name, it in items.items():
        seats = it.find("Seats")
        if seats is None or not seats.findall("Item"):
            continue
        out = []
        for s in seats.findall("Item"):
            sai = s.find("SeatAnimInfo")
            sa = items.get(sai.get("ref", "")) if sai is not None else None
            db = sa.find("DriveByInfo") if sa is not None else None
            out.append(db.get("ref", "") if db is not None and db.get("ref", "") != "NULL" else "")
        layouts[name] = out
    return {"weapon_groups": groups, "anim_infos": anims, "infos": infos, "layouts": layouts}


def main() -> int:
    from gta5.assets import ArchiveCache
    from vehicles import active_files  # type: ignore
    from vehicles_listing import load_listing as veh_listing  # type: ignore

    ac = ArchiveCache()
    files, _st = active_files(ac, veh_listing())
    texts = [ac.read(loc).decode("utf-8", "replace") for kind, loc, _p in files if kind == "layouts"]
    doc = parse(*texts)
    sc = REPO_ROOT / "gamedata" / "ai" / "seat_clips.json"
    doc["models"] = json.loads(sc.read_text()).get("models", {}) if sc.is_file() else {}
    doc["source"] = "update.rpf common/data/ai/vehiclelayouts.meta + the active packs' layouts; gamedata/ai/seat_clips.json models"
    OUT.parent.mkdir(parents=True, exist_ok=True)
    OUT.write_text(json.dumps(doc, indent=1))
    print(f"driveby: {len(doc['weapon_groups'])} weapon groups, {len(doc['anim_infos'])} anim infos, "
          f"{len(doc['infos'])} drive-by infos, {len(doc['layouts'])} layouts -> {OUT}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
