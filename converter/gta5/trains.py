"""GTA V trains: tracks and train make-up (common:/data/levels/gta5/).

* ``traintracks.xml``: ``<train_track filename=... trainConfigName=...
  isPingPongTrack stopsAtStations MPstopsAtStations speed brakingDist/>``,
  one per track file, in order (track index = position in this list).
* ``trainsN.dat``: plain text, the point count on the first line, then one
  point per line: ``x y z flag`` (GTA world metres). Flags are kept as read;
  seen values on the metro (trains4) mark station stretches, 0 elsewhere (the
  exact bit meanings are not documented publicly; FORMATS.md lists counts).
* ``trains.xml``: ``<train_config name ... carriage_gap>`` with ``<carriage
  model_name max_peds_per_carriage flip_model_dir do_interior_lights
  carriage_vert_offset repeat_count/>`` children, and ``<train_config_group
  name>`` lists of ``<train_config_ref name/>``.

The update.rpf copies (``common/data/levels/gta5/...``) override the base
ones (common.rpf ``data/levels/gta5/...``) file by file.
"""

from __future__ import annotations

import re
import xml.etree.ElementTree as ET
from dataclasses import dataclass, field

BASE = ("common.rpf", "data/levels/gta5/")
UPDATE = ("update/update.rpf", "common/data/levels/gta5/")


@dataclass
class Track:
    index: int
    filename: str
    config_group: str
    ping_pong: bool
    stops_at_stations: bool
    speed: float
    braking_dist: float
    points: list[tuple[float, float, float, int]] = field(default_factory=list)

    @property
    def length(self) -> float:
        d = 0.0
        for a, b in zip(self.points, self.points[1:]):
            d += ((a[0] - b[0]) ** 2 + (a[1] - b[1]) ** 2 + (a[2] - b[2]) ** 2) ** 0.5
        return d


@dataclass
class Carriage:
    model: str
    max_peds: int
    flip: bool
    interior_lights: bool
    vert_offset: float
    repeat: int


@dataclass
class TrainConfig:
    name: str
    carriage_gap: float
    populate_dist: float
    carriages: list[Carriage]
    no_random_spawn: bool = False       # only scripts create it (14 of the 29 configs)
    announce_stations: bool = False
    doors_beep: bool = False


def _clean(text: str) -> str:
    # the files carry comments and attribute values with spaces around "="
    return re.sub(r"<!--.*?-->", "", text, flags=re.S)


def _b(v: str | None) -> bool:
    return str(v).strip().lower() == "true"


def _f(v: str | None, d: float = 0.0) -> float:
    try:
        return float(str(v).strip())
    except (TypeError, ValueError):
        return d


def parse_tracks_xml(text: str) -> list[Track]:
    root = ET.fromstring(_clean(text).encode("utf-8"))
    out = []
    for i, t in enumerate(root.iter("train_track")):
        fn = t.get("filename", "").strip()
        out.append(Track(i, fn.split("/")[-1], t.get("trainConfigName", "").strip(), _b(t.get("isPingPongTrack")),
                         _b(t.get("stopsAtStations")), _f(t.get("speed"), 8.0), _f(t.get("brakingDist"), 10.0)))
    return out


def parse_track_dat(text: str) -> list[tuple[float, float, float, int]]:
    lines = [ln.split() for ln in text.splitlines() if ln.strip()]
    if not lines:
        return []
    n = int(lines[0][0])
    pts = []
    for p in lines[1:n + 1]:
        pts.append((float(p[0]), float(p[1]), float(p[2]), int(p[3]) if len(p) > 3 else 0))
    return pts


def parse_trains_xml(text: str) -> tuple[dict[str, TrainConfig], dict[str, list[str]]]:
    root = ET.fromstring(_clean(text).encode("utf-8"))
    configs: dict[str, TrainConfig] = {}
    for c in root.iter("train_config"):
        cars = [Carriage(k.get("model_name", "").strip().lower(), int(_f(k.get("max_peds_per_carriage"), 0)),
                         _b(k.get("flip_model_dir")), _b(k.get("do_interior_lights")),
                         _f(k.get("carriage_vert_offset"), 0.0), int(_f(k.get("repeat_count"), 1)))
                for k in c.iter("carriage")]
        name = c.get("name", "").strip()
        configs[name] = TrainConfig(name, _f(c.get("carriage_gap"), 0.1), _f(c.get("populate_train_dist"), 40.0), cars,
                                    _b(c.get("no_random_spawn")), _b(c.get("announce_stations")), _b(c.get("doors_beep")))
    groups = {g.get("name", "").strip(): [r.get("name", "").strip() for r in g.iter("train_config_ref")]
              for g in root.iter("train_config_group")}
    return configs, groups


def load(ac) -> dict:
    """Everything as one JSON-able dict (tracks with points, configs, groups)."""
    def read(name: str) -> str | None:
        for arch, prefix in (UPDATE, BASE):
            try:
                return ac.read((arch, prefix + name)).decode("utf-8", "replace")
            except Exception:  # noqa: BLE001 - not in this archive
                continue
        return None

    tracks = parse_tracks_xml(read("traintracks.xml") or "<x/>")
    for t in tracks:
        t.points = parse_track_dat(read(t.filename) or "")
    configs, groups = parse_trains_xml(read("trains.xml") or "<x/>")
    return {
        "tracks": [{"index": t.index, "file": t.filename, "config_group": t.config_group, "ping_pong": t.ping_pong,
                    "stops_at_stations": t.stops_at_stations, "speed": t.speed, "braking_dist": t.braking_dist,
                    "length": round(t.length, 1), "points": [list(p) for p in t.points]} for t in tracks],
        "configs": {n: {"carriage_gap": c.carriage_gap, "populate_dist": c.populate_dist,
                        "no_random_spawn": c.no_random_spawn, "announce_stations": c.announce_stations,
                        "doors_beep": c.doors_beep, "carriages": [vars(k) for k in c.carriages]}
                    for n, c in configs.items()},
        "groups": groups,
    }
