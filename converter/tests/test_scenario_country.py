"""Countryside scenario peds (10-31): the base-only regions' people points by scope, appended to the tiles."""

from __future__ import annotations

import sys
from pathlib import Path

import pytest

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from gta5 import population as pop  # noqa: E402
from gta5.popexport import (add_model_sets, add_scenario_rows, base_only_region_names,  # noqa: E402
                            scope_region_points)


class _PD:
    """The part of PopData the scope reads: the popzone boxes."""

    def __init__(self) -> None:
        self.zones = [
            pop.ZoneBox("SANDY", (0.0, 0.0, -100.0), (100.0, 100.0, 500.0), "Sandy"),        # county
            pop.ZoneBox("HAWICK", (200.0, 0.0, -100.0), (300.0, 100.0, 500.0), "Hawick"),    # city
            pop.ZoneBox("OCEANA", (-1000.0, -1000.0, -100.0), (1000.0, 1000.0, 500.0), "Oceana"),  # the sea, all over
        ]


def _pt(x: float, y: float) -> pop.ScenarioPoint:
    return pop.ScenarioPoint(1, (x, y, 0.0), 0.0, 0, 0, 0, 0, 0, 0, 0)


def test_country_keeps_county_points_and_the_sea_by_vote() -> None:
    pd = _PD()
    county, city, sea = _pt(50, 50), _pt(250, 50), _pt(500, 500)
    # a county region: its county point and its sea point; never a city one
    got = scope_region_points(pd, [county, _pt(60, 60), city, sea], "country")
    assert got == [county, got[1], sea] and got[1].pos[:2] == (60, 60)
    # a city region: only its county points
    assert scope_region_points(pd, [city, _pt(260, 60), county, sea], "country") == [county]


def test_all_and_update_scopes() -> None:
    pd = _PD()
    pts = [_pt(50, 50), _pt(250, 50)]
    assert scope_region_points(pd, pts, "all") == pts
    assert scope_region_points(pd, pts, "update") == []
    with pytest.raises(ValueError):
        scope_region_points(pd, pts, "town")


def test_rows_appended_after_the_tiles_own() -> None:
    own = [["WORLD_HUMAN_SMOKING", 1.0, 2.0, 3.0, 0.0, 0, 0, 0, "", "region", 0]]
    tile = {"roads": {"nodes": [1]}, "scenarios": [list(r) for r in own]}
    new = [["WORLD_HUMAN_SMOKING", 1.04, 2.0, 3.0, 0.5, 0, 0, 0, "", "region", 0],   # same point (dm): skipped
           ["WORLD_HUMAN_DRINKING", 10.0, 2.0, 3.0, 0.0, 7, 11, 0, "FARMER", "region", 0],
           ["WORLD_HUMAN_DRINKING", 10.0, 2.0, 3.0, 0.0, 7, 11, 0, "FARMER", "region", 0]]
    assert add_scenario_rows(tile, new) == 1
    assert tile["scenarios"][:1] == own and tile["scenarios"][1] == new[1]
    assert tile["roads"] == {"nodes": [1]}


def test_model_sets_added_once() -> None:
    doc = {"ped_model_sets": {"MIGRANT": ["a_m_m_farmer_01"]}}
    rows = [["X", 0, 0, 0, 0, 0, 0, 0, "FARMER", "region", 0], ["X", 0, 0, 0, 0, 0, 0, 0, "MIGRANT", "region", 0],
            ["X", 0, 0, 0, 0, 0, 0, 0, "", "region", 0], ["X", 0, 0, 0, 0, 0, 0, 0, "FARMER", "region", 0]]
    got = add_model_sets(doc, rows, {"FARMER": [("A_M_M_Farmer_01", 1.0)]})
    assert got == ["FARMER"]
    assert doc["ped_model_sets"]["FARMER"] == ["a_m_m_farmer_01"]
    assert doc["ped_model_sets"]["MIGRANT"] == ["a_m_m_farmer_01"]


def test_base_only_names() -> None:
    listing = {"meta": [
        ["x64a.rpf", "levels/gta5/scenario/mountchiliad.ymt", 0, 0],
        ["x64a.rpf", "levels/gta5/scenario/vinewood.ymt", 0, 0],
        ["update/update.rpf", "x64/levels/gta5/scenario/vinewood.ymt", 0, 0],
    ]}
    assert base_only_region_names(listing) == {"mountchiliad.ymt"}
