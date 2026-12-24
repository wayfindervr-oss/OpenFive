"""popexport.region_files (vehicles and wildlife round 10-31): the story level's scenario regions, base + update."""

from __future__ import annotations

import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from gta5.popexport import region_files  # noqa: E402

LISTING = {"meta": [
    ["x64a.rpf", "levels/gta5/scenario/mountchiliad.ymt", 0, 0],
    ["x64a.rpf", "levels/gta5/scenario/vinewood.ymt", 0, 0],
    ["update/update.rpf", "x64/levels/gta5/scenario/vinewood.ymt", 0, 0],
    ["update/update.rpf", "x64/levels/gta5/scenario/facility_main.ymt", 0, 0],
    ["x64a.rpf", "levels/gta5/scenario/prologue.ymt", 0, 0],
    ["x64a.rpf", "levels/gta5/scenario/sp_manifest.ymt", 0, 0],
    ["update/x64/dlcpacks/mpheist/dlc.rpf", "x64/levels/gta5/scenario/heist.ymt", 0, 0],
    ["x64a.rpf", "levels/gta5/popgroups.ymt", 0, 0],
]}


def test_update_only_is_the_old_set() -> None:
    got = region_files(LISTING, include_base=False)
    assert ("update/update.rpf", "x64/levels/gta5/scenario/vinewood.ymt") in got
    assert ("update/update.rpf", "x64/levels/gta5/scenario/facility_main.ymt") in got
    assert all(a.startswith("update/update.rpf") for a, _e in got)


def test_base_regions_with_the_update_over_them() -> None:
    got = region_files(LISTING, include_base=True)
    names = sorted(e.rsplit("/", 1)[-1] for _a, e in got)
    assert names == ["facility_main.ymt", "mountchiliad.ymt", "vinewood.ymt"]
    assert ("update/update.rpf", "x64/levels/gta5/scenario/vinewood.ymt") in got   # the update's copy wins
    assert ("x64a.rpf", "levels/gta5/scenario/mountchiliad.ymt") in got            # base-only kept
