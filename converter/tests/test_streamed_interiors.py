"""converter/streamed_interiors.py (missions round 28): the script host's index keeps every placement."""

from __future__ import annotations

import json
import sys
from pathlib import Path

import pytest

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

import streamed_interiors as si  # noqa: E402
from gta5.paths import REPO_ROOT  # noqa: E402


def test_no_story_cut_keeps_every_placement() -> None:
    f = si.no_story_cut(None)
    assert f("shr_int") == (False, "")
    assert f("anything") == (False, "")


def test_default_out_is_scripthosts_path() -> None:
    assert si.OUT == REPO_ROOT / "gamedata" / "quest_interiors"


def test_generated_index_has_the_story_interiors() -> None:
    p = si.OUT / "interiors.json"
    if not p.is_file():
        pytest.skip("gamedata/quest_interiors not generated (needs the install)")
    ids = {e["id"] for e in json.loads(p.read_text())["interiors"]}
    assert "v_carshowroom#0" in ids        # a story-layer interior the island pack leaves out
    assert "v_clothesmid#2" in ids         # lester1's clothes store
