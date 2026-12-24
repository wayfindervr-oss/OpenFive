"""Synthetic tests for the Quest cable layer (build_quest_cables.py): cable
surfaces read from a model, the radius scale, and the tile file round trip.
No game data needed."""

from __future__ import annotations

from pathlib import Path

import numpy as np

import build_quest_cables as qc
from gta5.gltf import ELEMENT_ARRAY_BUFFER, GltfBuilder


def _model(path: Path, radius_scale: float = 1.0) -> None:
    g = GltfBuilder()
    pos = np.array([[0, 5, 0], [0, 5, 0], [10, 4, 0], [10, 4, 0]], np.float32)
    nrm = np.tile(np.array([[1, 0, 0]], np.float32), (4, 1))
    uv = np.array([[-0.03, 0], [0.03, 0], [-0.03, 10], [0.03, 10]], np.float32)
    idx = np.array([0, 1, 2, 2, 1, 3], np.uint16)
    cable = g.material({"name": "c", "extras": {"shader": "cable", "params": {qc.P_RADIUS: [2.0 * radius_scale, 0, 0, 0]}}})
    other = g.material({"name": "o", "extras": {"shader": "default", "textures": {"DiffuseSampler": "x"}}})
    prims = [{"attributes": {"POSITION": g.accessor(pos, minmax=True), "NORMAL": g.accessor(nrm), "TEXCOORD_0": g.accessor(uv)},
              "indices": g.accessor(idx, ELEMENT_ARRAY_BUFFER), "material": cable},
             {"attributes": {"POSITION": g.accessor(pos, minmax=True)}, "indices": g.accessor(idx, ELEMENT_ARRAY_BUFFER), "material": other}]
    g.mesh("high", prims)
    g.mesh("med", prims[:1])
    path.write_bytes(g.to_glb())


def test_cable_mesh_reads_only_cable_surfaces_of_the_high_lod(tmp_path):
    p = tmp_path / "wire.glb"
    _model(p)
    st = qc.Stats()
    v, i = qc.cable_mesh(p, st)
    assert v.shape == (4, 8)
    assert list(i) == [0, 1, 2, 2, 1, 3]
    # half width x shader_radiusScale (2.0 here), the distance along unchanged
    assert np.allclose(v[:, 6], [-0.06, 0.06, -0.06, 0.06])
    assert np.allclose(v[:, 7], [0, 0, 10, 10])
    assert np.allclose(v[:, 3:6], [[1, 0, 0]] * 4)


def test_tile_round_trip(tmp_path):
    verts = np.arange(32, dtype=np.float32).reshape(4, 8)
    rows = [qc.Placement(pos=np.array([1.5, 2.5, -3.5], np.float32), lod_dist=218.0, verts=verts,
                         idx=np.array([0, 1, 2, 2, 1, 3], np.uint32)),
            qc.Placement(pos=np.array([0, 0, 0], np.float32), lod_dist=50.0, verts=verts[:2], idx=np.array([0, 1, 1], np.uint32))]
    p = tmp_path / "0_0.bin"
    qc.write_tile(p, rows)
    back = qc.read_tile(p)
    assert len(back) == 2
    (x, y, z), ld, v, i = back[0]
    assert (x, y, z) == (1.5, 2.5, -3.5) and ld == 218.0
    assert np.array_equal(v, verts) and list(i) == [0, 1, 2, 2, 1, 3]
    assert back[1][1] == 50.0 and back[1][2].shape == (2, 8)
