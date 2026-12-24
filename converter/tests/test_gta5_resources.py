"""Synthetic-fixture tests for models and textures (RSC7, YTD, YDR, YDD, YFT,
glTF export, RBF/gtxd). No game data needed."""

from __future__ import annotations

import struct

import numpy as np
import pytest

from gta5.assets import parse_gtxd_xml, parse_ide_txdp
from gta5.drawable import (
    check_drawable,
    decode_component,
    parse_ydd,
    parse_ydr,
    parse_yft,
    read_vertex_declaration,
    VertexComponent,
)
from gta5.export import drawable_to_gltf, gta_to_gltf
from gta5.gltf import accessor_array, read_glb
from gta5.hashes import joaat
from gta5.rbf import parent_txds, parse_rbf
from gta5.rsc7 import ResourceError, ResourceReader
from gta5.ytd import FORMATS, decode_bc2, decode_level, level_size, parse_ytd

from synth_resources import (
    DECL_FLAGS,
    DECL_TYPES,
    DXT3,
    QUAD_POS,
    ResBuilder,
    build_ydd,
    build_ydr,
    build_yft,
    build_ytd,
    rbf_parent_txds,
)

# ----------------------------------------------------------------- rsc7


def test_resource_reader_pointers():
    rb = ResBuilder()
    p = rb.data(b"hello\0")
    g = rb.data(b"\x01\x02\x03\x04", gfx=True)
    rr = ResourceReader.of(rb.resource("x", 13))
    assert rr.string(p) == "hello"
    assert rr.u32(g) == 0x04030201
    with pytest.raises(ResourceError):
        rr.offset(0x50000000 + rr.sys_size + 4)
    with pytest.raises(ResourceError):
        rr.offset(0x40000000)


# ----------------------------------------------------------------- textures


def test_level_sizes():
    dxt1 = struct.unpack("<I", b"DXT1")[0]
    assert level_size(dxt1, 8, 8) == 32
    assert level_size(dxt1, 2, 1) == 8  # one block minimum
    assert level_size(21, 4, 4) == 64


def test_ytd_parse_and_decode():
    td = parse_ytd(build_ytd())
    assert sorted(t.name for t in td.textures) == ["argb", "red_bc1"]
    t = td.get("red_bc1")
    assert (t.width, t.height, t.levels, t.format_name) == (8, 8, 2, "BC1")
    assert [len(m) for m in t.mips] == [32, 8]  # raw BC blocks kept for ASTC
    img = t.decode(0)
    assert img.shape == (8, 8, 4)
    assert tuple(img[3, 5]) == (255, 0, 0, 255)
    assert tuple(t.decode(1)[0, 0])[:3] == (0, 0, 255)
    a = td.get("argb").decode(0)
    assert tuple(a[0, 0]) == (255, 0, 0, 255)  # stored B,G,R,A
    assert tuple(a[0, 1]) == (0, 255, 0, 128)
    assert tuple(a[1, 1]) == (30, 20, 10, 40)


def test_bc2_decoder():
    # alpha nibbles 0..15, colour block all c0 (pure green 565 = 0x07E0)
    alpha = bytes((2 * i) | ((2 * i + 1) << 4) for i in range(8))
    blk = alpha + struct.pack("<HHI", 0x07E0, 0, 0)
    img = decode_level(DXT3, blk, 4, 4)
    assert tuple(img[0, 0]) == (0, 255, 0, 0)
    assert img[3, 3, 3] == 255
    assert img[0, 1, 3] == 17
    assert decode_bc2(blk, 4, 4).shape == (4, 4, 4)


def test_every_known_format_decodes():
    for fmt, (name, kind, bpe) in FORMATS.items():
        n = level_size(fmt, 8, 8)
        img = decode_level(fmt, bytes(range(256)) * (n // 256 + 1), 8, 8)
        assert img.shape == (8, 8, 4) and img.dtype == np.uint8, name


# ----------------------------------------------------------------- drawables


def test_vertex_declaration_and_components():
    rb = ResBuilder()
    p = rb.alloc(16)
    rb.put(p, "<IHBBQ", DECL_FLAGS, 36, 0, 4, DECL_TYPES)
    d = read_vertex_declaration(ResourceReader.of(rb.resource("d", 165)), p)
    assert d.signature == "position:float3 normal:float3 colour0:colour texcoord0:float2"
    assert [c.offset for c in d.components] == [0, 12, 24, 28]
    # dec3n packs signed 10:10:10:2
    w = (511 & 1023) | ((-511 & 1023) << 10) | (0 << 20)
    v = decode_component(struct.pack("<I", w), 4, 1, VertexComponent(3, 10, 0, 4))
    assert np.allclose(v[0, :3], [1, -1, 0])
    h = decode_component(np.array([0.5, -2.0], dtype=np.float16).tobytes(), 4, 1, VertexComponent(6, 1, 0, 4))
    assert np.allclose(h[0], [0.5, -2.0])


def test_bad_declaration_stride_rejected():
    rb = ResBuilder()
    p = rb.alloc(16)
    rb.put(p, "<IHBBQ", DECL_FLAGS, 40, 0, 4, DECL_TYPES)
    with pytest.raises(ResourceError):
        read_vertex_declaration(ResourceReader.of(rb.resource("d", 165)), p)


def test_ydr_parse():
    d = parse_ydr(build_ydr("quad"))
    assert d.name == "quad" and d.name_hash == joaat("quad")
    assert list(d.lods) == ["high"]
    g = next(d.geometries())
    assert (g.vertex_count, g.index_count, g.triangle_count) == (4, 6, 2)
    assert np.allclose(g.positions, QUAD_POS)
    assert np.allclose(g.attribute("normal"), [0, 0, 1])
    assert np.allclose(g.attribute("colour0")[0], [1, 128 / 255, 0, 1])
    assert np.allclose(g.attribute("texcoord0")[2], [1, 0])
    sh = d.shaders[0]
    assert sh.name == "normal_spec"
    assert sh.textures() == {"DiffuseSampler": "quad_diffuse"}
    assert np.allclose(sh.param("bumpiness").values, [[1, 0.5, 0.25, 1]])
    assert d.lod_stats() == {"high": (4, 2)}
    assert check_drawable(d).errors == []


def test_sanity_check_catches_bad_indices():
    d = parse_ydr(build_ydr("bad", idx=[0, 1, 2, 2, 3, 7]))
    errs = check_drawable(d).errors
    assert any("index out of range" in e for e in errs)


def test_ydd_parse():
    dd = parse_ydd(build_ydd(["a_prop", "b_prop", "c_prop"]))
    assert len(dd.drawables) == 3
    d = dd.get("b_prop")
    assert d is not None and d.name == "b_prop"
    for x in dd.drawables:
        assert check_drawable(x).errors == []


def test_yft_bone_bound_pieces():
    fr = parse_yft(build_yft("frag"))
    d = fr.drawable
    assert fr.name == "frag" and d is not None
    assert [b.name for b in d.skeleton.bones] == ["root", "piece"]
    models = d.lods["high"]
    assert d.model_transform(models[0]) is None
    xf = d.model_transform(models[1])
    assert np.allclose(xf[:3, 3], [0, 0, 2])
    # piece 2 sits at z = 2 only after the bone transform; the box says 0..2
    assert check_drawable(d).errors == []


# ----------------------------------------------------------------- glTF


def test_gltf_export_roundtrip():
    from gta5.ytd import parse_ytd

    td = parse_ytd(build_ytd())
    d = parse_ydr(build_ydr("quad"))
    g, rep = drawable_to_gltf(d, lambda n: td.get("red_bc1") if n == "quad_diffuse" else None)
    doc, binary = read_glb(g.to_glb())
    prim = doc["meshes"][0]["primitives"][0]
    pos = accessor_array(doc, binary, prim["attributes"]["POSITION"])
    assert np.allclose(pos, gta_to_gltf(QUAD_POS))  # Z-up -> Y-up
    assert list(accessor_array(doc, binary, prim["indices"])) == [0, 1, 2, 2, 3, 0]
    uv = accessor_array(doc, binary, prim["attributes"]["TEXCOORD_0"])
    assert np.allclose(uv[2], [1, 0])  # UVs copied unchanged
    assert rep.winding_agreement == 1.0 and not rep.flipped
    mat = doc["materials"][prim["material"]]
    assert "baseColorTexture" in mat["pbrMetallicRoughness"]
    assert doc["images"][0]["mimeType"] == "image/png"
    assert "_COLOR0" in prim["attributes"] and "COLOR_0" not in prim["attributes"]
    assert rep.textures_used == ["red_bc1"]


def test_gltf_axis_conversion_is_a_rotation():
    m = gta_to_gltf(np.eye(3))
    assert np.isclose(np.linalg.det(m), 1.0)


# ----------------------------------------------------------------- parent txds


def test_rbf_parent_txds():
    pairs = [("GlobalRoads", "dt1_rd1_1"), ("vehshare", "adder")]
    root = parse_rbf(rbf_parent_txds(pairs))
    assert root.name == "CMapParentTxds"
    assert parent_txds(root) == pairs


def test_ide_and_xml_parent_txds():
    ide = "# comment\ntxdp\nDTRoads, GlobalRoads\nend\n"
    assert parse_ide_txdp(ide) == [("GlobalRoads", "DTRoads")]
    xml = "<txdRelationships><Item><parent>vehshare</parent><child>vehshare_worn</child></Item></txdRelationships>"
    assert parse_gtxd_xml(xml) == [("vehshare", "vehshare_worn")]
