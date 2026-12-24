"""Pack rebuild (batched, MERGE_VERSION 12), builder A's rows of
converter/PACK_REBUILD_QUEUE.md: world-grid positions (31), multiply decals
(51), entity tint rows (21), decal_dirt / mirror_decal / decal_amb_only
(24-26), trees_lod normals (59), tree shadow proxies (15), night-only emissive
geometry (30 / 39), normal pages (17), LOD artificial AO (42). Synthetic data
only."""
from __future__ import annotations

import json
import struct
import sys
import zlib
from pathlib import Path

import numpy as np
import pytest

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

import build_quest_pack as bq  # noqa: E402
from gta5.gltf import GltfBuilder, read_glb  # noqa: E402


# ---------------------------------------------------------------------------
# helpers


def _qmesh(path: Path) -> tuple[dict, bytes]:
    raw = path.read_bytes()
    hl = struct.unpack_from("<I", raw, 4)[0]
    return json.loads(raw[8:8 + hl]), zlib.decompress(raw[8 + hl:])


def _positions(head: dict, d: bytes, s: int = 0) -> np.ndarray:
    off, _ln = head["surfaces"][s]["arrays"]["vertex"]
    _tid, count = struct.unpack_from("<II", d, off)
    return np.frombuffer(d, np.float32, count * 3, off + 8).reshape(-1, 3)


def godot_quantize(pos: np.ndarray, origin, size) -> np.ndarray:
    """Godot 4.7's compressed position (checked: trunc, see build_quest_pack.POS_Q0),
    decoded back, all in float32 as the engine does."""
    p = np.asarray(pos, np.float32)
    o = np.asarray(origin, np.float32)
    s = np.asarray(size, np.float32)
    q = np.clip(np.trunc(((p - o) / s) * np.float32(65535.0)), 0, 65535).astype(np.float32)
    return q / np.float32(65535.0) * s + o


def _surface(kind: int, pos) -> bq.SurfaceAcc:
    pos = np.asarray(pos, np.float64)
    n = len(pos)
    s = bq.SurfaceAcc(kind, "p")
    s.add(pos, np.tile([0, 1, 0], (n, 1)), np.full((n, 4), 255, np.uint8), np.zeros((n, 2)),
          np.zeros((n, 4), np.uint8), np.zeros((n, 4)), np.arange(n - n % 3, dtype=np.uint32))
    return s


class FakeTex:
    """Stand-in for PageMap: every texture on page "p" layer 3; palettes from a dict."""

    def __init__(self, palettes: dict | None = None) -> None:
        self.palettes = palettes or {}
        self.bumps: dict = {}

    def layer(self, arr, key):
        return f"p{arr}", 3

    def terrain(self, keys):
        return "t", [0, 1, 2, 3]

    def small(self, key):
        return None

    def top(self, key):
        return self.palettes.get(key)

    def full(self, key, want):
        return None

    def bump(self, diffuse, bump, bumpiness):
        self.bumps.setdefault(diffuse, [bump, bumpiness])


def _glb(prims: list[tuple[str, dict, np.ndarray, np.ndarray, np.ndarray | None]]) -> tuple[dict, bytes]:
    """prims: [(mesh name, material extras, positions (GTA model, glTF axes), indices, colour0 RGBA8)]."""
    g = GltfBuilder()
    for mname, extras, pos, idx, c0 in prims:
        mi = g.material({"name": "m", "extras": extras})
        pos = np.asarray(pos, np.float32)
        at = {"POSITION": g.accessor(pos, minmax=True),
              "NORMAL": g.accessor(np.tile(np.array([1.0, 0.0, 0.0], np.float32), (len(pos), 1))),
              "TEXCOORD_0": g.accessor(np.zeros((len(pos), 2), np.float32))}
        if c0 is not None:
            at["COLOR_0"] = g.accessor(np.asarray(c0, np.uint8), normalized=True)
        prim = {"attributes": at, "indices": g.accessor(np.asarray(idx, np.uint32), target=34963), "material": mi}
        g.mesh(mname, [prim])
    return read_glb(g.to_glb())


IDENT = [1.0, 0.0, 0.0, 0.0, 1.0, 0.0, 0.0, 0.0, 1.0, 0.0, 0.0, 0.0]


def _merge(monkeypatch, prims, items=None, gb=None, shadows=False):
    doc = _glb(prims)
    monkeypatch.setattr(bq, "load_glb", lambda name: doc)
    gb = gb or FakeTex()
    surfs, _g = bq.merge_unit(gb, items or [("a", "high", IDENT)], 1.5, shadows=shadows)
    return surfs, gb


QUAD = np.array([[0, 0, 0], [1, 0, 0], [1, 1, 0], [0, 1, 0]], np.float32)
QUAD_IDX = np.array([0, 1, 2, 0, 2, 3], np.uint32)


# ---------------------------------------------------------------------------
# row 31: world-aligned position grid


def test_pos_grid_power_of_two_and_aligned():
    o, q = bq.pos_grid([-1000.3, 2.0, 5.0], [-900.0, 60.0, 100.0])
    assert q == 1.0 / 256.0
    assert np.all(np.mod(o / q, 1.0) == 0.0)
    assert np.all(o <= [-1000.3, 2.0, 5.0])
    # 300 m does not fit 65535 / 256 m: the next power of two
    o2, q2 = bq.pos_grid([0.0, 0.0, 0.0], [300.0, 1.0, 1.0])
    assert q2 == 2.0 / 256.0 and np.all(np.mod(o2 / q2, 1.0) == 0.0)


def test_shared_vertices_meet_across_units(tmp_path):
    rng = np.random.default_rng(7)
    # a tile row edge two units share: the same world vertices, different extents
    edge = np.column_stack([np.linspace(4100.123, 4163.877, 30), 31.4 + rng.random(30) * 0.01,
                            -933.3 - rng.random(30) * 0.001])
    a = np.vstack([edge, edge + [0, 0, -50.0], [[4000.0, 20.0, -1000.0]]])
    b = np.vstack([edge, edge + [0, 0, 70.0], [[4250.0, 45.0, -860.0]]])
    heads = []
    for nm, pos in (("a", a), ("b", b)):
        bq.write_qmesh(tmp_path / f"{nm}.qmesh", [_surface(bq.OPAQUE, pos[: len(pos) - len(pos) % 3])])
        heads.append(_qmesh(tmp_path / f"{nm}.qmesh"))
    dec = []
    for head, d in heads:
        ox, oy, oz, q = head["qbox"]
        assert q == 1.0 / 256.0
        assert all(float(v / q).is_integer() for v in (ox, oy, oz))
        p = _positions(head, d)
        dec.append(godot_quantize(p[:30], (ox, oy, oz), [65535.0 * q] * 3))
        # the snapped positions stay within half a step of the input (+ the float32 copy in SurfaceAcc)
        assert np.abs(p[:30] - edge).max() <= q / 2 + 5e-4
    assert np.array_equal(dec[0], dec[1])   # bit-identical: no seam


def test_unit_boxes_without_grid_differ(tmp_path):
    """The old per-unit box: the same edge vertices decode apart (the dotted seams)."""
    edge = np.column_stack([np.linspace(10.01, 70.3, 30), np.full(30, 5.0), np.linspace(0.3, 0.9, 30)])
    da = godot_quantize(edge, edge.min(0) - [3.1, 1.0, 7.3], [80.0, 9.0, 41.0])
    db = godot_quantize(edge, edge.min(0) - [0.7, 2.0, 1.1], [95.0, 12.0, 77.0])
    assert not np.array_equal(da, db)


# ---------------------------------------------------------------------------
# row 51: multiply decals


def test_multiply_decal_flag(monkeypatch):
    k, info = bq.classify({"shader": "normal_decal_tnt", "bucket": 2, "textures": {"DiffuseSampler": "sc1_11_plasterpeel"}})
    assert k == bq.BLEND and info["multiply"]
    k, info = bq.classify({"shader": "decal", "bucket": 2, "textures": {"DiffuseSampler": "graffiti"}})
    assert not info["multiply"]
    k, info = bq.classify({"shader": "normal_spec_decal", "bucket": 1, "textures": {"DiffuseSampler": "im_wall_plaster34"}})
    assert not info["multiply"]   # alpha blend, not a decal
    # narrowed by diffuse name: signs, logos, road markings, grime overlays and painted plaster stay blends
    assert bq.multiply_decal("normal_spec_decal", "im_wall_plaster34_0761be0d85")
    assert bq.multiply_decal("normal_decal_tnt", "sc1_11_plasterpeel_dsc1_11_plasterpeel_a_0200621818")
    for d in ("im_cs1_04_sign_01im_cs1_04_sign_01_a_ac86dbabf0", "dc_bh1_16_logos_001", "im_roadmarkings02",
              "os_rnbj_bvwalloverlay_0002", "cs4_rsl_hp_salvationplaster_greencs4_rsl_hp_salvationpaint_a"):
        assert not bq.multiply_decal("normal_spec_decal", d) and not bq.multiply_decal("normal_decal_tnt", d)
    assert not bq.multiply_decal("decal", "im_wall_plaster34")
    ex = {"shader": "normal_spec_decal", "bucket": 2, "textures": {"DiffuseSampler": "im_wall_plaster34"}}
    surfs, _ = _merge(monkeypatch, [("high", ex, QUAD, QUAD_IDX, None)])
    lay = surfs[(bq.BLEND, "p1")].prims[0][5].astype(np.float32)
    assert np.all(lay[:, 2] == -1.0) and np.all(lay[:, 0] == 3.0)


# ---------------------------------------------------------------------------
# row 21: tint palette row from CEntityDef.tintValue


def test_entity_tint_row(monkeypatch):
    pal = np.zeros((4, 256, 4), np.uint8)
    for r in range(4):
        pal[r, :, 0] = 10 + 50 * r
    ex = {"shader": "normal_spec_tnt", "bucket": 0, "textures": {"DiffuseSampler": "d", "TintPaletteSampler": "pal"},
          "params": {"tintPaletteSelector": [1.0]}}
    c0 = np.full((4, 4), 255, np.uint8)
    c0[:, 2] = 7
    gb = FakeTex({"pal": pal})
    s3, _ = _merge(monkeypatch, [("high", ex, QUAD, QUAD_IDX, c0)], items=[("a", "high", IDENT, 3)], gb=gb)
    assert s3[(bq.OPAQUE, "p0")].prims[0][2][0, 0] == 160   # row 3
    s0, _ = _merge(monkeypatch, [("high", ex, QUAD, QUAD_IDX, c0)], items=[("a", "high", IDENT, 0)], gb=gb)
    assert s0[(bq.OPAQUE, "p0")].prims[0][2][0, 0] == 10    # the entity's row 0, not the selector's 1
    s1, _ = _merge(monkeypatch, [("high", ex, QUAD, QUAD_IDX, c0)], items=[("a", "high", IDENT)], gb=gb)
    assert s1[(bq.OPAQUE, "p0")].prims[0][2][0, 0] == 60    # no entity row: the selector


def test_ymap_entity_tint_fallback_offset():
    from gta5 import ymap
    assert ymap._ENTITY_FALLBACK["tintValue"] == (120, "<I")
    assert ymap.Entity(archetype=1, position=(0, 0, 0), rotation=(0, 0, 0, 1)).tint_value == 0


# ---------------------------------------------------------------------------
# rows 24-26: decal_dirt, mirror_decal, decal_amb_only


def test_decal_dirt_mask_and_vertex_colour(monkeypatch):
    ex = {"shader": "decal_dirt", "bucket": 2, "textures": {"DiffuseSampler": "v_57_frntshad"},
          "params": {"0x3E95FA90": [1.0, 0.0, 0.0, 0.0]}}
    k, info = bq.classify(ex)
    assert k == bq.BLEND and info["decal"] and info["vertex_rgb"]
    assert info["diffuse"] == "v_57_frntshad|a=1,0,0,0"
    assert bq.tex_file(info["diffuse"]) == "v_57_frntshad"
    img = np.zeros((2, 2, 4), np.uint8)
    img[..., 0] = 200
    img[..., 1] = 30
    img[..., 3] = 255
    out = bq.derive_texels(img, info["diffuse"])
    assert np.all(out[..., :3] == 255) and np.all(out[..., 3] == 200)   # white, alpha = R
    c0 = np.tile(np.array([35, 18, 1, 128], np.uint8), (4, 1))
    surfs, _ = _merge(monkeypatch, [("high", ex, QUAD, QUAD_IDX, c0)])
    col = surfs[(bq.BLEND, "p1")].prims[0][2]
    # the shaders' sRGB -> linear of COLOR gives back the vertex colour (0.137, 0.071, 0.004)
    lin = (col[0, :3] / 255.0) ** 2.2
    assert np.allclose(lin, [35 / 255, 18 / 255, 1 / 255], atol=0.01)
    assert col[0, 3] == int(128 / 255 / 4 * 255 + 0.5)   # vertex alpha kept


def test_distance_map_sign_text():
    """Freeway sign lettering (distance_map, no DiffuseSampler): the font's distance map coloured with 0xB3A79C9A,
    not a white layer (the 10-20 headset's white blocks)."""
    ex = {"shader": "distance_map", "bucket": 2, "textures": {"DistanceMapSampler": "fwy_font_dm"},
          "params": {"0xB3A79C9A": [0.818, 0.786, 0.727, 0.0]}}
    k, info = bq.classify(ex)
    assert k == bq.BLEND and info["decal"]
    assert info["diffuse"] == "fwy_font_dm|d=0.818,0.786,0.727,0.5"
    assert bq.tex_file(info["diffuse"]) == "fwy_font_dm"
    img = np.zeros((1, 4, 4), np.uint8)
    img[0, :, 0] = [0, 120, 128, 150]   # outside .. the edge (0.5) .. inside the stroke
    img[..., 3] = 255
    out = bq.derive_texels(img, info["diffuse"])
    assert np.all(out[..., :3] == bq.linear_to_srgb8(np.array([0.818, 0.786, 0.727]) * 255.0))
    a = out[0, :, 3].tolist()
    assert a[0] == 0 and a[3] == 255 and 60 < a[1] < 128 < a[2] < 160   # alpha 0.5 at the edge, steep across it


def test_mirror_decal_skipped_and_amb_only_multiplies():
    assert bq.classify({"shader": "mirror_decal", "bucket": 2, "textures": {"DiffuseSampler": "os_v_ss_wood06_n"}}) is None
    k, info = bq.classify({"shader": "decal_amb_only", "bucket": 2, "textures": {"DiffuseSampler": "gz_v_fa_shadowmap"},
                           "params": {"AmbientDecalMask": [0.0, 1.0, 0.0, 0.0]}})
    assert k == bq.BLEND and info["multiply"] and info["diffuse"] == "gz_v_fa_shadowmap|l=0,1,0,0"
    img = np.zeros((1, 1, 4), np.uint8)
    img[..., 1] = 90
    out = bq.derive_texels(img, info["diffuse"])
    assert out[0, 0].tolist() == [90, 90, 90, 255]
    # no mask parameter: nothing to draw
    assert bq.classify({"shader": "decal_amb_only", "bucket": 2, "textures": {"DiffuseSampler": "x"}}) is None


# ---------------------------------------------------------------------------
# row 59: trees_lod normals


def test_crown_normals_point_up_and_out(monkeypatch):
    # two crossed quads (separate pieces) of one tree card, centre (0, 5, 0) Godot
    a = np.array([[-1, 4, 0], [1, 4, 0], [1, 6, 0], [-1, 6, 0]], np.float64)
    b = np.array([[0, 4, -1], [0, 4, 1], [0, 6, 1], [0, 6, -1]], np.float64)
    wp = np.vstack([a, b])
    idx = np.concatenate([QUAD_IDX, QUAD_IDX + 4])
    n = bq.crown_normals(wp, idx)
    assert np.allclose(np.linalg.norm(n, axis=1), 1.0)
    assert np.all(n[[2, 3, 6, 7], 1] > 0.8)   # top corners up
    assert n[0, 0] < 0 and n[1, 0] > 0          # outward from the centre
    assert np.all(np.sign(n[:, 0]) * np.sign(wp[:, 0]) >= 0)
    lab = bq.components(idx, 8)
    assert len(set(lab[:4])) == 1 and len(set(lab[4:])) == 1 and lab[0] != lab[4]
    # in the merge: trees_lod2 primitives take them, other shaders keep their own
    ex = {"shader": "trees_lod2", "bucket": 3, "textures": {"DiffuseSampler": "t"}}
    surfs, _ = _merge(monkeypatch, [("high", ex, QUAD, QUAD_IDX, None)])
    nrm = surfs[(bq.CUTOUT, "p1")].prims[0][1]
    assert np.all(nrm[:, 1] > -0.5) and np.abs(nrm[:, 0]).max() > 0.3   # not the stored +x everywhere


# ---------------------------------------------------------------------------
# row 15: tree shadow proxies


def test_shadow_proxies_shadow_only(monkeypatch):
    leaves = {"shader": "trees_normal", "bucket": 3, "textures": {"DiffuseSampler": "leaf"}}
    proxy = {"shader": "trees_shadow_proxy", "bucket": 3, "textures": {"DiffuseSampler": "proxy"},
             "params": {"AlphaTest": [0.25], "AlphaScale": [1.0]}}
    prims = [("high:ns", leaves, QUAD, QUAD_IDX, None), ("high:so", proxy, QUAD, QUAD_IDX, None)]
    surfs, _ = _merge(monkeypatch, prims, shadows=True)
    assert (bq.SHADOW, "p1") in surfs
    sh = surfs[(bq.SHADOW, "p1")].prims[0]
    assert sh[2][0, 3] == int(1.0 * 0.5 / 0.25 / 4.0 * 255 + 0.5)   # AlphaScale x 0.5 / AlphaTest, / 4
    leaf = surfs[(bq.CUTOUT, "p1")].prims[0][5].astype(np.float32)
    assert np.all(leaf[:, 3] == -1.0)   # the leaf cards cast no shadow
    # a unit without shadows: no proxy, the leaves as before
    surfs, _ = _merge(monkeypatch, prims, shadows=False)
    assert (bq.SHADOW, "p1") not in surfs
    assert np.all(surfs[(bq.CUTOUT, "p1")].prims[0][5].astype(np.float32)[:, 3] == 0.0)
    # grouped with the other grouped kinds
    assert bq.SHADOW in bq.GROUP_KINDS and bq.KIND_NAMES[bq.SHADOW] == "shadow"


# ---------------------------------------------------------------------------
# rows 30 / 39: night-only emissive geometry


def test_night_only_geometry(monkeypatch):
    ex = {"shader": "emissivenight_geomnightonly", "bucket": 0, "textures": {"DiffuseSampler": "bulb"},
          "params": {"emissiveMultiplier": [4.0]}}
    k, info = bq.classify(ex)
    assert k == bq.OPAQUE and info["night_only"] and info["night"] and info["emissive"] == 4.0
    surfs, _ = _merge(monkeypatch, [("high", ex, QUAD, QUAD_IDX, None)])
    lay = surfs[(bq.OPAQUE, "p0")].prims[0][5].astype(np.float32)
    assert np.all(lay[:, 2] == -2.0) and np.all(lay[:, 1] == bq.emissive_code(4.0, True))


# ---------------------------------------------------------------------------
# row 17: normal pages


def test_normal_pages_parallel_hd_pages(tmp_path, monkeypatch):
    ex = {"shader": "normal_spec", "bucket": 0, "textures": {"DiffuseSampler": "im_road_001", "BumpSampler": "im_road_001_n"},
          "params": {"bumpiness": [3.0]}}
    k, info = bq.classify(ex)
    assert info["bump"] == "im_road_001_n" and info["bumpiness"] == 3.0
    surfs, gb = _merge(monkeypatch, [("high", ex, QUAD, QUAD_IDX, None)])
    assert gb.bumps == {"im_road_001": ["im_road_001_n", 3.0]}
    pages = {"g1_2_o512k0": {"arr": 0, "size": 512, "keys": ["a", "im_road_001"]},
             "g1_2_o256k0": {"arr": 0, "size": 256, "keys": ["b"]},
             "d2_0_0_o128k0": {"arr": 0, "size": 128, "keys": ["im_road_001"]}}
    jobs = bq.normal_page_jobs(pages, set(pages), {"im_road_001": ["im_road_001_n", 3.0]}, 2048)
    assert jobs == [("n1_2_o512k0", 256, [None, ["im_road_001_n", 3.0]], 2048)]   # HD only, half size
    # encoding: x, y x bumpiness, clamped to the unit disc
    img = np.zeros((1, 2, 4), np.uint8)
    img[0, 0, :2] = (128, 128)
    img[0, 1, :2] = (191, 128)   # x = 0.5
    e = bq.encode_normal(img, 3.0)
    assert abs(int(e[0, 0, 0]) - 128) <= 1 and abs(int(e[0, 0, 1]) - 128) <= 1 and e[0, 0, 2] == 255
    assert e[0, 1, 0] == 255   # 0.5 x 3 clamped to 1
    # the strip: flat where a layer has no normal map
    monkeypatch.setattr(bq, "SRC_TEX", tmp_path)
    name, st = bq.write_normal_page(("n0_0_o512k0", 8, [None, None], 2048))
    from PIL import Image
    a = np.asarray(Image.open(tmp_path / "n0_0_o512k0.png"))
    assert a.shape == (16, 8, 4) and np.all(a[..., :3] == [128, 128, 255]) and st["layers"] == 2
    assert (tmp_path / "n0_0_o512k0.png.import").is_file()


# ---------------------------------------------------------------------------
# row 42: LOD artificial AO


def test_lod_vertex_colour_g_in_custom0_alpha(monkeypatch):
    ex = {"shader": "normal_spec", "bucket": 0, "textures": {"DiffuseSampler": "lod_facade"}}
    c0 = np.tile(np.array([200, 60, 0, 255], np.uint8), (4, 1))
    surfs, _ = _merge(monkeypatch, [("high", ex, QUAD, QUAD_IDX, c0)], items=[("dt1_lod", "high", IDENT)])
    assert surfs[(bq.OPAQUE, "p0")].prims[0][4][0, 3] == int(60 * 254 / 255 + 0.5)


def test_merge_version_bumped():
    assert bq.MERGE_VERSION >= 12
