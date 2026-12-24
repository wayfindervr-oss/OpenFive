"""Step 1 round 14: tree tints, terrain weights, decal order, cloth duplicates and hanging cloth (synthetic data)."""
from __future__ import annotations

import sys
from pathlib import Path
from types import SimpleNamespace

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

import build_quest_pack as bq  # noqa: E402
import build_scene as bs  # noqa: E402
from gta5 import clothsim  # noqa: E402
from gta5.clothsim import VerletCloth  # noqa: E402


def test_classify_tints_trees_from_colour1() -> None:
    ex = {"shader": "trees_tnt", "bucket": 3,
          "textures": {"DiffuseSampler": "leaf", "TintPaletteSampler": "pal"}, "params": {}}
    kind, info = bq.classify(ex)
    assert info["tint"] == "pal" and info["tint_c1"]
    ex2 = dict(ex, shader="normal_spec_tnt", bucket=0)
    _k, info2 = bq.classify(ex2)
    assert info2["tint"] == "pal" and not info2["tint_c1"]


def test_terrain_weights_mix_vertex_colour1_by_alpha() -> None:
    m = np.array([[0.0, 0.0], [1.0, 1.0], [0.2, 0.8]], np.float32)
    c1 = np.array([[1.0, 0.5], [0.0, 0.0], [0.6, 0.4]], np.float32)
    a0 = np.array([1.0, 0.0, 0.5], np.float32)
    w = bq.mix_terrain_weights(m, c1, a0, "terrain_cb_w_4lyr_2tex_blend_lod")
    assert np.allclose(w, [[1.0, 0.5], [1.0, 1.0], [0.4, 0.6]])
    assert np.allclose(bq.mix_terrain_weights(m, c1, a0, "terrain_cb_w_4lyr_cm_tnt"), m)


def _acc(kind: int, page: str, tag: int) -> SimpleNamespace:
    return SimpleNamespace(kind=kind, page=page, tag=tag, prims=[], n=0, has_uv2=False)


def test_blend_surfaces_keep_first_use_order() -> None:
    surfs = {}
    for kind, page in ((bq.BLEND, "g2_z"), (bq.OPAQUE, "g1_a"), (bq.BLEND, "g2_a"), (bq.BLEND, "g2_m")):
        surfs[(kind, page)] = _acc(kind, page, len(surfs))
    out = bq.group_pages(surfs, per=1)
    blends = [s.page for s in out if s.kind == bq.BLEND]
    assert blends == ["g2_z", "g2_a", "g2_m"]


def _cloth(free_offset: float, n_free: int = 6) -> VerletCloth:
    pins = np.array([[x, 0.0, 5.0] for x in np.linspace(0, 2, 6)])
    free = np.array([[x, 0.0, 5.0 - free_offset] for x in np.linspace(0, 2, n_free)])
    p = np.concatenate([pins, free])
    e = np.array([[0, 1]])
    return VerletCloth(p, len(pins), e, np.ones(1), np.ones(1))


def test_hangs_needs_reach() -> None:
    assert clothsim.hangs(_cloth(1.2))        # pennants a metre below the rope
    assert not clothsim.hangs(_cloth(0.35))   # deep enough, but flaps right at the pins (an awning edge)


def test_drop_cloth_duplicates() -> None:
    p = np.random.default_rng(0).uniform(-1, 1, (5, 3))
    g_main = SimpleNamespace(vertex_count=5, positions=p.copy())
    g_other = SimpleNamespace(vertex_count=5, positions=p + 1.0)
    g_cloth = SimpleNamespace(vertex_count=5, positions=p.copy())
    d = SimpleNamespace(lods={"high": [SimpleNamespace(geometries=[g_main, g_other])]})
    cd = SimpleNamespace(lods={"high": [SimpleNamespace(geometries=[g_cloth])]})
    assert bs.drop_cloth_duplicates(d, cd) == 1
    assert d.lods["high"][0].geometries == [g_other]
