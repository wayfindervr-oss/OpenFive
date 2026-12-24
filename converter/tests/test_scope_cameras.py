"""gta5/cameras.py: a scope camera's zoom through its helper item (synthetic items, no game data)."""

from __future__ import annotations

import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from gta5.cameras import scope_fovs  # noqa: E402
from gta5.hashes import joaat  # noqa: E402


def test_scope_fovs_follows_the_zoom_helper() -> None:
    helper = 0x12345678
    by_name = {
        joaat("SNIPER_LOW_ZOOM_AIM_CAMERA"): {"Name": joaat("SNIPER_LOW_ZOOM_AIM_CAMERA"), "BaseFov": 45.0,
                                              "0xABF4E827": helper, "0x753786DB": True, "0x3D218610": 2},
        helper: {"Name": helper, "Zoom": {"MinFov": 7.5, "MaxFov": 45.0, "0x70201D5B": 11.25}},
        joaat("OTHER"): {"Name": joaat("OTHER"), "Zoom": {"MinFov": 1.0, "MaxFov": 2.0}},
    }
    assert scope_fovs(by_name, "SNIPER_LOW_ZOOM_AIM_CAMERA") == {"base_fov": 45.0, "min_fov": 7.5, "max_fov": 45.0}


def test_scope_fovs_missing_camera() -> None:
    assert scope_fovs({}, "SNIPER_AIM_CAMERA") == {}
