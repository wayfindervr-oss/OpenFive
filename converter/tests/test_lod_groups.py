"""Perf round 72 on High (2): merged LOD cell groups (converter/lod_groups.py), on synthetic qmeshes."""

from __future__ import annotations

import sys
from pathlib import Path

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

import build_quest_pack as q  # noqa: E402
import lod_groups as lg  # noqa: E402


def _member(tmp: Path, name: str, x0: float, surfaces: list[tuple[int, list[str], float]]) -> tuple[dict, bytes]:
    """A member qmesh written by the pack's own writer: per surface (kind, pages, layer) one triangle at x0."""
    accs = []
    for kind, pages, layer in surfaces:
        s = q.SurfaceAcc(kind, pages[0], pages if len(pages) > 1 else None)
        lay = np.zeros((3, 4), np.float32)
        cols = 4 if kind == q.TERRAIN else 1
        lay[:, :cols] = layer
        if kind != q.TERRAIN:
            lay[:, 1] = -5.0   # an emissive code: never remapped
        pos = np.array([[x0, 10.0, 0.0], [x0 + 1.003, 10.0, 0.0], [x0, 11.0, 0.5]], np.float64)
        s.add(pos, np.tile([0, 1, 0], (3, 1)), np.full((3, 4), 200, np.uint8), np.array([[0, 0], [3.5, 0], [0, 7.25]]),
              np.full((3, 4), 9, np.uint8), lay, np.array([0, 1, 2], np.uint32))
        accs.append(s)
    q.write_qmesh(tmp / f"{name}.qmesh", accs)
    return lg.read_qmesh(tmp / f"{name}.qmesh")


def test_slot_codes_and_shader_rule():
    for slot in range(lg.MAX_MEMBERS):
        code = lg.slot_code(slot)
        w = code / 255.0
        # the shaders' qc_cell_hidden: 0 < w < 0.6, code multiple of 8, slot = code / 8 - 1; never a fade (|w| >= 2)
        assert 0.0 < w < 0.6 and code % 8 == 0 and code // 8 - 1 == slot
    try:
        lg.slot_code(lg.MAX_MEMBERS)
        assert False
    except ValueError:
        pass


def test_decoded_positions_match_the_16bit_grid():
    q0 = q.POS_Q0
    p = q.snap_positions(np.array([[1.2345, -7.891, 300.1]]), q0)
    d = lg.decoded_positions(p, q0)
    # Godot's compressed decode: trunc((p - o) / q) q + o, o a multiple of q -> floor(p / q) q
    o = np.floor(p.astype(np.float64).min(0) / q0) * q0 - 10 * q0
    k = np.trunc((p.astype(np.float64) - o) / q0)
    assert np.allclose(d, o + k * q0, atol=1e-6)


def test_merge_bins_pages_and_remaps_slots(tmp_path):
    a = _member(tmp_path, "c1", 0.0, [(q.OPAQUE, ["pA"], 3.0), (q.CUTOUT, ["pT"], 1.0)])
    # member 2: a grouped opaque surface over two pages, layer 5 of its slot 1 (= page pB)
    b = _member(tmp_path, "c2", 100.0, [(q.OPAQUE, ["pA", "pB"], 5.0 + q.SLOT_STRIDE), (q.TERRAIN, ["pG"], 2.0)])
    surfs = lg.merge_members([a, b])
    kinds = [s.kind for s in surfs]
    assert kinds.count("opaque") == 1 and kinds.count("cutout") == 1 and kinds.count("terrain") == 1
    op = next(s for s in surfs if s.kind == "opaque")
    assert op.pages == ["pA", "pB"]
    assert len(op.pos) == 6 and len(op.idx) == 6
    # member 0's vertices: slot code 8, layer 3 on page pA (slot 0); member 1's: code 16, layer 5 on pB (slot 1)
    m0 = op.c2[:, 3] == lg.slot_code(0)
    m1 = op.c2[:, 3] == lg.slot_code(1)
    assert m0.sum() == 3 and m1.sum() == 3
    assert np.all(op.c1[m0, 0] == 3.0) and np.all(op.c1[m1, 0] == 5.0 + q.SLOT_STRIDE)
    assert np.all(op.c1[:, 1] == -5.0)   # the emissive code untouched
    assert np.all(op.c2[:, :3] == 0)
    # the second member's indices offset past the first's vertices
    assert sorted(op.idx.tolist()) == [0, 1, 2, 3, 4, 5]
    # positions: where each member's 16-bit grid put them
    qa = lg.read_head(tmp_path / "c1.qmesh")["qbox"][3]
    assert np.allclose(op.pos[m0][1], [np.floor(1.003 / qa) * qa, np.floor(10.0 / qa) * qa, 0.0], atol=1e-6)
    ter = next(s for s in surfs if s.kind == "terrain")
    assert np.all(ter.c1[:, :4] == 2.0) and np.all(ter.c2[:, 3] == lg.slot_code(1))


def test_more_than_eight_pages_split_into_bundles(tmp_path):
    mem = [_member(tmp_path, f"c{i}", 10.0 * i, [(q.OPAQUE, [f"p{i}"], 1.0)]) for i in range(11)]
    surfs = lg.merge_members(mem)
    assert [len(s.pages) for s in surfs] == [8, 3]
    # every vertex's layer slot points at its own member's page
    for s in surfs:
        for v in range(len(s.pos)):
            slot = int(s.c2[v, 3]) // 8 - 1
            assert s.pages[int(s.c1[v, 0]) // q.SLOT_STRIDE] == f"p{slot}"


def test_blend_keeps_order(tmp_path):
    a = _member(tmp_path, "c1", 0.0, [(q.BLEND, ["b1"], 1.0), (q.BLEND, ["b2"], 1.0)])
    b = _member(tmp_path, "c2", 50.0, [(q.BLEND, ["b3"], 1.0)])
    surfs = lg.merge_members([a, b])
    assert len(surfs) == 1 and surfs[0].pages == ["b1", "b2", "b3"]
    # draw order = member 0's surfaces in their order, then member 1's
    assert surfs[0].c2[:, 3].tolist() == [8, 8, 8, 8, 8, 8, 16, 16, 16]
    assert (surfs[0].c1[:, 0] // q.SLOT_STRIDE).tolist() == [0, 0, 0, 1, 1, 1, 2, 2, 2]


def test_write_and_read_back(tmp_path):
    a = _member(tmp_path, "c1", 0.0, [(q.OPAQUE, ["pA"], 3.0)])
    b = _member(tmp_path, "c2", 10.0, [(q.OPAQUE, ["pB"], 4.0)])
    st = lg.write_group_qmesh(tmp_path / "cg0.qmesh", lg.merge_members([a, b]))
    assert st["tris"] == 2 and st["verts"] == 6 and st["surfaces"] == 1
    head, buf = lg.read_qmesh(tmp_path / "cg0.qmesh")
    assert head["uncompressed"] and head["c2"] == "rgba8"
    s = head["surfaces"][0]
    assert s["pages"] == ["pA", "pB"] and s["layers"] == 4
    arr = lg.surface_arrays(s, buf)
    assert arr["vertex"].shape == (6, 3) and arr["custom0"].shape == (6, 4)
    tid, count, data = lg._blob(buf, s["arrays"]["custom2"])
    assert tid == lg.V_BYTES and count == 24 and list(data[3:24:4]) == [8, 8, 8, 16, 16, 16]


def test_groupable_rules():
    ok = {"surfaces": [{"kind": "opaque", "arrays": {}}]}
    assert lg.groupable(ok, 500)
    assert not lg.groupable(ok, lg.MAX_MEMBER_TRIS + 1)
    assert not lg.groupable({"surfaces": [{"kind": "water_prop", "arrays": {}}]}, 10)
    assert not lg.groupable({"surfaces": [{"kind": "opaque", "arrays": {"custom2": [0, 8]}}]}, 10)
    assert not lg.groupable({"surfaces": []}, 0)


def test_plan_groups_siblings_only_and_split():
    cells = [{"id": 0, "level": 2, "parent": -1, "self": "c0"}]
    units = {}
    heads = {}
    # parent 0: 20 level-1 children in a row 40 m apart (-> split: <= 16 members, <= 640 m)
    for i in range(20):
        cid = 1 + i
        box = [[40.0 * i, 0.0, 0.0], [40.0 * i + 30.0, 5.0, 30.0]]
        cells.append({"id": cid, "level": 1, "parent": 0, "self": f"c{cid}", "aabb": box})
        units[f"c{cid}"] = {"tris": 400, "aabb": box}
        heads[f"c{cid}"] = {"surfaces": [{"kind": "opaque", "arrays": {}}]}
    # parent 100 (another level-2 cell): one child only -> no group
    cells.append({"id": 100, "level": 2, "parent": -1, "self": "c100"})
    cells.append({"id": 101, "level": 1, "parent": 100, "self": "c101", "aabb": [[0, 0, 0], [1, 1, 1]]})
    units["c101"] = {"tris": 10, "aabb": [[0, 0, 0], [1, 1, 1]]}
    heads["c101"] = {"surfaces": [{"kind": "opaque", "arrays": {}}]}
    groups = lg.plan_groups(cells, units, heads, (1,))
    members = [m for g in groups for m in g.members]
    assert sorted(members) == list(range(1, 21))
    assert all(2 <= len(g.members) <= lg.MAX_MEMBERS for g in groups)
    assert all(g.parent == 0 and g.level == 1 for g in groups)
    assert [g.uid for g in groups] == [f"cg{i}" for i in range(len(groups))]
    for g in groups:
        xs = [40.0 * (m - 1) for m in g.members]
        assert max(xs) + 30.0 - min(xs) <= lg.MAX_EXTENT[1]
    # near / radius: only the children within reach
    near = lg.plan_groups(cells, units, heads, (1,), near=(0.0, 0.0), radius=100.0)
    assert sorted(m for g in near for m in g.members) == [1, 2, 3]   # (boxes from 0, 40, 80 m; the 4th starts at 120)
