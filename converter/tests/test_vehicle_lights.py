"""Night lights round 1: carcols vehicleLightSettings naming and the head light beam fit (synthetic data only)."""
from __future__ import annotations

import math
import sys
from pathlib import Path

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

import environment as env  # noqa: E402
from gta5.hashes import joaat  # noqa: E402


def _light(i: float, fmax: float, tex: object) -> dict:
    return {"_type": "0x4FD6DBBB", "0xEFCD993D": i, "0x9B35C6EC": fmax, "0x2BB342BA": 16.0, "0x4A41F0B2": 0.0,
            "0xF918871F": 60.0, "0x652EEC60": False, "color": 0xFFFFFFCC, "0x1A3AA17A": tex, "0x70D13811": False}


def _corona() -> dict:
    return {"_type": "0x6EE10387", "0xC052DEA7": 0.1, "0x17231B5B": 7.0, "0xEFCD993D": 5.0, "0xD3287B7F": 1.0,
            "color": 0xFFFFFFFF, "a": 1, "b": 128, "c": 255, "d": 0.0, "e": 0.0, "f": 0.0, "g": 0.25, "h": False}


def test_pso_members_by_order() -> None:
    entry = {"_type": "vehicleLightSettings", "id": 3}
    for k, name in enumerate(env.VEH_LIGHT_MEMBERS):
        entry[f"0x{k:08X}"] = _corona() if name.endswith("Corona") else _light(1.0 + k, 35.0, joaat("vehiclelight_car_led1"))
    entry["name"] = "synthetic"
    out = env.vehicle_light_settings(entry, {joaat("vehiclelight_car_led1"): "vehiclelight_car_led1"})
    assert out["id"] == 3 and out["name"] == "synthetic"
    hl = out["headLight"]
    assert hl["intensity"] == 7.0 and hl["falloffMax"] == 35.0 and hl["outerConeAngle"] == 60.0
    assert hl["textureName"] == "vehiclelight_car_led1"
    assert hl["color"] == [1.0, 1.0, 0.8]
    assert out["headLightCorona"]["size"] == 0.1 and out["headLightCorona"]["size_far"] == 7.0


def test_xml_members_by_name() -> None:
    entry = {"id": 9, "name": "dlc", "headLight": {"intensity": 1.5, "falloffMax": 40.0, "falloffExponent": 8.0,
             "innerConeAngle": 0.0, "outerConeAngle": 65.0, "emmissiveBoost": True, "color": "0xFF7FA7E3",
             "textureName": "VehicleLight_car_LED2", "mirrorTexture": False}}
    out = env.vehicle_light_settings(entry, {})
    assert out["headLight"]["textureName"] == "vehiclelight_car_led2"
    assert out["headLight"]["outerConeAngle"] == 65.0
    assert abs(out["headLight"]["color"][0] - 0x7F / 255.0) < 1e-6


def test_beam_fit_recovers_a_cone() -> None:
    # a texture drawn as level x (1 - rim^p) over a 50 deg cone, in the converter's tan-square mapping
    n = 128
    yy, xx = np.mgrid[0:n, 0:n]
    r = np.hypot((xx + 0.5) / n - 0.5, (yy + 0.5) / n - 0.5) * 2.0 * math.tan(math.radians(60.0))
    a = np.arctan(r)
    rim = np.clip((1.0 - np.cos(a)) / (1.0 - math.cos(math.radians(50.0))), 0.0, 1.0)
    lin = 0.4 * (1.0 - rim ** 3.0)
    srgb = np.clip(lin, 0.0, 1.0) ** (1.0 / 2.2) * 255.0
    fit = env.beam_fit(np.repeat(srgb[..., None], 3, axis=2))
    assert abs(fit["level"] - 0.4) < 0.03
    assert abs(fit["outer"] - 50.0) <= 2.0
    assert abs(fit["p"] - 3.0) < 0.6
