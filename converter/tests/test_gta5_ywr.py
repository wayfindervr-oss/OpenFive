"""Waypoint recordings (gta5/ywr.py) on synthetic resources; the install check skips without data."""

from __future__ import annotations

import math
import struct
from dataclasses import dataclass

import numpy as np
import pytest

from gta5.rsc7 import ResourceError
from gta5.ywr import POINT, check_route, heading_vector, mbr, parse_ywr


@dataclass
class _Res:
    system: bytes
    version: int = 1


def _ywr(points: list[tuple[float, float, float, int, int, int]]) -> _Res:
    """points: (x, y, z, flags, heading byte, speed byte)."""
    head = bytearray(0x30)
    struct.pack_into("<QI", head, 0x18, 0x50000030, len(points))
    body = b"".join(POINT.pack(x, y, z, f, 0, h, s, 0, 0, 0, 0) for x, y, z, f, h, s in points)
    return _Res(bytes(head) + body + bytes(16))


def test_parse_walk_north_east() -> None:
    # walking along +x+y (north-east): GTA heading 315 deg = byte 224
    pts = [(10.0 + i, 20.0 + i, 5.0, 0, 224, 64) for i in range(5)]
    r = parse_ywr(_ywr(pts), "t")
    assert r.position.shape == (5, 3)
    assert np.allclose(r.position[2], [12.0, 22.0, 5.0])
    assert r.heading[0] == pytest.approx(315.0)
    assert not r.vehicle
    assert r.length == pytest.approx(4 * math.sqrt(2), rel=1e-6)
    c = check_route(r)
    assert abs(c["heading_err_median"]) < 1e-3
    assert c["points"] == 5 and c["speeds"] == [64]
    assert mbr(64) == 1.0 and mbr(128) == 2.0 and mbr(192) == 3.0


def test_vehicle_flag_and_rows() -> None:
    r = parse_ywr(_ywr([(0, 0, 0, 0x80, 0, 40), (0, 4, 0, 0x80, 0, 42)]), "v")
    assert r.vehicle
    assert r.to_rows()[1] == [0.0, 4.0, 0.0, 0.0, 42, 128, 0, 0]


def test_heading_vector() -> None:
    x, y = heading_vector(90.0)  # GTA: 90 deg is west
    assert x == pytest.approx(-1.0) and y == pytest.approx(0.0, abs=1e-9)


def test_rejects_bad_pointer() -> None:
    res = _ywr([(0, 0, 0, 0, 0, 64)])
    b = bytearray(res.system)
    struct.pack_into("<Q", b, 0x18, 0x30)
    with pytest.raises(ResourceError):
        parse_ywr(_Res(bytes(b)))


def test_install_routes() -> None:
    """armenian1's first route from the install (skips without the install or keys)."""
    try:
        from gta5.assets import ArchiveCache
        from gta5.ywr import RouteIndex

        loc = RouteIndex().locate("arm1_01")
    except Exception as ex:  # noqa: BLE001
        pytest.skip(f"no install: {ex}")
    if not loc:
        pytest.skip("arm1_01 not in the install")
    arch, entry = loc.rsplit("/", 1)
    try:
        data = ArchiveCache().read((arch, entry))
    except FileNotFoundError as ex:  # the cached route index can outlive the install
        pytest.skip(f"no install: {ex}")
    r = parse_ywr(data, "arm1_01")
    c = check_route(r)
    assert c["points"] > 5 and not r.vehicle
    assert abs(c["heading_err_median"]) < 10.0
