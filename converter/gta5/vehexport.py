"""Vehicle model export for Godot (roadmap step 4).

A vehicle YFT (``<model>.yft`` + the HD ``<model>_hi.yft``) is a fragment:

* the main drawable holds the whole body as **skinned** geometry on the
  vehicle skeleton (92 bones on tailgater: chassis, bodyshell, doors,
  bonnet, boot, windows, wheels, hubs, suspension, seats, lights, steering
  wheel, dials, extras ...). Doors, bonnet, boot, windows, the steering wheel
  and the brake discs (skinned to ``hub_*``) move by moving their bones;
* the physics LOD (fragType 0xF0 -> fragPhysicsLODGroup, +0x10 LOD 1) lists
  the fragment children (+0xD0 pointer array, +0x11D u8 count). A child is
  ``+0x08 f32 pristine mass, +0x0C damaged mass, +0x10 u16 group, +0x12 u16
  bone tag, +0xA0 undamaged drawable, +0xA8 damaged drawable``. Only the
  ``wheel_lf`` child carries a drawable: the wheel (tyre + rim) in the wheel's
  own frame (axle along X, centred at the origin); the game draws it at all
  four wheel bones (mirrored on the right, ``wheelScaleRear / wheelScale`` on
  the rear axle).

Output (``export_vehicle``): ``<model>.glb`` with the skeleton as a glTF skin,
one skinned mesh per LOD (``body_hd`` from ``_hi.yft``, ``body_med`` /
``body_low`` / ``body_vlow`` from ``<model>.yft``), unskinned wheel meshes
(``wheel_hd`` ...), materials named ``m<shader index>`` described in
``vehicle.json`` with the textures as PNG files, plus the vehicle's
vehicles.meta and handling records, default paint colours, bones, wheels,
seats and a collision hull.

Axes as everywhere (FORMATS.md, "Axes"): ``(x, y, z)_GTA -> (x, z, -y)``.
A GTA vehicle faces +Y, i.e. Godot -Z (Godot's forward).
"""

from __future__ import annotations

import io
import json
import re
import sys
from dataclasses import dataclass, field
from pathlib import Path

import numpy as np

from .charexport import mat_to_y_up, quat_to_y_up, to_y_up, unique_bone_names
from .drawable import Drawable, Fragment, parse_yft, read_drawable_base
from .export import geometry_arrays, normal_map_rgba
from .gltf import ELEMENT_ARRAY_BUFFER, GltfBuilder
from .hashes import joaat
from .peds import dlc_rank
from .rsc7 import ROOT, ResourceReader
from .vehmeta import VehicleDatabase
from .ytd import Texture, TextureDictionary, parse_ytd

LOD_ORDER = ("hd", "med", "low", "vlow")
# plate style names whose joaat matches carcols' plate table and the
# carvariations plateProbabilities (the others are exported by hash)
PLATE_SET_NAMES = {joaat(n): n for n in ("Standard White", "Yellow Plate", "Blue Plate", "White Plate 2", "Yankton Plate")}
WHEEL_BONES = ("wheel_lf", "wheel_rf", "wheel_lr", "wheel_rr", "wheel_lm1", "wheel_rm1", "wheel_lm2", "wheel_rm2",
               "wheel_lm3", "wheel_rm3")
SEAT_BONES = ("seat_dside_f", "seat_pside_f", "seat_dside_r", "seat_pside_r")
DOOR_BONES = ("door_dside_f", "door_pside_f", "door_dside_r", "door_pside_r", "bonnet", "boot")
# carvariations colour list order (primary, secondary, pearl, wheel, interior, dashboard);
# matDiffuseColor.y of a paint shader is a 1-based index into it (FORMATS.md)
PAINT_SLOTS = ("primary", "secondary", "pearl", "wheel", "interior", "dashboard")


# ---------------------------------------------------------------------------
# fragment children


@dataclass
class FragChild:
    index: int
    group: int
    bone_tag: int
    mass: float
    damaged_mass: float
    drawable: Drawable | None
    damaged: Drawable | None


def _combo_palette(db, model: str) -> dict:
    out = {}
    var = db.variations.get(model)
    for combo in (var.colours if var else []):
        for ci in combo:
            ci = int(ci)
            if 0 <= ci < len(db.colours) and str(ci) not in out:
                c = db.colours[ci]
                out[str(ci)] = {"index": ci, "rgb": list(c.rgb), "name": c.name.strip(), "metallic": c.metallic}
    return out


def read_frag_children(res, frag: Fragment) -> list[FragChild]:
    rr = ResourceReader.of(res)
    (grp,) = rr.unpack("<Q", ROOT + 0xF0)
    if not grp:
        return []
    (lod,) = rr.unpack("<Q", grp + 0x10)
    if not lod:
        return []
    (chp,) = rr.unpack("<Q", lod + 0xD0)
    (n,) = rr.unpack("<B", lod + 0x11D)
    d = frag.drawable
    out = []
    for k in range(n if chp else 0):
        (c,) = rr.unpack("<Q", chp + 8 * k)
        m1, m2 = rr.unpack("<2f", c + 0x08)
        gi, tag = rr.unpack("<HH", c + 0x10)
        dp, dp2 = rr.unpack("<QQ", c + 0xA0)
        kw = dict(shared_shaders=d.shaders if d else None, shared_skeleton=d.skeleton if d else None)
        cd = read_drawable_base(rr, dp, **kw) if dp else None
        cd2 = read_drawable_base(rr, dp2, **kw) if dp2 else None
        out.append(FragChild(k, gi, tag, m1, m2, cd, cd2))
    return out


FRAG_GROUP_SIZE = 0xB0


def read_frag_groups(res) -> list[dict]:
    """The fragment's physics LOD groups (vehicles round 10-26: what breaks off): fragPhysicsLOD +0xC8 u64 pointer
    array, +0x11A u8 count; each group (0xB0 bytes) +0x10 f32 strength, +0x14 / +0x18 force transmission up / down,
    +0x44 f32 mass, +0x4C u8 child-groups pointer index, +0x4D u8 parent group (0xFF none), +0x4E u8 first child,
    +0x4F u8 child count, +0x54 f32 minDamageForce, +0x58 f32 damageHealth, +0x5C f32 weaponHealth, +0x80 char[32]
    name. Layout read from the data (the names land on the bones' names; the counts match the children's groups) on
    tailgater, mesa, sanchez, lazer and buzzard: every breakable group there has strength 100, minDamageForce 100,
    damageHealth 1000 (the game breaks vehicle parts in code)."""
    rr = ResourceReader.of(res)
    (grp,) = rr.unpack("<Q", ROOT + 0xF0)
    if not grp:
        return []
    (lod,) = rr.unpack("<Q", grp + 0x10)
    if not lod:
        return []
    (arr,) = rr.unpack("<Q", lod + 0xC8)
    (n,) = rr.unpack("<B", lod + 0x11A)
    out = []
    for k in range(n if arr else 0):
        (p,) = rr.unpack("<Q", arr + 8 * k)
        if not p:
            continue
        strength, ft_up, ft_down = rr.unpack("<3f", p + 0x10)
        (mass,) = rr.unpack("<f", p + 0x44)
        _cgi, parent, child0, nchild = rr.unpack("<4B", p + 0x4C)
        min_force, health, weapon_health = rr.unpack("<3f", p + 0x54)
        name = bytes(rr.unpack("<32B", p + 0x80)).split(b"\0")[0].decode("ascii", "replace")
        out.append({"name": name, "strength": round(strength, 3), "force_up": round(ft_up, 3), "force_down": round(ft_down, 3),
                    "mass": round(mass, 3), "parent": -1 if parent == 0xFF else parent, "child": child0, "children": nchild,
                    "min_damage_force": round(min_force, 3), "damage_health": round(health, 3),
                    "weapon_health": round(weapon_health, 3)})
    return out


def read_frag_cg(res) -> tuple[float, float, float] | None:
    """The fragment's centre of gravity (GTA axes, vehicle frame): fragPhysicsLOD
    +0x30 vec3 (repeated at +0x40), equal to the composite bound's +0x50 vec3 (the
    bound's box centre is +0x40). infernus (0, -0.019, 0.093), tailgater (-0.002,
    -0.055, 0.101): 3-4 cm below the bound box centre. Field read from the data
    (both copies agree); name from its value matching the bound's CG slot."""
    rr = ResourceReader.of(res)
    (grp,) = rr.unpack("<Q", ROOT + 0xF0)
    if not grp:
        return None
    (lod,) = rr.unpack("<Q", grp + 0x10)
    if not lod:
        return None
    v = rr.unpack("<3f", lod + 0x30)
    if not all(np.isfinite(v)) or max(abs(x) for x in v) > 10.0:
        return None
    return v


def read_joint_limits(res, frag: Fragment) -> dict[int, tuple[tuple, tuple]]:
    """Rotation limits of the drawable's joints (doors, bonnet, boot):
    rmcDrawableBase 0x90 -> joints: +0x10 u64 rotation limits, +0x30 u16
    count; each limit 0xC0 bytes: +0x08 u16 bone tag, +0x5C vec3 min, +0x68
    vec3 max (radians, about the bone's local GTA axes). Checked on the five
    exported vehicles: driver doors min z -1.257, passenger doors max z
    +1.257, boots min x -1.257, bonnets max x +1.257, bodhi2's tailgate max x
    +1.571 (drops open)."""
    rr = ResourceReader.of(res)
    (dp,) = rr.unpack("<Q", ROOT + 0x30)
    if not dp:
        return {}
    (jp,) = rr.unpack("<Q", dp + 0x90)
    if not jp:
        return {}
    (rp,) = rr.unpack("<Q", jp + 0x10)
    (rc,) = rr.unpack("<H", jp + 0x30)
    out = {}
    for i in range(rc if rp else 0):
        q = rp + i * 0xC0
        (tag,) = rr.unpack("<H", q + 0x08)
        mn = rr.unpack("<3f", q + 0x5C)
        mx = rr.unpack("<3f", q + 0x68)
        out[tag] = (mn, mx)
    return out


# ---------------------------------------------------------------------------
# finding files (patch packs override the base game in dlclist order)


class VehicleFiles:
    def __init__(self, ac, listing: dict, dlclist: list[str]) -> None:
        self.ac = ac
        self.dl = dlclist
        self.best: dict[str, tuple[int, tuple[str, str]]] = {}
        for a, e, _v, _s in listing["models"]:
            n = e.lower().rsplit("/", 1)[-1]
            r = dlc_rank(a, dlclist)
            if n not in self.best or r > self.best[n][0]:
                self.best[n] = (r, (a, e))
        self._ytd: dict[str, TextureDictionary | None] = {}

    def locate(self, filename: str) -> tuple[str, str] | None:
        b = self.best.get(filename.lower())
        return b[1] if b else None

    def ytd(self, name: str) -> TextureDictionary | None:
        if name not in self._ytd:
            loc = self.locate(name + ".ytd")
            self._ytd[name] = parse_ytd(self.ac.read(loc)) if loc else None
        return self._ytd[name]


def texture_chain(db: VehicleDatabase, txd: str) -> list[str]:
    out = [txd]
    while out[-1] in db.txd_parents and db.txd_parents[out[-1]] not in out:
        out.append(db.txd_parents[out[-1]])
    return out


# ---------------------------------------------------------------------------
# materials


def _pv(sh, name: str) -> list[float] | None:
    p = sh.param(name)
    return None if p is None or p.values is None else [float(x) for x in p.values[0]]


def material_desc(sh) -> dict:
    n = sh.name
    texs = sh.textures()
    d: dict = {"shader": n, "bucket": sh.render_bucket}
    for slot, param in (("diffuse", "DiffuseSampler"), ("diffuse2", "DiffuseSampler2"), ("normal", "BumpSampler"),
                        ("spec", "SpecSampler"), ("dirt", "DirtSampler"), ("plate_bg", "PlateBgSampler"),
                        ("plate_bg_normal", "PlateBgBumpSampler"), ("plate_font", "0x7A141F5C"),
                        ("plate_font_normal", "0xBB302C18")):
        if texs.get(param):
            d.setdefault("tex_names", {})[slot] = texs[param]
    for key, param in (("spec_intensity", "specularIntensityMult"), ("spec_falloff", "specularFalloffMult"),
                       ("spec_fresnel", "specularFresnel"), ("bumpiness", "bumpiness"),
                       ("emissive", "emissiveMultiplier"), ("reflective", "reflectivePower")):
        v = _pv(sh, param)
        if v is not None:
            d[key] = v[0]
    for key, param in (("dirt_color", "DirtColor"), ("spec_mask", "specMapIntMask"),
                       ("mat_diffuse_color", "matDiffuseColor")):
        v = _pv(sh, param)
        if v is not None:
            d[key] = v[:4]
    # every vector parameter as read (names where known, else the hash), e.g. the
    # licence plate's font grid 0x4DADDE1A (16, 4), glyph size 0x59495F93
    # (1/16, 1/4) and text box 0xB3C19D6B
    d["params"] = {q.name: [round(float(x), 5) for x in q.values[0]] for q in sh.params
                   if q.type and q.values is not None}
    mdc = d.get("mat_diffuse_color")
    if n.startswith("vehicle_paint") and mdc and int(round(mdc[0])) == 2 and 1 <= int(round(mdc[1])) <= 6:
        d["paint"] = PAINT_SLOTS[int(round(mdc[1])) - 1]
    if sh.render_bucket == 1 or "glass" in n or n.startswith("vehicle_decal") or n == "vehicle_badges":
        d["mode"] = "blend"
    elif "cutout" in n:
        d["mode"] = "cutout"
    else:
        d["mode"] = "opaque"
    d["emissive_kind"] = ("lights" if "lightsemissive" in n else "dash" if "dash_emissive" in n
                          else "emissive" if "emissive" in n else "")
    return d


# ---------------------------------------------------------------------------
# glTF


def _skin_arrays(g, m, sk_n: int) -> tuple[np.ndarray, np.ndarray]:
    """(joints, weights) for one geometry: skinned geometry through its bone-id
    table, unskinned models rigidly on their bone."""
    n = g.vertex_count
    if m.has_skin:
        w = g.attribute("blendweights")
        bi = g.attribute("blendindices")
        if w is not None and bi is not None:
            ids = np.array(g.bone_ids if g.bone_ids else range(sk_n), dtype=np.int64)
            b = bi[:, :4].astype(np.int64)
            j = ids[np.minimum(b, len(ids) - 1)]
            ww = w[:, :4].astype(np.float64)
            j = np.where((j >= sk_n) | (j < 0), 0, j)
            s = ww.sum(1, keepdims=True)
            ww = np.where(s > 1e-6, ww / np.maximum(s, 1e-6), np.array([1.0, 0, 0, 0]))
            return j.astype(np.uint16), ww.astype(np.float32)
    j = np.zeros((n, 4), dtype=np.uint16)
    j[:, 0] = m.bone_index if 0 <= m.bone_index < sk_n else 0
    w = np.zeros((n, 4), dtype=np.float32)
    w[:, 0] = 1
    return j, w


@dataclass
class VehicleExport:
    glb: bytes
    manifest: dict
    textures: dict[str, np.ndarray] = field(default_factory=dict)


def _prim_attrs(g: GltfBuilder, arrs: dict) -> dict:
    attrs = {"POSITION": g.accessor(to_y_up(arrs["POSITION"]).astype(np.float32), minmax=True)}
    if "NORMAL" in arrs:
        attrs["NORMAL"] = g.accessor(to_y_up(arrs["NORMAL"]).astype(np.float32))
    if "TANGENT" in arrs:
        tv = arrs["TANGENT"].copy()
        tv[:, :3] = to_y_up(tv[:, :3])
        attrs["TANGENT"] = g.accessor(tv.astype(np.float32))
    for t in (0, 1):
        if f"TEXCOORD_{t}" in arrs:
            attrs[f"TEXCOORD_{t}"] = g.accessor(arrs[f"TEXCOORD_{t}"].astype(np.float32))
    if "_COLOR0" in arrs:
        c = np.clip(arrs["_COLOR0"] * 255 + 0.5, 0, 255).astype(np.uint8)
        attrs["COLOR_0"] = g.accessor(c, normalized=True)
    return attrs


def build_vehicle(model: str, db: VehicleDatabase, files: VehicleFiles) -> VehicleExport:
    vm = db.vehicles[model]
    loc = files.locate(model + ".yft")
    if loc is None:
        raise FileNotFoundError(model + ".yft")
    res = files.ac.read(loc)
    frag = parse_yft(res)
    d = frag.drawable
    sk = d.skeleton
    children = read_frag_children(res, frag)
    limits = read_joint_limits(res, frag)
    hi_loc = files.locate(model + "_hi.yft")
    hi_frag = hi_children = None
    if hi_loc:
        hres = files.ac.read(hi_loc)
        hi_frag = parse_yft(hres)
        hi_children = read_frag_children(hres, hi_frag)
    names = unique_bone_names(sk)
    nb = len(sk.bones)

    g = GltfBuilder()
    g.doc["skins"] = []
    base = len(g.doc["nodes"])
    for i, b in enumerate(sk.bones):
        node: dict = {"name": names[i]}
        t = to_y_up(np.array(b.translation))
        q = quat_to_y_up(np.array(b.rotation))
        q = q / max(np.linalg.norm(q), 1e-12)
        if np.any(np.abs(t) > 0):
            node["translation"] = [float(x) for x in t]
        if abs(q[3] - 1) > 1e-9:
            node["rotation"] = [float(x) for x in q]
        g.node(node, root=False)
    roots = []
    for i, b in enumerate(sk.bones):
        if 0 <= b.parent < nb and b.parent != i:
            g.doc["nodes"][base + b.parent].setdefault("children", []).append(base + i)
        else:
            roots.append(base + i)
    absm = [mat_to_y_up(a) for a in sk.absolute()]
    ibm = np.array([np.linalg.inv(a).T.reshape(-1) for a in absm], dtype=np.float32)
    bv = g.buffer_view(ibm.tobytes())
    g.doc["accessors"].append({"bufferView": bv, "componentType": 5126, "count": nb, "type": "MAT4"})
    g.doc["skins"].append({"name": model, "joints": list(range(base, base + nb)),
                           "inverseBindMatrices": len(g.doc["accessors"]) - 1, "skeleton": roots[0]})
    root = g.node({"name": model, "children": list(roots)})

    # textures: the model's dictionaries (HD first for the hd LOD), then the parent chain
    chain = texture_chain(db, vm.txd or model)
    hd_chain = [chain[0] + "+hi"] + chain

    def lookup(name: str, hd: bool, drawable: Drawable) -> Texture | None:
        if drawable.embedded_textures is not None:
            t = drawable.embedded_textures.get(name)
            if t is not None:
                return t
        for tn in (hd_chain if hd else chain):
            td = files.ytd(tn)
            if td is not None:
                t = td.get(name)
                if t is not None:
                    return t
        return None

    manifest: dict = {"model": model, "materials": {}, "lods": {}, "missing_textures": []}
    textures: dict[str, np.ndarray] = {}
    mat_index: dict[tuple[str, int], int] = {}

    def material(drawable: Drawable, si: int, hd: bool, tag: str) -> int:
        key = (tag, si)
        if key in mat_index:
            return mat_index[key]
        sh = drawable.shaders[si]
        desc = material_desc(sh)
        mname = f"{tag}{si}"
        for slot, tn in desc.pop("tex_names", {}).items():
            if tn.lower() in ("givemechecker", "nonexistingtexture"):
                continue
            t = lookup(tn, hd, drawable)
            if t is None:
                manifest["missing_textures"].append(tn)
                continue
            fn = f"{t.name.lower()}{'_n' if 'normal' in slot else ''}.png"
            if fn not in textures:
                textures[fn] = normal_map_rgba(t) if "normal" in slot else t.decode(0)
            desc[slot] = fn
        manifest["materials"][mname] = desc
        mi = g.material({"name": mname})
        mat_index[key] = mi
        return mi

    lod_sources: list[tuple[str, Drawable, str, bool]] = []
    if hi_frag is not None and hi_frag.drawable is not None and "high" in hi_frag.drawable.lods:
        lod_sources.append(("hd", hi_frag.drawable, "high", True))
    else:
        lod_sources.append(("hd", d, "high", False))
    for ln, src in (("med", "med"), ("low", "low"), ("vlow", "vlow")):
        if src in d.lods:
            lod_sources.append((ln, d, src, False))

    stats: dict = {}
    hull_pts = None
    for ln, drw, src, hd in lod_sources:
        tag = "h" if drw is not d else "m"
        prims = []
        v = t = 0
        for m in drw.lods[src]:
            if not m.is_visible:
                continue
            for geo in m.geometries:
                if geo.vertex_count == 0 or geo.index_count == 0:
                    continue
                xf = None if m.has_skin else drw.model_transform(m)
                arrs = geometry_arrays(drw, xf, geo)
                attrs = _prim_attrs(g, arrs)
                j, w = _skin_arrays(geo, m, nb)
                attrs["JOINTS_0"] = g.accessor(j)
                attrs["WEIGHTS_0"] = g.accessor(w)
                idx = geo.indices.astype(np.uint32 if geo.vertex_count > 65535 else np.uint16)
                prims.append({"attributes": attrs, "indices": g.accessor(idx, target=ELEMENT_ARRAY_BUFFER),
                              "material": material(drw, geo.shader_index, hd, tag), "mode": 4})
                v += geo.vertex_count
                t += geo.triangle_count
                if ln == "vlow" or (hull_pts is None and ln == "low"):
                    pass
        if not prims:
            continue
        mesh = g.mesh(f"body_{ln}", prims)
        mn = g.node({"name": f"body_{ln}", "mesh": mesh, "skin": 0}, root=False)
        g.doc["nodes"][root]["children"].append(mn)
        manifest["lods"][f"body_{ln}"] = {"vertices": v, "triangles": t}

    # wheel meshes: every wheel bone whose fragment child has geometry (cars: only
    # wheel_lf, drawn at all four wheels; bikes: wheel_lf and wheel_lr), per LOD
    wheel_info: dict[str, dict] = {}
    tag_name = {b.tag: names[i] for i, b in enumerate(sk.bones)}

    def wheel_children(chs) -> dict[str, FragChild]:
        out_ = {}
        for c in chs or []:
            bn = tag_name.get(c.bone_tag, "")
            if bn in WHEEL_BONES and c.drawable is not None and c.drawable.lods and bn not in out_:
                out_[bn] = c
        return out_

    w_hi = wheel_children(hi_children)
    w_lo = wheel_children(children)
    for bn in [b for b in WHEEL_BONES if b in w_lo or b in w_hi]:
        srcs = []
        if bn in w_hi and "high" in w_hi[bn].drawable.lods:
            srcs.append(("hd", w_hi[bn].drawable, "high", True, hi_frag.drawable))
        elif bn in w_lo and "high" in w_lo[bn].drawable.lods:
            srcs.append(("hd", w_lo[bn].drawable, "high", False, d))
        if bn in w_lo:
            for ln, src in (("med", "med"), ("low", "low"), ("vlow", "vlow")):
                if src in w_lo[bn].drawable.lods:
                    srcs.append((ln, w_lo[bn].drawable, src, False, d))
        for ln, wd, src, hd, owner in srcs:
            tag = "h" if owner is not d else "m"
            prims = []
            allp = []
            for m in wd.lods[src]:
                for geo in m.geometries:
                    if geo.vertex_count == 0 or geo.index_count == 0:
                        continue
                    arrs = geometry_arrays(wd, None, geo)
                    allp.append(arrs["POSITION"])
                    attrs = _prim_attrs(g, arrs)
                    idx = geo.indices.astype(np.uint32 if geo.vertex_count > 65535 else np.uint16)
                    prims.append({"attributes": attrs, "indices": g.accessor(idx, target=ELEMENT_ARRAY_BUFFER),
                                  "material": material(owner, geo.shader_index, hd, tag), "mode": 4})
            if not prims:
                continue
            mesh = g.mesh(f"wheel_{bn}_{ln}", prims)
            mn = g.node({"name": f"wheel_{bn}_{ln}", "mesh": mesh}, root=False)
            g.doc["nodes"][root]["children"].append(mn)
            if bn not in wheel_info:
                p = np.concatenate(allp)
                wheel_info[bn] = {"radius": float(np.sqrt(p[:, 1] ** 2 + p[:, 2] ** 2).max()),
                                  "width": float(p[:, 0].max() - p[:, 0].min()),
                                  "x_min": float(p[:, 0].min()), "x_max": float(p[:, 0].max())}
    # collision hull: the vlow body (or the lowest LOD there is), body parts only
    lowest = next((s for s in ("vlow", "low", "med", "high") if s in d.lods), None)
    if lowest:
        pts = []
        for m in d.lods[lowest]:
            for geo in m.geometries:
                xf = None if m.has_skin else d.model_transform(m)
                pts.append(geometry_arrays(d, xf, geo)["POSITION"])
        hp = np.concatenate(pts) if pts else np.zeros((0, 3))
        if len(hp):
            q = np.unique(np.round(hp, 2), axis=0)
            hull_pts = to_y_up(q)

    # bones, wheels, seats, doors
    A = sk.absolute()
    bones = []
    for i, b in enumerate(sk.bones):
        gm = mat_to_y_up(A[i])
        bones.append({"name": names[i], "tag": b.tag, "parent": b.parent,
                      "pos": [round(float(x), 5) for x in gm[:3, 3]]})
    by_name = {names[i]: i for i in range(nb)}
    wheels = []
    for wb in WHEEL_BONES:
        if wb in by_name:
            p = mat_to_y_up(A[by_name[wb]])[:3, 3]
            rear = wb[-1] == "r" and wb[-2] in "lr"
            own = wb in wheel_info
            mesh_bone = wb if own else ("wheel_lf" if "wheel_lf" in wheel_info else next(iter(wheel_info), ""))
            wheels.append({"bone": wb, "pos": [float(x) for x in p], "right": wb[6] == "r",
                           "rear": rear, "front": wb.endswith("f"), "mesh": mesh_bone,
                           # a right-side wheel drawn with the left wheel's mesh is turned
                           # 180 degrees about the vertical axis (outer face outwards)
                           "turn": (not own) and wb[6] == "r",
                           "radius": wheel_info.get(mesh_bone, {}).get("radius", 0.35)})
    vm_raw = {k: v for k, v in vm.raw.items() if not isinstance(v, (dict,)) or k in ("PovCameraOffset",)}
    h = db.handling.get(vm.handling_id)
    cols = db.default_colours(model) or [0, 0, 0, 0, 0, 0]
    colour_desc = {}
    for slot, ci in zip(PAINT_SLOTS, cols):
        c = db.colours[ci] if 0 <= ci < len(db.colours) else None
        colour_desc[slot] = {"index": ci, "rgb": list(c.rgb) if c else [128, 128, 128],
                             "name": c.name.strip() if c else "", "metallic": c.metallic if c else None}
    # licence plate styles the model spawns with (carvariations plateProbabilities
    # -> carcols plate table): background / normal textures from vehshare, text
    # box, font colour; GtaVehicleModel draws one by weight
    plates = []
    var = db.variations.get(model)
    by_hash = {p.name_hash: (i, p) for i, p in enumerate(db.plates)}
    share = files.ytd("vehshare")
    share_by_hash = {joaat(t.name): t for t in share.textures} if share is not None else {}
    for nh, w in (var.plate_weights() if var else []):
        if nh not in by_hash:
            continue
        pi, ps = by_hash[nh]
        ent = {"set": PLATE_SET_NAMES.get(nh, f"0x{nh:08X}"), "index": pi, "weight": w,
               "text_box": [round(x, 4) for x in ps.text_box],
               "font_rgb": [(ps.font_argb >> 16) & 255, (ps.font_argb >> 8) & 255, ps.font_argb & 255],
               "outline_rgb": [(ps.outline_argb >> 16) & 255, (ps.outline_argb >> 8) & 255, ps.outline_argb & 255],
               "outline": ps.outline}
        for slot, th in (("diffuse", ps.texture_hash), ("normal", ps.normal_hash)):
            t = share_by_hash.get(th)
            if t is None:
                manifest["missing_textures"].append(f"0x{th:08X}")
                continue
            fn = f"{t.name.lower()}{'_n' if slot == 'normal' else ''}.png"
            if fn not in textures:
                textures[fn] = normal_map_rgba(t) if slot == "normal" else t.decode(0)
            ent[slot] = fn
        plates.append(ent)
    manifest.update({
        "plates": plates, "plate_type": vm.plate_type,
        "game_name": vm.game_name, "make": vm.make, "type": vm.type, "class": vm.vehicle_class,
        "source": list(loc), "source_hi": list(hi_loc) if hi_loc else None,
        "lod_distances": vm.lod_distances, "wheel_scale": vm.wheel_scale, "wheel_scale_rear": vm.wheel_scale_rear,
        "steer_wheel_mult": vm.steer_wheel_mult, "max_steering_wheel_angle": vm.max_steering_wheel_angle,
        "pov_camera_offset": [float(x) for x in vm.pov_camera_offset],
        "vehicle": _jsonable(vm_raw),
        "handling": {"name": h.name, "values": _jsonable(h.values),
                     "sub": [{"type": tt, **_jsonable(dd)} for tt, dd in h.sub]} if h else None,
        "colours": colour_desc, "colour_combinations": db.variations[model].colours if model in db.variations else [],
        # carcols entries of every combination's colours (rgb, name: "Worn" / "Matte" select the matte paint)
        "palette": _combo_palette(db, model),
        "bones": bones, "wheels": wheels, "wheel_mesh": wheel_info,
        "seats": {s: bones[by_name[s]]["pos"] for s in SEAT_BONES if s in by_name},
        "doors": [s for s in DOOR_BONES if s in by_name],
        # rotation limits (GTA axes of the bone, radians) of the hinged parts
        "joint_limits": {tag_name[t]: {"min": [round(float(x), 4) for x in l[0]], "max": [round(float(x), 4) for x in l[1]]}
                         for t, l in limits.items() if t in tag_name},
        "frag_children": [{"bone": next((names[i] for i, b in enumerate(sk.bones) if b.tag == c.bone_tag), str(c.bone_tag)),
                           "mass": c.mass, "group": c.group,
                           "vertices": sum(g_.vertex_count for ms in (c.drawable.lods.values() if c.drawable else [])
                                           for m_ in ms for g_ in m_.geometries)} for c in children],
        "hull": [[round(float(x), 3) for x in p] for p in (hull_pts if hull_pts is not None else [])],
        "bbox": [list(to_y_up(np.array(d.bb_min))), list(to_y_up(np.array(d.bb_max)))],
        "extras": [n for n in names if re.fullmatch(r"extra_\d+", n)],
    })
    # the breakable groups (vehicles round 10-26; the runtime falls back to the measured uniform values without them)
    manifest["frag_groups"] = read_frag_groups(res)
    cg = read_frag_cg(res)
    if cg is not None:
        # the physics centre of gravity (Godot axes); vecCentreOfMassOffset is added to it
        manifest["cg"] = [round(float(x), 4) for x in to_y_up(np.array(cg))]
    manifest["missing_textures"] = sorted(set(manifest["missing_textures"]))
    manifest["texture_chain"] = chain
    return VehicleExport(g.to_glb(), manifest, textures)


def _jsonable(v):
    if isinstance(v, dict):
        return {k: _jsonable(x) for k, x in v.items() if not k.startswith("_rep_")}
    if isinstance(v, (list, tuple)):
        return [_jsonable(x) for x in v]
    if isinstance(v, (np.floating, np.integer)):
        return v.item()
    return v


def write_png(path: Path, rgba: np.ndarray, max_size: int = 0) -> None:
    from PIL import Image

    path.parent.mkdir(parents=True, exist_ok=True)
    im = Image.fromarray(rgba, "RGBA")
    if max_size and max(im.size) > max_size:
        s = max_size / max(im.size)
        im = im.resize((max(1, int(im.size[0] * s)), max(1, int(im.size[1] * s))), Image.LANCZOS)
    b = io.BytesIO()
    im.save(b, "PNG", compress_level=6)
    path.write_bytes(b.getvalue())
    # memory round 4 (11-01): VRAM compressed with mips, as the ped textures (left to Godot's defaults a vehicle
    # texture imported lossless without mips: RGBA8 on the headset, ~5x the memory; converter/fix_texture_imports.py)
    from .charexport import write_texture_import

    write_texture_import(path)


def export_models(models: list[str], out: str | None = None, skip_missing: bool = False) -> list[str]:
    """Exports the models to out (default gamedata/vehicles) and adds them to its index.json. skip_missing: a model
    that cannot be built (not in this install) is reported and skipped instead of stopping the export; returns the
    skipped names."""
    import sys
    import time

    from .assets import ArchiveCache
    from .paths import REPO_ROOT

    here = Path(__file__).resolve().parents[1]
    if str(here) not in sys.path:
        sys.path.insert(0, str(here))
    from vehicles import build_database, dlclist  # noqa: E402
    from vehicles_listing import load_listing  # noqa: E402

    t0 = time.time()
    ac = ArchiveCache()
    listing = load_listing()
    db, _ = build_database(ac, listing)
    files = VehicleFiles(ac, listing, dlclist(ac))
    root = Path(out) if out else REPO_ROOT / "gamedata" / "vehicles"
    # the index lists every exported model (an export of a few adds to it)
    index = json.loads((root / "index.json").read_text()) if (root / "index.json").exists() else {}
    skipped: list[str] = []
    for m in models:
        try:
            ex = build_vehicle(m, db, files)
        except Exception as e:  # noqa: BLE001 - only with skip_missing; re-raised otherwise
            if not skip_missing:
                raise
            print(f"{m}: skipped ({type(e).__name__}: {e})")
            skipped.append(m)
            continue
        dd = root / m
        dd.mkdir(parents=True, exist_ok=True)
        (dd / f"{m}.glb").write_bytes(ex.glb)
        for fn, img in ex.textures.items():
            write_png(dd / "tex" / fn, img)
        (dd / "vehicle.json").write_text(json.dumps(ex.manifest, indent=1))
        index[m] = {"game_name": ex.manifest["game_name"], "class": ex.manifest["class"], "type": ex.manifest["type"]}
        print(f"{m}: {ex.manifest['lods']}, {len(ex.textures)} textures, glb {len(ex.glb) / 1e6:.1f} MB, "
              f"wheel {ex.manifest['wheel_mesh']}, missing {ex.manifest['missing_textures']}")
    (root / "index.json").write_text(json.dumps(index, indent=1))
    export_shared(files, root)
    print(f"done in {time.time() - t0:.0f} s -> {root}")
    return skipped


# vehshare.ytd textures every vehicle's damage states use (not referenced by any model's shaders): the burnt-out
# wreck (VehicleDamage.explode -> the paint shader's burnt term): vehicle_generic_burnt_out (DXT1; red = the
# charred paint's crackle, green / blue flat) and vehicle_generic_burnt_int (the charred grey)
SHARED_TEXTURES = ["vehicle_generic_burnt_out", "vehicle_generic_burnt_int"]
SHARED_DIR = "_shared"


def export_shared(files: VehicleFiles, root: Path) -> list[str]:
    """Writes SHARED_TEXTURES from vehshare.ytd to <root>/_shared/<name>.png; returns the names written."""
    share = files.ytd("vehshare")
    out: list[str] = []
    if share is None:
        print("vehshare.ytd not found: no shared vehicle textures")
        return out
    for t in share.textures:
        if t.name.lower() in SHARED_TEXTURES:
            write_png(root / SHARED_DIR / f"{t.name.lower()}.png", t.decode(0), 512)
            out.append(t.name.lower())
    print(f"shared vehicle textures: {out} -> {root / SHARED_DIR}")
    return out


def export_shared_only(out: str | None = None) -> None:
    from .assets import ArchiveCache
    from .paths import REPO_ROOT

    here = Path(__file__).resolve().parents[1]
    if str(here) not in sys.path:
        sys.path.insert(0, str(here))
    from vehicles import dlclist  # noqa: E402
    from vehicles_listing import load_listing  # noqa: E402

    ac = ArchiveCache()
    export_shared(VehicleFiles(ac, load_listing(), dlclist(ac)), Path(out) if out else REPO_ROOT / "gamedata" / "vehicles")
