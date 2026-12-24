"""Procedural plants (step 1 round 8): bound materials, procedural.meta, the
deterministic scatter, the tile format. Synthetic data only; the golden
values at the end are shared with scripts/tests/test_procplants.gd (the
runtime's port of the scatter)."""

from __future__ import annotations

import struct

import numpy as np
import pytest

import build_quest_procplants as bqp
from gta5.procplants import (
    FLAG_BITS,
    OBJ_FLAG_BITS,
    ProcInfo,
    scatter_objects,
    decode_ground_alpha,
    hash01,
    parse_procedural_meta,
    scatter,
    tri_keys,
    _h32,
)
from gta5.ybn import parse_ybn_surfaces

P5 = 0x50000000


def _bound(verts, polys, mats, mcols=None, pmi=None, vcols=None) -> bytes:
    """A type-4 phBoundGeometry (offsets as gta5.ybn documents): quantum 1 cm,
    centre 0."""
    nv, npoly = len(verts), len(polys)
    hdr = bytearray(0x130)
    hdr[0x10] = 4
    body = bytearray()

    def put(b: bytes) -> int:
        off = 0x130 + len(body)
        body.extend(b)
        body.extend(b"\0" * (-len(body) % 16))
        return off

    v = put(np.asarray(np.rint(np.asarray(verts) * 100), "<i2").tobytes())
    praw = bytearray()
    for a, b, c in polys:
        praw += struct.pack("<I3H6x", 0, a, b, c)   # type 0 (triangle) in byte 0
    pp = put(bytes(praw))
    mp = put(b"".join(struct.pack("<II", d1, d2) for d1, d2 in mats))
    struct.pack_into("<Q", hdr, 0x88, P5 | pp)
    struct.pack_into("<3f", hdr, 0x90, 0.01, 0.01, 0.01)
    struct.pack_into("<Q", hdr, 0xB0, P5 | v)
    struct.pack_into("<II", hdr, 0xD0, nv, npoly)
    struct.pack_into("<Q", hdr, 0xF0, P5 | mp)
    hdr[0x120] = len(mats)
    if mcols:
        struct.pack_into("<Q", hdr, 0xF8, P5 | put(bytes(np.asarray(mcols, np.uint8).ravel())))
        hdr[0x121] = len(mcols)
    else:
        struct.pack_into("<Q", hdr, 0xF8, 0)
    struct.pack_into("<Q", hdr, 0x118, P5 | put(bytes(pmi)) if pmi is not None else 0)
    struct.pack_into("<Q", hdr, 0xB8, P5 | put(bytes(np.asarray(vcols, np.uint8).ravel())) if vcols is not None else 0)
    return bytes(hdr) + bytes(body)


def test_surfaces_materials_and_colours():
    verts = [(0, 0, 0), (4, 0, 0), (0, 4, 0), (4, 4, 1)]
    polys = [(0, 1, 2), (1, 3, 2)]
    # material 0: type 47 (GRASS), tag 92, colour 1; material 1: type 1, tag 0, colour 0
    mats = [(47 | (92 << 8), 1 << 8), (1, 0)]
    mcols = [(10, 20, 30, 15), (101, 102, 82, 63)]     # stored B, G, R, A
    s = parse_ybn_surfaces(_bound(verts, polys, mats, mcols, pmi=[0, 1]))
    assert s.tris.shape == (2, 3, 3)
    assert s.mtype.tolist() == [47, 1] and s.proc.tolist() == [92, 0]
    assert s.has_ground.all()
    assert s.ground[0, 0].tolist() == [82, 102, 101, 63]     # -> R, G, B, A
    assert s.ground[1, 2].tolist() == [30, 20, 10, 15]
    np.testing.assert_allclose(s.tris[1, 1], [4, 4, 1], atol=1e-4)


def test_surfaces_vertex_colours_win():
    verts = [(0, 0, 0), (2, 0, 0), (0, 2, 0)]
    vc = [(1, 2, 3, 7), (4, 5, 6, 8), (7, 8, 9, 15)]
    s = parse_ybn_surfaces(_bound(verts, [(0, 1, 2)], [(5 << 8, 0)], [(0, 0, 0, 0)], pmi=[0], vcols=vc))
    assert s.ground[0].tolist() == [[3, 2, 1, 7], [6, 5, 4, 8], [9, 8, 7, 15]]
    s = parse_ybn_surfaces(_bound(verts, [(0, 1, 2)], [(5 << 8, 0)]))
    assert not s.has_ground.any() and s.proc.tolist() == [5]


META = """﻿<?xml version="1.0" encoding="UTF-8"?>
<CProceduralInfo>
  <procObjInfos />
  <plantInfos>
    <Item>
      <Tag>Lawn</Tag>
      <Color value="0xFFC7D8C4" />
      <GroundColor value="0xF86F6E5C" />
      <ScaleXY value="1.000000" /><ScaleZ value="0.800000" />
      <ScaleVariationXY value="0.500000" /><ScaleVariationZ value="0.250000" />
      <ScaleRangeXYZ value="0.500000" /><ScaleRangeZ value="1.000000" />
      <Density value="2.000000" /><DensityRange value="1.000000" />
      <ModelId value="17" /><TextureId value="11" />
      <Flags>PROCPLANT_LOD0 PROCPLANT_NOSHADOW</Flags>
      <Intensity value="200" /><IntensityVar value="55" />
    </Item>
    <Item>
      <Tag>Lawn</Tag>
      <Color value="0xFFFFFFFF" /><GroundColor value="0xF86F6E5C" />
      <ScaleXY value="0.5" /><ScaleZ value="0.5" />
      <Density value="0.5" /><DensityRange value="0" />
      <ModelId value="4" /><TextureId value="9" />
      <Flags>PROCPLANT_LOD1</Flags>
      <Intensity value="255" /><IntensityVar value="0" />
    </Item>
  </plantInfos>
  <procTagTable>
    <Item><name>null</name><procObjTag /><plantTag /><Flags /></Item>
    <Item><name>Lawn_tag</name><procObjTag>Litter</procObjTag><plantTag>Lawn</plantTag><Flags /></Item>
    <Item><name>Litter_only</name><procObjTag>Litter</procObjTag><plantTag /><Flags /></Item>
  </procTagTable>
</CProceduralInfo>
"""


def _info() -> ProcInfo:
    return parse_procedural_meta(META.encode("utf-8"))


def test_parse_meta():
    info = _info()
    assert [t[0] for t in info.tags] == ["null", "Lawn_tag", "Litter_only"]
    assert info.plants_for(1) == [0, 1] and info.plants_for(2) == [] and info.plants_for(0) == []
    p = info.plants[0]
    assert p.rgb == (0xC7, 0xD8, 0xC4) and p.model_id == 17 and p.texture_id == 11
    assert p.flags == FLAG_BITS["PROCPLANT_LOD0"] | FLAG_BITS["PROCPLANT_NOSHADOW"]
    assert (p.density, p.density_range, p.intensity, p.intensity_var) == (2.0, 1.0, 200, 55)
    assert info.plants[1].flags == FLAG_BITS["PROCPLANT_LOD1"]


def test_ground_alpha():
    d, z, xyz = decode_ground_alpha([15, 8, 63, 207, 0, 49])
    np.testing.assert_allclose(d, [1, 8 / 15, 1, 1, 0, 1 / 15])
    np.testing.assert_allclose(z, [0, 0, 1, 0, 0, 1])
    np.testing.assert_allclose(xyz, [0, 0, 0, 1, 0, 0])


def _square(n=10.0, alpha=15, has=True):
    tris = np.array([[(0, 0, 0), (n, 0, 0), (0, n, 0)], [(n, 0, 0), (n, n, 0), (0, n, 0)]], np.float32)
    g = np.zeros((2, 3, 4), np.uint8)
    g[..., :3] = (82, 102, 101)
    g[..., 3] = alpha
    return tris, np.array([1, 1], np.uint8), g, np.array([has, has])


def test_scatter_deterministic_and_dense():
    info = _info()
    tris, proc, g, has = _square()
    a = scatter(tris, proc, g, has, info).rec
    b = scatter(tris, proc, g, has, info).rec
    assert len(a) > 0 and a.tobytes() == b.tobytes()
    # LOD0 only: plant 1 (LOD1) is not drawn
    assert set(a["plant"].tolist()) == {0}
    # density (2 + 1 u) per m2 on 100 m2
    assert 200 <= len(a) <= 300
    # inside the square, on the ground
    assert (a["pos"][:, :2] >= 0).all() and (a["pos"][:, :2] <= 10).all() and np.allclose(a["pos"][:, 2], 0)
    # scales: ScaleZ 0.8 (1 +- 0.25), ground scale weights 0 (alpha 15)
    sz = a["sz"] / 64.0
    assert sz.min() >= 0.6 - 0.02 and sz.max() <= 1.0 + 0.02 and abs(sz.mean() - 0.8) < 0.05
    assert (a["bright"] >= 199).all() and (a["bright"] <= 255).all()
    assert (a["ground"] == (82, 102, 101)).all()


def test_scatter_density_weight_and_untagged():
    info = _info()
    tris, proc, g, has = _square(alpha=0x30)     # density weight 0 (scale Z 3)
    assert len(scatter(tris, proc, g, has, info).rec) == 0
    # half density (alpha 8 / 15) and ground scale Z 1 (alpha 0x38: x 2 with ScaleRangeZ 1)
    tris, proc, g, has = _square(alpha=8)
    n_half = len(scatter(tris, proc, g, has, info).rec)
    assert 0.4 * 250 <= n_half <= 0.65 * 250
    tris, proc, g, has = _square(alpha=0x3F)
    assert abs(scatter(tris, proc, g, has, info).rec["sz"].mean() / 64.0 - 1.6) < 0.1
    tris, proc, g, has = _square(alpha=15)
    assert len(scatter(tris, np.array([2, 0], np.uint8), g, has, info).rec) == 0
    # no colour in the bound: full density, the plant info's ground colour
    tris, proc, g, has = _square(has=False)
    r = scatter(tris, proc, g, has, info).rec
    assert len(r) > 0 and (r["ground"] == (0x6F, 0x6E, 0x5C)).all()
    # facing down: none
    assert len(scatter(tris[:, ::-1].copy(), proc, g, has, info).rec) == 0


def test_hash_is_32_bit():
    assert int(_h32(0)) == 0
    x = _h32(np.arange(1000))
    assert (x >= 0).all() and (x <= 0xFFFFFFFF).all() and len(set(x.tolist())) == 1000


def test_tile_roundtrip(tmp_path):
    t = bqp.TileData()
    tris, proc, g, has = _square()
    t.tris.append(tris)
    t.proc.append(proc)
    t.has.append(has)
    t.ground.append(g)
    p = tmp_path / "0_0.bin"
    bqp.write_tile(p, t)
    r = bqp.read_tile(p)
    assert np.array_equal(r.tris[0], tris) and r.proc[0].tolist() == [1, 1]
    assert r.has[0].all() and np.array_equal(r.ground[0], g)


def test_dedupe_names():
    names = {"ma@sc1_11_0", "ma@hei_sc1_11_0", "ma@lr_sc1_11_0", "ma@cs1_08_sea_0", "ma@hei_new_0"}
    assert bqp.dedupe_names(names, "ma@") == {"ma@sc1_11_0", "ma@cs1_08_sea_0", "ma@hei_new_0"}


# golden values shared with scripts/tests/test_procplants.gd
GOLD_H32 = {0: 0, 1: None, 12345: None, 4294967295: None}


def golden() -> dict:
    tris, proc, g, has = _square(4.0)
    r = scatter(tris[:1], proc[:1], g[:1], has[:1], _info()).rec
    return {"h32": {k: int(_h32(k)) for k in GOLD_H32}, "hash01": float(hash01(np.int64(123456789), 7, 3, 2)),
            "tri_key": int(tri_keys(tris[:1])[0]), "count": len(r),
            "first": [round(float(x), 4) for x in r["pos"][0]] + [int(r["sxy"][0]), int(r["sz"][0]), int(r["yaw"][0]), int(r["bright"][0])]}


def test_golden_values():
    gd = golden()
    assert gd["h32"][12345] == 2435775735 and gd["h32"][1] == 1753845952 and gd["h32"][4294967295] == 1734902346
    assert gd["tri_key"] == 3799629028
    assert gd["count"] == 20
    assert gd["first"] == pytest.approx([0.0567, 0.075, 0.0, 84, 46, 96, 201], abs=1e-3)
    assert gd["hash01"] == pytest.approx(0.3436816, abs=1e-6)


# -- procedural objects (step 1 round 9) ---------------------------------------

OBJ_META = META.replace("<procObjInfos />", """<procObjInfos>
    <Item>
      <Tag>Litter</Tag><PlantTag /><ModelName>NG_Proc_Paper_02A</ModelName>
      <Spacing value="2.000000" />
      <MinXRotation value="0.000000" /><MaxXRotation value="0.000000" />
      <MinYRotation value="0.000000" /><MaxYRotation value="0.000000" />
      <MinZRotation value="0.000000" /><MaxZRotation value="6.281250" />
      <MinScale value="1.000000" /><MaxScale value="1.400000" />
      <MinScaleZ value="-1.000000" /><MaxScaleZ value="-1.000000" />
      <MinZOffset value="0.010000" /><MaxZOffset value="0.020000" />
      <MinDistance value="15.000000" /><MaxDistance value="35.000000" />
      <MinTintPalette value="1" /><MaxTintPalette value="128" />
      <Flags>PROCOBJ_ALIGN_OBJ PROCOBJ_CAST_SHADOW</Flags>
    </Item>
    <Item>
      <Tag>Stones</Tag><PlantTag /><ModelName>proc_mntn_stone01</ModelName>
      <Spacing value="8.000000" /><MinScaleZ value="0.5" /><MaxScaleZ value="0.5" />
      <MaxDistance value="45.000000" /><Flags>PROCOBJ_ALIGN_OBJ</Flags>
    </Item>
  </procObjInfos>""")


def _oinfo() -> ProcInfo:
    return parse_procedural_meta(OBJ_META.encode("utf-8"))


def test_parse_objects():
    info = _oinfo()
    assert [o.model for o in info.objs] == ["NG_Proc_Paper_02A", "proc_mntn_stone01"]
    o = info.objs[0]
    assert (o.spacing, o.scale_min, o.scale_max, o.scale_z_min, o.dist_max) == (2.0, 1.0, 1.4, -1.0, 35.0)
    assert o.rot_max[2] == pytest.approx(6.28125) and (o.z_min, o.z_max) == (0.01, 0.02)
    assert o.flags == OBJ_FLAG_BITS["PROCOBJ_ALIGN_OBJ"] | OBJ_FLAG_BITS["PROCOBJ_CAST_SHADOW"]
    # tags 1 (Lawn_tag) and 2 (Litter_only) both name procObjTag Litter
    assert info.objs_for(1) == [0] and info.objs_for(2) == [0] and info.objs_for(0) == []
    # the plants are unchanged
    assert info.plants_for(1) == [0, 1]


def test_scatter_objects():
    info = _oinfo()
    tris, proc, g, has = _square()
    a = scatter_objects(tris, proc, g, has, info)
    assert a.tobytes() == scatter_objects(tris, proc, g, has, info).tobytes()
    # 1 / 2^2 per m2 on 100 m2
    assert 15 <= len(a) <= 35 and set(a["obj"].tolist()) == {0}
    assert (a["sxy"] >= 1.0).all() and (a["sxy"] <= 1.4).all() and np.allclose(a["sz"], a["sxy"])
    assert np.allclose(a["pos"][:, 2], 0.0, atol=0.021) and (a["pos"][:, 2] >= 0.0099).all()
    assert (a["rot"][:, 2] >= 0).all() and (a["rot"][:, 2] <= 6.28125).all() and np.allclose(a["rot"][:, :2], 0)
    # density weight 0: none; litter-only tag 2: objects (no plants)
    tris, proc, g, has = _square(alpha=0x30)
    assert len(scatter_objects(tris, proc, g, has, info)) == 0
    tris, proc, g, has = _square()
    assert len(scatter_objects(tris, np.array([2, 2], np.uint8), g, has, info)) == len(a)
    assert len(scatter(tris, np.array([2, 2], np.uint8), g, has, info).rec) == 0


def obj_golden() -> dict:
    info = _oinfo()
    tris = np.array([[(0, 0, 0), (4, 0, 0), (0, 4, 0)]], np.float32)
    g = np.zeros((1, 3, 4), np.uint8)
    g[..., :3] = (82, 102, 101)
    g[..., 3] = 15
    r = scatter_objects(tris, np.array([1], np.uint8), g, np.array([True]), info)
    return {"count": len(r), "first": [round(float(x), 4) for x in r["pos"][0]] + [round(float(r["sxy"][0]), 4),
                                                                                   round(float(r["rot"][0][2]), 4)]}


def test_object_golden_values():
    # shared with scripts/tests/test_procplants.gd
    gd = obj_golden()
    assert gd["count"] == OBJ_GOLD_COUNT
    assert gd["first"] == pytest.approx(OBJ_GOLD_FIRST, abs=1e-3)


OBJ_GOLD_COUNT = 2
OBJ_GOLD_FIRST = [1.3167, 2.648, 0.016, 1.2659, 1.7846]   # position (GTA), scale XY, yaw (rad)


if __name__ == "__main__":
    print(golden())
    print(obj_golden())
