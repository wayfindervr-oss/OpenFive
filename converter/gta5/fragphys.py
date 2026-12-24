"""Fragment physics (world physics round): the physics LOD of a ``.yft`` fragment, its bounds, and the
NaturalMotion character files, read for the ragdolls and the breakable props.

Layouts (CodeWalker's public ``Frag.cs`` / ``Bounds.cs`` field order; offsets summed from the field sizes and
checked on the install's files: z_z_fred / z_z_wilma, prop_fire_hydrant_1, prop_streetlight_01, prop_bin_01a,
prop_fnclink_02a, prop_sign_road_01a):

* ``fragType`` +0xF0 -> ``fragPhysicsLODGroup``; its +0x10 -> the high physics LOD (``fragPhysicsLOD``):
  +0x14 / +0x18 / +0x1C three floats (the third equals the root group's strength on the props checked),
  +0x20 -> articulated body type (ragdolls), +0x30 vec3 centre of gravity, +0xC8 -> group pointer array,
  +0xD0 -> child pointer array, +0xD8 -> archetype 1, +0x11A u8 group count, +0x11B u8 root group count,
  +0x11D u8 child count.
* archetype (``phArchetypeDamp``): +0x20 -> bound, +0x40 f32 mass, +0x44 1 / mass, +0x60 vec3 inertia.
* group (0xB0 bytes): +0x10 Strength, +0x14 ForceTransmissionScaleUp, +0x18 ...Down, +0x1C JointStiffness,
  +0x20 MinSoftAngle1, +0x24..0x2C MaxSoftAngle1..3, +0x30 RotationSpeed, +0x34 RotationStrength,
  +0x38 RestoringStrength, +0x3C RestoringMaxTorque, +0x40 LatchStrength, +0x44 Mass, +0x4C u8 child group
  index, +0x4D u8 parent group (255 none), +0x4E u8 first child, +0x4F u8 child count, +0x50 u8 child group
  count, +0x52 u8 glass window index (0 on every group: not a "has glass" marker), +0x53 u8 glass flags (bit 2: a
  glass pane group, e.g. v_ilev_247door's V_ILev_247DrGls), +0x54 MinDamageForce, +0x58 DamageHealth,
  +0x80 name (char[40]).
* child (0x100 bytes): +0x08 pristine mass, +0x0C damaged mass, +0x10 u16 group, +0x12 u16 bone tag,
  +0xA0 -> undamaged drawable, +0xA8 -> damaged drawable. Child i's bound is the archetype composite's
  child i.
* articulated body type: +0x78 -> joint pointer array, +0x89 u8 joint count. Joint: +0x15 u8 type (0 one
  degree of freedom, 1 three), +0x16 / +0x17 u8 the two bodies (fragment child indices, parent -> child);
  one-dof +0xA0 f32 min / max angle.
* ``phBound`` (0x70): +0x10 u8 type (0 sphere, 1 capsule, 3 box, 4 geometry, 8 BVH, 10 composite,
  12 disc, 13 cylinder), +0x14 sphere radius, +0x20 box max, +0x2C margin, +0x30 box min, +0x4C u8
  material, +0x50 sphere centre, +0x6C volume. Capsule: radius = margin, the segment along local Y with
  half length sphere radius - margin. Cylinder: radius = extent x / 2, half height extent y / 2, along Y.
  Composite: +0x70 -> child pointers, +0x78 -> child matrices (64 bytes: X, Y, Z rows then the
  translation row), +0xA0 u16 child count. Geometry children: ybn.py's vertices (+0xB0 int16 x3 x
  quantum +0x90 + centre +0xA0, +0xD0 u32 count).

NaturalMotion character (``common.rpf data/naturalmotion/fred.xml``, ``wilma.xml``): ``threedof`` and
``onedof`` elements in jointNumber order (the same order as the ragdoll fragment's joints: hip_left 0 ->
pelvis-to-left-thigh, knee_left 1 ...), with lean / twist limits (radians) and the default muscle
stiffness, strength and damping.

All positions here are GTA axes; ``ragdoll_doc`` / ``prop_doc`` convert to Godot's ((x, y, z) -> (x, z, -y)).
"""

from __future__ import annotations

import struct
import xml.etree.ElementTree as ET
from dataclasses import dataclass, field

import numpy as np

from .rsc7 import ROOT, ResourceError, ResourceReader

C = np.array([[1.0, 0.0, 0.0], [0.0, 0.0, 1.0], [0.0, -1.0, 0.0]])   # GTA -> Godot axes


@dataclass
class Shape:
    kind: str                     # sphere, capsule, box, cylinder, hull
    xf: np.ndarray                # 4x4: the shape's frame in the fragment (GTA axes)
    radius: float = 0.0
    half: float = 0.0             # capsule / cylinder half length of the axis (local Y)
    size: tuple = (0.0, 0.0, 0.0)  # box full size
    centre: tuple = (0.0, 0.0, 0.0)  # box / sphere centre in the shape frame
    points: np.ndarray | None = None  # hull points (shape frame)
    material: int = 0


@dataclass
class FragGroup:
    name: str
    strength: float
    ft_up: float
    ft_down: float
    mass: float
    parent: int
    first_child: int
    child_count: int
    child_group: int
    child_group_count: int
    min_damage_force: float
    damage_health: float
    soft_angles: tuple = (0.0, 0.0, 0.0, 0.0)
    glass_index: int = 255
    glass_flags: int = 0          # +0x53 GlassFlags: bit 2 = the group is a glass pane (CodeWalker Frag.cs; glass round 11-03)


@dataclass
class FragChildPhys:
    mass: float
    damaged_mass: float
    group: int
    bone_tag: int
    has_drawable: bool
    has_damaged: bool
    shape: Shape | None = None


@dataclass
class FragJoint:
    kind: int                      # 0 one dof, 1 three dof
    parent: int                    # fragment child indices
    child: int
    limits: tuple = ()             # one dof: (min, max) radians


@dataclass
class FragPhysics:
    mass: float
    inertia: tuple
    cg: tuple
    lod_floats: tuple
    groups: list[FragGroup] = field(default_factory=list)
    children: list[FragChildPhys] = field(default_factory=list)
    joints: list[FragJoint] = field(default_factory=list)
    root_groups: int = 1


def _xf(m: tuple) -> np.ndarray:
    x = np.eye(4)
    x[:3, 0] = m[0:3]
    x[:3, 1] = m[4:7]
    x[:3, 2] = m[8:11]
    x[:3, 3] = m[12:15]
    return x


def read_shape(rr: ResourceReader, p: int, xf: np.ndarray | None = None) -> Shape | None:
    """One non-composite bound as a Shape (None for types without a simple form)."""
    t = rr.u8(p + 0x10)
    sr = rr.f32(p + 0x14)
    mx = np.array(rr.vec3(p + 0x20))
    mg = rr.f32(p + 0x2C)
    mn = np.array(rr.vec3(p + 0x30))
    sc = rr.vec3(p + 0x50)
    mat = rr.u8(p + 0x4C)
    x = np.eye(4) if xf is None else xf
    if t == 0:
        return Shape("sphere", x, radius=sr, centre=tuple(sc), material=mat)
    if t == 1:
        return Shape("capsule", x, radius=mg, half=max(sr - mg, 0.0), centre=tuple(sc), material=mat)
    if t == 3:
        return Shape("box", x, size=tuple(np.abs(mx - mn)), centre=tuple((mx + mn) * 0.5), material=mat)
    if t == 13:
        e = np.abs(mx - mn)
        return Shape("cylinder", x, radius=float(e[0]) * 0.5, half=float(e[1]) * 0.5, centre=tuple(sc), material=mat)
    if t in (4, 8):
        q = np.array(rr.vec3(p + 0x90), np.float64)
        c = np.array(rr.vec3(p + 0xA0), np.float64)
        nv = rr.u32(p + 0xD0)
        vp = rr.u64(p + 0xB0)
        pts = None
        if vp and 0 < nv < 200000:
            v = rr.array(vp, "<i2", nv * 3).reshape(-1, 3).astype(np.float64)
            pts = c + v * q
            if len(pts) > 48:   # a hull's worth: the extreme points along 26 directions + the box corners
                pts = _reduce_points(pts)
        return Shape("hull", x, size=tuple(np.abs(mx - mn)), centre=tuple((mx + mn) * 0.5), points=pts, material=mat)
    return None


def _reduce_points(pts: np.ndarray) -> np.ndarray:
    dirs = []
    for a in (-1, 0, 1):
        for b in (-1, 0, 1):
            for c in (-1, 0, 1):
                if a or b or c:
                    dirs.append((a, b, c))
    d = np.array(dirs, np.float64)
    idx = np.unique(np.argmax(pts @ d.T, axis=0))
    return pts[idx]


def read_composite(rr: ResourceReader, p: int) -> list[Shape | None]:
    if rr.u8(p + 0x10) != 10:
        s = read_shape(rr, p)
        return [s]
    ch, mt = rr.u64(p + 0x70), rr.u64(p + 0x78)
    n = rr.u16(p + 0xA0)
    out: list[Shape | None] = []
    for i in range(n):
        c = rr.u64(ch + 8 * i) if ch else 0
        xf = _xf(rr.unpack("<16f", mt + 64 * i)) if mt else np.eye(4)
        out.append(read_shape(rr, c, xf) if c else None)
    return out


def geometry_triangles(rr: ResourceReader, p: int, xf: np.ndarray | None = None) -> np.ndarray:
    """Boats round 2 (11-05): a geometry / BVH bound's triangles (n, 3, 3), GTA axes, in the composite's frame when
    ``xf`` (the child matrix) is given; its box polygons as 12 triangles (ybn's layout: +0x88 polygons, 16 bytes,
    low 3 bits of byte 0 the kind, u16 vertex indices at 4 / 6 / 8 (/ 10 for a box), top bit a flag)."""
    from .ybn import _box_tris

    t = rr.u8(p + 0x10)
    if t not in (4, 8):
        return np.zeros((0, 3, 3), np.float32)
    q = np.array(rr.vec3(p + 0x90), np.float64)
    c = np.array(rr.vec3(p + 0xA0), np.float64)
    nv, npoly = rr.unpack("<II", p + 0xD0)
    vp, pp = rr.u64(p + 0xB0), rr.u64(p + 0x88)
    if not vp or not pp or nv == 0 or npoly == 0 or nv > 200000 or npoly > 400000:
        return np.zeros((0, 3, 3), np.float32)
    v = rr.array(vp, "<i2", nv * 3).reshape(-1, 3).astype(np.float64) * q + c
    if xf is not None:
        v = v @ xf[:3, :3].T + xf[:3, 3]
    raw = rr.array(pp, "<u1", npoly * 16).reshape(npoly, 16)
    kind = raw[:, 0] & 7
    idx = raw.view(np.uint16).reshape(npoly, 8)
    out = []
    tri = kind == 0
    if tri.any():
        ti = idx[tri][:, 2:5] & 0x7FFF
        ok = (ti < nv).all(1)
        out.append(v[ti[ok]].astype(np.float32))
    for i in np.nonzero(kind == 3)[0]:
        bi = idx[i, 2:6] & 0x7FFF
        if (bi < nv).all():
            out.append(_box_tris(v[bi]))
    return np.concatenate(out) if out else np.zeros((0, 3, 3), np.float32)


def composite_children(rr: ResourceReader, p: int) -> list[tuple[int, int, np.ndarray]]:
    """A composite bound's children: (pointer, type, 4x4 matrix in the composite frame, GTA axes); a single bound
    is its own one child."""
    if rr.u8(p + 0x10) != 10:
        return [(p, rr.u8(p + 0x10), np.eye(4))]
    ch, mt = rr.u64(p + 0x70), rr.u64(p + 0x78)
    out = []
    for i in range(rr.u16(p + 0xA0)):
        c = rr.u64(ch + 8 * i) if ch else 0
        if not c:
            continue
        out.append((c, rr.u8(c + 0x10), _xf(rr.unpack("<16f", mt + 64 * i)) if mt else np.eye(4)))
    return out


def frag_bound(rr: ResourceReader) -> int:
    """The high physics LOD's archetype bound pointer (0: none)."""
    grp = rr.u64(ROOT + 0xF0)
    if not rr.valid(grp, 0x30):
        return 0
    lod = rr.u64(grp + 0x10)
    if not rr.valid(lod, 0x130):
        return 0
    a1 = rr.u64(lod + 0xD8)
    if not rr.valid(a1, 0x70):
        return 0
    b = rr.u64(a1 + 0x20)
    return b if rr.valid(b, 0x70) else 0


def read_frag_physics(rr: ResourceReader) -> FragPhysics | None:
    """The high physics LOD of a fragment (None when it has none: the peds' own yfts)."""
    grp = rr.u64(ROOT + 0xF0)
    if not rr.valid(grp, 0x30):
        return None
    lod = rr.u64(grp + 0x10)
    if not rr.valid(lod, 0x130):
        return None
    ng, nroot, nc = rr.u8(lod + 0x11A), rr.u8(lod + 0x11B), rr.u8(lod + 0x11D)
    a1 = rr.u64(lod + 0xD8)
    mass, inertia, shapes = 0.0, (0.0, 0.0, 0.0), []
    if rr.valid(a1, 0x70):
        mass = rr.f32(a1 + 0x40)
        inertia = rr.vec3(a1 + 0x60)
        b = rr.u64(a1 + 0x20)
        if rr.valid(b, 0x70):
            shapes = read_composite(rr, b)
    fp = FragPhysics(mass, tuple(inertia), tuple(rr.vec3(lod + 0x30)), tuple(rr.unpack("<3f", lod + 0x14)),
                     root_groups=nroot)
    gp = rr.u64(lod + 0xC8)
    for i in range(ng if gp else 0):
        g = rr.u64(gp + 8 * i)
        f = rr.unpack("<18f", g)
        b = rr.unpack("<8B", g + 0x4C)
        md, dh = rr.unpack("<2f", g + 0x54)
        nm = rr.bytes_at(g + 0x80, 40).split(b"\0")[0].decode("latin-1")
        fp.groups.append(FragGroup(nm, f[4], f[5], f[6], f[17], b[1], b[2], b[3], b[0], b[4], md, dh,
                                   tuple(f[8:12]), b[6], b[7]))
    cp = rr.u64(lod + 0xD0)
    for i in range(nc if cp else 0):
        c = rr.u64(cp + 8 * i)
        m1, m2 = rr.unpack("<2f", c + 0x08)
        gi, tag = rr.unpack("<HH", c + 0x10)
        d1, d2 = rr.unpack("<QQ", c + 0xA0)
        fp.children.append(FragChildPhys(m1, m2, gi, tag, bool(d1), bool(d2), shapes[i] if i < len(shapes) else None))
    ab = rr.u64(lod + 0x20)
    if rr.valid(ab, 0xB0):
        jp = rr.u64(ab + 0x78)
        nj = rr.u8(ab + 0x89)
        for j in range(nj if jp else 0):
            q = rr.u64(jp + 8 * j)
            kind = rr.u8(q + 0x15)
            i1, i2 = rr.unpack("<BB", q + 0x16)
            lim = tuple(rr.unpack("<2f", q + 0xA0)) if kind == 0 else ()
            fp.joints.append(FragJoint(kind, i1, i2, lim))
    return fp


# ---------------------------------------------------------------------------
# NaturalMotion character files


@dataclass
class NmJoint:
    name: str
    number: int
    parent: int
    kind: str                  # "3dof" / "1dof"
    lean1: tuple = (0.0, 0.0)
    lean2: tuple = (0.0, 0.0)
    twist: tuple = (0.0, 0.0)
    angle: tuple = (0.0, 0.0)  # one dof
    stiffness: float = 0.5
    strength: float = 100.0
    damping: float = 20.0
    lean_cap: float = 300.0
    twist_cap: float = 300.0


def parse_nm_character(text: bytes | str) -> list[NmJoint]:
    root = ET.fromstring(text)

    def f(e: ET.Element, tag: str, d: float = 0.0) -> float:
        x = e.find(tag)
        try:
            return float(x.text) if x is not None and x.text else d
        except ValueError:
            return d

    out: list[NmJoint] = []
    for e in root:
        if e.tag not in ("threedof", "onedof"):
            continue
        j = NmJoint(e.get("name", ""), int(f(e, "jointNumber")), int(f(e, "parentIndex")),
                    "3dof" if e.tag == "threedof" else "1dof",
                    stiffness=f(e, "defaultmusclestiffness", 0.5), strength=f(e, "defaultmusclestrength", 100.0),
                    damping=f(e, "defaultmuscledamping", 20.0), lean_cap=f(e, "defaultleanforcecap", 300.0),
                    twist_cap=f(e, "defaulttwistforcecap", f(e, "defaultleanforcecap", 300.0)))
        if j.kind == "3dof":
            j.lean1 = (f(e, "minfirstleanangle"), f(e, "maxfirstleanangle"))
            j.lean2 = (f(e, "minsecondleanangle"), f(e, "maxsecondleanangle"))
            j.twist = (f(e, "mintwistangle"), f(e, "maxtwistangle"))
        else:
            j.angle = (f(e, "minangle"), f(e, "maxangle"))
        out.append(j)
    out.sort(key=lambda j: j.number)
    return out


# ---------------------------------------------------------------------------
# documents for the runtime (Godot axes)


def to_godot_xf(m: np.ndarray) -> np.ndarray:
    out = np.eye(4)
    out[:3, :3] = C @ m[:3, :3] @ C.T
    out[:3, 3] = C @ m[:3, 3]
    return out


def _xf12(m: np.ndarray) -> list[float]:
    """Basis columns x, y, z then the origin (Godot's Transform3D(Vector3 x, y, z, origin) order)."""
    return [round(float(v), 6) for v in np.concatenate([m[:3, 0], m[:3, 1], m[:3, 2], m[:3, 3]])]


def shape_doc(s: Shape, frame: np.ndarray) -> dict:
    """A shape in `frame` (4x4, GTA axes, the frame the doc's transforms are relative to) for Godot."""
    rel = np.linalg.inv(frame) @ s.xf
    ctr = np.eye(4)
    ctr[:3, 3] = s.centre
    g = to_godot_xf(rel @ ctr)
    d: dict = {"kind": s.kind, "xf": _xf12(g), "material": s.material}
    if s.kind in ("capsule", "cylinder"):
        # GTA's axis is the shape's local Y; Godot's capsule / cylinder axis is its local Y too, and the
        # conversion maps GTA Y -> Godot -Z: the doc's basis is turned so its Y is the GTA Y again
        gy = to_godot_xf(rel)
        axis = gy[:3, :3] @ (C @ np.array([0.0, 1.0, 0.0]))
        d["axis"] = [round(float(v), 6) for v in axis / max(np.linalg.norm(axis), 1e-9)]
        d["radius"] = round(float(s.radius), 5)
        d["half"] = round(float(s.half), 5)
    elif s.kind == "sphere":
        d["radius"] = round(float(s.radius), 5)
    elif s.kind == "box":
        d["size"] = [round(float(v), 5) for v in (s.size[0], s.size[2], s.size[1])]
    elif s.kind == "hull":
        d["size"] = [round(float(v), 5) for v in (s.size[0], s.size[2], s.size[1])]
        if s.points is not None:
            p = (np.linalg.inv(frame) @ s.xf @ np.c_[s.points, np.ones(len(s.points))].T).T[:, :3]
            d["points"] = [round(float(v), 4) for v in (p @ C.T).reshape(-1)]
            d["xf"] = _xf12(np.eye(4))
    return d


## the body nearest the root carries the skeleton's root (SKEL_ROOT): the ped skeleton's pelvis and spine root
## are siblings under it, and a physical bone's joint links to the nearest ancestor bone with a body
ROOT_BONE = "SKEL_ROOT"


def ragdoll_doc(fp: FragPhysics, skeleton, bone_names: list[str], nm: list[NmJoint], source: str) -> dict:
    """The ragdoll of a ped fragment (z_z_fred / z_z_wilma): per body its bone, mass and shape in the bone's
    frame; per joint the two bones, its kind and the NaturalMotion limits and muscle defaults."""
    A = skeleton.absolute()
    tag2i = {b.tag: i for i, b in enumerate(skeleton.bones)}
    bodies = []
    for k, ch in enumerate(fp.children):
        bi = tag2i.get(ch.bone_tag, -1)
        if bi < 0 or ch.shape is None:
            continue
        name = bone_names[bi]
        frame = A[bi]
        sd = shape_doc(ch.shape, frame)
        g = fp.groups[ch.group] if ch.group < len(fp.groups) else None
        bodies.append({"index": k, "bone": name, "mass": round(float(ch.mass), 4),
                       "group": g.name if g else "", "shape": sd,
                       "bone_xf": _xf12(to_godot_xf(frame))})
    by_index = {b["index"]: b for b in bodies}
    joints = []
    for j, fj in enumerate(fp.joints):
        if fj.parent not in by_index or fj.child not in by_index:
            continue
        n = nm[j] if j < len(nm) else None
        d = {"parent": by_index[fj.parent]["bone"], "child": by_index[fj.child]["bone"],
             "kind": "1dof" if fj.kind == 0 else "3dof", "name": n.name if n else ""}
        if fj.kind == 0 and fj.limits:
            d["rage_limits"] = [round(float(v), 5) for v in fj.limits]
        if n is not None:
            if n.kind == "3dof":
                d.update(lean1=list(n.lean1), lean2=list(n.lean2), twist=list(n.twist))
            else:
                d["angle"] = list(n.angle)
            d["muscle"] = {"stiffness": n.stiffness, "strength": n.strength, "damping": n.damping,
                           "lean_cap": n.lean_cap, "twist_cap": n.twist_cap}
        joints.append(d)
    return {"mass": round(float(fp.mass), 3), "bodies": bodies, "joints": joints, "source": source}


def prop_doc(fp: FragPhysics, name: str, flags: int, lod_dist: float) -> dict:
    """A breakable / movable fragment prop: its groups (strength, mass, the break tree) and children (mass,
    group, shape in the fragment frame) for the runtime's swap to a dynamic body."""
    groups = [{"name": g.name, "strength": round(float(g.strength), 3), "ft_up": round(float(g.ft_up), 4),
               "ft_down": round(float(g.ft_down), 4), "mass": round(float(g.mass), 4), "parent": g.parent,
               "first_child": g.first_child, "child_count": g.child_count, "min_damage": round(float(g.min_damage_force), 3),
               "damage_health": round(float(g.damage_health), 3), "glass": g.glass_index,
               "glass_flags": g.glass_flags} for g in fp.groups]
    children = []
    for ch in fp.children:
        c = {"mass": round(float(ch.mass), 4), "group": ch.group, "bone_tag": ch.bone_tag, "drawable": ch.has_drawable}
        if ch.shape is not None:
            c["shape"] = shape_doc(ch.shape, np.eye(4))
        children.append(c)
    return {"name": name, "mass": round(float(fp.mass), 4), "cg": [round(float(v), 5) for v in C @ np.array(fp.cg)],
            "flags": int(flags), "lod_dist": float(lod_dist), "root_strength": round(float(fp.lod_floats[2]), 3),
            "groups": groups, "children": children}


def pack_u32(*v: int) -> bytes:   # (tests' synthetic resources)
    return struct.pack("<%dI" % len(v), *v)


__all__ = ["FragPhysics", "FragGroup", "FragChildPhys", "FragJoint", "Shape", "NmJoint", "read_frag_physics",
           "read_composite", "read_shape", "parse_nm_character", "ragdoll_doc", "prop_doc", "shape_doc",
           "to_godot_xf", "ResourceError"]
