"""Rigged props for cutscenes: a prop whose cutscene clips move its own bones (doors on their hinge,
sofa cushions, the hot-dog stand's parasol, beach towels) -> a glTF whose every skeleton bone is a node
``#<bone tag>`` (rest transform, parented like the skeleton) with the prop's geometry under the bone
that moves it. The cutscene runtime (scripts/cutscene/cutscene_bones.gd) sets those nodes from the
clip's bone tracks, which are local bone transforms in the same axes.

* unskinned models bound to a bone (``Model.bone_index``): their vertices are stored in that bone's
  frame, so the geometry goes under the bone's node unchanged;
* skinned models: each triangle follows the bone with the largest weight of its first vertex
  (rigid split; cutscene props' skinned parts are near-rigid: hinged panels, cushions), its vertices
  brought into that bone's frame through the inverse bind (absolute) transform.

Axes as every export: GTA (x, y, z) -> glTF (x, z, -y) (export.gta_to_gltf); quaternions likewise.
Output (gitignored): ``gamedata/cutscenes/_props/<model>.glb`` + ``index.json`` (bones, models,
triangles). Props without a skeleton (or a one-bone skeleton) are not exported here: the plain
gamedata/props export serves them.
"""

from __future__ import annotations

import json
import sys
from pathlib import Path

import numpy as np

from .export import ELEMENT_ARRAY_BUFFER, ExportReport, build_material, geometry_arrays, gta_to_gltf, pick_lod
from .gltf import GltfBuilder
from .paths import REPO_ROOT

OUT = REPO_ROOT / "gamedata" / "cutscenes" / "_props"


def _q_y_up(q) -> list[float]:
    x, y, z, w = (float(v) for v in q)
    return [x, z, -y, w]


def rigged_gltf(d, lookup, name: str, by_name: bool = False) -> tuple[GltfBuilder, dict]:
    """``by_name``: bone nodes named by the bone's name (the clip .tres tracks' "Skeleton3D:<name>", the story layers'
    rayfire composites) instead of ``#<tag>`` (the cutscene runtime's)."""
    sk = d.skeleton
    bones = sk.bones
    g = GltfBuilder()
    rep = ExportReport()
    rep.lod = pick_lod(d, "high")
    absb = sk.absolute()
    inv_abs = [np.linalg.inv(m) for m in absb]
    # bone nodes (parents first by index order: GTA skeletons list parents before children)
    node_of: list[int] = []
    for b in bones:
        label = (b.name or f"tag_{b.tag}") if by_name else f"#{b.tag}"
        nd = {"name": label, "translation": [float(v) for v in gta_to_gltf(np.array([b.translation]))[0]],
              "rotation": _q_y_up(b.rotation)}
        sc = [float(v) if np.isfinite(v) and v != 0 else 1.0 for v in b.scale]
        if any(abs(s - 1.0) > 1e-5 for s in sc):
            nd["scale"] = [sc[0], sc[2], sc[1]]
        node_of.append(g.node(nd, root=False))
    for i, b in enumerate(bones):
        if 0 <= b.parent < len(bones) and b.parent != i:
            g.doc["nodes"][node_of[b.parent]].setdefault("children", []).append(node_of[i])
    root = g.node({"name": name, "children": [node_of[i] for i, b in enumerate(bones)
                                              if not (0 <= b.parent < len(bones) and b.parent != i)]})
    del root
    # geometry grouped per bone
    groups: dict[int, list] = {}
    mats: dict = {}
    tris = 0
    for m in d.lods[rep.lod]:
        if not m.is_visible:
            continue
        for geom in m.geometries:
            if geom.vertex_count == 0 or geom.index_count == 0:
                continue
            arrs = geometry_arrays(d, None, geom)
            idx = geom.indices.astype(np.int64).reshape(-1, 3)
            if not m.has_skin:
                bi = m.bone_index if 0 <= m.bone_index < len(bones) else 0
                groups.setdefault(bi, []).append((geom, arrs, idx))
                continue
            bw = geom.attribute("blendweights")
            bix = geom.attribute("blendindices")
            if bw is None or bix is None:
                groups.setdefault(0, []).append((geom, arrs, idx))
                continue
            dom = bix[np.arange(len(bix)), np.argmax(bw[:, :4], axis=1)].astype(np.int64)
            table = geom.bone_ids or list(range(len(bones)))
            vb = np.array([table[j] if j < len(table) else 0 for j in dom], dtype=np.int64)
            tb = vb[idx[:, 0]]
            for bi in np.unique(tb):
                sel = idx[tb == bi]
                used = np.unique(sel)
                remap = np.full(geom.vertex_count, -1, np.int64)
                remap[used] = np.arange(len(used))
                sub = {}
                M = inv_abs[int(bi)]
                for k, v in arrs.items():
                    v = v[used]
                    if k == "POSITION":
                        v = v @ M[:3, :3].T + M[:3, 3]
                    elif k == "NORMAL":
                        v = v @ M[:3, :3].T
                    elif k == "TANGENT":
                        v = v.copy()
                        v[:, :3] = v[:, :3] @ M[:3, :3].T
                    sub[k] = v
                groups.setdefault(int(bi), []).append((geom, sub, remap[sel]))
    for bi, items in groups.items():
        prims = []
        for geom, arrs, idx in items:
            sh = d.shaders[geom.shader_index] if geom.shader_index < len(d.shaders) else None
            attrs: dict = {}
            for key, arr in arrs.items():
                if key in ("POSITION", "NORMAL"):
                    attrs[key] = g.accessor(gta_to_gltf(arr).astype(np.float32), minmax=(key == "POSITION"))
                elif key == "TANGENT":
                    v = arr.astype(np.float32).copy()
                    v[:, :3] = gta_to_gltf(arr[:, :3])
                    attrs[key] = g.accessor(v)
                elif key.startswith("TEXCOORD"):
                    attrs[key] = g.accessor(arr.astype(np.float32))
            n = len(arrs["POSITION"])
            ii = idx.reshape(-1).astype(np.uint32 if n > 65535 else np.uint16)
            prim: dict = {"attributes": attrs, "indices": g.accessor(ii, target=ELEMENT_ARRAY_BUFFER), "mode": 4}
            if sh is not None:
                prim["material"] = build_material(g, sh, lookup, rep, mats)
            prims.append(prim)
            tris += len(idx)
        mesh = g.mesh(f"{name}_{bones[bi].tag}", prims)
        mn = g.node({"name": f"mesh_{bones[bi].tag}", "mesh": mesh}, root=False)
        g.doc["nodes"][node_of[bi]].setdefault("children", []).append(mn)
    info = {"bones": len(bones), "groups": len(groups), "triangles": int(tris),
            "tags": [b.tag for b in bones], "missing_textures": sorted(set(rep.textures_missing))}
    return g, info


def export_props(models: list[str], log=print) -> dict:
    sys.path.insert(0, str(REPO_ROOT / "converter"))
    from export_gltf import Resolver  # type: ignore

    OUT.mkdir(parents=True, exist_ok=True)
    idx_p = OUT / "index.json"
    index = json.loads(idx_p.read_text()) if idx_p.is_file() else {}
    res = Resolver()
    for name in sorted(set(models)):
        if name in index:
            continue
        try:
            d, arch, notes = res.drawable(name)
        except Exception as ex:  # noqa: BLE001
            index[name] = {"error": f"{type(ex).__name__}: {ex}"}
            continue
        if d.skeleton is None or len(d.skeleton.bones) < 2:
            index[name] = {"rigged": False}
            continue
        g, info = rigged_gltf(d, res.texture_lookup(d, arch, notes), name)
        (OUT / f"{name}.glb").write_bytes(g.to_glb())
        index[name] = {"rigged": True, "glb": f"{name}.glb", **info}
        log(f"  cut prop {name}: {info['bones']} bones, {info['groups']} moving parts, {info['triangles']} triangles")
    idx_p.write_text(json.dumps(index, indent=1, sort_keys=True))
    return index
