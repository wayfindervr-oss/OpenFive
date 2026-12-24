"""Archetype -> .glb for the world loader, with GTA shader data kept intact.

Differs from ``export.drawable_to_gltf`` (a preview mapping to glTF PBR):

* every drawable LOD present (high, med, low, vlow) becomes its own glTF mesh
  named after the LOD; the drawable's own LOD switch distances go in
  ``scene.extras.lod_dists`` so the loader can pick a level per instance the
  way the game does;
* materials carry the GTA shader instead of PBR factors, in
  ``material.extras``: ``shader`` (name), ``bucket``, ``textures``
  (parameter -> texture key) and ``params`` (parameter -> list of floats);
* textures are written once, compressed blocks untouched, as DDS files keyed
  by name + content hash (``<tex dir>/<key>.dds``); the loader reads them
  with ``Image.load_dds_from_buffer``;
* vertex colour 0 -> ``COLOR_0``, colour 1 -> ``TEXCOORD_2`` (RG) +
  ``TEXCOORD_3`` (BA), which Godot imports as ``CUSTOM0``; texcoord 0/1 ->
  ``TEXCOORD_0/1``. GTA uses colour 0 for ambient occlusion / tint / terrain
  blend weights and colour 1 for more blend weights, never as albedo.

Axis conversion as in export.py: GTA (x, y, z) Z-up -> glTF (x, z, -y).
Everything written is derived from the player's files and lives under the
gitignored ``gamedata/``.
"""

from __future__ import annotations

import hashlib
import os
import struct
from pathlib import Path

import numpy as np

from .drawable import LOD_NAMES, Drawable, Shader
from .export import geometry_arrays, gta_to_gltf
from .gltf import ELEMENT_ARRAY_BUFFER, GltfBuilder
from .ytd import FORMATS, Texture, decode_level

# ---------------------------------------------------------------------------
# DDS


def _fourcc(s: str) -> int:
    return struct.unpack("<I", s.encode("ascii"))[0]


_BC_FOURCC = {"BC1": "DXT1", "BC2": "DXT3", "BC3": "DXT5", "BC4": "ATI1", "BC5": "ATI2"}
_DXGI = {"BC7": 98, "BC6H": 95}  # BC7_UNORM, BC6H_UF16
_BLOCK = {"BC1": 8, "BC4": 8}


def texture_to_dds(t: Texture) -> bytes:
    """DDS with the full mip chain. Block-compressed levels are copied as they
    are; levels the source stops short of (GTA stops at 4x4) are filled with
    the smallest stored level's first block. Other formats are decoded to
    RGBA8."""
    fname = FORMATS[t.format][0]
    w, h = t.width, t.height
    full = 1 + int(np.floor(np.log2(max(w, h))))
    dx10 = None
    if fname == "BC1" and bc1_has_alpha(t.mips[0]):
        # Godot uploads BC1 as RGB (no punch-through alpha); cut-out textures
        # (fences, foliage) need it, so these are stored decoded.
        fname = "decoded"
    if fname in _BC_FOURCC or fname in _DXGI:
        bs = _BLOCK.get(fname, 16)
        levels = list(t.mips[: t.levels])
        while len(levels) < full:
            lw, lh = max(1, w >> len(levels)), max(1, h >> len(levels))
            n = max(1, (lw + 3) // 4) * max(1, (lh + 3) // 4)
            levels.append(levels[-1][:bs] * n)
        pf = struct.pack("<II4sIIIII", 32, 0x4, (_BC_FOURCC.get(fname) or "DX10").encode(), 0, 0, 0, 0, 0)
        if fname in _DXGI:
            dx10 = struct.pack("<IIIII", _DXGI[fname], 3, 0, 1, 0)
        pitch = max(1, (w + 3) // 4) * bs
        flags = 0x1 | 0x2 | 0x4 | 0x1000 | 0x20000 | 0x80000  # caps|height|width|pixelformat|mipmapcount|linearsize
        linear = len(levels[0])
    else:
        levels = []
        prev = None
        for i in range(full):
            lw, lh = max(1, w >> i), max(1, h >> i)
            if i < t.levels and i < len(t.mips):
                img = decode_level(t.format, t.mips[i], lw, lh)
            else:
                from PIL import Image
                img = np.asarray(Image.fromarray(prev, "RGBA").resize((lw, lh), Image.BILINEAR))
            prev = img
            levels.append(np.ascontiguousarray(img, dtype=np.uint8).tobytes())
        # RGBA8 (A8B8G8R8): masks R 0xff, G 0xff00, B 0xff0000, A 0xff000000
        pf = struct.pack("<II4sIIIII", 32, 0x41, b"\0\0\0\0", 32, 0xFF, 0xFF00, 0xFF0000, 0xFF000000)
        flags = 0x1 | 0x2 | 0x4 | 0x1000 | 0x20000 | 0x8
        linear = w * 4
    caps = 0x1000 | 0x8 | 0x400000  # texture | complex | mipmap
    hdr = struct.pack("<4sIIIIIII", b"DDS ", 124, flags, h, w, linear, 0, len(levels))
    hdr += b"\0" * 44 + pf + struct.pack("<IIIII", caps, 0, 0, 0, 0)
    return hdr + (dx10 or b"") + b"".join(levels)


def bc1_has_alpha(data: bytes) -> bool:
    """True when a BC1 level uses 1-bit alpha: a block with colour0 <= colour1
    that selects index 3 (transparent)."""
    b = np.frombuffer(data, dtype=np.uint8)
    n = len(b) // 8
    if n == 0:
        return False
    blk = b[: n * 8].reshape(n, 8)
    c0 = blk[:, 0].astype(np.uint16) | (blk[:, 1].astype(np.uint16) << 8)
    c1 = blk[:, 2].astype(np.uint16) | (blk[:, 3].astype(np.uint16) << 8)
    three = c0 <= c1
    if not three.any():
        return False
    idx = blk[three, 4:8]
    # any 2-bit index equal to 3
    for sh in (0, 2, 4, 6):
        if np.any(((idx >> sh) & 3) == 3):
            return True
    return False


def texture_key(t: Texture) -> str:
    h = hashlib.md5(t.mips[0] if t.mips else b"").hexdigest()[:10]
    safe = "".join(c if c.isalnum() or c in "_-" else "_" for c in t.name.lower())
    return f"{safe}_{h}"


# ---------------------------------------------------------------------------
# glb


def _params(sh: Shader) -> dict[str, list[float]]:
    out = {}
    for p in sh.params:
        if p.type > 0 and p.values is not None:
            out[p.name] = [round(float(x), 6) for x in np.asarray(p.values, dtype=np.float32).reshape(-1)]
    return out


def _primitive(g: GltfBuilder, d: Drawable, xf, geom, material) -> dict:
    arrs = geometry_arrays(d, xf, geom)
    attrs = {}
    attrs["POSITION"] = g.accessor(gta_to_gltf(arrs["POSITION"]).astype(np.float32), minmax=True)
    if "NORMAL" in arrs:
        attrs["NORMAL"] = g.accessor(gta_to_gltf(arrs["NORMAL"]).astype(np.float32))
    if "TANGENT" in arrs:
        t4 = arrs["TANGENT"].astype(np.float32).copy()
        t4[:, :3] = gta_to_gltf(arrs["TANGENT"][:, :3])
        attrs["TANGENT"] = g.accessor(t4)
    for i in (0, 1):
        uv = arrs.get(f"TEXCOORD_{i}")
        if uv is not None:
            attrs[f"TEXCOORD_{i}"] = g.accessor(np.ascontiguousarray(uv[:, :2], dtype=np.float32))
    c0 = geom.attribute("colour0")
    if c0 is not None:
        attrs["COLOR_0"] = g.accessor(np.clip(c0 * 255 + 0.5, 0, 255).astype(np.uint8), normalized=True)
    c1 = geom.attribute("colour1")
    if c1 is not None:
        attrs["TEXCOORD_2"] = g.accessor(np.ascontiguousarray(c1[:, 0:2], dtype=np.float32))
        attrs["TEXCOORD_3"] = g.accessor(np.ascontiguousarray(c1[:, 2:4], dtype=np.float32))
    if "TEXCOORD_0" not in attrs:
        attrs["TEXCOORD_0"] = g.accessor(np.zeros((geom.vertex_count, 2), np.float32))
    if "TEXCOORD_1" not in attrs and "TEXCOORD_2" in attrs:
        # glTF texcoord sets must be contiguous for Godot to map 2/3 to CUSTOM0
        attrs["TEXCOORD_1"] = attrs["TEXCOORD_0"]
    idx = geom.indices.astype(np.uint32 if geom.vertex_count > 65535 else np.uint16)
    prim = {"attributes": attrs, "indices": g.accessor(idx, target=ELEMENT_ARRAY_BUFFER), "mode": 4}
    if geom.shader_index < len(d.shaders):
        prim["material"] = material(geom.shader_index)
    return prim


def archetype_glb(name: str, d: Drawable, lookup, tex_dir: Path, written: set[str]) -> tuple[bytes, dict]:
    """-> (glb bytes, report). ``lookup(texture name) -> Texture | None``."""
    g = GltfBuilder()
    rep = {"lods": {}, "textures_missing": [], "textures": 0, "shaders": []}
    mat_cache: dict[int, int] = {}

    def material(si: int) -> int:
        if si in mat_cache:
            return mat_cache[si]
        sh = d.shaders[si]
        texs = {}
        unresolved = {}
        for pname, tname in sh.textures().items():
            t = lookup(tname)
            if t is None:
                rep["textures_missing"].append(tname)
                unresolved[pname] = tname   # e.g. DetailSampler ENV_NOISE_CONCRETE (not in the txd chain)
                continue
            key = texture_key(t)
            if key not in written:
                out = tex_dir / f"{key}.dds"
                if not out.is_file():
                    # several export workers may write the same texture: unique temp, tolerate losing the race
                    tmp = out.with_suffix(f".{os.getpid()}.tmp")
                    tmp.write_bytes(texture_to_dds(t))
                    try:
                        os.replace(tmp, out)
                    except OSError:
                        if not out.is_file():
                            raise
                        tmp.unlink(missing_ok=True)
                written.add(key)
            texs[pname] = key
            rep["textures"] += 1
        if sh.name not in rep["shaders"]:
            rep["shaders"].append(sh.name)
        m = {"name": f"m{si}", "extras": {"shader": sh.name, "bucket": sh.render_bucket,
                                          "bucket_mask": sh.bucket_mask, "textures": texs, "params": _params(sh)}}
        if unresolved:
            m["extras"]["textures_unresolved"] = unresolved
        mi = g.material(m)
        mat_cache[si] = mi
        return mi

    # Each drawable LOD is split by the models' render mask: bit 0 = drawn in
    # the main (colour) pass, bit 1 = drawn in the shadow pass. Mesh names:
    # "<lod>" visible + casts shadows, "<lod>:ns" visible only, "<lod>:so"
    # shadow only (e.g. trees_shadow_proxy, which stands in for the leaves).
    variants = (("", 3), (":ns", 1), (":so", 2))
    for lod in LOD_NAMES:
        for suffix, mask in variants:
            models = [m for m in d.lods.get(lod, []) if (m.render_mask & 3) == mask]
            prims = []
            tris = 0
            for mdl in models:
                xf = d.model_transform(mdl)
                for geom in mdl.geometries:
                    if geom.vertex_count == 0 or geom.index_count == 0:
                        continue
                    prims.append(_primitive(g, d, xf, geom, material))
                    tris += geom.triangle_count
            if not prims:
                continue
            mesh = g.mesh(lod + suffix, prims)
            g.node({"name": lod + suffix, "mesh": mesh})
            rep["lods"][lod + suffix] = tris
    g.doc["scenes"][0]["extras"] = {
        "archetype": name,
        "drawable": d.name,
        "lod_dists": [float(x) for x in d.lod_dists],
        "bb_min": [float(x) for x in d.bb_min],
        "bb_max": [float(x) for x in d.bb_max],
    }
    rep["textures_missing"] = sorted(set(rep["textures_missing"]))
    return g.to_glb(), rep
