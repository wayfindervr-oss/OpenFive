"""Pre-baked night lighting (gta5/bakedlights.py): synthetic lights and qmesh files only."""

from __future__ import annotations

import struct
import sys
from pathlib import Path

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from gta5 import bakedlights as bl  # noqa: E402
import build_quest_pack as q  # noqa: E402


def _light(pos, dirn=(0, -1, 0), col=(1, 0.5, 0.25), inten=10.0, rng=10.0, kexp=0.0, cone_i=20.0, cone_o=40.0,
           typ=1, hours=0xF0003F) -> list[float]:
    """One lights.bin row (17 floats)."""
    return [*pos, *dirn, *col, inten, rng, kexp, cone_i, cone_o, 0.0, float(hours), float(typ << 2)]


def _set(tmp_path: Path, rows: list) -> bl.LightSet:
    p = tmp_path / "lights.bin"
    np.asarray(rows, np.float32).tofile(p)
    return bl.load_lights(p, None)


def test_hour_classes():
    assert bl.hour_class(0xF0003F) == 0
    assert bl.hour_class(0xE0007F) == 1
    assert bl.hour_class(0xFFFFFF) == 2
    assert bl.hour_class(0xE0001F) == 0     # 21 -> 04: two hours off A and off B (a tie: A)
    assert bl.hour_class(0xE000FF) == 1     # 21 -> 07: one hour off B
    assert bl.class_on(0, 20.5) and not bl.class_on(0, 6.0) and bl.class_on(1, 6.5) and not bl.class_on(1, 20.5)


def test_omni_falloff_and_facing(tmp_path):
    ls = _set(tmp_path, [_light((0, 5, 0), typ=1, kexp=0.0)])
    pos = np.array([[0, 0, 0], [0, 0, 0], [0, -6, 0], [0, 4, 0]], np.float64)
    nrm = np.array([[0, 1, 0], [0, -1, 0], [0, 1, 0], [0, 1, 0]], np.float64)
    tot, bc = bl.light_sum(ls, np.array([0]), pos, nrm)
    x = 0.5
    want = 10.0 * (1 - x * x) ** 2
    assert np.allclose(tot[0], np.array([1, 0.5, 0.25]) * want)
    assert np.all(tot[1] == 0)            # facing away
    assert np.all(tot[2] == 0)            # out of range
    assert tot[3, 0] > tot[0, 0]          # nearer: brighter
    assert np.allclose(bc[0], [want * np.mean([1, 0.5, 0.25]), 0, 0])


def test_codewalker_curve_and_spot_cone(tmp_path):
    ls = _set(tmp_path, [_light((0, 5, 0), typ=2, kexp=64.0, cone_i=20.0, cone_o=40.0)])
    pos = np.array([[0, 0, 0], [3, 0, 0], [5, 0, 0]], np.float64)
    nrm = np.tile([0.0, 1.0, 0.0], (3, 1))
    tot, _ = bl.light_sum(ls, np.array([0]), pos, nrm)
    assert np.isclose(tot[0, 0], 10.0 * (1 - 0.5) / (1 + 64 * 0.25))
    assert tot[1, 0] > 0 and tot[1, 0] < tot[0, 0] * 0.8   # inside the outer cone (31 deg), past the inner
    assert tot[2, 0] == 0                                  # 45 deg: outside the cone


def test_encode_decode_roundtrip():
    tot = np.array([[1.0, 2.0, 0.5], [100.0, 50.0, 10.0], [0.0, 0.0, 0.0]])
    bc = np.array([[1.0, 0.0, 0.0], [0.0, 3.0, 1.0], [0, 0, 0]])
    c3 = bl.encode(tot, bc)
    assert c3.dtype == np.uint8 and c3.shape == (3, 4)
    full = bl.decode(c3, (1.0, 1.0, 1.0))
    assert np.allclose(full[:2], tot[:2], rtol=0.05, atol=0.01)
    only_b = bl.decode(c3, (0.0, 1.0, 0.0))
    assert np.allclose(only_b[1], tot[1] * 0.75, rtol=0.06)
    assert np.allclose(bl.decode(c3, (1.0, 0.0, 0.0))[0], tot[0], rtol=0.05)
    assert np.all(c3[2] == 0)


def _unit(tmp_path: Path) -> Path:
    s = q.SurfaceAcc(q.OPAQUE, "g0_0_o512k0")
    pos = np.array([[0, 0, 0], [1, 0, 0], [0, 0, 1]], np.float32)
    s.add(pos, np.tile([0, 1, 0], (3, 1)), np.full((3, 4), 255, np.uint8), np.zeros((3, 2)),
          np.zeros((3, 4), np.uint8), np.zeros((3, 2)), np.array([0, 1, 2], np.uint32))
    w = q.SurfaceAcc(q.WATER, "")
    w.add(pos + 0, np.tile([0, 1, 0], (3, 1)), np.full((3, 4), 255, np.uint8), np.zeros((3, 2)),
          np.zeros((3, 4), np.uint8), np.zeros((3, 2)), np.array([0, 1, 2], np.uint32))
    p = tmp_path / "u.qmesh"
    q.write_qmesh(p, [s, w])
    return p


def test_bake_qmesh_adds_custom3_and_is_incremental(tmp_path):
    p = _unit(tmp_path)
    ls = _set(tmp_path, [_light((0.3, 3, 0.3), rng=8.0)])
    r = bl.bake_qmesh(p, ls)
    assert r["state"] == "baked" and r["lit_verts"] == 3
    head, buf = bl.read_qmesh(p)
    op, wa = head["surfaces"]
    assert "custom3" in op["arrays"] and "custom3" not in wa["arrays"]   # water takes none
    off, _ln = op["arrays"]["custom3"]
    tid, cnt = struct.unpack_from("<II", buf, off)
    assert tid == 29 and cnt == 12
    # the other arrays survive the rewrite
    v = bl._arr(buf, op["arrays"]["vertex"], np.float32, 3)
    assert v.shape == (3, 3) and abs(float(v[1, 0]) - 1.0) < 0.01
    mt = p.stat().st_mtime_ns
    r2 = bl.bake_qmesh(p, ls, prev_key=r["key"])
    assert r2["state"] == "unchanged" and p.stat().st_mtime_ns == mt
    # the light moves away: the bake is removed
    far = _set(tmp_path, [_light((500, 3, 500), rng=8.0)])
    r3 = bl.bake_qmesh(p, far, prev_key=r["key"])
    assert r3["state"] == "cleared"
    head, _ = bl.read_qmesh(p)
    assert all("custom3" not in s["arrays"] for s in head["surfaces"])
    assert bl.bake_qmesh(p, far, prev_key=r3["key"])["state"] == "unchanged"


def test_remerged_unit_is_baked_again(tmp_path):
    p = _unit(tmp_path)
    ls = _set(tmp_path, [_light((0.3, 3, 0.3), rng=8.0)])
    r = bl.bake_qmesh(p, ls)
    import os
    import time
    time.sleep(0.01)
    _unit(tmp_path)                     # the merge writes the unit again (no CUSTOM3)
    os.utime(p, ns=(time.time_ns(), time.time_ns()))
    r2 = bl.bake_qmesh(p, ls, prev_key=r["key"])
    assert r2["state"] == "baked"
    head, _ = bl.read_qmesh(p)
    assert "custom3" in head["surfaces"][0]["arrays"]


def test_baked_light_flags_inside_rect(tmp_path):
    # GTA (x, y) = Godot (x, -z): a light at GTA (100, -900) reach 10 inside, one at the rect's edge outside
    ls = _set(tmp_path, [_light((100, 30, 900), rng=10.0), _light((65, 30, 900), rng=10.0)])
    f = q.baked_light_flags(ls, (60, -1100, 330, -780))
    assert f.tolist() == [1, 0]


# ---------------------------------------------------------------- interiors round 2: baked interior lights

def _ilight(pos, typ=2, inten=10.0, rng=8.0, kexp=8.0, cone_o=60.0, extent=0.0, hours=0xF0003F) -> dict:
    d = {"pos": list(pos), "dir": [0.0, -1.0, 0.0], "type": typ, "colour": [1.0, 1.0, 1.0], "intensity": inten,
         "falloff": rng, "falloff_exponent": kexp, "cone_inner": 0.0, "cone_outer": cone_o, "hours": hours}
    if extent:
        d["extent"] = extent
        d["dir"] = [1.0, 0.0, 0.0]
    return d


def _floor_unit(tmp_path: Path, size: float = 8.0, name: str = "f.qmesh") -> Path:
    """Two 8 m floor triangles sharing the diagonal through other vertex indices (a UV seam), and a blend decal."""
    s = q.SurfaceAcc(q.OPAQUE, "g0_0_o512k0")
    p = np.array([[0, 0, 0], [size, 0, 0], [size, 0, size], [0, 0, size]], np.float32)
    up = np.tile([0, 1, 0], (3, 1))
    for tri in ((0, 2, 1), (0, 3, 2)):
        s.add(p[list(tri)], up, np.full((3, 4), 255, np.uint8), np.zeros((3, 2)), np.zeros((3, 4), np.uint8),
              np.zeros((3, 2)), np.array([0, 1, 2], np.uint32))
    b = q.SurfaceAcc(q.BLEND, "g0_0_a512k0")
    b.add(p[[0, 2, 1]] + np.float32([0, 0.01, 0]), up, np.full((3, 4), 255, np.uint8), np.zeros((3, 2)),
          np.zeros((3, 4), np.uint8), np.zeros((3, 2)), np.array([0, 1, 2], np.uint32))
    path = tmp_path / name
    q.write_qmesh(path, [s, b])
    return path


def test_sealed_interiors_rule():
    mods = {"carpark": {"natural_ambient_multiplier": [0.0, 0.0]}, "shop247": {"natural_ambient_multiplier": [1.0]},
            "shop247_none": {"natural_ambient_multiplier": [0.0]}}
    ints = [{"id": "park#0", "rooms": [{"limbo": True, "timecycle": ""}, {"timecycle": "carpark"}]},
            {"id": "shop#0", "rooms": [{"timecycle": "shop247"}, {"timecycle": "shop247_none"}]},
            {"id": "none#0", "rooms": [{"timecycle": "unknown"}]}]
    assert bl.sealed_interiors(ints, mods) == {"park#0"}


def test_interior_units_from_sets():
    man = {"subs": [{"sets": [["s1e0", "@dt1_05_carpark#0:1"], ["s1e1", "@v_x#2:0^"], ["s1e2", "%ch1_01_day"]]}]}
    assert q.interior_units(man) == {"s1e0": "dt1_05_carpark#0", "s1e1": "v_x#2"}


def _edges(pos: np.ndarray, t: np.ndarray) -> dict:
    cnt: dict = {}
    for tri in t:
        for u, v in ((tri[0], tri[1]), (tri[1], tri[2]), (tri[2], tri[0])):
            k = tuple(sorted((tuple(np.round(pos[u], 5)), tuple(np.round(pos[v], 5)))))
            cnt[k] = cnt.get(k, 0) + 1
    return cnt


def test_tessellate_is_conforming_and_keeps_attributes(tmp_path):
    p = _floor_unit(tmp_path)
    head, buf = bl.read_qmesh(p)
    arrays, tris = bl._read_surface(buf, head["surfaces"][0])
    ls = bl.interior_light_set([_ilight((4, 3, 4))])
    a2, t2 = bl.tessellate(arrays, tris, ls, np.array([0]), edge=2.0)
    pos = a2["vertex"][1].astype(np.float64)
    e = np.concatenate([pos[t2[:, 0]] - pos[t2[:, 1]], pos[t2[:, 1]] - pos[t2[:, 2]], pos[t2[:, 2]] - pos[t2[:, 0]]])
    assert np.linalg.norm(e, axis=1).max() <= 2.0 + 1e-6
    # area and winding (the side the normal faces) kept
    p0 = arrays["vertex"][1].astype(np.float64)
    s0 = np.sign(np.cross(p0[tris[0, 1]] - p0[tris[0, 0]], p0[tris[0, 2]] - p0[tris[0, 0]])[1])
    cr = np.cross(pos[t2[:, 1]] - pos[t2[:, 0]], pos[t2[:, 2]] - pos[t2[:, 0]])
    assert np.isclose(0.5 * np.abs(cr[:, 1]).sum(), 64.0)
    assert np.all(np.sign(cr[:, 1]) == s0)
    # conforming: every edge is used by two triangles inside and one on the border, the square's sides in 2 m pieces
    cnt = _edges(pos, t2)
    assert set(cnt.values()) <= {1, 2}
    assert sum(1 for c in cnt.values() if c == 1) == 4 * 4
    # attributes: normals still up, half-float custom1 carried for every vertex
    assert np.allclose(a2["normal"][1], [0, 1, 0])
    assert a2["custom1"][1].dtype == np.float16 and len(a2["custom1"][1]) == len(pos)
    assert a2["custom0"][1].dtype == np.uint8 and len(a2["custom0"][1]) == len(pos)


def test_tessellate_leaves_unlit_triangles(tmp_path):
    p = _floor_unit(tmp_path)
    head, buf = bl.read_qmesh(p)
    arrays, tris = bl._read_surface(buf, head["surfaces"][0])
    far = bl.interior_light_set([_ilight((500, 3, 500))])
    a2, t2 = bl.tessellate(arrays, tris, far, np.array([0]))
    assert len(t2) == len(tris) and len(a2["vertex"][1]) == len(arrays["vertex"][1])


def test_bake_interior_unit_code_and_cut(tmp_path):
    p = _floor_unit(tmp_path)
    ext = _set(tmp_path, [_light((4, 3, 4), rng=8.0)])
    iset = bl.interior_light_set([_ilight((4, 3, 4)), _ilight((2, 2.5, 2), typ=4, inten=0.5, rng=1.0, extent=1.2),
                                  _ilight((1, 2, 1), rng=0.01)])   # a corona-only light (no range): left out
    assert len(iset) == 2 and np.isclose(iset.cos_i[1], 0.6)
    r = bl.bake_qmesh(p, ext, interior=iset)
    assert r["state"] == "baked" and r["tris_added"] > 0
    head, buf = bl.read_qmesh(p)
    op, bd = head["surfaces"]
    assert op["tris"] + bd["tris"] == r["tris_after"]
    c3 = bl._arr(buf, op["arrays"]["custom3"], np.uint8, 4)
    assert len(c3) == op["verts"]
    lit = c3[:, :3].max(1) > 0
    assert lit.any() and np.all(c3[lit, 3] == bl.INTERIOR_CODE) and np.all(c3[~lit, 3] == 0)
    assert "custom3" in bd["arrays"] and bd["tris"] > 1   # the decal over the floor is cut and lit too
    pos = bl._arr(buf, op["arrays"]["vertex"], np.float32, 3)
    centre = np.argmin(np.linalg.norm(pos - [4, 0, 4], axis=1))
    corner = np.argmin(np.linalg.norm(pos - [0, 0, 8], axis=1))
    assert int(c3[centre, 0]) > int(c3[corner, 0])          # a pool under the spot
    idx = bl._arr(buf, op["arrays"]["index"], np.int32, 1)
    assert len(idx) == 3 * op["tris"] and idx.max() < op["verts"]
    # incremental: unchanged with the same lights; a forced re-bake does not cut again
    assert bl.bake_qmesh(p, ext, prev_key=r["key"], interior=iset)["state"] == "unchanged"
    r3 = bl.bake_qmesh(p, ext, interior=iset, force=True)
    assert r3["tris_added"] == 0 and r3["tris_after"] == r["tris_after"]


def test_interior_code_never_from_map_lights():
    rng = np.random.default_rng(1)
    c3 = bl.encode(rng.uniform(0, 50, (4000, 3)), rng.uniform(0, 1, (4000, 3)) ** 4)
    assert c3[:, 3].max() <= 241 < bl.INTERIOR_CODE


def test_pool_lights_cut_exterior_floor(tmp_path, monkeypatch):
    # env round 10-26 (opt-in, QC_EXT_TESS=1 at build): a steep short light (k 64, 10 m) is a pool light, its reach
    # where its attenuation falls to 5 %; a soft street lamp (k 8) is not; the floor under the pool is cut, off: not
    ls = _set(tmp_path, [_light((4.0, 0.6, 4.0), kexp=64.0, rng=10.0, typ=1), _light((40.0, 6.0, 40.0), kexp=8.0, rng=20.0)])
    ps = bl.pool_set(ls)
    assert 3.5 < ps.reach[0] < 4.5 and ps.reach[1] == 0.0
    monkeypatch.setattr(bl, "EXT_TESS", False)
    a = bl.bake_qmesh(_floor_unit(tmp_path, name="a.qmesh"), ls)
    assert "tris_added" not in a
    monkeypatch.setattr(bl, "EXT_TESS", True)
    b = bl.bake_qmesh(_floor_unit(tmp_path, name="b.qmesh"), ls)
    assert b["tris_added"] > 0 and b["key"].split("@")[0].endswith(f":x{bl.EXT_TESS_VERSION}:{bl.EXT_TESS_EDGE}")
