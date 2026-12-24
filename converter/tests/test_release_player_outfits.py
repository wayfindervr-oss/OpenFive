"""Release 0.1 (12-23): the release's story export gives the three players every drawable, not only the default outfit
(Trevor's prologue mask and jacket were missing: no release step passes export_mission's --variations)."""
import argparse
import importlib.util
import json
from pathlib import Path

import pytest

SRC = Path(__file__).resolve().parents[2] / "release" / "story_assets.py"


def test_players_export_every_drawable(tmp_path, monkeypatch):
    if not SRC.is_file():
        pytest.skip("no release folder")
    spec = importlib.util.spec_from_file_location("story_assets_under_test", SRC)
    sa = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(sa)
    import export_mission
    import gta5.ysc_assets as ya

    j = tmp_path / "assets.json"
    j.write_text(json.dumps({"peds": ["ig_test"]}))
    monkeypatch.setattr(sa, "OUT_JSON", j)
    monkeypatch.setattr(ya, "FileIndex", lambda: None)
    seen = []
    monkeypatch.setattr(export_mission, "export_peds", lambda models, variations, all_players: seen.append((models, all_players)))
    sa.cmd_export(argparse.Namespace(only="peds"))
    models, all_players = seen[0]
    assert models[:3] == ["player_zero", "player_one", "player_two"] and "ig_test" in models
    assert all_players is True
