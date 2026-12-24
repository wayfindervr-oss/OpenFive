"""Synthetic tests for round-2 fixes: the 24-byte resource prefix, version-164
drawables, owner-skeleton resolution and the drawable-box rules."""

from __future__ import annotations

import struct
import zlib

import numpy as np
import pytest

from gta5.assets import owner_candidates
from gta5.drawable import (
    Bone,
    Drawable,
    Geometry,
    KNOWN_BOX_OUTLIERS,
    Model,
    Shader,
    Skeleton,
    VertexComponent,
    VertexDeclaration,
    check_drawable,
    parse_ydr,
    verify_skin,
)
from gta5.hashes import joaat
from gta5.rpf import RESOURCE_PREFIXES, inflate_resource

from synth_resources import build_ydr

# ----------------------------------------------------------------- RPF resource prefix


def _deflate(b: bytes) -> bytes:
    c = zlib.compressobj(9, zlib.DEFLATED, -15)
    return c.compress(b) + c.flush()


def test_resource_prefix_16_and_24():
    payload = bytes(range(256)) * 32  # 8192 bytes
    body = _deflate(payload)
    assert inflate_resource(b"\xAA" * 16 + body, len(payload)) == (payload, 16)
    data, skip = inflate_resource(b"\x55" * 24 + body, len(payload))
    assert (data, skip) == (payload, 24)
    assert RESOURCE_PREFIXES == (16, 24)


def test_resource_prefix_24_needs_exact_size():
    payload = b"x" * 8192
    body = _deflate(payload)
    # wrong declared size: the 24-byte variant is not accepted
    with pytest.raises(zlib.error):
        inflate_resource(b"\x55" * 24 + body, 4096)
    # garbage: the 16-byte error is reported
    with pytest.raises(zlib.error):
        inflate_resource(bytes(range(256)) * 4, 8192)


# ----------------------------------------------------------------- version 164


def test_ydr_version_164_has_no_name_pointer():
    d = parse_ydr(build_ydr("old_destruction", version=164))
    assert d.name == "old_destruction"  # from the file name
    assert d.lod_stats() == {"high": (4, 2)}
    assert not check_drawable(d).errors


# ----------------------------------------------------------------- owners


def test_owner_candidates():
    c = owner_candidates("x/mpbiker_male_p.rpf/mp_m_freemode_01_p_mp_m_biker/p_head_000.ydd")
    assert "mp_m_freemode_01" in c
    assert c.index("mp_m_freemode_01") > c.index("mp_m_freemode_01_p_mp_m_biker")
    assert owner_candidates("x/pedprops.rpf/a_m_y_soucent_01_p.ydd")[0] == "a_m_y_soucent_01"
    assert owner_candidates("x/componentpeds.rpf/a_f_m_fatbla_01.ydd")[0] == "a_f_m_fatbla_01"
    c = owner_candidates("x/vehiclemods/ratel_mods.rpf/ratel_cap_a.yft")
    assert c[0] == "ratel" and "ratel_cap_a" not in c


# ----------------------------------------------------------------- box rules

POS = VertexComponent(0, 6, 0, 12)
BW = VertexComponent(1, 9, 12, 4)
BI = VertexComponent(2, 9, 16, 4)


def geom(pos, weights=None, idx=None, shader=0, bone_ids=None) -> Geometry:
    pos = np.asarray(pos, dtype=np.float32)
    n = len(pos)
    skinned = weights is not None
    comps = [POS, BW, BI] if skinned else [POS]
    stride = 20 if skinned else 12
    out = bytearray()
    for i in range(n):
        out += struct.pack("<3f", *pos[i])
        if skinned:
            out += bytes(int(round(w * 255)) for w in weights[i])
            out += bytes(idx[i])
    flags = 0x7 if skinned else 0x1
    decl = VertexDeclaration(flags, stride, len(comps), 0x996 if skinned else 0x6, comps)
    tris = np.array([0, 1, 2] * max(1, n // 3), dtype=np.uint16) % n
    return Geometry(shader, n, len(tris), 3, decl, bytes(out), tris, bone_ids or [])


def model(geoms, skin=False, mask=0xFF) -> Model:
    boxes = []
    for g in geoms:
        p = g.positions
        boxes.append((tuple(p.min(0)), tuple(p.max(0))))
    if len(geoms) > 1:
        allp = np.concatenate([g.positions for g in geoms])
        boxes = [(tuple(allp.min(0)), tuple(allp.max(0)))] + boxes
    return Model(geoms, boxes, mask, 0, skin, 0)


def drawable(models, bmin, bmax, skel=None, shaders=None, name="t", sphere=None) -> Drawable:
    bmin, bmax = np.array(bmin, float), np.array(bmax, float)
    c = sphere[0] if sphere else tuple((bmin + bmax) / 2)
    r = sphere[1] if sphere else float(np.linalg.norm(bmax - bmin) / 2)
    return Drawable(name, shaders or [Shader(joaat("default"), 0, 0)], {"high": models}, (0, 0, 0, 0), (0, 0, 0, 0),
                    c, r, tuple(bmin), tuple(bmax), None, skel, joaat(name))


def rules(chk) -> list[str]:
    return [m[0] for m in chk.measures if m[0] != "skin-bone-distance"]


CUBE = np.array([[x, y, z] for x in (0, 1) for y in (0, 2) for z in (0, 3)], dtype=float)


def test_box_contains_strictly():
    d = drawable([model([geom(CUBE)])], (0, 0, 0), (1, 2, 3))
    chk = check_drawable(d)
    assert not chk.errors and not chk.notes


def test_box_violation_is_an_error():
    d = drawable([model([geom(CUBE)])], (0, 0, 0), (0.5, 1, 1), sphere=((0, 0, 0), 0.1))
    assert any("outside drawable bounding box" in e for e in check_drawable(d).errors)


def test_geometry_subset_rule():
    plate = CUBE * [1, 1, 0.1]
    strut = np.array([[0.2, 0.5, -1.0], [0.3, 0.6, -0.5], [0.25, 0.55, -0.8]])
    d = drawable([model([geom(plate), geom(strut)])], (0, 0, 0), (1, 2, 0.3), sphere=((0, 0, 0), 0.1))
    chk = check_drawable(d)
    assert not chk.errors and rules(chk) == ["geometry-subset"]


def test_z_rotated_angle_rule():
    a = np.radians(60)
    R = np.array([[np.cos(a), -np.sin(a), 0], [np.sin(a), np.cos(a), 0], [0, 0, 1]])
    pts = CUBE * [4, 0.1, 1]  # long and thin: the turned box is narrower in X
    q = pts @ R.T + [100, 50, 0]  # the box is the rotated, moved copy
    d = drawable([model([geom(pts)])], q.min(0), q.max(0), sphere=((100, 50, 0), 0.1))
    chk = check_drawable(d)
    assert not chk.errors and rules(chk) == ["z-rotated-angle"]


def _ped_skeleton() -> Skeleton:
    s = np.sqrt(0.5)
    bones = [
        Bone("SKEL_ROOT", 0, 0, -1, 0, (0, 0, 0, 1), (0, 0, 0), (1, 1, 1)),
        Bone("SKEL_Spine_Root", 57597, 1, 0, 0, (0, s, 0, s), (0, 0, 0), (1, 1, 1)),  # 90 deg about Y
        Bone("SKEL_Head", 31086, 2, 1, 0, (0, 0, 0, 1), (0.6, 0, 0), (1, 1, 1)),
    ]
    sk = Skeleton(bones)
    sk.inverse_bind = np.array([np.linalg.inv(a) for a in sk.absolute()])
    return sk


def test_ped_frame_rule_needs_the_owner_skeleton():
    sk = _ped_skeleton()
    prop = CUBE * [0.1, 0.2, 0.3]
    R = sk.absolute()[1][:3, :3]
    q = prop @ R.T + [0, 0, 1.6]  # box: rotated into the ped frame, at the head
    d = drawable([model([geom(prop)])], q.min(0), q.max(0), sphere=((0, 0, 1.6), 0.01))
    assert check_drawable(d).errors
    chk = check_drawable(d, owner=sk)
    assert not chk.errors and rules(chk) == ["ped-frame"]


def test_skinned_rule_and_skin_verification():
    sk = _ped_skeleton()
    pos = np.array([[0.0, 0.0, 0.1], [0.0, 0.1, 0.0], [0.1, 0.0, 0.0]])
    w = [(1, 0, 0, 0)] * 3
    ix = [(1, 0, 0, 0)] * 3
    g = geom(pos, w, ix, bone_ids=[0, 1, 2])
    assert verify_skin(drawable([model([g], skin=True)], (0, 0, 0), (1, 1, 1)), sk)[0] == []
    # box that does not bound the stored positions: accepted only because the
    # skin data verified against the owner's skeleton
    d = drawable([model([g], skin=True)], (5, 5, 5), (5.01, 5.01, 5.01), sphere=((9, 9, 9), 0.001))
    assert check_drawable(d).errors
    chk = check_drawable(d, owner=sk)
    assert not chk.errors and rules(chk) == ["skinned"]
    # broken weights are reported instead
    bad = geom(pos, [(0.5, 0, 0, 0)] * 3, ix, bone_ids=[0, 1, 2])
    d2 = drawable([model([bad], skin=True)], (5, 5, 5), (5.01, 5.01, 5.01), sphere=((9, 9, 9), 0.001))
    assert any("blend weights" in e for e in check_drawable(d2, owner=sk).errors)
    # inverse binds that disagree with the bind pose are reported
    sk.inverse_bind = sk.inverse_bind.copy()
    sk.inverse_bind[2, 0, 3] += 0.5
    assert verify_skin(d, sk)[0]


def test_cloth_meshes_skip_weight_check():
    sk = _ped_skeleton()
    pos = np.array([[0.0, 0.0, 0.1], [0.0, 0.1, 0.0], [0.1, 0.0, 0.0]])
    g = geom(pos, [(0.5, 0.5, 0.0, 0.6)] * 3, [(1, 2, 255, 1)] * 3, bone_ids=[0, 1, 2])
    d = drawable([model([g], skin=True)], (0, 0, 0), (1, 1, 1), shaders=[Shader(joaat("ped_cloth"), 0, 0)])
    assert d.shaders[0].name == "ped_cloth"
    assert verify_skin(d, sk)[0] == []


def test_sphere_rule():
    pts = CUBE * [0.2, 0.2, 0.2]
    d = drawable([model([geom(pts)])], (5, 5, 5), (5.01, 5.01, 5.01), sphere=((0.1, 0.2, 0.3), 0.4))
    chk = check_drawable(d)
    assert not chk.errors and rules(chk) == ["sphere"]


def test_documented_outliers_are_named():
    assert all(isinstance(k[0], int) and k[1] in ("high", "med", "low", "vlow") and v
               for k, v in KNOWN_BOX_OUTLIERS.items())
    assert len(KNOWN_BOX_OUTLIERS) == 4
