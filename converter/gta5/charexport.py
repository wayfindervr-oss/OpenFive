"""Ped and clip export for Godot (roadmap step 3).

* ``ped_to_gltf``: a dressed ``peds.Ped`` -> binary glTF with the ped
  skeleton as a glTF skin (every bone a joint node, local T/R/S from the
  YFT, inverse bind matrices from the bind pose), one mesh per component
  (one primitive per geometry: POSITION, NORMAL, TANGENT, TEXCOORD_0/1,
  JOINTS_0, WEIGHTS_0), materials named ``<component>:<shader index>`` and
  described in the manifest (textures are written as separate PNGs).
* ``clip_to_tres``: a clip -> Godot ``Animation`` text resource with one
  ``position_3d`` / ``rotation_3d`` track per animated bone
  (``Skeleton3D:<bone name>``), keys at the clip's frames between its start
  and end time, root motion (mover track 5) summarised as metadata.

Axes (FORMATS.md, "Axes"): ``(x, y, z)_GTA -> (x, z, -y)``; a local
rotation ``R`` becomes ``C R C^T`` (quaternion ``(x, z, -y, w)``), scale
``(sx, sz, sy)``, so the whole skeleton (bind pose and clip poses) and
the vertices go through the same proper rotation.
"""

from __future__ import annotations

import io
import json
from dataclasses import dataclass, field
from pathlib import Path

import numpy as np

from .drawable import Skeleton, quat_matrix
from .export import geometry_arrays, normal_map_rgba
from .gltf import ELEMENT_ARRAY_BUFFER, GltfBuilder
from .peds import COMPONENTS, Ped, SkinData, cloth_own_skin, component_bone_map, copy_nearest_skin, is_cloth_shader, skin_geometry
from .ycd import (FMT_QUAT, TRACK_BONE_ROTATION, TRACK_BONE_TRANSLATION, TRACK_MOVER_ROTATION,
                  TRACK_MOVER_TRANSLATION, Animation, Clip)

C = np.array([[1.0, 0, 0], [0, 0, 1.0], [0, -1.0, 0]])


def to_y_up(v: np.ndarray) -> np.ndarray:
    v = np.asarray(v, dtype=np.float64)
    return np.stack([v[..., 0], v[..., 2], -v[..., 1]], -1)


def quat_to_y_up(q: np.ndarray) -> np.ndarray:
    q = np.asarray(q, dtype=np.float64)
    return np.stack([q[..., 0], q[..., 2], -q[..., 1], q[..., 3]], -1)


def mat_to_y_up(m: np.ndarray) -> np.ndarray:
    out = np.eye(4)
    out[:3, :3] = C @ m[:3, :3] @ C.T
    out[:3, 3] = C @ m[:3, 3]
    return out


def unique_bone_names(sk: Skeleton) -> list[str]:
    seen: dict[str, int] = {}
    out = []
    for i, b in enumerate(sk.bones):
        n = b.name or f"bone_{b.tag}"
        if n in seen:
            n = f"{n}_{i}"
        seen[n] = i
        out.append(n)
    return out


# ---------------------------------------------------------------------------
# materials


# soft alpha over an opaque depth prepass: hair cards and eyelashes (the
# eyelashes, ped_hair_cutout_alpha in the teef component, were 2-3 px black
# rims around the eyes as a hard 0.33 cut-out)
ALPHA_HAIR = ("ped_hair_spiked", "ped_hair_cutout_alpha")
ALPHA_CUTOUT = ("ped_fur",)
# Hair layers with orderNumber 1 (ped_hair_spiked): an outer shell 1-2 cm off
# the scalp layer (Michael 1,068 vertices, Trevor 882). Not visible in the
# real game's close-ups (round 2 references): drawn, it is a puffed helmet with
# a skin-coloured gap at Michael's hairline; left out, head-shot SSIM rises
# (Michael 0.689 -> 0.698, Trevor 0.648 -> 0.652). How the game hides it
# (another pass, shadows only, an expression) is not known.
HIDDEN_HAIR_ORDERS = (1.0,)
ALPHA_BLEND = ("ped_alpha", "ped_decal", "ped_decal_decoration", "ped_decal_expensive", "ped_decal_nodiff")


def material_for(shader, comp_name: str) -> dict:
    """Material description for the Godot ped shader (scripts/chars)."""
    n = shader.name
    p = {q.name: (q.values[0].tolist() if q.values is not None else None) for q in shader.params if q.type}

    def f(name: str, default: float) -> float:
        v = p.get(name)
        return float(v[0]) if v else default

    mode = "opaque"
    if any(n.startswith(a) for a in ALPHA_HAIR):
        mode = "hair"
    elif any(n.startswith(a) for a in ALPHA_CUTOUT):
        mode = "cutout"
    elif any(n.startswith(a) for a in ALPHA_BLEND) or "alpha" in n:
        mode = "blend"
    falloff = f("specularFalloffMult", 50.0)
    mask = p.get("specMapIntMask") or [1.0, 0.0, 0.0, 0.0]
    return {
        "shader": n,
        "mode": mode,
        "double_sided": mode != "opaque" or "hair" in n,
        # skin: heads and bare hands/arms are lit with wrapped diffuse
        "skin": comp_name in ("head", "hand") or "wrinkle_cs" in n,
        "spec_intensity": f("specularIntensityMult", 0.1),
        "spec_falloff": falloff,
        # Blinn-Phong exponent -> GGX roughness (alpha = sqrt(2 / (n + 2)), roughness = sqrt(alpha))
        "roughness": float(np.sqrt(np.sqrt(2.0 / (falloff + 2.0)))),
        "fresnel": f("specularFresnel", 0.95),
        "bumpiness": f("bumpiness", 1.0),
        "spec_mask": [float(x) for x in mask[:3]],
        "order": f("orderNumber", 0.0),  # hair layer order (ped_hair_* shaders)
        "hidden": n.startswith("ped_hair") and f("orderNumber", 0.0) in HIDDEN_HAIR_ORDERS,
    }


# ---------------------------------------------------------------------------
# ped -> glTF


@dataclass
class PedExport:
    glb: bytes
    manifest: dict
    textures: dict[str, np.ndarray] = field(default_factory=dict)  # file name -> RGBA


def ped_to_gltf(ped: Ped, embedded_lookup=None, lod: str = "high", material_prefix: str | None = None) -> PedExport:
    """lod: the drawable LOD exported ("high"; ambient peds also "med" / "low").
    material_prefix: material keys are ``<prefix>:<shader>`` instead of
    ``<component slot>:<shader>`` (one file per drawable, gta5/pedexport.py)."""
    sk = ped.skeleton
    names = unique_bone_names(sk)
    g = GltfBuilder()
    g.doc["skins"] = []
    # bone nodes
    base = len(g.doc["nodes"])
    for i, b in enumerate(sk.bones):
        node = {"name": names[i]}
        t = to_y_up(np.array(b.translation))
        q = quat_to_y_up(np.array(b.rotation))
        q = q / max(np.linalg.norm(q), 1e-12)
        s = np.array(b.scale, dtype=np.float64)
        s = np.where(np.isfinite(s) & (s != 0), s, 1.0)
        if np.any(np.abs(t) > 0):
            node["translation"] = [float(x) for x in t]
        if abs(q[3] - 1) > 1e-9:
            node["rotation"] = [float(x) for x in q]
        if np.any(np.abs(s - 1) > 1e-6):
            node["scale"] = [float(s[0]), float(s[2]), float(s[1])]
        g.node(node, root=False)
    roots = []
    for i, b in enumerate(sk.bones):
        pi = b.parent
        if 0 <= pi < len(sk.bones) and pi != i:
            g.doc["nodes"][base + pi].setdefault("children", []).append(base + i)
        else:
            roots.append(base + i)
    absm = [mat_to_y_up(a) for a in sk.absolute()]
    ibm = np.array([np.linalg.inv(a).T.reshape(-1) for a in absm], dtype=np.float32)  # column-major
    bv = g.buffer_view(ibm.tobytes())
    g.doc["accessors"].append({"bufferView": bv, "componentType": 5126, "count": len(absm), "type": "MAT4"})
    ibm_acc = len(g.doc["accessors"]) - 1
    g.doc["skins"].append({"name": ped.name, "joints": list(range(base, base + len(sk.bones))),
                           "inverseBindMatrices": ibm_acc, "skeleton": roots[0]})
    root = g.node({"name": ped.name, "children": roots})

    manifest: dict = {"name": ped.name, "components": [], "materials": {}, "skipped": ped.skipped,
                      "bones": [{"name": names[i], "tag": b.tag, "parent": b.parent} for i, b in enumerate(sk.bones)]}
    textures: dict[str, np.ndarray] = {}
    min_z = np.inf
    stats = {"vertices": 0, "triangles": 0, "cloth_vertices": 0}
    for comp in ped.components:
        d = comp.drawable
        cname = COMPONENTS[comp.index]
        maps = component_bone_map(d, sk)
        prims = []
        # one LOD (high by default); maps follow component_bone_map's (lod, model, geometry) order
        k = 0
        geoms = []
        for dl, models in d.lods.items():
            for m in models:
                for geo in m.geometries:
                    if dl == lod and m.is_visible:
                        geoms.append((geo, maps[k]))
                    k += 1
        skins: list[SkinData | None] = []
        cloth_own: list[tuple[SkinData, np.ndarray] | None] = []
        for geo, mp in geoms:
            sh = d.shaders[geo.shader_index].name
            skins.append(None if is_cloth_shader(sh) else skin_geometry(d, geo, mp, sk))
            cloth_own.append(cloth_own_skin(geo, mp) if is_cloth_shader(sh) else None)
        # nearest-copy sources: the ordinary geometries and the cloth geometries' own skinned vertices
        body_pos = [geo.positions for (geo, _), s in zip(geoms, skins) if s is not None]
        body_skin = [s for s in skins if s is not None]
        for (geo, _), co in zip(geoms, cloth_own):
            if co is not None and co[1].any():
                body_pos.append(geo.positions[co[1]])
                body_skin.append(SkinData(co[0].joints[co[1]], co[0].weights[co[1]]))
        for gi, ((geo, mp), sd) in enumerate(zip(geoms, skins)):
            if geo.vertex_count == 0:
                continue
            sh = d.shaders[geo.shader_index]
            if sd is None:
                if not body_pos:
                    continue
                src_pos = np.concatenate(body_pos)
                src = SkinData(np.concatenate([s.joints for s in body_skin]),
                               np.concatenate([s.weights for s in body_skin]))
                sd = copy_nearest_skin(geo.positions, src_pos, src)
                co = cloth_own[gi]
                if co is not None:
                    # round 7: the cloth geometry's own ordinary weights win (sleeves follow the arms); only
                    # the simulated panels take the nearest skinned vertex's
                    m = co[1]
                    sd = SkinData(np.where(m[:, None], co[0].joints, sd.joints), np.where(m[:, None], co[0].weights, sd.weights),
                                  copied=True)
                    stats["cloth_own_vertices"] = stats.get("cloth_own_vertices", 0) + int(m.sum())
                stats["cloth_vertices"] += geo.vertex_count
            arrs = geometry_arrays(d, None, geo)
            min_z = min(min_z, float(arrs["POSITION"][:, 2].min()))
            attrs = {
                "POSITION": g.accessor(to_y_up(arrs["POSITION"]).astype(np.float32), minmax=True),
                "JOINTS_0": g.accessor(sd.joints.astype(np.uint16)),
                "WEIGHTS_0": g.accessor(sd.weights.astype(np.float32)),
            }
            if "NORMAL" in arrs:
                attrs["NORMAL"] = g.accessor(to_y_up(arrs["NORMAL"]).astype(np.float32))
            if "TANGENT" in arrs:
                tv = arrs["TANGENT"].copy()
                tv[:, :3] = to_y_up(tv[:, :3])
                attrs["TANGENT"] = g.accessor(tv.astype(np.float32))
            if "_COLOR0" in arrs:
                # vertex colour 0: r = natural ambient occlusion (as on the map), used by the ped shader
                c = arrs["_COLOR0"]
                c = np.clip(c * 255 + 0.5, 0, 255).astype(np.uint8) if c.dtype != np.uint8 else c
                co = cloth_own[gi]
                if co is not None and (~co[1]).any() and c.shape[1] >= 4:
                    # round 11: the simulated panels' swing weight in alpha (255 elsewhere: every ped vertex
                    # colour has alpha 1): 0 at the panels' top (pinned at the waist) .. 1 at their hem;
                    # 254 - 254 x weight, so a free vertex is < 255 (PedMaterials' cloth swing reads 1 - a)
                    z = arrs["POSITION"][:, 2]
                    free = ~co[1]
                    zt, zb = float(z[free].max()), float(z[free].min())
                    wgt = np.clip((zt - z) / max(zt - zb, 1e-3), 0.0, 1.0)
                    c = c.copy()
                    c[free, 3] = np.round(254 - 254 * wgt[free]).astype(np.uint8)
                attrs["COLOR_0"] = g.accessor(c, normalized=True)
            for t in (0, 1):
                if f"TEXCOORD_{t}" in arrs:
                    attrs[f"TEXCOORD_{t}"] = g.accessor(arrs[f"TEXCOORD_{t}"].astype(np.float32))
            mkey = f"{material_prefix or cname}:{geo.shader_index}"
            if mkey not in manifest["materials"]:
                mat = material_for(sh, cname)
                texs = sh.textures()
                for slot, param in (("diffuse", "DiffuseSampler"), ("normal", "BumpSampler"), ("spec", "SpecSampler")):
                    tn = texs.get(param)
                    if not tn or tn.lower() == "givemechecker":
                        continue
                    tex = None
                    if slot == "diffuse" and comp.diffuse is not None:
                        tex = comp.diffuse  # the variation's texture (ped folder YTD)
                    elif d.embedded_textures is not None:
                        tex = d.embedded_textures.get(tn)
                    if tex is None and embedded_lookup is not None:
                        tex = embedded_lookup(tn)
                    if tex is None:
                        mat.setdefault("missing", []).append(tn)
                        continue
                    fn = f"{tex.name.lower()}.png" if slot != "normal" else f"{tex.name.lower()}_n.png"
                    if fn not in textures:
                        textures[fn] = normal_map_rgba(tex) if slot == "normal" else tex.decode(0)
                    mat[slot] = fn
                manifest["materials"][mkey] = mat
            mi = g.material({"name": mkey})
            idx = geo.indices.astype(np.uint32 if geo.vertex_count > 65535 else np.uint16)
            prims.append({"attributes": attrs, "indices": g.accessor(idx, target=ELEMENT_ARRAY_BUFFER),
                          "material": mi, "mode": 4})
            stats["vertices"] += geo.vertex_count
            stats["triangles"] += geo.triangle_count
        if not prims:
            continue
        mesh = g.mesh(comp.name, prims)
        mnode = g.node({"name": comp.name, "mesh": mesh, "skin": 0}, root=False)
        g.doc["nodes"][root].setdefault("children", []).append(mnode)
        manifest["components"].append({"slot": cname, "drawable": comp.name, "texture": comp.diffuse_name,
                                       "source": list(comp.source), "primitives": len(prims)})
    manifest["root_height"] = -min_z if np.isfinite(min_z) else 1.0
    manifest["stats"] = stats
    return PedExport(g.to_glb(), manifest, textures)


# ---------------------------------------------------------------------------
# clips -> Godot Animation (.tres)


def _fmt(v: float) -> str:
    s = f"{v:.6g}"
    return "0" if s in ("-0", "0") else s


@dataclass
class ClipExport:
    text: str
    length: float
    tracks: int
    mover_speed: float
    mover_distance: tuple[float, float, float]


def clip_frames(clip: Clip) -> tuple[Animation, np.ndarray, np.ndarray]:
    """(animation, frame indices, key times) of a single-animation clip
    between its start and end times."""
    ref = clip.anims[0]
    a = ref.animation
    if a is None:
        raise ValueError(f"clip {clip.short_name} has no animation")
    t = a.times()
    sel = np.flatnonzero((t >= ref.start - 1e-4) & (t <= ref.end + 1e-4))
    if len(sel) == 0:
        sel = np.arange(a.frames)
    times = (t[sel] - ref.start) / (ref.rate if ref.rate else 1.0)
    return a, sel, times


def clip_to_tres(clip: Clip, tag_to_name: dict[int, str], loop: bool = True,
                 bones_filter: set[str] | None = None) -> ClipExport:
    a, sel, times = clip_frames(clip)
    ref = clip.anims[0]
    length = float((ref.end - ref.start) / (ref.rate if ref.rate else 1.0))
    lines = []
    ti = 0
    mover = (0.0, 0.0, 0.0)
    mover_rot = np.array([0.0, 0.0, 0.0, 1.0])
    for i, b in enumerate(a.bone_ids):
        if b.track == TRACK_MOVER_ROTATION and b.format == FMT_QUAT:
            mover_rot = a.evaluate(i)[sel][0]
    # round 10: a clip list (type 2) plays several animations at once, each over its own window: the
    # protagonists' movement clips are a body animation plus a hands animation (the 15 finger bones,
    # 32 tracks); round 2-9 exported only the first (the fingers stayed at the skeleton's default)
    parts = [(a, sel, times, True)]
    for r in clip.anims[1:]:
        ra = r.animation
        if ra is None:
            continue
        rt = ra.times()
        rs = np.flatnonzero((rt >= r.start - 1e-4) & (rt <= r.end + 1e-4))
        if len(rs) == 0:
            rs = np.arange(ra.frames)
        parts.append((ra, rs, (rt[rs] - r.start) / (r.rate if r.rate else 1.0), False))
    done: set[tuple[int, int]] = set()
    for a, sel, times, first in parts:
      for i, b in enumerate(a.bone_ids):
        if b.track == TRACK_MOVER_TRANSLATION:
            if not first:
                continue
            # root motion over the clip, in the mover's own frame at the clip's
            # start (the mover may be turned, e.g. 180 deg in move_m@generic walk)
            v = a.evaluate(i)[sel]
            d = quat_matrix(mover_rot).T @ (v[-1, :3] - v[0, :3])
            mover = tuple(float(x) for x in d)
            continue
        if b.track not in (TRACK_BONE_TRANSLATION, TRACK_BONE_ROTATION):
            continue
        if (b.bone_id, b.track) in done:
            continue
        done.add((b.bone_id, b.track))
        name = tag_to_name.get(b.bone_id)
        if name is None or (bones_filter is not None and name not in bones_filter):
            continue
        v = a.evaluate(i)[sel]
        if b.track == TRACK_BONE_ROTATION and b.format == FMT_QUAT:
            v = quat_to_y_up(v)
            # one hemisphere along the track so linear blending takes the short way
            for k in range(1, len(v)):
                if np.dot(v[k], v[k - 1]) < 0:
                    v[k] = -v[k]
            kind = "rotation_3d"
        else:
            v = to_y_up(v[:, :3])
            kind = "position_3d"
        if np.allclose(v, v[0], atol=1e-6):
            keys_t, keys_v = times[:1], v[:1]
        else:
            keys_t, keys_v = times, v
        flat = []
        for tt, vv in zip(keys_t, keys_v):
            flat.append(_fmt(float(tt)))
            flat.append("1")
            flat.extend(_fmt(float(x)) for x in vv)
        lines.append(f'tracks/{ti}/type = "{kind}"')
        lines.append(f"tracks/{ti}/imported = false")
        lines.append(f"tracks/{ti}/enabled = true")
        lines.append(f'tracks/{ti}/path = NodePath("Skeleton3D:{name}")')
        lines.append(f"tracks/{ti}/interp = 1")
        lines.append(f"tracks/{ti}/loop_wrap = true")
        lines.append(f"tracks/{ti}/keys = PackedFloat32Array({', '.join(flat)})")
        ti += 1
    a = parts[0][0]
    dist = float(np.linalg.norm(mover[:2]))
    speed = dist / length if length > 0 else 0.0
    head = [
        '[gd_resource type="Animation" format=3]',
        "",
        "[resource]",
        f'resource_name = "{clip.short_name}"',
        f"length = {_fmt(length)}",
        f"loop_mode = {1 if loop else 0}",
        f"step = {_fmt(1.0 / a.fps)}",
    ]
    tail = [
        f"metadata/mover_speed = {_fmt(speed)}",
        f"metadata/mover_distance = Vector3({', '.join(_fmt(x) for x in to_y_up(np.array(mover)))})",
        f'metadata/source_clip = "{clip.name}"',
        f"metadata/fps = {_fmt(a.fps)}",
    ]
    return ClipExport("\n".join(head + lines + tail) + "\n", length, ti, speed, mover)


def facial_to_tres(bake, name: str, loop: bool = True) -> tuple[str, int]:
    """A FacialBake (gta5/facial.py) -> Godot Animation text: position_3d /
    rotation_3d / scale_3d tracks on the FACIAL_* bones (axis-converted like
    every clip); constant tracks keep one key."""
    times = bake.times
    lines, ti = [], 0
    for bone in sorted(bake.bones):
        for trk, kind in ((0, "position_3d"), (1, "rotation_3d"), (2, "scale_3d")):
            v = bake.bones[bone].get(trk)
            if v is None:
                continue
            if trk == 1:
                v = quat_to_y_up(v)
                for k in range(1, len(v)):
                    if np.dot(v[k], v[k - 1]) < 0:
                        v[k] = -v[k]
            elif trk == 0:
                v = to_y_up(v)
            else:
                v = np.stack([v[:, 0], v[:, 2], v[:, 1]], 1)
            if np.allclose(v, v[0], atol=1e-6):
                kt, kv = times[:1], v[:1]
            else:
                kt, kv = times, v
            flat = []
            for tt, vv in zip(kt, kv):
                flat += [_fmt(float(tt)), "1"] + [_fmt(float(x)) for x in vv]
            lines += [f'tracks/{ti}/type = "{kind}"', f"tracks/{ti}/imported = false", f"tracks/{ti}/enabled = true",
                      f'tracks/{ti}/path = NodePath("Skeleton3D:{bone}")', f"tracks/{ti}/interp = 1",
                      f"tracks/{ti}/loop_wrap = true", f"tracks/{ti}/keys = PackedFloat32Array({', '.join(flat)})"]
            ti += 1
    head = ['[gd_resource type="Animation" format=3]', "", "[resource]", f'resource_name = "{name}"',
            f"length = {_fmt(float(times[-1]))}", f"loop_mode = {1 if loop else 0}", f"step = {_fmt(1 / 30)}"]
    tail = [f"metadata/facial_inputs = {bake.inputs}"]
    return "\n".join(head + lines + tail) + "\n", ti


def gaze_rig_to_y_up(rig: dict) -> dict:
    """Bone deltas of gta5.facial.gaze_rig in Godot axes (local rotation
    deltas and translations go through the same proper rotation)."""
    out = dict(rig)
    out["bones"] = {}
    for bn, d in rig["bones"].items():
        o = {}
        for k, v in d.items():
            v = np.array(v)
            o[k] = [float(x) for x in (quat_to_y_up(v) if k.startswith("rot") else to_y_up(v))]
        out["bones"][bn] = o
    return out


def write_png(path: Path, rgba: np.ndarray) -> None:
    from PIL import Image

    path.parent.mkdir(parents=True, exist_ok=True)
    b = io.BytesIO()
    Image.fromarray(rgba, "RGBA").save(b, "PNG", compress_level=6)
    path.write_bytes(b.getvalue())


def write_texture_import(png: Path) -> None:
    """Godot import settings for a ped texture: VRAM compressed (S3TC / BPTC
    on the desktop, ETC2 / ASTC on the Quest), mipmaps, no 3D detection (the
    textures are bound at runtime, so the editor's detection never fires and
    left alone they import lossless without mipmaps). Normal maps keep their
    three channels (the ped shader reads .rgb), not Godot's RG normal-map
    compression."""
    want = (
        '[remap]\n\nimporter="texture"\ntype="CompressedTexture2D"\n\n[params]\n\n'
        "compress/mode=2\ncompress/high_quality=false\ncompress/lossy_quality=0.7\n"
        "compress/hdr_compression=1\ncompress/normal_map=2\ncompress/channel_pack=0\n"
        "mipmaps/generate=true\nmipmaps/limit=-1\nprocess/fix_alpha_border=true\n"
        "detect_3d/compress_to=0\n"
    )
    imp = png.with_name(png.name + ".import")
    if imp.is_file():
        old = imp.read_text()
        if all(k in old for k in ("compress/mode=2\n", "mipmaps/generate=true\n", "compress/normal_map=2\n")):
            return  # Godot keeps its own remap / deps sections; same parameters: leave it
    imp.write_text(want)


def write_json(path: Path, doc: dict) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(doc, indent=1))
