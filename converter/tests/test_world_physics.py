"""World physics round: fragment physics (gta5/fragphys.py), the NaturalMotion character files, the ragdoll and prop
documents, and the props layer's pieces (prop_physics.py). Synthetic fixtures only."""

from __future__ import annotations

import struct

import numpy as np
import pytest

from gta5.drawable import Bone, Skeleton
from gta5.fragphys import (FragChildPhys, FragGroup, FragJoint, FragPhysics, Shape, parse_nm_character, prop_doc,
                           ragdoll_doc, read_frag_physics, shape_doc)
from gta5.rsc7 import ResourceReader
from synth_resources import ResBuilder

import prop_physics as pp


def _bound(rb: ResBuilder, kind: int, radius: float, margin: float, mn, mx, material: int = 7) -> int:
    p = rb.alloc(0x80)
    rb.put(p + 0x10, "<B", kind)
    rb.put(p + 0x14, "<f", radius)
    rb.put(p + 0x20, "<3f", *mx)
    rb.put(p + 0x2C, "<f", margin)
    rb.put(p + 0x30, "<3f", *mn)
    rb.put(p + 0x4C, "<B", material)
    return p


def _matrix(t=(0.0, 0.0, 0.0)) -> tuple:
    return (1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, t[0], t[1], t[2], 1)


def build_frag() -> ResourceReader:
    """A two-group fragment: a root (Strength -1) holding a capsule, a child group (Strength 2000, parent 0) with a
    box 3 m up; the archetype's mass 150 kg; one one-dof joint (root -> child, limits -1 .. 0.5)."""
    rb = ResBuilder()
    root = rb.alloc(0x130)
    grp = rb.alloc(0x30)
    lod = rb.alloc(0x130)
    rb.put(root + 0xF0, "<Q", grp)
    rb.put(grp + 0x10, "<Q", lod)
    rb.put(lod + 0x14, "<3f", 0.01, 100.0, -1.0)
    rb.put(lod + 0x30, "<3f", 0.0, 0.0, 1.5)
    # groups
    gp = rb.alloc(16)
    groups = []
    for i, (name, strength, mass, parent) in enumerate((("root", -1.0, 50.0, 255), ("top", 2000.0, 100.0, 0))):
        g = rb.alloc(0xB0)
        rb.put(g + 0x10, "<4f", strength, 0.2, 0.3, 0.0)
        rb.put(g + 0x44, "<f", mass)
        rb.put(g + 0x4C, "<8B", 1 if i == 0 else 255, parent, i, 1, 1 if i == 0 else 0, 255, 255 if i == 0 else 0,
               0 if i == 0 else 2)   # (+0x52 glass window index, +0x53 GlassFlags: group 1 a glass pane)
        rb.put(g + 0x54, "<2f", 100.0, 1000.0)
        nm = name.encode()
        rb.put(g + 0x80, f"<{len(nm)}s", nm)
        groups.append(g)
    rb.put(gp, "<QQ", *groups)
    rb.put(lod + 0xC8, "<Q", gp)
    # children
    cp = rb.alloc(16)
    kids = []
    for i, (m, tag) in enumerate(((50.0, 0), (100.0, 1234))):
        c = rb.alloc(0x100)
        rb.put(c + 0x08, "<2f", m, m)
        rb.put(c + 0x10, "<HH", i, tag)
        kids.append(c)
    rb.put(cp, "<QQ", *kids)
    rb.put(lod + 0xD0, "<Q", cp)
    rb.put(lod + 0x11A, "<4B", 2, 1, 0, 2)   # groups, root groups, (u11C), children
    # archetype + composite bound
    a1 = rb.alloc(0xE0)
    rb.put(a1 + 0x40, "<2f", 150.0, 1 / 150.0)
    rb.put(a1 + 0x60, "<3f", 1.0, 2.0, 3.0)
    comp = _bound(rb, 10, 3.0, 0.0, (-1, -1, 0), (1, 1, 3.5))
    cap = _bound(rb, 1, 0.6, 0.2, (-0.2, -0.6, -0.2), (0.2, 0.6, 0.2))
    box = _bound(rb, 3, 0.5, 0.01, (-0.5, -0.25, -0.1), (0.5, 0.25, 0.1))
    chp = rb.alloc(16)
    rb.put(chp, "<QQ", cap, box)
    mats = rb.alloc(128)
    rb.put(mats, "<16f", *_matrix())
    rb.put(mats + 64, "<16f", *_matrix((0.0, 0.0, 3.0)))
    rb.put(comp + 0x70, "<QQ", chp, mats)
    rb.put(comp + 0xA0, "<H", 2)
    rb.put(a1 + 0x20, "<Q", comp)
    rb.put(lod + 0xD8, "<Q", a1)
    # articulated body: one joint
    ab = rb.alloc(0xB0)
    jp = rb.alloc(8)
    j = rb.alloc(0xB0)
    rb.put(j + 0x15, "<3B", 0, 0, 1)
    rb.put(j + 0xA0, "<2f", -1.0, 0.5)
    rb.put(jp, "<Q", j)
    rb.put(ab + 0x78, "<Q", jp)
    rb.put(ab + 0x88, "<BB", 0, 1)
    rb.put(lod + 0x20, "<Q", ab)
    return ResourceReader.of(rb.resource("t.yft", 162))


def test_read_frag_physics_groups_children_bounds_joints():
    fp = read_frag_physics(build_frag())
    assert fp is not None
    assert fp.mass == pytest.approx(150.0)
    assert [g.name for g in fp.groups] == ["root", "top"]
    assert fp.groups[0].strength == -1.0 and fp.groups[1].strength == 2000.0
    assert fp.groups[1].parent == 0 and fp.groups[0].parent == 255
    assert fp.groups[1].min_damage_force == pytest.approx(100.0)
    assert [c.group for c in fp.children] == [0, 1] and fp.children[1].bone_tag == 1234
    cap, box = fp.children[0].shape, fp.children[1].shape
    assert cap.kind == "capsule" and cap.radius == pytest.approx(0.2) and cap.half == pytest.approx(0.4)
    assert box.kind == "box" and box.size == pytest.approx((1.0, 0.5, 0.2))
    assert box.xf[:3, 3] == pytest.approx((0, 0, 3))
    assert len(fp.joints) == 1 and fp.joints[0].kind == 0 and fp.joints[0].limits == pytest.approx((-1.0, 0.5))
    assert fp.lod_floats[2] == pytest.approx(-1.0)


def test_read_frag_physics_none_without_physics():
    rb = ResBuilder()
    rb.alloc(0x130)
    assert read_frag_physics(ResourceReader.of(rb.resource("p.yft", 162))) is None


def test_shape_doc_axes():
    # GTA axes -> Godot (x, z, -y): a capsule along GTA Y lies along Godot -Z; a box's size (x, z, y)
    cap = Shape("capsule", np.eye(4), radius=0.1, half=0.3)
    d = shape_doc(cap, np.eye(4))
    assert d["axis"] == pytest.approx([0.0, 0.0, -1.0])
    assert d["radius"] == pytest.approx(0.1) and d["half"] == pytest.approx(0.3)
    m = np.eye(4)
    m[:3, 3] = (1.0, 2.0, 3.0)
    box = Shape("box", m, size=(1.0, 2.0, 3.0))
    d = shape_doc(box, np.eye(4))
    assert d["size"] == pytest.approx([1.0, 3.0, 2.0])
    assert d["xf"][9:12] == pytest.approx([1.0, 3.0, -2.0])
    # relative to a frame: the frame's inverse first
    f = np.eye(4)
    f[:3, 3] = (1.0, 2.0, 3.0)
    assert shape_doc(box, f)["xf"][9:12] == pytest.approx([0.0, 0.0, 0.0])


NM = """<?xml version="1.0"?><rockstar><name>Fred</name>
<onedof name="knee_left"><jointNumber>1</jointNumber><parentIndex>1</parentIndex><minangle>-2.4</minangle>
<maxangle>0</maxangle><defaultmusclestiffness>0.5</defaultmusclestiffness><defaultmusclestrength>100</defaultmusclestrength>
<defaultmuscledamping>20</defaultmuscledamping></onedof>
<threedof name="hip_left"><jointNumber>0</jointNumber><parentIndex>0</parentIndex><minfirstleanangle>-0.3</minfirstleanangle>
<maxfirstleanangle>1.5</maxfirstleanangle><minsecondleanangle>-0.5</minsecondleanangle><maxsecondleanangle>0.3</maxsecondleanangle>
<mintwistangle>-0.5</mintwistangle><maxtwistangle>0.2</maxtwistangle><defaultmusclestiffness>5</defaultmusclestiffness></threedof>
</rockstar>"""


def test_parse_nm_character_orders_by_joint_number():
    js = parse_nm_character(NM)
    assert [j.name for j in js] == ["hip_left", "knee_left"]
    assert js[0].kind == "3dof" and js[0].lean1 == (-0.3, 1.5) and js[0].twist == (-0.5, 0.2) and js[0].stiffness == 5.0
    assert js[1].kind == "1dof" and js[1].angle == (-2.4, 0.0) and js[1].strength == 100.0


def test_ragdoll_doc_bodies_on_bones_and_joints():
    sk = Skeleton([Bone("SKEL_ROOT", 0, 0, -1, 0, (0, 0, 0, 1), (0, 0, 0), (1, 1, 1)),
                   Bone("SKEL_Pelvis", 11816, 1, 0, 0, (0, 0, 0, 1), (0, 0, 1.0), (1, 1, 1)),
                   Bone("SKEL_L_Thigh", 58271, 2, 1, 0, (0, 0, 0, 1), (0.1, 0, 0), (1, 1, 1))])
    m0 = np.eye(4)
    m0[:3, 3] = (0, 0, 1.0)
    m1 = np.eye(4)
    m1[:3, 3] = (0.1, 0, 0.8)
    fp = FragPhysics(20.0, (1, 1, 1), (0, 0, 0), (0, 0, 0),
                     groups=[FragGroup("pelvis", -1, 0, 0, 13.8, 255, 0, 1, 255, 0, 0, 0),
                             FragGroup("thigh", -1, 0, 0, 9.5, 255, 1, 1, 255, 0, 0, 0)],
                     children=[FragChildPhys(13.8, -1, 0, 11816, True, False, Shape("capsule", m0, radius=0.14, half=0.06)),
                               FragChildPhys(9.5, -1, 1, 58271, True, False, Shape("capsule", m1, radius=0.09, half=0.18))],
                     joints=[FragJoint(1, 0, 1)])
    doc = ragdoll_doc(fp, sk, ["SKEL_ROOT", "SKEL_Pelvis", "SKEL_L_Thigh"], parse_nm_character(NM), "test")
    assert [b["bone"] for b in doc["bodies"]] == ["SKEL_Pelvis", "SKEL_L_Thigh"]
    # the thigh's capsule 0.2 m under its bone (GTA z -0.2 -> Godot y -0.2)
    assert doc["bodies"][1]["shape"]["xf"][9:12] == pytest.approx([0.0, -0.2, 0.0], abs=1e-6)
    j = doc["joints"][0]
    assert j["parent"] == "SKEL_Pelvis" and j["child"] == "SKEL_L_Thigh" and j["name"] == "hip_left"
    assert j["lean1"] == [-0.3, 1.5] and j["muscle"]["stiffness"] == 5.0


def test_prop_doc_and_classes():
    fp = read_frag_physics(build_frag())
    d = prop_doc(fp, "t_post", 0x20C20000, 100.0)
    assert d["root_strength"] == pytest.approx(-1.0)
    assert [g["strength"] for g in d["groups"]] == [-1.0, 2000.0]
    # glass round 11-03: +0x53 GlassFlags read (bit 2: the pane group); +0x52 the window index
    assert [g["glass_flags"] for g in d["groups"]] == [0, 2]
    assert [g["glass"] for g in d["groups"]] == [255, 0]
    assert pp.classify(d) == pp.ANCHORED
    d["groups"][0]["strength"] = 0.0
    assert pp.classify(d) == pp.LOOSE
    d["groups"][0]["strength"] = 800.0
    assert pp.classify(d) == pp.BREAKABLE
    d["groups"][0]["strength"] = -1.0
    d["groups"][1]["strength"] = -1.0
    assert pp.classify(d) == pp.FIXED
    assert pp.classify({"kind": "drawable", "groups": []}) == pp.LOOSE


def test_materials_density_and_tunables():
    txt = "# header\n12.00\nCLAY_SOFT\tLOOSE_TERRAIN\tCLAY\tDIRT\t-\t-\t0.7\t0.2\t3755.5\t0.7\nMETAL x y z - - 0.5 0.1 7800 1\n"
    assert pp.parse_materials_density(txt) == [3755.5, 7800.0]
    meta = """<Item key="prop_a"><objectName>prop_a</objectName><objectMass value="50.0" /></Item>
<Item key="prop_b"><objectName>prop_b</objectName><objectLinearSpeedDamping x="1" y="1" z="1" /></Item>"""
    assert pp.parse_tunable_masses(meta) == {"prop_a": 50.0}


def test_tiles_roundtrip_and_cells(tmp_path):
    rows = np.array([[0, 1, 0, 0, 0, 1, 0, 0, 0, 1, 10.0, 0.0, -20.0], [1, 1, 0, 0, 0, 1, 0, 0, 0, 1, 130.0, 1.0, 5.0]], np.float32)
    p = tmp_path / "t.bin"
    pp.write_tile(p, rows)
    assert p.read_bytes()[:4] == b"QPR1"
    assert np.array_equal(pp.read_tile(p), rows)
    assert pp.tile_of(10.0, -20.0) == (0, -1) and pp.tile_of(130.0, 5.0) == (1, 0)


def test_point_grid_near():
    g = pp.PointGrid(np.array([[0.0, 0.0, 10.0], [100.0, 0.0, 0.0]]))
    assert g.near(5.0, 5.0, 11.0, 14.0, 6.0)
    assert not g.near(5.0, 5.0, 30.0, 14.0, 6.0)      # a deck far above the road
    assert not g.near(50.0, 50.0, 0.0, 14.0, 6.0)


def test_bone_groups_walks_up_to_a_child():
    sk = Skeleton([Bone("root", 0, 0, -1, 0, (0, 0, 0, 1), (0, 0, 0), (1, 1, 1)),
                   Bone("pole", 7, 1, 0, 0, (0, 0, 0, 1), (0, 0, 1), (1, 1, 1)),
                   Bone("arm", 9, 2, 1, 0, (0, 0, 0, 1), (0, 0, 1), (1, 1, 1))])

    class F:
        children = [FragChildPhys(1, 1, 0, 0, True, False), FragChildPhys(1, 1, 1, 7, True, False)]

    assert pp.bone_groups(sk, F()) == [0, 1, 1]


class _N:
    def __init__(self, **kw):
        self.level, self.drop, self.parent, self.eset, self.hours = 0, False, -1, "", 0
        self.__dict__.update(kw)


def test_selectable_only_drawn_hd_orphans_with_a_pivot():
    assert pp.selectable(_N(), 140.0)
    assert not pp.selectable(_N(), 0.0)              # no fade code: no pivot in the merged mesh
    assert not pp.selectable(_N(parent=3), 140.0)    # a family child: its pivot is the LOD parent's
    assert not pp.selectable(_N(drop=True), 140.0)
    assert not pp.selectable(_N(level=1), 140.0)
    assert not pp.selectable(_N(hours=0xFF), 140.0)


def test_fx_by_name():
    assert pp.fx_for("prop_fire_hydrant_1") == "ent_dst_gen_water_spray"
    assert pp.fx_for("prop_streetlight_01") == "ent_brk_lamppost_base"
    assert pp.fx_for("prop_bin_01a") == ""


def test_install_ragdoll_when_present():
    """With the player's install: z_z_fred's physics LOD has 21 bodies (97 kg) and 20 joints."""
    from gta5.paths import gta5_dir
    if not (gta5_dir() / "x64a.rpf").is_file():
        pytest.skip("no install")
    from gta5.assets import ArchiveCache
    try:
        ac = ArchiveCache()
        res = ac.read(("x64a.rpf", "models/z_z_fred.yft"))
    except Exception:  # noqa: BLE001 (no keys cached)
        pytest.skip("archive not readable")
    fp = read_frag_physics(ResourceReader.of(res))
    assert fp is not None and len(fp.children) == 21 and len(fp.joints) == 20
    assert fp.mass == pytest.approx(97.0, abs=0.5)
    assert sum(1 for c in fp.children if c.shape is not None and c.shape.kind == "capsule") >= 15
