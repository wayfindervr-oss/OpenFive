"""Online map extras (optional mode, online_extras.py): group selection on synthetic ymap names, boxes, the pack
paths of --region extras."""

from __future__ import annotations

import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

import online_extras as oe  # noqa: E402

NAMES = [
    "apa_yacht_grp01_1", "apa_yacht_grp01_1_int", "apa_yacht_grp01_1_lod", "apa_yacht_grp12_3",
    "hei_yacht_heist", "hei_yacht_heist_bar", "hei_yacht_heist_bar_lod", "m23_2_hei_yacht_collision_fixes",
    "m24_1_carrier", "m24_1_carrier_int1", "m24_1_carrier_ladders",
    "hei_carrier", "hei_carrier_int3", "hei_carrier_slod",
    "sf_yacht_01", "sf_yacht_01_int", "sf_yacht_02",
    "po1_01_race", "po1_01_race_lod", "xm3_train_crash",
    "sunkcargoship", "sunkcargoship_lod", "sunk_ship_fire", "crashed_cargoplane", "crashed_cargoplane",
    # not extras: the story's intact ship (drawn by the island pack), Zancudo's MP gates, the island's own map
    "cargoship", "cargoship_lod", "cs3_07_mpgates", "po1_01", "hei_carrier_x", "m23_2_cargoship",
]


def test_keys_and_kinds() -> None:
    g = oe.group_names(NAMES)
    assert g["sunkcargoship"][0] == "story" and g["crashed_cargoplane"][0] == "story"
    for k in ("apa_yacht_grp01_1", "apa_yacht_grp12_3", "hei_yacht_heist", "m24_1_carrier", "hei_carrier",
              "sf_yacht_01", "sf_yacht_02", "po1_01_race", "xm3_train_crash"):
        assert g[k][0] == "online", k
    for n in ("cargoship", "cs3_07_mpgates", "po1_01", "m23_2_cargoship", "apa_yacht_grp01_1_lod"):
        assert n not in g, n


def test_members() -> None:
    g = oe.group_names(NAMES)
    assert sorted(g["apa_yacht_grp01_1"][1]) == ["apa_yacht_grp01_1", "apa_yacht_grp01_1_int", "apa_yacht_grp01_1_lod"]
    assert "m23_2_hei_yacht_collision_fixes" in g["hei_yacht_heist"][1]
    assert "hei_yacht_heist_bar_lod" in g["hei_yacht_heist"][1]
    assert sorted(g["hei_carrier"][1]) == ["hei_carrier", "hei_carrier_int3", "hei_carrier_slod", "hei_carrier_x"]
    assert "sunk_ship_fire" in g["sunkcargoship"][1] and "sunkcargoship_lod" in g["sunkcargoship"][1]
    # a key never joins another key's group; duplicates count once
    assert g["sf_yacht_01"][1] == ["sf_yacht_01", "sf_yacht_01_int"] and g["sf_yacht_02"][1] == ["sf_yacht_02"]
    assert g["crashed_cargoplane"][1] == ["crashed_cargoplane"]
    assert "cargoship_lod" not in g["sunkcargoship"][1]


def test_godot_box() -> None:
    # GTA (x, y, z) -> Godot (x, z, -y), padded
    b = oe.godot_box([10.0, -20.0, 0.0], [30.0, -5.0, 8.0], pad=1.0)
    assert b == [9.0, -1.0, 4.0, 31.0, 9.0, 21.0]


def test_region_paths() -> None:
    import build_quest_pack as bqp
    try:
        bqp.set_pack("extras")
        assert bqp.QUEST_DIR.name == "quest_extras" and bqp.RES_ROOT == "res://gamedata/quest_extras"
        assert bqp.PACK_PATH.name == "questcity_online_extras.pck"
        assert bqp.DELTA_PATH.name == "questcity_online_extras_delta.pck"
        assert bqp.SRC_DIR.name == "quest_build_extras"
        bqp.set_pack("yankton")
        assert bqp.PACK_PATH.name == "questcity_yankton.pck" and bqp.DELTA_PATH.name == "questcity_yankton_delta.pck"
    finally:
        bqp.set_pack("island")
    assert bqp.PACK_PATH.name == "questcity_gamedata.pck" and bqp.DELTA_PATH.name == "questcity_delta.pck"


def test_write_json(tmp_path: Path) -> None:
    g = oe.Group(name="po1_01_race", story=False, members=["po1_01_race", "po1_01_race_lod"], entities=716,
                 gta_min=[0.0, -3000.0, -5.0], gta_max=[200.0, -2900.0, 20.0], script_ipls=["po1_01_race"])
    doc = oe.write_json([g], tmp_path / "extras.json")
    assert doc["groups"][0]["ipls"] == ["po1_01_race"] and doc["approved"] == "2026-10-25"
    assert (tmp_path / "extras.json").is_file()
