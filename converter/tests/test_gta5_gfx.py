"""Scaleform (GFx/SWF) parsing, tessellation, text, export and comparison - synthetic fixtures."""

from __future__ import annotations

import json

import numpy as np
import pytest

from synth_gfx import sample_movie
from gta5 import gfx, gfx_geom, gfx_text
from gta5.gfx_export import (block_ops, export_movie, font_json, parse_fontmap, parse_hudcolor_dat)


@pytest.mark.parametrize("compressed", [False, True])
def test_parse_sample_movie_all_tags_exact(compressed):
    m = gfx.parse_movie(sample_movie(compressed), "sample.gfx")
    assert m.signature == ("CFX" if compressed else "GFX") and m.version == 8
    assert (m.width, m.height, m.frame_rate) == (256.0, 128.0, 30.0)
    bad = [(t.name, t.error) for t in m.tags if t.error or not (t.exact or t.code in (0, 1))]
    assert not bad
    assert m.background == (10, 20, 30, 255)
    assert m.exporter["swf_name"] == "sample"
    assert m.exports == {"Clip": 10, "logo": 7}
    assert m.imports == [("gfxfontlib.swf", 20, "$Font2")]


def test_shape_records_to_absolute_edges():
    m = gfx.parse_movie(sample_movie(), "s")
    s = m.characters[1]
    assert isinstance(s, gfx.Shape) and s.fills[0].color == (255, 0, 0, 255)
    edges = [e for p in s.paths for e in p.edges]
    assert [(e.x0, e.y0, e.x1, e.y1) for e in edges] == [
        (0, 0, 400, 0), (400, 0, 400, 200), (400, 200, 0, 200), (0, 200, 0, 0)]
    assert all(p.fill1 == 1 for p in s.paths)


def test_sprite_timeline_labels_and_moves():
    m = gfx.parse_movie(sample_movie(), "s")
    sp = m.characters[10]
    assert sp.frame_count == 2 and len(sp.frames) == 2
    assert sp.frames[0].commands[0].name == "box"
    assert sp.frames[1].label == "second"
    mv = sp.frames[1].commands[0]
    assert mv.move and mv.char_id is None and mv.matrix[4] == 200


def test_avm1_decode_and_branch_resolution():
    m = gfx.parse_movie(sample_movie(), "s")
    ab = m.root.frames[0].actions[0]
    assert ab.complete and ab.error is None
    names = [a.name for a in ab.actions]
    assert names[:5] == ["ConstantPool", "Push", "Multiply", "SetVariable", "Push"]
    push = ab.actions[1]
    assert push.args == ["total", 2, 3]
    ops = block_ops(ab)
    jump = next(i for i, o in enumerate(ops) if o[0] == 0x99)
    # the jump skips the Stop: its target is the op after it
    assert ops[jump][1] == jump + 2 and ops[jump + 1][0] == 0x07


def test_avm1_push_double_word_order():
    import struct
    r = gfx.Reader(bytes([6]) + struct.pack("<d", 1.5)[4:8] + struct.pack("<d", 1.5)[0:4])
    assert gfx._push_values(r) == [1.5]


def test_compacted_font_glyph_and_kerning():
    m = gfx.parse_movie(sample_movie(), "s")
    (f,) = m.fonts[5]
    assert f.name == "Test Sans" and f.em == 256.0 and f.ascent == 220.0
    g = f.glyphs[0]
    assert g.code == ord("A") and g.advance == 24.0
    pts = [(e.x0, e.y0) for e in g.contours[0]] + [(g.contours[0][-1].x1, g.contours[0][-1].y1)]
    assert pts == [(0, 0), (20, 0), (20, -40), (0, -40), (0, 0)]
    assert f.kerning == {(65, 65): -3.0}
    tris = gfx_geom.glyph_triangles(g.contours, 0.5)
    assert gfx_geom.triangles_area(tris) == pytest.approx(800.0)


def test_edit_text_and_external_image():
    m = gfx.parse_movie(sample_movie(), "s")
    t = m.characters[6]
    assert t.text == "AA" and t.font_id == 5 and t.height == 240 and t.align == 2
    assert (t.left_margin, t.right_margin, t.leading) == (20, 40, 2)
    e = m.characters[7]
    assert (e.export_name, e.file_name, e.width, e.height) == ("logo", "logo.dds", 64, 32)


def test_triangulate_nonzero_and_even_odd():
    sq = [(0, 0, 10, 0), (10, 0, 10, 10), (10, 10, 0, 10), (0, 10, 0, 0)]
    hole = [(3, 3, 3, 7), (3, 7, 7, 7), (7, 7, 7, 3), (7, 3, 3, 3)]   # opposite winding
    assert gfx_geom.triangles_area(gfx_geom.triangulate(sq + hole)) == pytest.approx(84.0)
    same = [(3, 3, 7, 3), (7, 3, 7, 7), (7, 7, 3, 7), (3, 7, 3, 3)]   # same winding
    assert gfx_geom.triangles_area(gfx_geom.triangulate(sq + same)) == pytest.approx(100.0)
    assert gfx_geom.triangles_area(gfx_geom.triangulate(sq + same, even_odd=True)) == pytest.approx(84.0)
    # crossing edges (bow tie) are split at the intersection
    bow = [(0, 0, 10, 10), (10, 10, 10, 0), (10, 0, 0, 10), (0, 10, 0, 0)]
    assert gfx_geom.triangles_area(gfx_geom.triangulate(bow, even_odd=True)) == pytest.approx(50.0)


def test_quadratic_flattening_tolerance():
    e = gfx.Edge(0, 0, 100, 0, 50, 100)
    pts = gfx_geom.flatten_edge(e, 0.5)
    assert pts[-1] == (100, 0) and len(pts) > 4


def test_export_movie_json_shape():
    m = gfx.parse_movie(sample_movie(), "sample.gfx")
    from pathlib import Path
    import tempfile
    with tempfile.TemporaryDirectory() as d:
        doc = export_movie(m, Path(d))
    json.dumps(doc)
    c1 = doc["chars"]["1"]
    assert c1["t"] == "shape" and c1["d"][0]["k"] == "s" and c1["d"][0]["c"] == [255, 0, 0, 255]
    v = np.array(c1["d"][0]["v"]).reshape(-1, 2)
    assert v.min(0).tolist() == [0, 0] and v.max(0).tolist() == [20, 10]   # pixels
    assert doc["chars"]["10"]["f"][1]["l"] == "second"
    assert doc["chars"]["7"]["tex"] == "logo"
    assert doc["chars"]["5"]["t"] == "font" and "65" in doc["chars"]["5"]["glyphs"]
    assert doc["root"]["f"][0]["a"] == [0] and doc["blocks"][0]["ops"][0][0] == 0x88


def test_font_json_glyph_mesh():
    m = gfx.parse_movie(sample_movie(), "s")
    fj = font_json(m.fonts[5][0])
    adv, tris, idx = fj["glyphs"]["65"]
    assert adv == 24.0 and len(tris) % 6 == 0 and idx == 0


def test_gxt2_roundtrip():
    from gta5.hashes import joaat
    strings = {joaat("CELL_0"): "Contacts", joaat("PM_SCR_MAP"): "MAP", joaat("X"): "ünïcode ~r~red~s~"}
    assert gfx_text.parse_gxt2(gfx_text.build_gxt2(strings)) == strings
    db = {"global": {f"{h:08x}": s for h, s in strings.items()}}
    assert gfx_text.lookup(db, "cell_0") == "Contacts"


def test_text_export_cli(tmp_path, monkeypatch):
    """`python -m gta5.gfx_text export` writes every table (synthetic cache, no install)."""
    import json as _json
    cache = tmp_path / "cache"
    (cache / "ui" / "text").mkdir(parents=True)
    db = {"global": {"0000beef": "Contacts"}, "arm1aud": {"0000cafe": "~z~Line one."}}
    (cache / "ui" / "text" / "american.json").write_text(_json.dumps(db), encoding="utf-8")
    monkeypatch.setenv("QUESTCITY_CACHE", str(cache))
    out = tmp_path / "ui"
    assert gfx_text.main(["export", "--out", str(out)]) == 0
    assert _json.loads((out / "text" / "american" / "arm1aud.json").read_text(encoding="utf-8")) == db["arm1aud"]
    assert (out / "text" / "american" / "global.json").is_file()
    out2 = tmp_path / "ui2"
    assert gfx_text.main(["export", "--out", str(out2), "--tables", "global"]) == 0
    assert sorted(p.name for p in (out2 / "text" / "american").iterdir()) == ["global.json"]


def test_hudcolor_and_fontmap_parsers():
    cols = parse_hudcolor_dat("[HD]\n# c\nHUD_COLOUR_PURE_WHITE\tRGBA\t255 255 255 255\n"
                              "HUD_COLOUR_RED  RGBA 224 50 50 255 # x\n[CRT]\nHUD_COLOUR_PURE_WHITE RGBA 1 1 1 1\n")
    assert cols == [("HUD_COLOUR_PURE_WHITE", (255, 255, 255, 255)), ("HUD_COLOUR_RED", (224, 50, 50, 255))]
    # link lines keep their enum slot and take the linked colour
    linked = parse_hudcolor_dat("[HD]\nHUD_COLOUR_GREEN RGBA 114 204 114 255\n"
                                "HUD_COLOUR_PAUSE_SINGLEPLAYER\tHUD_COLOUR_GREEN\nHUD_COLOUR_X RGBA 1 2 3 4\n")
    assert [n for n, _ in linked] == ["HUD_COLOUR_GREEN", "HUD_COLOUR_PAUSE_SINGLEPLAYER", "HUD_COLOUR_X"]
    assert linked[1][1] == (114, 204, 114, 255)
    fm = parse_fontmap('<efigs name="$Font2"   mapping="Chalet-LondonNineteenSixty"  bold="0"  />\n'
                       '<korean name="$Font2" mapping="HYRKorean" bold="1" />')
    assert fm == {"efigs": {"$Font2": ["Chalet-LondonNineteenSixty", False]},
                  "korean": {"$Font2": ["HYRKorean", True]}}


def test_compare_metrics():
    from gta5.gfx_compare import best_shift, compare_images, ssim
    rng = np.random.default_rng(1)
    a = (rng.random((64, 80, 3)) * 255).astype(np.uint8)
    assert ssim(a, a) == pytest.approx(1.0)
    b = np.roll(a, (2, -3), axis=(0, 1))
    assert best_shift(b, a, 4) == (-3, 2) or best_shift(a, b, 4) == (-3, 2)
    r = compare_images(a, a)
    assert r["mae"] == 0.0


def test_vector_map_roundtrip(tmp_path):
    from gta5.gfx_map import read_vector_map, write_vector_map
    xy = np.array([[0, 0], [10, 0], [0, 10]], np.float32)
    rgba = np.array([[255, 0, 0, 255]] * 3, np.uint8)
    tiles = [{"bbox": [0, 0, 10, 10], "groups": [(-12.0, xy, rgba), (0.0, xy + 1, rgba)]}]
    p = tmp_path / "m.bin"
    assert write_vector_map(tiles, p) == 2
    back = read_vector_map(p)
    assert back[0]["bbox"] == [0, 0, 10, 10] and back[0]["groups"][1][0] == 0.0
    assert np.allclose(back[0]["groups"][1][1], xy + 1)


# ---------------------------------------------------------------------------
# against the user's install (skipped without it)

from gta5.paths import install_present  # noqa: E402


@pytest.mark.skipif(not install_present(), reason="GTA V install not present")
def test_install_movies_parse():
    from gta5.keys import KeyError_, load_keys
    try:
        load_keys(require_ng=True)
    except KeyError_ as ex:
        pytest.skip(str(ex))
    rep = gfx.survey_install(log=lambda *_: None)
    s = rep["summary"]
    assert s["movies"] >= 800
    assert s["tags_exact"] / s["tags"] > 0.9999
    assert s["action_blocks_ok"] == s["action_blocks"]
    assert len(s["movies_with_errors"]) <= 3
