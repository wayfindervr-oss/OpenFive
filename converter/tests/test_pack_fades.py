"""Step 1 round 26: per-vertex distance fades (build_quest_pack FADE_*, CUSTOM2).
Synthetic data only."""
from __future__ import annotations

import json
import struct
import sys
import zlib
from pathlib import Path
from types import SimpleNamespace

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

import build_quest_pack as bq  # noqa: E402
import build_scene as bs  # noqa: E402
from test_pack_rebuild_a import IDENT, QUAD, QUAD_IDX, _merge, _qmesh  # noqa: E402

OPAQUE_X = {"shader": "default", "bucket": 0, "textures": {"DiffuseSampler": "d"}}


def _node(parent: int = -1, lod_dist: float = 40.0) -> SimpleNamespace:
    return SimpleNamespace(parent=parent, lod_dist=lod_dist)


def test_fade_far_orphans_only():
    # the band lies past the lodDist (Forum's bucket, lodDist 10, whole at 9.5 m in the game)
    assert bq.fade_far(_node(-1, 40.0)) == 40.0 * bs.ORPHAN_LOD_SCALE + bq.FADE_BAND
    assert bq.fade_far(_node(3, 40.0)) == 0.0          # parented: until its cell / family hands over
    assert bq.fade_far(_node(-1, 0.0)) == 0.0
    assert bq.fade_far(_node(-1, 5000.0)) == 0.0       # past FADE_MAX
    wp = np.zeros((1, 3))
    c2 = bq.fade_array(wp, [0.0, 0.0, 0.0], bq.fade_far(_node(-1, 10.0)))
    assert bq.fade_decode(c2, wp, [9.5, 0.0, 0.0])[0] == 1.0
    c3 = bq.fade_array(wp, [0.0, 0.0, 0.0], bq.fade_far(_node(-1, 40.0)))
    assert bq.fade_decode(c3, wp, [78.0, 0.0, 0.0])[0] < 0.15   # Vinewood's hydrants (game: gone at 74-78 m)
    assert bq.fade_decode(c3, wp, [60.0, 0.0, 0.0])[0] == 1.0


INF = float("inf")


def test_family_fade_never_leaves_a_hole():
    cld, band = 135.0, bq.FADE_BAND
    # variant ranges [lo, hi] of the LOD entity's distance
    assert bq.family_fade(0.0, 60.0, cld) == (True, 0.0, False, 0.0)          # children only, solid
    assert bq.family_fade(250.0, INF, cld) == (False, 0.0, True, 0.0)         # LOD model only, solid
    k, kc, m, mc = bq.family_fade(120.0, 153.0, cld)                          # can reach the band: both
    assert k and m and kc == cld + band and mc == -(cld + band)
    k, kc, m, mc = bq.family_fade(150.0, INF, cld)
    assert k and m and kc == cld + band
    # any exact distance in the variant's range: coverage children + model == 1 when both,
    # == 1 for the one drawn otherwise (no hole, no double cover)
    wp = np.zeros((1, 3))
    for lo, hi in ((0.0, 60.0), (100.0, 123.0), (120.0, 153.0), (150.0, 253.0), (250.0, 400.0)):
        k, kc, m, mc = bq.family_fade(lo, hi, cld)
        for d in np.linspace(lo, hi, 9):
            cam = [d, 0.0, 0.0]
            a = (bq.fade_decode(bq.fade_array(wp, [0, 0, 0], kc), wp, cam)[0] if k else 0.0) + \
                (bq.fade_decode(bq.fade_array(wp, [0, 0, 0], mc), wp, cam)[0] if m else 0.0)
            assert abs(a - 1.0) < 1e-3, (lo, hi, d, a)
    assert bq.family_fade(10.0, 20.0, 0.0) == (True, 0.0, False, 0.0)         # no hand-over distance


def test_wisdahl_family_still_mostly_hd_at_148m():
    """Legion's dt1_22_sign_01 family (childLodDist 135) at 148 m: the game shows the HD sign."""
    wp = np.zeros((1, 3))
    _k, kc, _m, mc = bq.family_fade(120.0, 153.0, 135.0)
    a_hd = bq.fade_decode(bq.fade_array(wp, [0, 0, 0], kc), wp, [148.0, 0, 0])[0]
    assert a_hd > 0.3


def test_fade_array_pivot_and_code():
    wp = np.array([[100.0, 30.0, -200.0], [140.0, 35.0, -230.0]])
    piv = [120.0, 30.0, -215.0]
    c2 = bq.fade_array(wp, piv, 63.0)
    assert c2.dtype == np.float16 and c2.shape == (2, 4)
    # half floats: the pivot back within a few cm for offsets of tens of metres
    assert np.abs(wp + c2[:, :3].astype(np.float64) - np.array(piv)).max() < 0.02
    assert np.all(c2[:, 3] == np.float16(63.0))


def test_fade_coverage_out_in_and_complementary():
    band = bq.FADE_BAND
    cld = 90.0
    wp = np.zeros((1, 3))
    child = bq.fade_array(wp, [0.0, 0.0, 0.0], cld)
    parent = bq.fade_array(wp, [0.0, 0.0, 0.0], -cld)   # (codes as ends)
    for d in (0.0, 60.0, cld - band, cld - band / 2, cld - 1.0, cld, cld + 30.0):
        cam = [d, 0.0, 0.0]
        a_c = bq.fade_decode(child, wp, cam)[0]
        a_p = bq.fade_decode(parent, wp, cam)[0]
        assert abs(a_c + a_p - 1.0) < 1e-6, d          # no hole, no double cover
    assert bq.fade_decode(child, wp, [cld - band - 1, 0, 0])[0] == 1.0
    assert bq.fade_decode(child, wp, [cld + 1, 0, 0])[0] == 0.0
    assert abs(bq.fade_decode(child, wp, [cld - band / 2, 0, 0])[0] - 0.5) < 1e-6
    # |w| < FADE_MIN: no fade (also a missing CUSTOM2 read as (0, 0, 0, 1))
    none = np.array([[0.0, 0.0, 0.0, 1.0]], np.float16)
    assert bq.fade_decode(none, wp, [5000.0, 0, 0])[0] == 1.0


def test_coverage_measured_at_the_entity_position():
    """Every vertex of a placement fades together: the distance is to the pivot."""
    wp = np.array([[0.0, 0.0, 0.0], [30.0, 0.0, 0.0], [-30.0, 0.0, 0.0]])
    c2 = bq.fade_array(wp, [0.0, 0.0, 0.0], 60.0)
    a = bq.fade_decode(c2, wp, [50.0, 0.0, 0.0])
    assert np.allclose(a, a[0]) and abs(a[0] - 0.5) < 1e-3


def test_merge_carries_fade_only_for_faded_items(monkeypatch):
    prims = [("high", OPAQUE_X, QUAD, QUAD_IDX, None)]
    xf = list(IDENT)
    xf[9:12] = [10.0, 2.0, -5.0]
    surfs, _ = _merge(monkeypatch, prims, items=[("a", "high", xf, 0, 60.0)])
    s = surfs[(bq.OPAQUE, "p0")]
    assert s.has_fade
    fd = s.prims[0][8]
    assert fd.shape == (4, 4) and np.all(fd[:, 3] == np.float16(60.0))
    wp = s.prims[0][0].astype(np.float64)
    assert np.abs(wp + fd[:, :3].astype(np.float64) - [10.0, 2.0, -5.0]).max() < 0.01
    # the same placement without a code (4-element item): no fade data at all
    surfs2, _ = _merge(monkeypatch, prims, items=[("a", "high", xf, 0)])
    s2 = surfs2[(bq.OPAQUE, "p0")]
    assert not s2.has_fade and s2.prims[0][8] is None


def test_qmesh_custom2_present_only_with_fades(monkeypatch, tmp_path):
    prims = [("high", OPAQUE_X, QUAD, QUAD_IDX, None)]
    surfs, _ = _merge(monkeypatch, prims, items=[("a", "high", IDENT, 0, 60.0), ("a", "high", IDENT, 0)])
    st = bq.write_qmesh(tmp_path / "f.qmesh", bq.group_pages(surfs))
    head, d = _qmesh(tmp_path / "f.qmesh")
    arrs = head["surfaces"][0]["arrays"]
    assert "custom2" in arrs
    off, _ln = arrs["custom2"]
    tid, count = struct.unpack_from("<II", d, off)
    assert tid == bq.V_BYTES and count == 8 * 8   # 8 vertices x 4 halves
    c2 = np.frombuffer(d, np.float16, 32, off + 8).reshape(-1, 4)
    assert np.all(c2[:4, 3] == np.float16(60.0)) and np.all(c2[4:] == 0)   # the unfaded copy: zeros
    surfs2, _ = _merge(monkeypatch, prims, items=[("a", "high", IDENT, 0)])
    st2 = bq.write_qmesh(tmp_path / "n.qmesh", bq.group_pages(surfs2))
    head2, _d2 = _qmesh(tmp_path / "n.qmesh")
    assert "custom2" not in head2["surfaces"][0]["arrays"]
    # GPU estimate: 8 bytes per vertex more where present
    assert st["gpu_bytes"] - 2 * st2["gpu_bytes"] == 8 * 8


def test_unit_key_unchanged_without_fades():
    """Items with no fade keep their 4-element form: those units keep their merge key
    (the incremental rebuild re-merges only the units holding faded placements)."""
    u4 = {"items": [("a", "high", IDENT, 0)], "shadow": True}
    u5 = {"items": [("a", "high", IDENT, 0, 60.0)], "shadow": True}
    assert bq._unit_key(u4, {}, []) != bq._unit_key(u5, {}, [])
    assert bq._unit_key(u4, {}, []) == bq._unit_key({"items": [("a", "high", IDENT, 0)], "shadow": True}, {}, [])
    assert json.dumps(u4["items"])  # (json-serialisable as the key needs)


def test_family_child_measures_the_lod_entity(monkeypatch):
    """6th item element: the fade pivot (the family's LOD entity), not the child's own position."""
    prims = [("high", OPAQUE_X, QUAD, QUAD_IDX, None)]
    xf = list(IDENT)
    xf[9:12] = [10.0, 2.0, -5.0]
    surfs, _ = _merge(monkeypatch, prims, items=[("a", "high", xf, 0, 155.0, [40.0, 2.0, -5.0])])
    pr = surfs[(bq.OPAQUE, "p0")].prims[0]
    piv = pr[0].astype(np.float64) + pr[8][:, :3].astype(np.float64)
    assert np.abs(piv - [40.0, 2.0, -5.0]).max() < 0.05

def test_attach_orphans_joins_overlapping_orphans():
    """Fort Zancudo's water tower: orphan legs overlapping the family child (the cab) join the family."""
    def node(i, parent, lo, hi, arch=1):
        return SimpleNamespace(id=i, parent=parent, level=0, drop=False, hours=0, eset="", arch=arch, lo=lo, hi=hi)
    nodes = [node(0, 5, [0, 0, 10], [8, 8, 20]),      # cab: the family child
             node(1, -1, [0, 0, 0], [8, 8, 10.5]),    # legs: orphan touching the cab
             node(2, -1, [50, 50, 0], [52, 52, 3])]   # far orphan
    subs = [SimpleNamespace(id=0, cell=7, nodes=[0]), SimpleNamespace(id=1, cell=7, nodes=[1, 2])]
    fam = bq.Family(lod=5, child_lod_dist=299.0, home=0, kids=[0])
    info = {1: {"shaders": ["normal"]}}
    n = bq.attach_orphans({5: fam}, nodes, subs, info, lambda m: (m.lo, m.hi), log=lambda *a: None)
    assert n == 1 and fam.attached == [1]
    assert subs[0].nodes == [0, 1] and subs[1].nodes == [2]


def test_attach_orphans_leaves_orphans_drawn_past_the_hand_over():
    """World-pack round (Grove Street's pole flyer, sc1_props_flyers12, lodDist 100, family childLodDist 96):
    an orphan the game draws at least as far as the family's hand-over (lodDist x ORPHAN_LOD_SCALE >=
    childLodDist) stays independent; a shorter-lived piece (lodDist 40: 60 m < 96) joins."""
    def node(i, parent, lo, hi, lod_dist, arch=1):
        return SimpleNamespace(id=i, parent=parent, level=0, drop=False, hours=0, eset="", arch=arch, lo=lo, hi=hi,
                               lod_dist=lod_dist)
    nodes = [node(0, 5, [0, 0, 0], [8, 8, 10], 96.0),       # family child (the pole / wall)
             node(1, -1, [0, 0, 2], [1, 1, 3], 100.0),       # flyer on it: drawn to 150 m >= 96
             node(2, -1, [0, 0, 9], [8, 8, 11], 40.0)]       # small piece: drawn to 60 m < 96
    subs = [SimpleNamespace(id=0, cell=7, nodes=[0]), SimpleNamespace(id=1, cell=7, nodes=[1, 2])]
    fam = bq.Family(lod=5, child_lod_dist=96.0, home=0, kids=[0])
    info = {1: {"shaders": ["normal"]}}
    n = bq.attach_orphans({5: fam}, nodes, subs, info, lambda m: (m.lo, m.hi), log=lambda *a: None)
    assert n == 1 and fam.attached == [2]
    assert subs[0].nodes == [0, 2] and subs[1].nodes == [1]


def test_lone_fade_codes_keep_a_lone_family_member_solid():
    """Paleto shop-row hole (10-30): s21711d2 held the family's LOD model with its cross-fade code (-69) while every
    child was cut from that variant; with the fades off the shaders collapsed it (nothing drawn there). A family keeps
    its codes only where its model and a child are both picked; an orphan's own fade and a paired family stay."""
    picks = [[1, "high", 69.0, (0.0, 0.0, 0.0)],     # child of family 10 (its model is picked too)
             [10, "lod", -69.0],                      # family 10's model
             [20, "lod", -72.0],                      # family 20's model: its children were all cut
             [3, "high", 45.0, None],                 # an orphan's own fade (fade_far)
             [4, "high", 80.0, (1.0, 2.0, 3.0)]]      # child of family 30, whose model has no drawable here
    fam = [(10, False), (10, True), (20, True), None, (30, False)]
    assert bq.lone_fade_codes(picks, fam) == 2
    assert [p[2] for p in picks] == [69.0, -69.0, 0.0, 45.0, 0.0]
    assert picks[4][3] is None and picks[0][3] == (0.0, 0.0, 0.0)
