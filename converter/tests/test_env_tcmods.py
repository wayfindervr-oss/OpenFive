"""Env round 32: every timecycle_mods file in load order (synthetic data-file rows)."""
from __future__ import annotations

import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

import environment as env  # noqa: E402


def test_tc_mod_files_order_and_filter() -> None:
    rows = [["timecycle_mods_1.xml", "update/x64/dlcpacks/mpb/dlc.rpf", "common/data/timecycle/timecycle_mods_1.xml"],
            ["timecycle_mods_1.xml", "update/update.rpf", "common/data/timecycle/timecycle_mods_1.xml"],
            ["w_clear.xml", "common.rpf", "data/timecycle/w_clear.xml"],
            ["timecycle_mods_2.xml", "common.rpf", "data/timecycle/timecycle_mods_2.xml"],
            ["timecycle_mods_1.xml", "common.rpf", "data/timecycle/timecycle_mods_1.xml"],
            ["timecycle_mods_1.xml", "update/x64/dlcpacks/mpa/dlc.rpf", "common/data/timecycle/timecycle_mods_1.xml"]]
    locs = env.tc_mod_files(rows)
    assert [l[0] for l in locs] == ["common.rpf", "common.rpf", "update/update.rpf",
                                    "update/x64/dlcpacks/mpa/dlc.rpf", "update/x64/dlcpacks/mpb/dlc.rpf"]
    assert locs[0][1].endswith("timecycle_mods_1.xml") and locs[1][1].endswith("timecycle_mods_2.xml")


def test_later_file_replaces_modifier() -> None:
    a = env.parse_tc_modifiers('<modifier name="X"><fog_start>1.0 0.5</fog_start></modifier><modifier name="Y"><t>2 1</t></modifier>')
    b = env.parse_tc_modifiers('<modifier name="x"><fog_start>3.0 1.0</fog_start></modifier>')
    a.update(b)
    assert a["x"]["fog_start"] == [3.0, 1.0] and "y" in a
