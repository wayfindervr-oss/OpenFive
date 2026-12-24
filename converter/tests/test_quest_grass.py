"""Synthetic tests for the Quest grass layer (build_quest_grass.py): the
instance quantisation, the tile file round trip and the fur-model test.
No game data needed."""

from __future__ import annotations

import json

import numpy as np

import build_quest_grass as qg
from gta5.ymap import GrassBatch


def _batch(n: int = 5) -> GrassBatch:
    rng = np.random.default_rng(1)
    mn, mx = (100.0, -200.0, 10.0), (164.0, -150.0, 14.0)
    pos = (np.asarray(mn) + rng.random((n, 3)) * (np.asarray(mx) - np.asarray(mn))).astype(np.float32)
    nrm = np.zeros((n, 3), np.float32)
    nrm[:, 0] = np.linspace(-0.4, 0.4, n)
    nrm[:, 2] = np.sqrt(1 - nrm[:, 0] ** 2)
    raw = np.arange(n, dtype=np.uint8) * 50
    return GrassBatch(archetype=123, aabb_min=mn, aabb_max=mx, scale_range=(0.6, 1.2, 0.3), lod_dist=50,
                      lod_fade_start_dist=15.0, lod_inst_fade_range=0.75, orient_to_terrain=1.0, positions=pos,
                      normals=nrm, colors=np.tile(np.array([[160, 148, 128]], np.uint8), (n, 1)),
                      scales=0.6 + 0.6 * raw.astype(np.float32) / 255.0, scale_raw=raw,
                      ao=np.full(n, 255, np.uint8))


def test_quantise_keeps_positions_normals_and_bytes():
    b = _batch()
    q = qg.quantise(b)
    assert q.dtype.itemsize == qg.INSTANCE_SIZE and len(q) == 5
    back = qg.decode(q, b.aabb_min, b.aabb_max)
    # u16 steps over a 64 m box: under a millimetre
    assert np.abs(back - b.positions).max() < 2e-3
    nx = q["nx"].astype(np.float32) / 255.0 * 2.0 - 1.0
    assert np.abs(nx - b.normals[:, 0]).max() < 0.01
    assert list(q["scale"]) == list(b.scale_raw) and (q["col"] == [160, 148, 128]).all() and (q["ao"] == 255).all()


def test_tile_round_trip(tmp_path):
    b = _batch(7)
    t = qg.Tile(fur=[qg.FurPlacement(3, 150.0, [1, 0, 0, 0, 1, 0, 0, 0, 1, 10.5, 2.0, -30.25])],
                batches=[qg.Batch(1, 50.0, 15.0, 0.75, 1.0, (0.6, 1.2, 0.3), b.aabb_min, b.aabb_max, qg.quantise(b))])
    p = tmp_path / "0_-1.bin"
    qg.write_tile(p, t)
    back = qg.read_tile(p)
    assert len(back.fur) == 1 and back.fur[0].name == 3 and back.fur[0].lod_dist == 150.0
    assert np.allclose(back.fur[0].xform, t.fur[0].xform)
    bb = back.batches[0]
    assert bb.name == 1 and bb.lod_dist == 50.0 and np.allclose(bb.scale_range, (0.6, 1.2, 0.3))
    assert np.allclose(bb.aabb_min, b.aabb_min) and np.array_equal(bb.inst, t.batches[0].inst)


def test_fur_models_found_by_shader(tmp_path):
    (tmp_path / "lawn.json").write_text(json.dumps({"shaders": ["grass_fur_mask"]}))
    (tmp_path / "wall.json").write_text(json.dumps({"shaders": ["normal_spec"]}))
    cache: dict[str, bool] = {}
    assert qg.has_shader(tmp_path, "lawn", "grass_fur", cache)
    assert not qg.has_shader(tmp_path, "wall", "grass_fur", cache)
    assert not qg.has_shader(tmp_path, "absent", "grass_fur", cache)


def test_names_are_indexed_once():
    st = qg.Stats()
    assert st.name("a") == 0 and st.name("b") == 1 and st.name("a") == 0
    assert st.names == ["a", "b"]
