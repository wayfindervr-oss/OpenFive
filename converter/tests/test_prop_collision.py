"""Prop collision (11-15): converter/prop_collision.py on synthetic bounds (no game data)."""
from __future__ import annotations

import struct

import numpy as np

import prop_collision as pc
from gta5.rsc7 import SYS_BASE, ResourceReader


def _geometry(prims: list[tuple[int, int, float, int]], verts: list[tuple[int, int, int]], q: float = 0.01) -> bytes:
    """A BVH bound (type 8) at offset 0: vertices at 0x200 (int16 x 3, position = centre + quantum x v), polygons at
    0x400 (16 bytes: kind in the low 3 bits of byte 0, u16 vertex at 2, f32 radius at 4, u16 vertex at 8)."""
    b = bytearray(0x800)
    b[0x10] = 8
    struct.pack_into("<3f", b, 0x90, q, q, q)
    struct.pack_into("<3f", b, 0xA0, 0.0, 0.0, 0.0)
    struct.pack_into("<Q", b, 0xB0, SYS_BASE + 0x200)
    struct.pack_into("<Q", b, 0x88, SYS_BASE + 0x400)
    struct.pack_into("<II", b, 0xD0, len(verts), len(prims))
    for i, v in enumerate(verts):
        struct.pack_into("<3h", b, 0x200 + 6 * i, *v)
    for i, (kind, i1, r, i2) in enumerate(prims):
        o = 0x400 + 16 * i
        struct.pack_into("<HHfHHI", b, o, kind, i1, r, i2, 0xFFFF, 0)
    return bytes(b)


def test_polygon_primitives_capsule_sphere_cylinder() -> None:
    # vertices (GTA): (1, 2, 0), (1, 2, 3), (5, 5, 1)
    raw = _geometry([(2, 0, 0.15, 1), (1, 2, 0.5, 0xFFFF), (4, 0, 0.2, 1), (0, 0, 0.0, 1)],
                    [(100, 200, 0), (100, 200, 300), (500, 500, 100)])
    rr = ResourceReader(raw)
    out = pc.polygon_primitives(rr, SYS_BASE)
    assert [k for k, *_ in out] == [2, 1, 4]   # (the triangle-kind polygon is not a primitive)
    k, a, b, r = out[0]
    assert np.allclose(a, [1, 2, 0]) and np.allclose(b, [1, 2, 3]) and abs(r - 0.15) < 1e-6
    assert np.allclose(out[1][1], out[1][2]) and np.allclose(out[1][1], [5, 5, 1])


def test_segment_shape_upright_capsule_in_godot_axes() -> None:
    a, b = pc._g(np.array([1.0, 2.0, 0.0])), pc._g(np.array([1.0, 2.0, 3.0]))
    d = pc.segment_shape(2, a, b, 0.15)
    assert d["kind"] == "capsule" and abs(d["half"] - 1.5) < 1e-4
    y = np.array(d["xf"][3:6])
    assert np.allclose(np.abs(y), [0, 1, 0])          # GTA up = Godot +Y
    assert np.allclose(d["xf"][9:12], [1.0, 1.5, -2.0])   # Godot (x, z, -y)
    s = pc.segment_shape(1, a, a, 0.4)
    assert s["kind"] == "sphere" and s["radius"] == 0.4


def test_mask_of_flags() -> None:
    assert pc.mask_of(0, None) == 3                       # no composite flags: both
    assert pc.mask_of(0x3E, 0x7F3BEC0) == 3               # a tree trunk: peds and vehicles
    assert pc.mask_of(0x2, 0x610000) == 0                 # a canopy for weapons / cameras only
    assert pc.mask_of(0x80000, 0x5F33EC4) == 0            # FOLIAGE type flag (a bush's leaves)
    assert pc.mask_of(0x0, 0x200) == 1                    # peds only


def test_foliage_materials() -> None:
    names = ["DEFAULT", "BUSHES", "TREE_BARK", "LEAVES"]
    assert pc.is_foliage({1}, names) and pc.is_foliage({1, 3}, names)
    assert not pc.is_foliage({1, 2}, names) and not pc.is_foliage(set(), names) and not pc.is_foliage({0}, names)


def test_tile_roundtrip(tmp_path) -> None:
    pl = np.array([[3, 1, 1, 0, 0, 0, 1, 0, 0, 0, 1, 10.5, 2.0, -7.25]], np.float32)
    pr = np.array([[2, 3, 0, 0, 0, 0, 3, 0, 0.2], [1, 1, 5, 5, 5, 5, 5, 5, 0.6]], np.float32)
    f = tmp_path / "0_0.bin"
    pc.write_tile(f, pl, pr)
    a, b = pc.read_tile(f)
    assert np.array_equal(a, pl) and np.array_equal(b, pr)
    assert f.read_bytes()[:4] == b"QPC1"


def test_place_key_matches_props_layer_rounding() -> None:
    xf = [1, 0, 0, 0, 1, 0, 0, 0, 1, 12.3449, 30.0, -900.01]
    assert pc.place_key("Prop_StreetLight_01", xf) == ("prop_streetlight_01", 247, 600, -18000)
    assert pc.tile_of(-0.1, 64.0) == (-1, 1)
