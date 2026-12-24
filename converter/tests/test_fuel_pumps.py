"""Realism: Fuel pump placements (gta5/fuel_pumps.py) on a synthetic entity array."""
from __future__ import annotations

import json
import math

import numpy as np

from gta5.fuel_pumps import export_pumps, pump_hashes, pumps_from, stations_of, yaw_of
from gta5.hashes import joaat

DT = np.dtype([("archetype", np.uint32), ("ymap", np.int32), ("pos", np.float32, 3), ("rot", np.float32, 4)])


def _q_stored(yaw_deg: float) -> tuple:
    """The stored (inverted) quaternion of a placement turned `yaw_deg` about +Z."""
    h = math.radians(yaw_deg) / 2.0
    return (0.0, 0.0, -math.sin(h), math.cos(h))


def _ents() -> np.ndarray:
    rows = [
        (joaat("prop_gas_pump_1a"), 0, (-70.0, -1760.0, 28.5), _q_stored(50.0)),
        (joaat("prop_gas_pump_1a"), 1, (-70.0, -1760.0, 28.5), _q_stored(50.0)),   # the same spot in another ymap
        (joaat("prop_gas_pump_1b"), 0, (-62.0, -1765.0, 28.5), _q_stored(50.0)),
        (joaat("prop_vintage_pump"), 0, (1700.0, 6420.0, 31.0), _q_stored(-90.0)),
        (joaat("prop_gas_pump_1c"), 9, (500.0, 500.0, 20.0), _q_stored(0.0)),     # an inactive ymap
        (joaat("prop_bench_01a"), 0, (-71.0, -1761.0, 28.5), _q_stored(0.0)),     # not a pump
    ]
    a = np.zeros(len(rows), dtype=DT)
    for i, (h, y, p, q) in enumerate(rows):
        a[i] = (h & 0xFFFFFFFF, y, p, q)
    return a


def test_yaw_of_inverted_quaternion() -> None:
    for y in (0.0, 50.0, -90.0, 170.0):
        assert abs(yaw_of(_q_stored(y)) - y) < 1e-3


def test_pumps_from_filters_and_dedups() -> None:
    p = pumps_from(_ents(), active={0, 1})
    names = [r[4] for r in p]
    assert names.count("prop_gas_pump_1a") == 1
    assert "prop_gas_pump_1b" in names and "prop_vintage_pump" in names
    assert "prop_gas_pump_1c" not in names
    assert all(n in pump_hashes().values() for n in names)
    a = next(r for r in p if r[4] == "prop_gas_pump_1a")
    assert abs(a[3] - 50.0) < 0.01 and a[:3] == [-70.0, -1760.0, 28.5]


def test_stations_group_nearby_pumps() -> None:
    st = stations_of(pumps_from(_ents(), active={0, 1}))
    assert len(st) == 2
    assert sorted(s[3] for s in st) == [1, 2]


def test_export_writes_json(tmp_path) -> None:
    cache = tmp_path / "cache"
    cache.mkdir()
    np.save(cache / "gta5_ymap_entities.npy", _ents())
    (cache / "gta5_active_ymaps.json").write_text(json.dumps({"active": [0, 1]}))
    st = export_pumps(tmp_path / "out", cache)
    assert st["pumps"] == 3 and st["stations"] == 2
    doc = json.loads((tmp_path / "out" / "fuel_pumps.json").read_text())
    assert len(doc["pumps"]) == 3 and len(doc["stations"]) == 2
