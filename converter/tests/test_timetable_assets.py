"""converter/timetable_assets.py on synthetic harness output (no game data)."""

from __future__ import annotations

import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from timetable_assets import parse_gaps, story_list  # noqa: E402


def test_parse_gaps_merges_runs():
    a = 'f 1 x\ngaps: { "model: 0x00000001": 3, "clip dictionary: d@a": 2 }\nplayer stats {}'
    b = 'gaps: { "model: 0x00000001": 1, "speech: s/T": 1 }'
    assert parse_gaps([a, b]) == {"model: 0x00000001": 4, "clip dictionary: d@a": 2, "speech: s/T": 1}


def test_story_list_kinds_and_static():
    located = {"ped models": {"ped_a": "x.rpf/ped_a.yft", "ped_gone": None}, "prop models": {"prop_a": "y.rpf/prop_a.ydr"},
               "vehicle models": {}, "clip dictionaries": {"d@a": "z.rpf/d@a.ycd"}, "vehicle recordings": {}}
    static = [{"ped models": {"ped_b": "x.rpf/ped_b.yft"}, "clip dictionaries": {"d@b": "z.rpf/d@b.ycd", "null": None},
               "prop models": {"prop_lib": "y.rpf/prop_lib.ydr"}}]
    doc = story_list(located, static)
    assert doc["peds"] == ["ped_a", "ped_b"]
    assert doc["props"] == ["prop_a"]  # a script's static props (library tables) are not added
    assert doc["anims"] == ["d@a", "d@b"]
    assert doc["vehicles"] == [] and doc["recordings"] == []


def test_story_list_static_props_from_ambient_scripts():
    doc = story_list({}, [], [{"prop models": {"prop_golf_ball": "v.rpf/prop_golf_ball.ydr", "gone": None}}])
    assert doc["props"] == ["prop_golf_ball"]
