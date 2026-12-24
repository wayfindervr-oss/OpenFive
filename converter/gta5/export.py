"""Drawable -> binary glTF (.glb) conversion.

Coordinates: GTA V is right-handed, Z up (X east, Y north). glTF is
right-handed, Y up. ``(x, y, z) -> (x, z, -y)`` is a rotation (-90 deg about
X), so triangle winding is preserved. GTA V's front faces are
counter-clockwise for outward normals in our checks (``winding_agreement``),
the same as glTF, so indices are copied as they are; a mesh whose winding
disagrees with its own vertex normals is reported (and can be flipped).

UVs: both D3D and glTF put (0, 0) at the top-left of the image, so texture
coordinates are copied unchanged.

Materials (glTF has no GTA shaders; this is a preview/import mapping):
``DiffuseSampler`` (or terrain ``TextureSampler_layer0``) -> baseColor,
``BumpSampler`` -> normal map (Z rebuilt from X/Y). Cut-out style shaders
(cutout, trees, grass, decal, alpha) get alpha MASK/BLEND and double-siding.
Models not drawn in the main pass (shadow/reflection proxies, ``grmModel``
render mask bit 0 clear) are left out unless ``include_proxies``.
Vertex colour 0 is kept as the custom attribute ``_COLOR0`` (GTA uses it for
ambient occlusion and blend weights, not albedo), unless ``vertex_colors``
asks for ``COLOR_0``.
"""

from __future__ import annotations

import io
from dataclasses import dataclass, field
from typing import Callable

import numpy as np

from .drawable import LOD_NAMES, Drawable, Geometry, Shader
from .gltf import ELEMENT_ARRAY_BUFFER, GltfBuilder
from .ytd import Texture

TextureLookup = Callable[[str], "Texture | None"]

BASE_PARAMS = ("DiffuseSampler", "TextureSampler_layer0", "DiffuseTexSampler", "DiffuseSampler2",
               "DiffuseExtraSampler", "DiffuseHfSampler", "DiffuseNoBorderTexSampler")
NORMAL_PARAMS = ("BumpSampler", "BumpSampler_layer0", "NormalSampler")


def gta_to_gltf(v: np.ndarray) -> np.ndarray:
    """(x, y, z) Z-up -> (x, z, -y) Y-up."""
    out = np.empty_like(v)
    out[:, 0] = v[:, 0]
    out[:, 1] = v[:, 2]
    out[:, 2] = -v[:, 1]
    return out


@dataclass
class ExportReport:
    lod: str = ""
    primitives: int = 0
    vertices: int = 0
    triangles: int = 0
    textures_used: list[str] = field(default_factory=list)
    textures_missing: list[str] = field(default_factory=list)
    shaders: list[str] = field(default_factory=list)
    winding_agreement: float = 0.0  # fraction of triangles whose winding agrees with vertex normals
    flipped: bool = False
    proxy_models_skipped: int = 0  # shadow/reflection-only models (render mask bit 0 clear)


def pick_lod(d: Drawable, lod: str) -> str:
    if lod in d.lods:
        return lod
    for ln in LOD_NAMES:
        if ln in d.lods:
            return ln
    raise ValueError(f"drawable {d.name} has no geometry")


def winding_agreement(pos: np.ndarray, nrm: np.ndarray, idx: np.ndarray) -> tuple[int, int]:
    """(agreeing, total) triangles: CCW face normal . mean vertex normal > 0."""
    if len(idx) < 3 or nrm is None:
        return 0, 0
    t = idx.reshape(-1, 3).astype(np.int64)
    p0, p1, p2 = pos[t[:, 0]], pos[t[:, 1]], pos[t[:, 2]]
    fn = np.cross(p1 - p0, p2 - p0)
    vn = nrm[t[:, 0]] + nrm[t[:, 1]] + nrm[t[:, 2]]
    d = np.einsum("ij,ij->i", fn, vn)
    valid = np.abs(d) > 1e-12
    return int(np.sum(d[valid] > 0)), int(np.sum(valid))


def _png(rgba: np.ndarray) -> bytes:
    from PIL import Image

    b = io.BytesIO()
    Image.fromarray(rgba, "RGBA").save(b, "PNG", compress_level=1)
    return b.getvalue()


def normal_map_rgba(t: Texture) -> np.ndarray:
    """Tangent-space normal map in glTF form: RGB = XYZ * 0.5 + 0.5 with Z
    rebuilt from X/Y (GTA stores X/Y; BC5 has no Z at all)."""
    img = t.decode(0).astype(np.float32) / 255.0
    x = img[:, :, 0] * 2 - 1
    y = img[:, :, 1] * 2 - 1
    z = np.sqrt(np.clip(1 - x * x - y * y, 0, 1))
    out = np.empty(img.shape[:2] + (4,), dtype=np.uint8)
    out[:, :, 0] = img[:, :, 0] * 255 + 0.5
    out[:, :, 1] = img[:, :, 1] * 255 + 0.5
    out[:, :, 2] = (z * 0.5 + 0.5) * 255 + 0.5
    out[:, :, 3] = 255
    return out


def _alpha_mode(shader_name: str) -> tuple[str | None, bool]:
    n = shader_name.lower()
    if any(k in n for k in ("cutout", "trees", "grass", "_fence")):
        return "MASK", True
    if "decal" in n or "glass" in n or "alpha" in n:
        return "BLEND", "glass" not in n
    return None, False


def build_material(g: GltfBuilder, sh: Shader, lookup: TextureLookup, rep: ExportReport, cache: dict,
                   extras=None) -> int:
    """extras: optional (builder, shader, lookup) -> dict stored as the material's glTF "extras"."""
    key = id(sh)
    if key in cache:
        return cache[key]
    texs = sh.textures()
    m: dict = {"name": sh.name, "pbrMetallicRoughness": {"metallicFactor": 0.0, "roughnessFactor": 0.75}}
    base_name = next((texs[p] for p in BASE_PARAMS if p in texs), None)
    if base_name is None:
        cands = [v for k, v in texs.items() if "diffuse" in k.lower() or "texturesampler" in k.lower()]
        base_name = cands[0] if cands else None
    if base_name:
        t = lookup(base_name)
        if t is None:
            rep.textures_missing.append(base_name)
        else:
            ti = g.image_png(f"base:{t.name}", _png(t.decode(0)), t.name)
            m["pbrMetallicRoughness"]["baseColorTexture"] = {"index": ti}
            rep.textures_used.append(t.name)
    nrm_name = next((texs[p] for p in NORMAL_PARAMS if p in texs), None)
    if nrm_name:
        t = lookup(nrm_name)
        if t is None:
            rep.textures_missing.append(nrm_name)
        else:
            ti = g.image_png(f"nrm:{t.name}", _png(normal_map_rgba(t)), t.name)
            m["normalTexture"] = {"index": ti}
            rep.textures_used.append(t.name)
    mode, double = _alpha_mode(sh.name)
    if mode:
        m["alphaMode"] = mode
        if mode == "MASK":
            m["alphaCutoff"] = 0.5
    if double:
        m["doubleSided"] = True
    if "emissive" in sh.name.lower() and "night" not in sh.name.lower() and "baseColorTexture" in m["pbrMetallicRoughness"]:
        m["emissiveTexture"] = dict(m["pbrMetallicRoughness"]["baseColorTexture"])
        m["emissiveFactor"] = [1.0, 1.0, 1.0]
    if extras is not None:
        ex = extras(g, sh, lookup)
        if ex:
            m["extras"] = ex
    mi = g.material(m)
    cache[key] = mi
    return mi


def geometry_arrays(d: Drawable, model_xf, geom: Geometry) -> dict[str, np.ndarray]:
    pos = geom.positions.astype(np.float64)
    nrm = geom.attribute("normal")
    nrm = None if nrm is None else nrm[:, :3].astype(np.float64)
    tan = geom.attribute("tangent")
    if model_xf is not None:
        pos = pos @ model_xf[:3, :3].T + model_xf[:3, 3]
        if nrm is not None:
            nrm = nrm @ model_xf[:3, :3].T
        if tan is not None:
            tan = tan.copy()
            tan[:, :3] = tan[:, :3] @ model_xf[:3, :3].T
    out = {"POSITION": pos}
    if nrm is not None:
        ln = np.linalg.norm(nrm, axis=1, keepdims=True)
        ln[ln < 1e-8] = 1
        out["NORMAL"] = nrm / ln
    if tan is not None and tan.shape[1] >= 3 and nrm is not None:
        t3 = tan[:, :3].astype(np.float64)
        ln = np.linalg.norm(t3, axis=1, keepdims=True)
        ok = ln[:, 0] > 1e-8
        ln[~ok] = 1
        t3 = t3 / ln
        w = np.where(tan[:, 3] < 0, -1.0, 1.0) if tan.shape[1] >= 4 else np.ones(len(t3))
        if np.all(ok):
            out["TANGENT"] = np.concatenate([t3, w[:, None]], 1)
    for i in range(8):
        uv = geom.attribute(f"texcoord{i}")
        if uv is not None:
            out[f"TEXCOORD_{i}"] = uv[:, :2]
    c0 = geom.attribute("colour0")
    if c0 is not None:
        out["_COLOR0"] = c0
    return out


def _rigid_skin(d: Drawable, m, geom: Geometry) -> tuple[np.ndarray, np.ndarray] | None:
    """(joints (n, 4) skeleton bone indices, weights (n, 4)) of one geometry: a skinned model's blend indices through
    the geometry's bone-id table (an empty table: the indices are bone indices), a bone-bound model's vertices all on
    its bone. None for a model that is neither."""
    nb = len(d.skeleton.bones)
    n = geom.vertex_count
    if m.has_skin:
        w = geom.attribute("blendweights")
        bi = geom.attribute("blendindices")
        if w is None or bi is None:
            return None
        bi = bi[:, :4].astype(np.int64)
        ids = np.asarray(geom.bone_ids, np.int64) if geom.bone_ids else np.arange(nb, dtype=np.int64)
        j = np.where(bi < len(ids), ids[np.minimum(bi, len(ids) - 1)], 0)
        j = np.where((j >= 0) & (j < nb), j, 0)
        w = w[:, :4].astype(np.float64)
        s = w.sum(1, keepdims=True)
        w = np.where(s > 1e-6, w / np.maximum(s, 1e-6), np.array([1.0, 0, 0, 0]))
        return j.astype(np.uint16), w.astype(np.float32)
    if 0 <= m.bone_index < nb:
        j = np.zeros((n, 4), np.uint16)
        j[:, 0] = m.bone_index
        w = np.zeros((n, 4), np.float32)
        w[:, 0] = 1.0
        return j, w
    return None


def _skeleton_skin(g: GltfBuilder, sk, name: str) -> tuple[int, list[int]]:
    """The skeleton as joint nodes + a skin (as gta5/charexport.ped_to_gltf); returns (skin index, root nodes)."""
    from .charexport import mat_to_y_up, quat_to_y_up, to_y_up, unique_bone_names

    names = unique_bone_names(sk)
    g.doc.setdefault("skins", [])
    base = len(g.doc["nodes"])
    for i, b in enumerate(sk.bones):
        node = {"name": names[i]}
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
        pi = b.parent
        if 0 <= pi < len(sk.bones) and pi != i:
            g.doc["nodes"][base + pi].setdefault("children", []).append(base + i)
        else:
            roots.append(base + i)
    absm = [mat_to_y_up(a) for a in sk.absolute()]
    ibm = np.array([np.linalg.inv(a).T.reshape(-1) for a in absm], dtype=np.float32)  # column-major
    bv = g.buffer_view(ibm.tobytes())
    g.doc["accessors"].append({"bufferView": bv, "componentType": 5126, "count": len(absm), "type": "MAT4"})
    g.doc["skins"].append({"name": name, "joints": list(range(base, base + len(sk.bones))),
                           "inverseBindMatrices": len(g.doc["accessors"]) - 1, "skeleton": roots[0]})
    return len(g.doc["skins"]) - 1, roots


def drawable_to_gltf(d: Drawable, lookup: TextureLookup, lod: str = "high", name: str | None = None,
                     vertex_colors: bool = False, fix_winding: bool = True, include_proxies: bool = False,
                     builder: GltfBuilder | None = None, material_extras=None,
                     skin: bool = False) -> tuple[GltfBuilder, ExportReport]:
    """``skin``: keep the drawable's own skeleton as a glTF skin (every bone a joint node, local transforms and
    inverse binds converted as the peds' in gta5/charexport.py; skinned geometries' blend indices through their
    bone-id tables, a bone-bound model's vertices on its bone with weight 1). Combat round 6: the weapons' moving
    parts (slide, bolt, pump, hammer, trigger, magazine bone) are rigid skins on their skeletons."""
    rep = ExportReport()
    rep.lod = pick_lod(d, lod)
    g = builder or GltfBuilder()
    mats: dict = {}
    prims_data = []
    agree = total = 0
    for m in d.lods[rep.lod]:
        if not m.is_visible and not include_proxies:
            rep.proxy_models_skipped += 1
            continue
        xf = d.model_transform(m)
        for geom in m.geometries:
            if geom.vertex_count == 0 or geom.index_count == 0:
                continue
            arrs = geometry_arrays(d, xf, geom)
            if skin and d.skeleton is not None and d.skeleton.bones:
                sj = _rigid_skin(d, m, geom)
                if sj is not None:
                    arrs["JOINTS_0"], arrs["WEIGHTS_0"] = sj
            a, t = winding_agreement(arrs["POSITION"], arrs.get("NORMAL"), geom.indices)
            agree += a
            total += t
            prims_data.append((geom, arrs))
    rep.winding_agreement = agree / total if total else 1.0
    flip = fix_winding and total > 0 and rep.winding_agreement < 0.5
    rep.flipped = flip
    prims = []
    for geom, arrs in prims_data:
        sh = d.shaders[geom.shader_index] if geom.shader_index < len(d.shaders) else None
        attrs: dict = {}
        for key, arr in arrs.items():
            if key in ("POSITION", "NORMAL"):
                v = gta_to_gltf(arr).astype(np.float32)
                attrs[key] = g.accessor(v, minmax=(key == "POSITION"))
            elif key == "TANGENT":
                v = arr.astype(np.float32).copy()
                v[:, :3] = gta_to_gltf(arr[:, :3])
                attrs[key] = g.accessor(v)
            elif key.startswith("TEXCOORD"):
                attrs[key] = g.accessor(arr.astype(np.float32))
            elif key == "JOINTS_0":
                attrs[key] = g.accessor(arr.astype(np.uint16))
            elif key == "WEIGHTS_0":
                attrs[key] = g.accessor(arr.astype(np.float32))
            elif key == "_COLOR0":
                c = np.clip(arr * 255 + 0.5, 0, 255).astype(np.uint8) if arr.dtype != np.uint8 else arr
                if c.shape[1] == 3:
                    c = np.concatenate([c, np.full((len(c), 1), 255, np.uint8)], 1)
                attrs["COLOR_0" if vertex_colors else "_COLOR0"] = g.accessor(c, normalized=True)
        idx = geom.indices.astype(np.uint32 if geom.vertex_count > 65535 else np.uint16)
        if flip:
            idx = idx.reshape(-1, 3)[:, [0, 2, 1]].reshape(-1)
        prim: dict = {"attributes": attrs, "indices": g.accessor(idx, target=ELEMENT_ARRAY_BUFFER), "mode": 4}
        if sh is not None:
            prim["material"] = build_material(g, sh, lookup, rep, mats, material_extras)
            if sh.name not in rep.shaders:
                rep.shaders.append(sh.name)
        prims.append(prim)
        rep.primitives += 1
        rep.vertices += geom.vertex_count
        rep.triangles += geom.triangle_count
    mesh = g.mesh(name or d.name or "drawable", prims)
    if skin and any("JOINTS_0" in p["attributes"] for p in prims):
        # every primitive of a skinned mesh needs joints: unskinned ones go on the root bone
        for p, (geom, arrs) in zip(prims, prims_data):
            if "JOINTS_0" not in p["attributes"]:
                n = len(arrs["POSITION"])
                p["attributes"]["JOINTS_0"] = g.accessor(np.zeros((n, 4), np.uint16))
                p["attributes"]["WEIGHTS_0"] = g.accessor(np.tile(np.array([1, 0, 0, 0], np.float32), (n, 1)))
        si, roots = _skeleton_skin(g, d.skeleton, name or d.name or "drawable")
        mnode = g.node({"name": name or d.name or "drawable", "mesh": mesh, "skin": si}, root=False)
        g.node({"name": (name or d.name or "drawable") + "_root", "children": roots + [mnode]})
    else:
        g.node({"name": name or d.name or "drawable", "mesh": mesh})
    rep.textures_missing = sorted(set(rep.textures_missing))
    rep.textures_used = sorted(set(rep.textures_used))
    return g, rep
