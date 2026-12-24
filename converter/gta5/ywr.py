"""Waypoint recordings (``update.rpf/x64/levels/gta5/waypointrec.rpf/<name>.ywr``).

A waypoint recording is a route a ped (or a vehicle) was recorded walking or
driving; scripts load it with REQUEST_WAYPOINT_RECORDING and replay it with
TASK_FOLLOW_WAYPOINT_RECORDING / TASK_VEHICLE_FOLLOW_WAYPOINT_RECORDING, or use
it as an assisted-movement route.

Layout (RSC7, resource version 1; the header and the 20-byte point were read
off the data, checked against all 863 files of the install by ``check_route``
and ``survey``; CodeWalker's public YwrFile.cs has the same sizes)::

    0x00  resource file base (vft, page map pointer)
    0x10  u64 0
    0x18  u64 pointer to the points (always 0x50000030)
    0x20  u32 point count (2..509), then 12 zero bytes
    point (0x14 bytes):
    0x00  3 x f32 position (GTA world)
    0x0C  u8  flags  (bit 7: a vehicle route, all points of 120 files; bits 0..6 rare, by route:
                      0x01 / 0x02 on foot escapes, 0x20 a ladder test, 0x40 swims; meaning not named)
    0x0D  u8  0 (3 points in one file differ)
    0x0E  u8  heading, 256 steps per turn, GTA convention (degrees counter-clockwise from +y):
              against the direction to the next point, median error -1.3 deg, 90 % within +-13 deg
    0x0F  u8  speed. On-foot routes: move blend ratio x 64 (64 walk, 128 run, 192 sprint are
              the common values: 1.0 / 2.0 / 3.0, the game's PEDMOVEBLENDRATIO steps).
              Vehicle routes: a speed. Points are ~byte/10 m apart up to a 10 m cap (sampled about every
              0.4 s if the scale is linear). Working hypothesis byte / 4 = m/s (VEHICLE_SPEED_SCALE): the
              most common value 147 -> 36.8 m/s, fanatic2's bike race median 54 / max 69 -> 13.5 / 17 m/s;
              scripts add m/s offsets to the speed native's result (fanatic2: + 4.8). Not confirmed
    0x10  2 x u8, then u16 0: 0 on most routes; equal pairs (0x5F5F, 0xFFFF...) on 54 race /
              vehicle routes (kept raw)

Points are spaced by distance (on foot ~1.75 m whatever the speed), so a route
carries no timing: playback speed comes from the move blend ratio.
"""

from __future__ import annotations

import json
import math
import struct
from dataclasses import dataclass

import numpy as np

from .paths import cache_dir
from .rsc7 import ResourceError

POINT = struct.Struct("<3f8B")
assert POINT.size == 0x14
FLAG_VEHICLE = 0x80
MBR_SCALE = 64.0
VEHICLE_SPEED_SCALE = 0.25  # m/s per speed byte on vehicle routes (hypothesis, see above)


@dataclass
class Route:
    name: str
    position: np.ndarray   # (n, 3) GTA world
    flags: np.ndarray      # (n,) u8
    heading: np.ndarray    # (n,) degrees, GTA convention
    speed: np.ndarray      # (n,) raw byte
    extra: np.ndarray      # (n, 2) u8 (bytes 0x10, 0x11)

    @property
    def vehicle(self) -> bool:
        return bool(len(self.flags)) and bool(np.all(self.flags & FLAG_VEHICLE))

    @property
    def length(self) -> float:
        return float(np.sum(np.linalg.norm(np.diff(self.position, axis=0), axis=1))) if len(self.position) > 1 else 0.0

    def to_rows(self) -> list[list[float]]:
        """Compact rows for the engine: x, y, z, heading, speed byte, flags, extra0, extra1."""
        return [[round(float(p[0]), 3), round(float(p[1]), 3), round(float(p[2]), 3), round(float(h), 2), int(s), int(f),
                 int(e[0]), int(e[1])] for p, h, s, f, e in zip(self.position, self.heading, self.speed, self.flags, self.extra)]


def parse_ywr(res, name: str = "") -> Route:
    """``res``: an RSC7 resource (``rpf.Resource``: ``system`` bytes)."""
    if getattr(res, "version", 1) != 1:
        raise ResourceError(f"ywr version {res.version}, expected 1")
    s = bytes(res.system)
    ptr, count = struct.unpack_from("<QI", s, 0x18)
    if ptr >> 28 != 5 or count == 0:
        raise ResourceError(f"ywr points pointer 0x{ptr:X} count {count}")
    off = ptr & 0x0FFFFFFF
    if off + count * POINT.size > len(s):
        raise ResourceError("ywr points run past the system block")
    rows = [POINT.unpack_from(s, off + i * POINT.size) for i in range(count)]
    a = np.array(rows, dtype=np.float64)
    return Route(name, a[:, 0:3], a[:, 3].astype(np.uint8), a[:, 5] * 360.0 / 256.0, a[:, 6].astype(np.uint8),
                 a[:, 7:9].astype(np.uint8))


def check_route(r: Route) -> dict:
    """Self-consistency (the evidence for the layout): stored heading against the direction of
    travel, point spacing, and the speed values."""
    out: dict = {"points": len(r.position), "vehicle": r.vehicle, "length": round(r.length, 2)}
    d = np.diff(r.position, axis=0)
    step = np.linalg.norm(d[:, :2], axis=1)
    out["spacing_median"] = round(float(np.median(step)), 3) if len(step) else 0.0
    mv = step > 0.3
    if mv.any():
        travel = (np.degrees(np.arctan2(d[mv, 1], d[mv, 0])) - 90.0) % 360.0
        err = (r.heading[1:][mv] - travel + 180.0) % 360.0 - 180.0
        out["heading_err_median"] = round(float(np.median(err)), 2)
        out["heading_err_p90_abs"] = round(float(np.percentile(np.abs(err), 90)), 2)
    out["speeds"] = sorted({int(x) for x in r.speed})[:12]
    return out


def mbr(speed_byte: int) -> float:
    """Move blend ratio of an on-foot point (1 walk, 2 run, 3 sprint)."""
    return speed_byte / MBR_SCALE


class RouteIndex:
    """Lower-case route name -> archive path, for every .ywr in the install (cached)."""

    def __init__(self) -> None:
        path = cache_dir() / "ysc" / "ywr_index.json"
        if path.is_file():
            self.files = json.loads(path.read_text(encoding="utf-8"))
            return
        from .keys import load_keys
        from .paths import gta5_dir
        from .rpf import RpfArchive, find_install_rpfs, walk

        keys = load_keys()
        root = gta5_dir()
        files: dict[str, str] = {}
        for p in find_install_rpfs(root):
            try:
                a = RpfArchive.open(p, keys, str(p.relative_to(root)).replace("\\", "/"))
            except Exception:  # noqa: BLE001
                continue
            for ar in walk(a, on_error=lambda *_x: None):
                for e in ar.files():
                    if e.name.lower().endswith(".ywr"):
                        files.setdefault(e.name.lower()[:-4], f"{ar.path}/{e.name}".replace("\\", "/"))
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(json.dumps(files, indent=0), encoding="utf-8")
        self.files = files

    def locate(self, name: str) -> str | None:
        return self.files.get(name.lower())

    def names(self) -> set[str]:
        return set(self.files)


def script_routes(prog, names: set[str]) -> list[str]:
    """The route names a script refers to: its string literals that name a .ywr (route names are
    distinctive, ``arm1_01``; scripts keep them in statics and pass those to the waypoint natives)."""
    from .ysc_ops import sweep

    found: set[str] = set()
    ins = list(sweep(prog.code))
    for k, i in enumerate(ins):
        if i.name != "STRING" or k == 0:
            continue
        p = ins[k - 1]
        c = p.args[0] if p.args and p.name.startswith("PUSH_CONST") else (
            int(p.name[11:]) if p.name[11:].isdigit() else None)
        if c is None:
            continue
        try:
            st = prog.string_at(c).decode("latin-1").lower()
        except Exception:  # noqa: BLE001
            continue
        if st in names:
            found.add(st)
    return sorted(found)


def heading_vector(deg: float) -> tuple[float, float]:
    """GTA heading -> unit direction (x, y)."""
    r = math.radians(deg)
    return -math.sin(r), math.cos(r)
