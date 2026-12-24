"""Step 1 round 12: the PRI_OPTIONAL_LOW distance rule and the (off) rope sag, on synthetic data."""
from __future__ import annotations

import sys
from pathlib import Path

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

import build_scene as bs  # noqa: E402
from gta5 import clothsim  # noqa: E402
from gta5.mapindex import ENTITY_DTYPE  # noqa: E402


def _ent(priority: int) -> np.void:
    e = np.zeros(1, dtype=ENTITY_DTYPE)[0]
    e["priority"] = priority
    return e


def test_priority3_lod_scale() -> None:
    # step 1 round 14: priority 3 at x1.5 (round 12: x1), never above the scene's own scale
    assert bs.entity_lod_scale(_ent(3), 2.0) == 1.5
    assert bs.entity_lod_scale(_ent(3), 1.0) == 1.0
    assert bs.entity_lod_scale(_ent(0), 2.0) == 2.0


def test_optional_fragments_skipped() -> None:
    # step 1 round 14: priority-3 fragments are left out unless the archetype has flag bit 27
    frag = {"asset_type": 1, "flags": 0x20C20000}
    assert bs.optional_skipped(_ent(3), frag)
    assert not bs.optional_skipped(_ent(3), {"asset_type": 1, "flags": 0x28C20000})
    assert not bs.optional_skipped(_ent(3), {"asset_type": 2, "flags": 0x20000000})
    assert not bs.optional_skipped(_ent(2), frag)
    assert not bs.optional_skipped(_ent(3), None)


def test_rope_pins() -> None:
    p = np.stack([np.linspace(0, 20, 11), np.zeros(11), np.full(11, 5.0)], 1)
    out = clothsim.rope_pins(p, sag=0.05)
    assert np.allclose(out[[0, -1]], p[[0, -1]])
    assert abs(out[5, 2] - (5.0 - 0.05 * 20)) < 1e-9
    assert np.allclose(clothsim.rope_pins(p, sag=0.0), p)
    short = p[:3] * 0.1
    assert np.allclose(clothsim.rope_pins(short, sag=0.05), short)
