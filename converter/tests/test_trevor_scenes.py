"""trevor_scenes.py on synthetic runs, lists and a synthetic pack (no game data)."""

from __future__ import annotations

import struct
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

import trevor_scenes as ts  # noqa: E402


def test_scene_range() -> None:
    assert ts.scene_range("231-233,250") == [231, 232, 233, 250]


def test_merge_union_lacking() -> None:
    runs = [{"peds": ["a"], "anims": ["switch@x"], "gaps": {"model: 0x1": 2}},
            {"peds": ["a", "b"], "recordings": ["r1"], "gaps": {"model: 0x1": 1, "clip dictionary: d": 3}}]
    names, gaps = ts.merge_runs(runs)
    assert names["peds"] == {"a", "b"} and names["recordings"] == {"r1"}
    assert gaps == {"model: 0x1": 3, "clip dictionary: d": 3}
    doc = ts.with_gaps(names, {"prop models": {"p1": "x.rpf/p1.ydr", "lost": None}, "clip dictionaries": {"d": "y"}})
    assert doc["props"] == ["p1"] and doc["anims"] == ["d", "switch@x"]
    base = {"peds": ["a"], "anims": ["d"], "player_model": "player_one"}
    add = ts.lacking(doc, base)
    assert add["peds"] == ["b"] and add["anims"] == ["switch@x"] and add["props"] == ["p1"]
    u = ts.union(base, add)
    assert u["peds"] == ["a", "b"] and u["player_model"] == "player_one"


def _pck(path: Path, files: list[str]) -> None:
    """A minimal pack format 3 file: header, then the directory at its offset."""
    d = struct.pack("<I", len(files))
    for f in files:
        b = f.encode() + b"\0" * (-len(f) % 4)
        d += struct.pack("<I", len(b)) + b + struct.pack("<QQ", 0, 0) + b"\0" * 16 + struct.pack("<I", 0)
    head = b"GDPC" + struct.pack("<IIIII", 3, 4, 7, 2, 2) + struct.pack("<QQ", 128, 128) + b"\0" * 88
    path.write_bytes(head + d)


def test_pck_paths_and_in_packs(tmp_path: Path) -> None:
    p = tmp_path / "x.pck"
    _pck(p, ["res://gamedata/vehicles/bodhi2/bodhi2.glb", "gamedata/props/prop_a.glb",
             "gamedata/peds/a_m_y_x/parts/head.glb"])
    paths = set(ts.pck_paths(p))
    assert "gamedata/vehicles/bodhi2/bodhi2.glb" in paths
    have = ts.in_packs({"vehicles": ["bodhi2", "romero"], "props": ["prop_a", "prop_b"], "peds": ["a_m_y_x"]}, paths)
    assert have["vehicles"] == ["bodhi2"] and have["props"] == ["prop_a"] and have["peds"] == ["a_m_y_x"]
