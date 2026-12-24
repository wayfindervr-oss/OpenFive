"""Synthetic tests for the headset copies of the detail layers
(build_quest_layers.py): the mesh file round trip, triangle soups, the
winding flip, the cables copy and the plants build. No game data needed."""

from __future__ import annotations

import json
import struct

import numpy as np
from PIL import Image

import build_quest_layers as ql


def _tri():
    pos = np.array([[0, 0, 0], [1, 0, 0], [0, 1, 0], [1, 1, 0]], np.float32)
    nrm = np.tile([0, 0, 1], (4, 1)).astype(np.float32)
    uv = np.array([[0, 0], [1, 0], [0, 1], [1, 1]], np.float32)
    idx = np.array([0, 1, 2, 2, 1, 3], np.uint32)
    return pos, nrm, uv, idx


def test_mesh_records_round_trip(tmp_path):
    pos, nrm, uv, idx = _tri()
    col = np.array([[255, 0, 0, 255], [0, 255, 0, 128], [0, 0, 255, 0], [10, 20, 30, 40]], np.uint8)
    uv2 = uv * 2.0
    c1 = np.array([[3, 255, 0, 0]] * 4, np.uint8)
    recs = [ql.mesh_record("a:é", pos, nrm, uv, idx),
            ql.mesh_record("b", pos, nrm, uv, idx, col=col, uv2=uv2, custom1=c1)]
    n = ql.write_meshes(tmp_path / "m.bin", recs)
    assert n == (tmp_path / "m.bin").stat().st_size and n % 4 == 0
    back = ql.read_meshes(tmp_path / "m.bin")
    assert set(back) == {"a:é", "b"}
    assert np.array_equal(back["a:é"]["pos"], pos) and np.array_equal(back["a:é"]["idx"], idx)
    assert "col" not in back["a:é"]
    assert np.array_equal(back["b"]["col"], col)
    assert np.allclose(back["b"]["uv2"], uv2)
    assert np.array_equal(back["b"]["custom1"], c1)


def test_soup_expands_every_corner():
    pos, nrm, uv, idx = _tri()
    si, sp, sn, su, none = ql.soup(idx, pos, nrm, uv, None)
    assert list(si) == list(range(6)) and none is None
    assert np.array_equal(sp, pos[idx]) and np.array_equal(su, uv[idx])


def test_godot_winding_reverses_each_triangle():
    assert list(ql.godot_winding(np.array([0, 1, 2, 3, 4, 5]))) == [0, 2, 1, 3, 5, 4]


def test_color_u8_from_float_and_rgb():
    c = ql._color_u8(np.array([[1.0, 0.5, 0.0]], np.float32))
    assert c.tolist() == [[255, 128, 0, 255]]


def test_build_cables_copies_tiles(tmp_path):
    src = tmp_path / "src"
    src.mkdir()
    (src / "index.json").write_text(json.dumps({"tiles": ["0_0"]}))
    (src / "0_0.bin").write_bytes(b"QCB1" + struct.pack("<I", 0))
    (src / "notes.txt").write_text("x")
    r = ql.build_cables(src, tmp_path / "out")
    assert r["files"] == 2
    assert (tmp_path / "out" / "0_0.bin").read_bytes()[:4] == b"QCB1"
    assert not (tmp_path / "out" / "notes.txt").exists()


def test_build_plants_models_in_godot_axes_and_texture_array(tmp_path):
    src = tmp_path / "pp"
    (src / "t").mkdir(parents=True)
    (src / "tex").mkdir()
    (src / "t" / "0_0.bin").write_bytes(b"QPP1" + struct.pack("<I", 0))
    # one plant model in GTA axes: a vertical quad 0.5 m tall (z up)
    p = np.array([[0, 0, 0], [0.2, 0, 0], [0, 0, 0.5], [0.2, 0, 0.5]], np.float32)
    n = np.tile([0, -1, 0], (4, 1)).astype(np.float32)
    uv = np.array([[0, 1], [1, 1], [0, 0], [1, 0]], np.float32)
    ib = np.array([0, 1, 2, 2, 1, 3], np.uint16)
    rec = struct.pack("<If2I", 17, 0.5, 4, 6) + p.tobytes() + n.tobytes() + uv.tobytes() + ib.tobytes()
    (src / "models.bin").write_bytes(b"QPM1" + struct.pack("<I", 1) + rec)
    Image.new("RGBA", (64, 64), (10, 200, 30, 128)).save(src / "tex" / "txgrass11.png")
    (src / "index.json").write_text(json.dumps({"tile": 256.0, "tiles": ["0_0"], "plants": [], "tags": [],
                                                "models": [17], "textures": [11, 12], "objects": [], "object_models": []}))
    out = tmp_path / "out"
    ql.build_plants(src, out)
    idx = json.loads((out / "index.json").read_text())
    hs = idx["headset"]
    assert hs["plant_layers"] == {"11": 0}   # txgrass12 missing: no layer
    assert hs["plant_models"]["17"]["height"] == 0.5
    m = ql.read_meshes(out / "meshes.bin")["plant:17"]
    assert len(m["pos"]) == 6 and list(m["idx"]) == list(range(6))   # a soup
    # GTA (x, y, z) -> Godot (x, z, -y): the quad's top at Godot y 0.5
    assert np.isclose(m["pos"][:, 1].max(), 0.5) and np.allclose(m["nrm"][0], [0, 0, 1])
    strip = Image.open(out / "plants_tex.png")
    assert strip.size == (ql.PLANT_TEX, ql.PLANT_TEX)
    imp = (out / "plants_tex.png.import").read_text()
    assert "slices/vertical=1" in imp and "compress/mode=2" in imp
    assert (out / "t" / "0_0.bin").is_file()
