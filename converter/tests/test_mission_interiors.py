"""mission_interiors.room_boxes on synthetic rooms (no game data)."""

from __future__ import annotations

import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from mission_interiors import room_boxes  # noqa: E402

BIG = 3.4028234663852886e38


def test_portals_extend_a_room_box() -> None:
    rooms = [{"name": "limbo", "bb_min": [-50, -50, 0], "bb_max": [50, 50, 10]},
             {"name": "hall", "bb_min": [0, 0, 0], "bb_max": [10, 4, 3]}]
    portals = [(1, 0, [[20, 1, 0], [20, 1, 3], [20, 3, 3], [20, 3, 0]])]  # the hall's door to outside at x 20
    out = room_boxes(rooms, portals)
    assert out[0]["limbo"] and out[0]["bb_max"] == [50, 50, 10]   # the limbo room keeps its box (no portal growth)
    assert out[1]["bb_min"] == [0, 0, 0] and out[1]["bb_max"] == [20, 4, 3]


def test_an_empty_box_comes_from_its_portals() -> None:
    rooms = [{"name": "limbo", "bb_min": [0, 0, 0], "bb_max": [1, 1, 1]},
             {"name": "corridor", "bb_min": [BIG, BIG, BIG], "bb_max": [-BIG, -BIG, -BIG]}]
    portals = [(1, 0, [[5, 0, 0], [5, 0, 3], [5, 2, 3], [5, 2, 0]]), (2, 1, [[9, 0, 0], [9, 2, 3]])]
    out = room_boxes(rooms, portals)
    assert out[1]["bb_min"] == [5, 0, 0] and out[1]["bb_max"] == [9, 2, 3]


def test_a_room_without_box_or_portals_is_left_out() -> None:
    rooms = [{"name": "limbo", "bb_min": [0, 0, 0], "bb_max": [1, 1, 1]},
             {"name": "lost", "bb_min": [BIG, BIG, BIG], "bb_max": [-BIG, -BIG, -BIG]}]
    assert [r["name"] for r in room_boxes(rooms, [])] == ["limbo"]


def test_one_way_portals_are_not_doorways() -> None:
    rooms = [{"name": "limbo", "bb_min": [0, 0, 0], "bb_max": [1, 1, 1]},
             {"name": "office", "bb_min": [0, 0, 0], "bb_max": [4, 4, 3]}]
    window = (1, 0, [[30, 0, 0], [30, 4, 3]], 9)   # flags 1 | 8: a window onto the street
    door = (1, 0, [[6, 1, 0], [6, 2, 2]], 0)
    out = room_boxes(rooms, [window, door])
    assert out[1]["bb_max"] == [6, 4, 3]
