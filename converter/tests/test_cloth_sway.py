"""Step 1 round 29: map cloth sway weights (gta5.clothsim.sway_weights) and their pack encoding
(build_quest_pack: CUSTOM1.w = 2 + weight on swaying cloth cut-outs). Synthetic data only."""
from __future__ import annotations

import sys
from pathlib import Path
from types import SimpleNamespace

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

import build_quest_pack as bq  # noqa: E402
from gta5 import clothsim  # noqa: E402
from gta5.hashes import joaat  # noqa: E402
from test_pack_rebuild_a import IDENT, QUAD, QUAD_IDX, _merge  # noqa: E402


def test_sway_weights_zero_at_pins_full_at_reach():
    pos = np.array([[0, 0, 0], [1, 0, 0], [0, 0, -0.5], [0, 0, -1.5]], float)
    c = SimpleNamespace(positions=pos, pinned=2)
    w = clothsim.sway_weights(c)
    assert w[0] == 0.0 and w[1] == 0.0
    assert abs(w[2] - 0.5 / clothsim.SWAY_REACH) < 1e-9 and w[3] == 1.0
    assert clothsim.sway_weights(SimpleNamespace(positions=pos, pinned=0)) is None


def test_param_label_matches_the_pack_key():
    from gta5.drawable import param_label
    assert param_label(joaat(clothsim.SWAY_PARAM)) == bq.CLOTH_SWAY_KEY


def test_merge_writes_the_weight_on_swaying_cloth(monkeypatch):
    extras = {"shader": "cloth_spec_alpha", "bucket": 3, "textures": {"DiffuseSampler": "d"},
              "params": {bq.CLOTH_SWAY_KEY: [1.0, 1.0, 0.0, 0.0], "AlphaTest": [0.5, 0, 0, 0]}}
    c0 = np.array([[229, 96, 0, 255], [229, 96, 128, 255], [229, 96, 255, 255], [229, 96, 64, 255]], np.uint8)
    surfs, _ = _merge(monkeypatch, [("high", extras, QUAD, QUAD_IDX, c0)], items=[("a", "high", IDENT)])
    lay = surfs[(bq.CUTOUT, "p1")].prims[0][5].astype(np.float32)
    assert np.allclose(lay[:, 3], 2.0 + c0[:, 2] / 255.0, atol=2e-3)
    # the same cloth without the marker: no weight (w stays 0)
    extras2 = dict(extras, params={"AlphaTest": [0.5, 0, 0, 0]})
    surfs2, _ = _merge(monkeypatch, [("high", extras2, QUAD, QUAD_IDX, c0)], items=[("a", "high", IDENT)])
    assert np.all(surfs2[(bq.CUTOUT, "p1")].prims[0][5].astype(np.float32)[:, 3] == 0.0)
