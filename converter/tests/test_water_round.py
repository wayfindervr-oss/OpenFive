"""Water round 10-27: collision-only sub-chunks for the squares with static bounds and nothing drawn, and the swim
data reader (synthetic data only)."""

from __future__ import annotations

import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

import build_quest_pack as q  # noqa: E402
import swim_data as sd  # noqa: E402


def _sub(i: int, gx: int, gy: int) -> dict:
    return {"id": i, "cell": 0, "aabb": [[0, 0, 0], [1, 1, 1]], "grid": [gx, gy], "pbox": None, "core": "u0",
            "variants": ["u0"] * 8, "timed": [], "sets": [], "collision": None}


def _box(mn: tuple, mx: tuple) -> list:
    return [["x.rpf", "b.ybn"], list(mn), list(mx)]


def test_squares_without_sub():
    subs = [_sub(0, 0, 0)]
    # one box over squares (0,0) .. (1,0): (0,0) has a sub-chunk, (1,0) does not
    boxes = [_box((10.0, 10.0, -20.0), (100.0, 50.0, 5.0))]
    assert q.collision_only_squares(subs, boxes, 64.0, None) == [(1, 0)]


def test_margin_and_rect():
    subs: list = []
    # a box ending 0.5 m short of x = 64 still reaches the next square within the stages' 1 m margin
    boxes = [_box((0.5, 0.5, 0.0), (63.5, 63.0, 1.0))]
    sq = q.collision_only_squares(subs, boxes, 64.0, None)
    assert (0, 0) in sq and (1, 0) in sq and (-1, -1) in sq
    # outside the pack's rect: none
    assert q.collision_only_squares(subs, boxes, 64.0, [1000.0, 1000.0, 2000.0, 2000.0]) == []


def test_add_is_idempotent():
    man = {"subs": [_sub(0, 0, 0), _sub(1, 0, 0)], "rect": [-500.0, -500.0, 500.0, 500.0]}
    boxes = [_box((70.0, 5.0, -30.0), (120.0, 60.0, 0.0))]
    assert q.add_collision_only_subs(man, boxes) == 1
    s = man["subs"][-1]
    assert s["col_only"] and s["id"] == 2 and s["grid"] == [1, 0] and s["aabb"] is None and s["core"] is None
    assert s["variants"] == [None] * 8
    # again: the earlier collision-only sub-chunk is replaced, not doubled
    assert q.add_collision_only_subs(man, boxes) == 1
    assert len(man["subs"]) == 3


def test_task_data_depth_offset():
    xml = b"""<?xml version="1.0" encoding="UTF-8"?>
<CTaskDataInfoManager><aTaskData>
<Item type="CTaskDataInfo"><Name>STANDARD_PED</Name><SurfaceSwimmingDepthOffset value="0.900000" /></Item>
<Item type="CTaskDataInfo"><Name>Fish</Name><SurfaceSwimmingDepthOffset value="0.500000" /></Item>
</aTaskData></CTaskDataInfoManager>"""
    assert sd.parse_task_data(xml) == {"STANDARD_PED": {"SurfaceSwimmingDepthOffset": 0.9},
                                       "Fish": {"SurfaceSwimmingDepthOffset": 0.5}}
