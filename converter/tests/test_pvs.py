"""Precomputed visibility (gta5/pvs.py, build_quest_pvs.py): synthetic occluders only."""

from __future__ import annotations

import sys
from pathlib import Path

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from gta5 import pvs  # noqa: E402
import build_quest_pvs as bqp  # noqa: E402
import build_quest_occluders as bqo  # noqa: E402


def box_soup(centre, size, yaw_deg: float = 0.0) -> tuple[np.ndarray, np.ndarray]:
    """One axis box (Godot space) as occluders.bin writes it: 8 corners in BOX_TRIS order + its 36 indices."""
    c = np.asarray(centre, dtype=np.float64)
    h = np.asarray(size, dtype=np.float64) * 0.5
    a = np.radians(yaw_deg)
    r = np.array([[np.cos(a), 0, -np.sin(a)], [0, 1, 0], [np.sin(a), 0, np.cos(a)]])
    # local axes x (length), y (width), z (height) of the GTA box map to Godot x, -z... any orthonormal frame works
    ax = [r[0], r[2], r[1]]
    v = []
    for i in range(8):
        sx, sy, sz = (i >> 2) & 1, (i >> 1) & 1, i & 1
        v.append(c + (2 * sx - 1) * h[0] * ax[0] + (2 * sy - 1) * h[2] * ax[1] + (2 * sz - 1) * h[1] * ax[2])
    return np.asarray(v), bqo.BOX_TRIS.reshape(-1).copy()


def occ_of(*soups) -> pvs.Occluders:
    return pvs.occluders_from_soups(list(soups))


V = (np.array([-2.0, 0.0, -2.0]), np.array([2.0, 4.0, 2.0]))


def far_box(z: float, w: float = 4.0, h: float = 6.0):
    return np.array([-w / 2, 0.0, z - 2.0]), np.array([w / 2, h, z + 2.0])


def brute_blocked(occ: pvs.Occluders, vlo, vhi, tlo, thi, n: int = 3000, seed: int = 1) -> bool:
    """Random segments between the boxes (corners and faces included): all blocked?"""
    rng = np.random.default_rng(seed)
    p = vlo + (vhi - vlo) * rng.random((n, 3))
    x = tlo + (thi - tlo) * rng.random((n, 3))
    hits = pvs._blocks(occ, np.arange(len(occ.lo)), p, x)
    return bool(hits.any(axis=1).all())


def test_box_from_soup_and_shrink():
    occ = occ_of(box_soup((0, 5, 10), (20, 10, 1)))
    assert occ.n_box == 1 and len(occ.tri) == 0
    assert np.allclose(sorted(occ.box_h[0]), sorted([10 - pvs.SHRINK, 5 - pvs.SHRINK, 0.5 - pvs.SHRINK]))
    assert np.allclose(occ.box_c[0], (0, 5, 10))


def test_wall_hides_target_behind_it():
    occ = occ_of(box_soup((0, 4.5, 10), (40, 11, 1)))
    tlo, thi = far_box(30.0)
    assert pvs.hidden(occ, *V, tlo, thi)
    assert brute_blocked(occ, *V, tlo, thi)


def test_wall_too_low_or_with_a_gap_is_visible():
    low = occ_of(box_soup((0, 1.5, 10), (40, 3, 1)))      # the camera (up to 4 m) sees over it
    tlo, thi = far_box(30.0)
    assert not pvs.hidden(low, *V, tlo, thi)
    gap = occ_of(box_soup((-11, 4.5, 10), (20, 11, 1)), box_soup((11, 4.5, 10), (20, 11, 1)))   # 2 m gap at x = 0
    assert not pvs.hidden(gap, *V, tlo, thi)


def test_two_walls_together_hide_what_neither_does_alone():
    # two walls overlapping 3 m at x = 0: no single one blocks every corner pair
    a = box_soup((-8.5, 4.5, 10), (20, 11, 1))
    b = box_soup((8.5, 4.5, 10), (20, 11, 1))
    tlo, thi = far_box(30.0, w=8.0)
    occ = occ_of(a, b)
    hits = pvs._blocks(occ, np.arange(2), np.repeat(pvs.corners(*V), 8, 0), np.tile(pvs.corners(tlo, thi), (8, 1)))
    assert not hits.all(axis=0).any()
    assert pvs.hidden(occ, *V, tlo, thi, pvs.Budget(max_nodes=2000))
    assert brute_blocked(occ, *V, tlo, thi)


def test_rotated_box_and_triangles():
    occ = occ_of(box_soup((0, 4.5, 10), (40, 11, 1), yaw_deg=10.0))
    tlo, thi = far_box(30.0)
    assert pvs.hidden(occ, *V, tlo, thi)
    # a big triangle wall (an occludeModel's), and the same with a hole cut as two triangles leaving a slot
    tri = np.array([[-60.0, -1.0, 10.0], [60.0, -1.0, 10.0], [0.0, 60.0, 10.0]])
    soup = (tri, np.array([0, 1, 2]))
    assert pvs.hidden(occ_of(soup), *V, tlo, thi)
    assert brute_blocked(occ_of(soup), *V, tlo, thi)


def test_overlap_and_no_occluders_are_visible():
    occ = occ_of(box_soup((0, 4.5, 10), (40, 11, 1)))
    assert not pvs.hidden(occ, *V, V[0] + 1.0, V[1] + 1.0)
    assert not pvs.hidden(occ_of(box_soup((0, 5, -50), (4, 4, 4))), *V, *far_box(30.0))


def test_random_scenes_never_hide_a_visible_target():
    rng = np.random.default_rng(7)
    proved = 0
    for k in range(25):
        soups = []
        for _ in range(6):
            c = (rng.uniform(-20, 20), rng.uniform(2, 8), rng.uniform(6, 20))
            s = (rng.uniform(2, 25), rng.uniform(3, 16), rng.uniform(0.5, 6))
            soups.append(box_soup(c, s, rng.uniform(0, 90)))
        occ = occ_of(*soups)
        z = rng.uniform(25, 45)
        tlo, thi = far_box(z, w=rng.uniform(1, 10), h=rng.uniform(1, 8))
        if pvs.hidden(occ, *V, tlo, thi, pvs.Budget(max_nodes=600)):
            proved += 1
            assert brute_blocked(occ, *V, tlo, thi, n=4000, seed=k), f"scene {k}"
    assert proved > 0


def test_view_cells_split_height_clusters_and_dilate():
    pts = np.array([[1.0, 10.0, 1.0], [3.0, 10.5, 2.0], [2.0, 30.0, 2.0], [20.0, 5.0, 1.0]])
    cells = pvs.view_cells(pts, 16.0, below=0.5, above=7.0, gap=6.0, dilate=1.0)
    c00 = [c for c in cells if (c.cx, c.cz) == (0, 0)]
    assert len(c00) == 2
    assert np.isclose(c00[0].ylo, 9.5) and np.isclose(c00[0].yhi, 17.5)
    assert np.isclose(c00[0].lo[0], -1.0) and np.isclose(c00[0].hi[2], 17.0)
    assert any((c.cx, c.cz) == (1, 0) for c in cells)


def test_file_roundtrip(tmp_path):
    cells = pvs.view_cells(np.array([[1.0, 2.0, 3.0], [40.0, 2.0, -3.0]]), 16.0)
    d = pvs.PvsData(16.0, ["s1c", "s1d0", "c42"], np.arange(18, dtype=np.float64).reshape(3, 6), cells,
                    [np.array([0, 2], dtype=np.uint32), np.array([], dtype=np.uint32)])
    p = tmp_path / "pvs.bin"
    pvs.write_pvs(p, d)
    r = pvs.read_pvs(p)
    assert r.unit_ids == d.unit_ids and np.allclose(r.unit_aabb, d.unit_aabb)
    assert [(c.cx, c.cz) for c in r.cells] == [(c.cx, c.cz) for c in cells]
    assert [list(h) for h in r.hidden] == [[0, 2], []]


def test_bake_on_a_synthetic_manifest():
    # a street (points along z = 0), a wall along it, a sub-chunk behind the wall and one in the street's view
    pts = np.array([[x, 0.0, 0.0] for x in np.arange(-30.0, 30.0, 2.0)])
    wall = box_soup((0, 9, 20), (200, 22, 2))
    occ = occ_of(wall)
    m = {"units": {
        "s1c": {"aabb": [[-20, 0, 40], [20, 12, 80]], "tris": 1000},
        "s1d0": {"aabb": [[-20, 0, 40], [20, 15, 80]], "tris": 500},
        "s2c": {"aabb": [[-20, 0, -80], [20, 12, -40]], "tris": 700},
        "c9": {"aabb": [[-60, 0, 30], [60, 25, 90]], "tris": 300}},
        "subs": [{"core": "s1c", "variants": ["s1d0", "s1d0"], "timed": [], "sets": []},
                 {"core": "s2c", "variants": [None], "timed": [], "sets": []}],
        "cells": [{"level": 1, "self": "c9"}, {"level": 2, "self": "c9"}]}
    data, st = bqp.bake(m, occ, pts, cell=16.0, rng=200.0, jobs=1, log=lambda *_: None)
    assert set(data.unit_ids) == {"s1c", "s1d0", "c9"}
    assert all(len(h) == 3 for h in data.hidden)
    assert st["tris_hidden"] > 0 and st["share_hidden"] < 1.0
