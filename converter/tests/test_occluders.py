"""GTA V occluders (CMapData boxOccluders / occludeModels) -> occluders.bin (frame-rate round)."""

from __future__ import annotations

import math
import struct

import numpy as np
import pytest

from synth import F, MetaBuilder, S
from gta5.hashes import meta_hash
from gta5.meta import Meta
from gta5.occluders import BOX_DIR_SCALE, Box, decode_box, model_from_parts, parse_occluders
from gta5.paths import install_present
import build_quest_occluders as bqo


def _mapdata_schema() -> S:
    return S("CMapData", 512, [
        F("name", 8, 0x4A), F("flags", 16, 0x15), F("contentFlags", 20, 0x15),
        F("ARRAYINFO", 0, 0x05, ref_key=meta_hash("BoxOccluder")), F("boxOccluders", 128, 0x52, ref_index=3),
        F("ARRAYINFO", 0, 0x05, ref_key=meta_hash("OccludeModel")), F("occludeModels", 144, 0x52, ref_index=5),
    ])


def _synthetic_ymap() -> bytes:
    mb = MetaBuilder()
    mb.schemas["CMapData"] = _mapdata_schema()
    mb.schemas["BoxOccluder"] = S("BoxOccluder", 16, [])
    mb.schemas["OccludeModel"] = S("OccludeModel", 64, [])
    root = mb.add_block(meta_hash("CMapData"))
    # two boxes: 10 x 4 x 6 m at (100, 200, 30) heading 30 deg; a 0.5 m sliver (dropped by the tiles)
    a = math.radians(30.0)
    boxes = struct.pack("<8h", 400, 800, 120, round(math.cos(a) * BOX_DIR_SCALE), 40, 16, 24, round(math.sin(a) * BOX_DIR_SCALE))
    boxes += struct.pack("<8h", -400, -40, 4, 16384, 2, 2, 2, 0)
    bb = mb.add_block(meta_hash("BoxOccluder"), boxes)
    # one model: a quad (4 vertices, 2 triangles) at x 300..310, y 0, z 0..10
    verts = np.array([[300, 0, 0], [310, 0, 0], [310, 0, 10], [300, 0, 10]], dtype="<f4").tobytes()
    tris = bytes([0, 1, 2, 0, 2, 3])
    blob_id = mb.add_block(0x11, verts + tris)
    model = struct.pack("<3f4x3f4xI4xI4xHHI", 300, 0, 0, 310, 0, 10, len(verts) + len(tris), mb.ptr(blob_id, 0), len(verts), 2 | 0x8000, 0)
    model += b"\0" * (64 - len(model))
    mm = mb.add_block(meta_hash("OccludeModel"), model)
    mb.blocks[root - 1] = (meta_hash("CMapData"), bytearray(mb.pack("CMapData", {
        "name": 1, "contentFlags": 32, "boxOccluders": (mb.ptr(bb, 0), 2), "occludeModels": (mb.ptr(mm, 0), 1)})))
    return mb.build(root, ["CMapData", "BoxOccluder", "OccludeModel"]), mb.graphics


def test_parse_synthetic_occluders():
    sysb, gfx = _synthetic_ymap()
    boxes, models = parse_occluders(Meta(sysb, gfx))
    assert len(boxes) == 2 and len(models) == 1
    b = boxes[0]
    assert b.centre == (100.0, 200.0, 30.0)
    assert b.size == (10.0, 4.0, 6.0)
    assert math.degrees(b.yaw) == pytest.approx(30.0, abs=0.01)
    m = models[0]
    assert m.verts.shape == (4, 3) and m.tris.shape == (2, 3)
    assert m.tris.tolist() == [[0, 1, 2], [0, 2, 3]]
    assert m.bmax == (310.0, 0.0, 10.0)


def test_box_corners_heading():
    b = decode_box((0, 0, 0, 0, 40, 8, 4, 16384))   # heading 90 deg: length along +y
    c = b.corners()
    assert c[:, 0].min() == pytest.approx(-1.0) and c[:, 0].max() == pytest.approx(1.0)
    assert c[:, 1].min() == pytest.approx(-5.0) and c[:, 1].max() == pytest.approx(5.0)
    assert c[:, 2].min() == pytest.approx(-0.5)


def test_model_bounds_checked():
    v = np.zeros((3, 3), dtype="<f4").tobytes()
    with pytest.raises(Exception):
        model_from_parts((0, 0, 0), (1, 1, 1), 36, 1, 0, v + bytes([0, 1, 7]))


def test_tiles_roundtrip(tmp_path):
    sysb, gfx = _synthetic_ymap()
    boxes, models = parse_occluders(Meta(sysb, gfx))
    tiles = bqo.build_tiles(boxes, models)
    # the sliver box is dropped; the box tile and the model tile are apart
    assert sorted(tiles) == [(0, 0), (1, 0)]
    info = bqo.write_occluders(tmp_path / "occluders.bin", tiles)
    assert info["tiles"] == 2 and info["triangles"] == 12 + 2
    tile, back = bqo.read_occluders(tmp_path / "occluders.bin")
    assert tile == bqo.TILE
    t0 = next(t for t in back if (t["tx"], t["ty"]) == (0, 0))
    v = np.asarray(t0["verts"])
    # Godot space: x, z up -> y, -y -> z
    assert v[:, 1].min() == pytest.approx(27.0) and v[:, 1].max() == pytest.approx(33.0)
    assert -v[:, 2].mean() == pytest.approx(200.0, abs=1e-3)
    assert len(t0["idx"]) == 36 and int(np.max(t0["idx"])) == 7
    lo, hi = np.array(t0["lo"]), np.array(t0["hi"])
    assert (v.min(axis=0) >= lo - 1e-4).all() and (v.max(axis=0) <= hi + 1e-4).all()
    t1 = next(t for t in back if (t["tx"], t["ty"]) == (1, 0))
    assert np.asarray(t1["verts"])[:, 2].tolist() == [-0.0, -0.0, -0.0, -0.0]


def test_box_triangles_closed():
    # every edge of the 12 box triangles is shared by exactly two triangles, in opposite directions
    edges: dict = {}
    for t in bqo.BOX_TRIS.tolist():
        for a, b in ((t[0], t[1]), (t[1], t[2]), (t[2], t[0])):
            edges[(a, b)] = edges.get((a, b), 0) + 1
    assert all(edges.get((b, a)) == 1 for (a, b) in edges)
    assert len(edges) == 36


@pytest.mark.skipif(not install_present(), reason="GTA V install not present")
def test_install_occluders_legion():
    try:
        boxes, models, st = bqo.gather((-200.0, -1200.0, 600.0, -600.0), margin=0.0, log=lambda *_: None)
    except FileNotFoundError as ex:
        pytest.skip(f"ymap index not built: {ex}")
    assert st["ymaps"] > 0 and len(boxes) + len(models) > 50
    # box headings follow the buildings they sit in (atan2(iSinZ, iCosZ)); sizes in quarter metres stay sane
    assert all(0.0 <= b.size[0] < 1000.0 and b.size[2] < 1000.0 for b in boxes)
    for m in models[:50]:
        assert (m.verts >= np.array(m.bmin) - 0.5).all() and (m.verts <= np.array(m.bmax) + 0.5).all()


# --- zero-area triangles dropped from the cell selves (build_quest_pack.degenerate_mask) ---

def test_degenerate_mask_exact():
    import build_quest_pack as bq
    pos = np.array([[0, 0, 0], [1, 0, 0], [2, 0, 0], [0, 1, 0], [1e-3, 1e-3, 0]], dtype=np.float32)
    idx = np.array([0, 1, 3, 0, 1, 2, 1, 1, 3, 0, 4, 1], dtype=np.int32)
    # a real triangle, three collinear vertices, a repeated index, a tiny but real triangle
    assert bq.degenerate_mask(pos, idx).tolist() == [False, True, True, False]


def test_qmesh_drops_degenerate_only_when_asked(monkeypatch, tmp_path):
    import build_quest_pack as bq
    from test_pack_rebuild_a import IDENT, _merge, _qmesh
    quad = np.array([[0, 0, 0], [1, 0, 0], [1, 1, 0], [0, 1, 0], [2, 0, 0]], dtype=np.float32)
    idx = np.array([0, 1, 2, 0, 2, 3, 0, 1, 4], dtype=np.int32)   # the last: collinear
    prims = [("high", {"shader": "default", "bucket": 0, "textures": {"DiffuseSampler": "d"}}, quad, idx, None)]
    surfs, _ = _merge(monkeypatch, prims, items=[("a", "high", IDENT, 0)])
    st = bq.write_qmesh(tmp_path / "k.qmesh", bq.group_pages(surfs))
    assert st["tris"] == 3 and "degenerate_dropped" not in st
    st2 = bq.write_qmesh(tmp_path / "d.qmesh", bq.group_pages(surfs), drop_degenerate=True)
    assert st2["tris"] == 2 and st2["degenerate_dropped"] == 1
    head, _d = _qmesh(tmp_path / "d.qmesh")
    assert head["surfaces"][0]["tris"] == 2


def test_degenerate_key_only_for_cell_selves(monkeypatch):
    import build_quest_pack as bq
    from test_pack_rebuild_a import IDENT
    items = [("a", "high", IDENT, 0)]
    assert bq.drops_degenerate({"id": "c12"}) and not bq.drops_degenerate({"id": "s5d0"})
    # an HD unit keeps the key it had before the round (no re-merge of the HD units)
    k_hd = bq._unit_key({"id": "s5d0", "items": items}, {}, [])
    assert bq._unit_key({"id": "c12", "items": items}, {}, []) != k_hd
    monkeypatch.setattr(bq, "DROP_DEGENERATE", False)
    assert bq._unit_key({"id": "c12", "items": items}, {}, []) == k_hd
