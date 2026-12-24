"""converter/script_scenarios.py (missions round 28): the scripts' scenario point tiles (synthetic rows)."""

from __future__ import annotations

import json
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

import script_scenarios as ss  # noqa: E402


def test_tile_names_floor_negative() -> None:
    assert ss.tile_name(162.69, -3115.59) == "t0_-7"
    assert ss.tile_name(-0.5, 0.5) == "t-1_0"


def test_write_tiles_and_index(tmp_path: Path) -> None:
    rows = [["WORLD_HUMAN_SMOKING", 203.67, -3132.5, 4.79], ["WORLD_HUMAN_SECURITY_SHINE_TORCH", 162.69, -3115.59, 4.95],
            ["WORLD_HUMAN_LEANING", 600.0, 10.0, 30.0]]
    rep = ss.write(tmp_path, rows)
    assert rep == {"points": 3, "tiles": 2}
    idx = json.loads((tmp_path / "index.json").read_text())
    assert idx["tile"] == ss.TILE and idx["tiles"] == ["t0_-7", "t1_0"]
    t = json.loads((tmp_path / "t0_-7.json").read_text())["points"]
    assert [r[0] for r in t] == ["WORLD_HUMAN_SMOKING", "WORLD_HUMAN_SECURITY_SHINE_TORCH"]
