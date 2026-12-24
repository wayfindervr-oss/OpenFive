"""Synthetic tests for the Quest pack (build_quest_pack.py): LOD-tree cells,
drawable LOD picks, material classes, the qmesh container, DDS levels and
the collision heightfield. No game data needed."""

from __future__ import annotations

import json
import struct

import numpy as np

import build_quest_pack as q


def _node(i, level, x, y, parent=-1, kids=(), num_children=0, lod_dist=100.0):
    n = q.Node(id=i, level=level, lod_level=0, pos=np.array([x, y, 0.0]), arch=1000 + i, xf=[1, 0, 0, 0, 1, 0, 0, 0, 1, x, 0, -y],
               lod_dist=lod_dist, num_children=num_children, parent=parent, kids=list(kids))
    n.key_pos = (x, y)
    n.included = True
    n.area = True
    return n


def test_cells_follow_lod_parents():
    # SLOD1 (level 2) at the origin with two LODs (level 1) in different 128 m
    # squares; each LOD has one HD child; plus one orphan HD prop.
    nodes = [
        _node(0, 2, 10, 10, kids=(1, 2), num_children=2),
        _node(1, 1, 20, 20, parent=0, kids=(3,), num_children=1),
        _node(2, 1, 300, 20, parent=0, kids=(4,), num_children=1),
        _node(3, 0, 25, 25, parent=1),
        _node(4, 0, 290, 30, parent=2),
        _node(5, 0, 1000, 1000),
    ]
    for n in nodes:
        n.openable = n.level > 0
    for n in (nodes[3], nodes[4]):
        p = nodes[n.parent]
        n.key_pos = (float(p.pos[0]), float(p.pos[1]))
    cells, subs = q.build_cells(nodes)
    by_node = {}
    for c in cells:
        for nid in c.nodes:
            by_node[nid] = c
    c0, c1, c2 = by_node[0], by_node[1], by_node[2]
    assert c0.level == 2 and c1.level == 1 and c2.level == 1
    # both LODs hang under the SLOD1's cell: opening it swaps exactly its descendants
    assert c1.id in c0.children and c2.id in c0.children
    assert c1.id != c2.id
    # HD children sit in sub-chunks of their LOD's cell
    sub_of = {nid: s for s in subs for nid in s.nodes}
    assert sub_of[3].cell == c1.id and sub_of[4].cell == c2.id
    # the orphan gets placeholder cells of its own (no meshes above it)
    s5 = sub_of[5]
    assert not cells[s5.cell].nodes
    top = cells[s5.cell]
    while top.parent >= 0:
        top = cells[top.parent]
        assert not top.nodes
    assert top.level == q.TOP


def test_top_level_cells_per_entity():
    # perf round 1 (QC_TOP_PER_ENTITY=1, off by default): two SLOD3 (level 4) entities in one 2 km square get a
    # cell each, so each hands over to its own SLOD2 children; the default layout shares one cell
    nodes = [_node(0, 4, 100, 100, kids=(2,), num_children=1), _node(1, 4, 900, 100, kids=(3,), num_children=1),
             _node(2, 3, 100, 100, parent=0), _node(3, 3, 900, 100, parent=1)]
    for n in nodes:
        n.openable = True
    cells, _subs = q.build_cells(nodes, top_per_entity=True)
    owner = {nid: c for c in cells for nid in c.nodes}
    assert owner[0].id != owner[1].id and owner[0].level == owner[1].level == q.TOP
    assert owner[2].parent == owner[0].id and owner[3].parent == owner[1].id
    # each opens at its own entity's childLodDist (manifest "r"); one without it keeps the streamer's radius
    nodes[0].child_lod_dist = 2500.0
    q.top_open_radius(cells, nodes)
    assert owner[0].open_r == 2500.0 and owner[1].open_r == 0.0
    cells, _subs = q.build_cells(nodes, top_per_entity=False)
    owner = {nid: c for c in cells for nid in c.nodes}
    assert owner[0].id == owner[1].id and set(owner[0].children) == {owner[2].id, owner[3].id}


def test_unopenable_cells_are_separate():
    nodes = [_node(0, 1, 10, 10, num_children=0), _node(1, 1, 20, 20, kids=(2,), num_children=1), _node(2, 0, 20, 20, parent=1)]
    nodes[0].openable = False
    nodes[1].openable = True
    nodes[2].key_pos = (20.0, 20.0)
    cells, _subs = q.build_cells(nodes)
    owner = {nid: c for c in cells for nid in c.nodes}
    assert owner[0].id != owner[1].id
    assert owner[0].openable is False and owner[1].openable is True


def test_pick_lod_follows_drawable_distances():
    info = {"lods": {"high": 900, "med": 300, "low:ns": 80}, "lod_dists": [30.0, 80.0, 200.0, 9998.0]}
    assert q.pick_lod(info, 0) == "high"
    assert q.pick_lod(info, 50) == "med"
    assert q.pick_lod(info, 150) == "low"
    assert q.pick_lod(info, 500) == "low"  # vlow missing: the nearest coarser-or-finer one
    assert q.pick_lod({"lods": {}}, 0) is None


def test_classify_buckets():
    assert q.classify({"shader": "normal_spec", "bucket": 0, "textures": {"DiffuseSampler": "a"}})[0] == q.OPAQUE
    assert q.classify({"shader": "cutout_fence", "bucket": 3, "textures": {"DiffuseSampler": "a"}})[0] == q.CUTOUT
    k, info = q.classify({"shader": "decal", "bucket": 2, "textures": {"DiffuseSampler": "a"}})
    assert k == q.BLEND and info["decal"]
    k, info = q.classify({"shader": "terrain_cb_w_4lyr", "bucket": 0,
                          "textures": {f"TextureSampler_layer{i}": f"t{i}" for i in range(4)}})
    assert k == q.TERRAIN and info["layers"] == ["t0", "t1", "t2", "t3"]
    assert q.classify({"shader": "water_river", "bucket": 6, "textures": {"x": "y"}}) is None
    # row 15: shadow proxies are shadow-only surfaces now (were skipped)
    assert q.classify({"shader": "trees_shadow_proxy", "bucket": 3, "textures": {"x": "y"}})[0] == q.SHADOW
    k, info = q.classify({"shader": "trees_normal", "bucket": 3, "textures": {"DiffuseSampler": "a"}})
    assert k == q.CUTOUT and abs(info["alpha_mult"] - 0.5 / 0.35) < 1e-6


def test_qmesh_container(tmp_path):
    s = q.SurfaceAcc(q.OPAQUE)
    pos = np.array([[0, 0, 0], [1, 0, 0], [0, 1, 0]], np.float32)
    s.add(pos, np.tile([0, 0, 1], (3, 1)), np.full((3, 4), 255, np.uint8), np.zeros((3, 2)), np.zeros((3, 4), np.uint8),
          np.full((3, 2), 7.0), np.array([0, 1, 2], np.uint32))
    st = q.write_qmesh(tmp_path / "u.qmesh", [s])
    assert st["tris"] == 1 and st["verts"] == 3
    import zlib
    raw = (tmp_path / "u.qmesh").read_bytes()
    assert raw[:4] == b"QMSZ"
    hl = struct.unpack_from("<I", raw, 4)[0]
    head = json.loads(raw[8:8 + hl])
    d = zlib.decompress(raw[8 + hl:])
    assert len(d) == head["raw"]
    off, ln = head["surfaces"][0]["arrays"]["vertex"]
    tid, count = struct.unpack_from("<II", d, off)
    assert tid == q.V_VEC3 and count == 3 and ln == 8 + 36
    off, _ln = head["surfaces"][0]["arrays"]["index"]
    tid, count = struct.unpack_from("<II", d, off)
    assert tid == q.V_INT32 and count == 3
    off, _ln = head["surfaces"][0]["arrays"]["custom1"]
    tid, count = struct.unpack_from("<II", d, off)
    assert tid == q.V_BYTES and count == 3 * 2 * 2  # two half floats per vertex
    assert np.frombuffer(d, np.float16, 6, off + 8)[0] == 7.0


def _tri_surface(kind: int, page: str, layer: float, nlay: int = 4) -> "q.SurfaceAcc":
    s = q.SurfaceAcc(kind, page)
    lay = np.zeros((3, nlay), np.float32)
    lay[:, :4 if kind == q.TERRAIN else 1] = layer
    if kind != q.TERRAIN:
        lay[:, 1] = -5.0   # emissive code: never shifted
    s.add(np.eye(3), np.tile([0, 1, 0], (3, 1)), np.full((3, 4), 255, np.uint8), np.zeros((3, 2)),
          np.zeros((3, 4), np.uint8), lay, np.array([0, 1, 2], np.uint32))
    return s


def test_group_pages_bundles_and_slots(tmp_path):
    surfs = {}
    for i in range(10):   # ten opaque pages -> bundles of 8 + 2
        surfs[(q.OPAQUE, f"g0_0_o256k{i}")] = _tri_surface(q.OPAQUE, f"g0_0_o256k{i}", 3.0)
    surfs[(q.TERRAIN, "g0_0_o512k0")] = _tri_surface(q.TERRAIN, "g0_0_o512k0", 5.0)
    surfs[(q.TERRAIN, "g0_0_o512k1")] = _tri_surface(q.TERRAIN, "g0_0_o512k1", 6.0)
    surfs[(q.WATER, "")] = _tri_surface(q.WATER, "", 0.0)
    out = q.group_pages(surfs)
    kinds = [(s.kind, s.arrays) for s in out]
    assert len(out) == 4   # water + opaque 8 + opaque 2 + terrain 2
    assert (q.WATER, None) in kinds
    op = [s for s in out if s.kind == q.OPAQUE]
    assert [len(s.arrays) for s in op] == [8, 2]
    assert op[0].arrays == sorted(op[0].arrays) and op[0].array == op[0].arrays[0]
    # slot k: layer + 128 k on x only; the emissive code (y) untouched
    for k, p in enumerate(op[0].prims):
        assert float(p[5][0, 0]) == 3.0 + q.SLOT_STRIDE * k
        assert float(p[5][0, 1]) == -5.0
    assert float(op[1].prims[1][5][0, 0]) == 3.0 + q.SLOT_STRIDE
    ter = [s for s in out if s.kind == q.TERRAIN][0]
    assert ter.prims[1][5][0].tolist() == [6.0 + q.SLOT_STRIDE] * 4
    # the qmesh names the slot pages; one-page surfaces do not
    q.write_qmesh(tmp_path / "g.qmesh", out)
    raw = (tmp_path / "g.qmesh").read_bytes()
    hl = struct.unpack_from("<I", raw, 4)[0]
    head = json.loads(raw[8:8 + hl])
    assert [s.get("pages") for s in head["surfaces"]] == [None, op[0].arrays, op[1].arrays, ter.arrays]


def test_group_pages_keeps_blend_per_page_when_off():
    surfs = {(q.BLEND, p): _tri_surface(q.BLEND, p, 2.0) for p in ("a", "b", "c")}
    out = q.group_pages(surfs, group_blend=False)
    assert [(s.array, s.arrays) for s in out] == [("a", None), ("b", None), ("c", None)]
    assert all(float(s.prims[0][5][0, 0]) == 2.0 for s in out)


def test_group_pages_bundles_blend_in_first_use_order():
    # perf round 1: blend pages in the order merge_unit met them (not sorted), 8 per surface,
    # the primitives page by page in that order (the decals stack as the per-page surfaces drew them)
    order = ["z", "c", "q", "a", "m", "b", "y", "d", "k", "e"]
    surfs = {(q.BLEND, p): _tri_surface(q.BLEND, p, 2.0) for p in order}
    surfs[(q.OPAQUE, "o")] = _tri_surface(q.OPAQUE, "o", 1.0)
    out = q.group_pages(surfs)
    blends = [s for s in out if s.kind == q.BLEND]
    assert [s.arrays for s in blends] == [order[:8], order[8:]]
    assert out.index(blends[0]) < out.index(blends[1]) < out.index([s for s in out if s.kind == q.OPAQUE][0])
    assert [float(p[5][0, 0]) for p in blends[0].prims] == [2.0 + q.SLOT_STRIDE * k for k in range(8)]
    assert all(float(p[5][0, 1]) == -5.0 for p in blends[0].prims)   # the emissive / multiply codes untouched
    # a lone page stays a plain surface
    one = q.group_pages({(q.BLEND, "a"): _tri_surface(q.BLEND, "a", 2.0)})
    assert [(s.array, s.arrays) for s in one] == [("a", None)]


def test_group_pages_refuses_layers_past_the_slot_stride():
    surfs = {(q.OPAQUE, "a"): _tri_surface(q.OPAQUE, "a", 1.0), (q.OPAQUE, "b"): _tri_surface(q.OPAQUE, "b", 200.0)}
    import pytest
    with pytest.raises(ValueError):
        q.group_pages(surfs)


def test_surface_chunks_keep_16bit_indices():
    s = q.SurfaceAcc(q.OPAQUE)
    for _ in range(3):
        n = 30000
        s.add(np.zeros((n, 3)), np.zeros((n, 3)), np.zeros((n, 4)), np.zeros((n, 2)), np.zeros((n, 4)), np.zeros((n, 2)),
              np.zeros(3, np.uint32))
    assert [sum(len(p[0]) for p in ch) for ch in s.chunks()] == [60000, 30000]


def test_dds_level_pick(tmp_path):
    # 16x16 RGBA8 DDS with 5 levels: asking for 4 px decodes the 4x4 level
    w = h = 16
    levels = []
    for i in range(5):
        lw = max(1, w >> i)
        levels.append(bytes([i * 40, 0, 0, 255]) * (lw * lw))
    pf = struct.pack("<II4sIIIII", 32, 0x41, b"\0\0\0\0", 32, 0xFF, 0xFF00, 0xFF0000, 0xFF000000)
    hdr = struct.pack("<4sIIIIIII", b"DDS ", 124, 0x100F, h, w, w * 4, 0, 5) + b"\0" * 44 + pf + b"\0" * 20
    p = tmp_path / "t.dds"
    p.write_bytes(hdr + b"".join(levels))
    img = q.dds_rgba(p, 4)
    assert img.shape == (4, 4, 4) and img[0, 0, 0] == 80
    assert q.dds_rgba(p, None).shape == (16, 16, 4)


def test_heightfield_takes_top_surface():
    # ground at 0 and a 10 m roof over half of a 4 m tile (Godot axes: y up)
    ground = np.array([[[0, 0, 0], [4, 0, 0], [0, 0, 4]], [[4, 0, 0], [4, 0, 4], [0, 0, 4]]], np.float32)
    roof = np.array([[[2, 10, 0], [4, 10, 0], [2, 10, 4]], [[4, 10, 0], [4, 10, 4], [2, 10, 4]]], np.float32)
    hf = q.heightfield([ground, roof], 0.0, 0.0, 4.0, 1.0)
    assert hf.shape == (5, 5)
    assert hf[2, 0] == 0.0 and hf[2, 4] == 10.0


def test_ybn_box_from_alternate_corners():
    from gta5.ybn import _box_tris
    # alternate corners (---, ++-, +-+, -++) of a 2 x 4 x 6 box centred at (10, 20, 30)
    h = np.array([1.0, 2.0, 3.0])
    c = np.array([10.0, 20.0, 30.0])
    corners = np.array([c + h * s for s in ([-1, -1, -1], [1, 1, -1], [1, -1, 1], [-1, 1, 1])])
    t = _box_tris(corners).reshape(-1, 3)
    assert np.allclose(t.min(0), c - h) and np.allclose(t.max(0), c + h)
    assert len(t) == 36


class _FakeTex(q.TexBase):
    def __init__(self, sizes):
        super().__init__(2048)
        self.sizes = sizes

    def native(self, key):
        return self.sizes.get(key, 0)


def test_pages_store_each_texture_once():
    tex = _FakeTex({"a": 512, "b": 512, "c": 2048, "t0": 256, "t1": 512, "t2": 512, "t3": 512})
    refs1 = [("t", 0, "a"), ("t", 0, "c"), ("T", ("t0", "t1", "t2", "t3"))]
    refs2 = [("t", 0, "a"), ("t", 1, "b")]
    mapping, pages = q.assign_pages([((0, 0), refs1), ((5, 5), refs2)], tex)
    # "a" is shared: one copy, homed where it is first used
    assert mapping[("t", 0, "a")][0].startswith("g0_0_o512")
    keys = [k for p in pages.values() for k in p["keys"]]
    assert keys.count("a") == 1 and keys.count("c") == 1
    # terrain layers stay together in one page of the largest layer's size
    page, lay = mapping[("T", ("t0", "t1", "t2", "t3"))]
    assert pages[page]["size"] == 512 and lay == [lay[0] + i for i in range(4)]
    # alpha textures get alpha pages
    assert "_a512" in mapping[("t", 1, "b")][0]
    # a page holds at most page_layers(size) layers
    assert all(len(p["keys"]) <= q.page_layers(p["size"]) for p in pages.values())


def test_distant_pages_are_reduced_and_separate():
    class _Shifted(q.ShiftTex, _FakeTex):
        def __init__(self, sizes, shift):
            _FakeTex.__init__(self, sizes)
            self.shift = shift

    sizes = {"a": 512, "b": 2048, "tiny": 4}
    refs = [("t", 0, "a"), ("t", 0, "b"), ("t", 0, "tiny")]
    full, _ = q.assign_pages([((0, 0), refs)], _FakeTex(sizes))
    mapping, pages = q.assign_pages([((0, 0), refs)], _Shifted(sizes, 2), prefix="d2_")
    # own page set (never the full-resolution "g" pages), two mips dropped, 4 x 4 at least
    assert all(n.startswith("d2_0_0_o") for n in pages)
    assert pages[mapping[("t", 0, "a")][0]]["size"] == 128
    assert pages[mapping[("t", 0, "b")][0]]["size"] == 512
    assert pages[mapping[("t", 0, "tiny")][0]]["size"] == 4
    assert all(p[0].startswith("g") for p in full.values())
    assert q.DISTANT_SHIFT.get(0, 0) == 0   # HD keeps full resolution


def test_qmesh_refuses_non_finite():
    import pytest
    s = q.SurfaceAcc(q.OPAQUE)
    pos = np.array([[0, 0, 0], [1, 0, 0], [0, np.nan, 0]], np.float32)
    s.add(pos, np.tile([0, 0, 1], (3, 1)), np.full((3, 4), 255, np.uint8), np.zeros((3, 2)), np.zeros((3, 4), np.uint8),
          np.zeros((3, 2)), np.array([0, 1, 2], np.uint32))
    import tempfile, pathlib
    with tempfile.TemporaryDirectory() as d:
        with pytest.raises(ValueError):
            q.write_qmesh(pathlib.Path(d) / "x.qmesh", [s])


def test_reduced_cutout_keeps_coverage():
    rng = np.random.default_rng(0)
    # thin fronds: 25 % of the texels opaque, scattered, which box filtering washes out
    a0 = np.where(rng.random((64, 64)) < 0.25, 255, 0).astype(np.uint8)
    img = np.dstack([np.full((64, 64, 3), 90, np.uint8), a0])
    from PIL import Image
    small = np.asarray(Image.fromarray(img, "RGBA").resize((16, 16), Image.BOX))
    assert (small[:, :, 3] >= 128).mean() < 0.1
    kept = q._keep_coverage(a0, small)
    assert abs((kept[:, :, 3] >= 128).mean() - 0.25) < 0.1   # (box values tie: not exact)


def test_classify_pack_v8():
    # fountain water: its own kind, parameters by joaat hash
    k, info = q.classify({"shader": "water_fountain", "bucket": 6, "textures": {},
                          "params": {"0xE9C969FB": [0.65, 0.76, 0.77, 0.0], "0xA95FC535": [10.0, 0, 0, 0]}})
    assert k == q.WATER_PROP and info["spec"] == 10.0 and abs(info["fog"][1] - 0.76) < 1e-6
    # other water shaders stay with the water.xml quads
    assert q.classify({"shader": "water_riverlod", "textures": {"x": "y"}, "params": {}}) is None
    # detail map named only in the unresolved textures (not in the txd chain)
    k, info = q.classify({"shader": "normal_spec_detail", "bucket": 0, "textures": {"DiffuseSampler": "road"},
                          "textures_unresolved": {"DetailSampler": "ENV_NOISE_CONCRETE"},
                          "params": {"detailSettings": [1.35, 0.0, 7.5, 8.0]}})
    assert k == q.OPAQUE and info["detail"] == (q.DETAIL_NAMES.index("env_noise_concrete"), 1.35, 7.5, 8.0)
    # grass fur: the UV1 colour map is kept for the vertex tint
    k, info = q.classify({"shader": "grass_fur", "bucket": 0,
                          "textures": {"DiffuseSampler": "g", "DiffuseHfSampler": "hf"}, "params": {}})
    assert info["diffuse"] == "g" and info["hf"] == "hf"


def test_entity_sets_grouping_and_defaults(tmp_path, monkeypatch):
    assert q.entity_set_hash("csr_beforeMission") == 0x1E387FF0 == q.entity_set_hash("0x1e387ff0")
    n0 = q.Node(id=0, level=0, lod_level=0, pos=np.zeros(3), arch=1, xf=[0] * 12, lod_dist=50.0, num_children=0)
    n1 = q.Node(id=1, level=0, lod_level=0, pos=np.zeros(3), arch=2, xf=[0] * 12, lod_dist=50.0, num_children=0,
                eset="v_carshowroom:1e387ff0")
    assert q.group_sets([n0, n1], [0, 1]) == {"v_carshowroom:1e387ff0": [1]}
    assert q.group_timed([n0, n1], [0, 1]) == {}
    prof = tmp_path / "sets.txt"
    prof.write_text("# save\nv_carshowroom:csr_beforeMission 1\nv_carshowroom:csr_inMission 0\n")
    monkeypatch.setattr(q, "ENTITY_SET_PROFILE", prof)
    sub = q.Sub(id=0, cell=0, grid=(0, 0))
    sub.sets = [["s0e0", "v_carshowroom:1e387ff0"], ["s0e1", "v_carshowroom:e0c83293"], ["s0e2", "v_carshowroom:7f162558"]]
    d = q.entity_set_defaults({"subs": [sub]})
    assert d == {"v_carshowroom:1e387ff0": True, "v_carshowroom:7f162558": False, "v_carshowroom:e0c83293": False}
