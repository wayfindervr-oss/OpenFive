"""World points of the script brains: where the map places them (``python -m gta5.worldpoints``).

A world-point script brain (``REGISTER_WORLD_POINT_SCRIPT_BRAIN(script, activation range, brain set)``, 99 of them
registered by standard_global_init: savegame_bed, the random events re_*, the launchers, the gpb_ / pb_ ambient
peds...) is started by the game when the player comes within its activation range of a world point naming it. The
points are 2d effects of type 13 in the text IPLs ``common.rpf/data/levels/gta5/ambient.ipl``, ``ambient_sd.ipl`` and
``ambient_leeds.ipl`` (their ``2dfx`` section, "IPL generated from SceneXml files"), one row each::

    <parent>, x, y, z, 13, qx, qy, qz, qw, <script name>, <flags>

(GTA world metres; the parent is ``Scene_Root``; the rotation is a quaternion, (0, 0, 0, -1) unrotated). FORMAT:
the column layout read from the rows themselves (every type-13 row names one of the registered scripts); a later
copy of a file in update.rpf would win (none on build 1.0.3889.0). ``ambient_leeds.ipl`` (money round 2, 10-27) holds the 90
strangers-and-freaks and minigame points: every launcher_<character> (Tonya, Maude, Hunting, Josh, Barry, Nigel,
Epsilon...), launcher_Racing (9 street races), launcher_Hunting_Ambient (-1703.17, 4664.09, 22.31: main's restart
point), launcher_carwash, the underwater pickups, ob_sofa_*. ``ambient_mp.ipl`` (AM_MP_*, MP brains only) is not read.

Output (derived from the player's files, gitignored): ``gamedata/script_brains/world_points.json``
``{"points": [{"script": ..., "pos": [x, y, z], "rot": [qx, qy, qz, qw], "flags": n, "src": "ambient.ipl"}, ...]}``.
"""

from __future__ import annotations

import json
from dataclasses import asdict, dataclass
from pathlib import Path

from .paths import REPO_ROOT

WORLD_POINT_2DFX = 13
SOURCES = [("common.rpf", "data/levels/gta5/ambient.ipl"), ("common.rpf", "data/levels/gta5/ambient_sd.ipl"),
           ("common.rpf", "data/levels/gta5/ambient_leeds.ipl")]
OVERRIDES = {"data/levels/gta5/ambient.ipl": ("update/update.rpf", "common/data/levels/gta5/ambient.ipl"),
             "data/levels/gta5/ambient_sd.ipl": ("update/update.rpf", "common/data/levels/gta5/ambient_sd.ipl"),
             "data/levels/gta5/ambient_leeds.ipl": ("update/update.rpf", "common/data/levels/gta5/ambient_leeds.ipl")}
OUT = REPO_ROOT / "gamedata" / "script_brains" / "world_points.json"


@dataclass
class WorldPoint:
    script: str
    pos: tuple[float, float, float]
    rot: tuple[float, float, float, float]
    flags: int
    src: str


def parse_ipl_world_points(text: str, src: str = "") -> list[WorldPoint]:
    """The type-13 rows of a text IPL's ``2dfx`` section."""
    out: list[WorldPoint] = []
    section = ""
    for raw in text.splitlines():
        line = raw.split("#", 1)[0].strip()
        if not line:
            continue
        if "," not in line:
            section = "" if line == "end" else line.lower()
            continue
        if section != "2dfx":
            continue
        f = [x.strip() for x in line.split(",")]
        if len(f) < 10:
            continue
        try:
            kind = int(f[4])
        except ValueError:
            continue
        if kind != WORLD_POINT_2DFX:
            continue
        try:
            pos = (float(f[1]), float(f[2]), float(f[3]))
            rot = (float(f[5]), float(f[6]), float(f[7]), float(f[8]))
            flags = int(f[10]) if len(f) > 10 and f[10].lstrip("-").isdigit() else 0
        except ValueError:
            continue
        out.append(WorldPoint(f[9], pos, rot, flags, src))
    return out


def load_install_world_points() -> list[WorldPoint]:
    from .assets import ArchiveCache

    ac = ArchiveCache()
    pts: list[WorldPoint] = []
    for a, e in SOURCES:
        data = None
        for loc in (OVERRIDES.get(e), (a, e)):
            if loc is None:
                continue
            try:
                data = ac.read(loc)
                break
            except Exception:  # noqa: BLE001
                continue
        if data is None:
            continue
        pts += parse_ipl_world_points(bytes(data).decode("latin-1"), Path(e).name)
    ac.close()
    return pts


def write(points: list[WorldPoint], out: Path = OUT) -> None:
    out.parent.mkdir(parents=True, exist_ok=True)
    out.write_text(json.dumps({"points": [asdict(p) for p in points]}, indent=0), encoding="utf-8")


def main() -> None:
    pts = load_install_world_points()
    write(pts)
    by: dict[str, int] = {}
    for p in pts:
        by[p.script.lower()] = by.get(p.script.lower(), 0) + 1
    print(f"{len(pts)} world points, {len(by)} scripts -> {OUT}")
    print(", ".join(f"{k} {v}" for k, v in sorted(by.items())))


if __name__ == "__main__":
    main()
