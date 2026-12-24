"""gta5/terrainshadow.py on synthetic data (no install needed)."""

from __future__ import annotations

import math
import struct
import json
import sys
from pathlib import Path

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from gta5 import terrainshadow as ts  # noqa: E402


def test_sun_orbit_matches_the_runtime() -> None:
    # QuestEnvironment.sun_orbit: up at 06:00 / 20:00 on the horizon, 19:00 ~10.9 deg in the west-south-west
    assert abs(ts.sun_orbit(6.0)[1]) < 1e-9
    assert abs(ts.sun_orbit(20.0)[1]) < 1e-9
    d = ts.sun_orbit(19.0)
    assert abs(math.degrees(math.asin(d[1])) - 10.9) < 0.1
    bearing = math.degrees(math.atan2(d[0], -d[2])) % 360.0   # Godot -z = north
    assert 255.0 < bearing < 270.0


def test_ridge_shadows_the_lee_side_only() -> None:
    H = np.zeros((40, 40), np.float32)
    H[:, 10] = 100.0                       # a 100 m wall along z at x cell 10
    sun = np.array([-math.cos(math.radians(10.0)), math.sin(math.radians(10.0)), 0.0])   # from the west, 10 deg
    S = ts.shadow_slice(H, sun)
    reach = 100.0 / math.tan(math.radians(10.0)) / ts.CELL   # ~17.7 cells east of the wall
    assert S[20, 12] > 50.0                 # just east of the wall: deep in its shadow
    assert S[20, 10 + int(reach) + 2] < 0.0  # past the shadow's reach: lit at ground level
    assert S[20, 5] < 0.0                   # the sun side
    assert (S[:, 12] == S[0, 12]).all()     # the same along the wall


def test_sun_down_or_no_caster_is_none() -> None:
    H = np.zeros((8, 8), np.float32)
    assert (ts.shadow_slice(H, np.array([0.0, -0.1, 1.0])) == ts.NONE).all()
    S = ts.shadow_slice(H, ts.sun_orbit(18.0))
    assert (S < 0.0).all()


def test_raster_takes_the_highest_surface() -> None:
    g = np.full((4, 4), -np.inf, np.float32)
    pos = np.array([[0, 5, 0], [128, 5, 0], [0, 5, 128], [10, 20, 10], [20, 20, 10], [10, 20, 20]], np.float32)
    ts._raster(g, 0.0, 0.0, pos, np.array([[0, 1, 2], [3, 4, 5]]))
    assert g[0, 0] == 20.0                  # the small high triangle wins its cell
    assert g[0, 3] == 5.0 and g[3, 0] == 5.0   # the big one fills its whole half
    assert not np.isfinite(g[3, 3])         # outside both


def test_file_roundtrip(tmp_path: Path) -> None:
    head = {"x0": -10.0, "z0": -20.0, "cell": 32.0, "w": 3, "h": 2, "hours": [18.0, 18.25]}
    hb = json.dumps(head).encode()
    data = np.arange(12, dtype=np.float16)
    p = tmp_path / "t.bin"
    p.write_bytes(b"QTSH" + struct.pack("<I", len(hb)) + hb + data.tobytes())
    h, a = ts.read(p)
    assert h["w"] == 3 and a.shape == (2, 2, 3) and float(a[1, 1, 2]) == 11.0
