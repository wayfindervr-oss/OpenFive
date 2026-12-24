"""Headset round 11-02: the weapon export carries an emissive shader's emissiveMultiplier (synthetic shader)."""

from __future__ import annotations

import sys
from pathlib import Path

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from gta5.drawable import Shader, ShaderParam  # noqa: E402
from gta5.hashes import joaat  # noqa: E402
from weapons import _spec_extras  # noqa: E402


def _shader(name: str, mult: float | None) -> Shader:
    params = []
    if mult is not None:
        params.append(ShaderParam(joaat("emissiveMultiplier"), 1, values=np.array([[mult, 0, 0, 0]], np.float32)))
    return Shader(joaat(name), 0, 0, params)


def test_emissive_multiplier_exported() -> None:
    ex = _spec_extras(None, _shader("weapon_emissivestrong_alpha", 8.0), lambda n: None)
    assert ex == {"qc_emissive": 8.0}


def test_no_emissive_on_other_shaders() -> None:
    assert "qc_emissive" not in _spec_extras(None, _shader("weapon_normal_spec_alpha", 8.0), lambda n: None)
    assert _spec_extras(None, _shader("weapon_emissivestrong_alpha", None), lambda n: None) == {}
