"""Headset copies of the map's detail layers (grass batches + fur lawns,
procedural plants + objects, cables) for the Quest pack: everything the
fast / low / medium presets draw, loadable from res://gamedata/quest/layers
inside build/questcity_gamedata.pck (quest_bake.gd packs the folder). The
desktop builds of the layers (build_quest_grass.py, build_quest_procplants.py,
build_quest_cables.py) are the input; nothing here reads the game install.

    _tools\\py\\Scripts\\python.exe converter\\build_quest_layers.py [--out DIR] [--only grass,plants,cables]

The desktop layers read gamedata/models (glTF) and gamedata/textures (DDS),
neither of which ships. Here every model a layer draws becomes a record of
one mesh file in Godot axes, and every texture a PNG with VRAM-compressed
import settings (ETC2 / ASTC on the Quest; texture_imports / charexport
write_texture_import for single textures, build_quest_pack.write_import for
arrays), so `godot --import` in the main checkout makes the Quest variants
the pack takes.

Output (DIR, default gamedata/quest/layers):
    cables/        the desktop tiles + index.json as they are (QCB1)
    grass/         index.json (the desktop index + "models": per batch / fur
                   archetype its LODs, surfaces and materials), the desktop
                   tiles (QGR1), meshes.bin, tex/<key>.png (+ .import)
    plants/        index.json (the desktop index + "headset": texture layers),
                   t/*.bin (QPP1 as the desktop's), meshes.bin (plant models
                   and procedural object LODs), plants_tex.png and
                   objs_tex.png texture-array strips (+ .import)

meshes.bin ("QLM1", little-endian; every block a multiple of 4 bytes):
    u32 records; per record: u32 name bytes, name (utf-8, zero-padded to 4),
    u32 vertices, u32 indices, u32 flags (1 colour, 2 uv2, 4 custom1),
    f32 x3 positions (Godot axes), f32 x3 normals, f32 x2 uv,
    [f32 x4 colour (0-1)], [f32 x2 uv2], [u8 x4 custom1], u32 indices (Godot's
    clockwise front faces)
"""

from __future__ import annotations

import argparse
import json
import shutil
import struct
import sys
import time
from pathlib import Path

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parent))

from gta5.gltf import accessor_array, read_glb  # noqa: E402
from gta5.paths import REPO_ROOT  # noqa: E402

GAMEDATA = REPO_ROOT / "gamedata"
MAGIC = b"QLM1"
F_COLOR, F_UV2, F_CUSTOM1 = 1, 2, 4
# plant texture layers at the game's own size (plantsmgr.ytd, 512 px)
PLANT_TEX = 512
# procedural object textures: one array, every layer at this size (litter a
# few cm across: a 256 px layer is ~1 mm per texel; documented Quest cut)
OBJ_TEX = 256
# fur and grass-batch samplers the headset shaders read
GRASS_SAMPLERS = ("DiffuseSampler",)
FUR_SAMPLERS = ("DiffuseSampler", "DiffuseHfSampler", "FurMaskSampler",
                "ComboHeightSamplerFur01", "ComboHeightSamplerFur23", "0x958EB755", "0x533D9FB8")
FUR_PARAMS = ("0x114D742C", "0xFF245382", "0x41D91335", "0x2A670F69", "0x42EBBDCF", "0xF6DFE913", "0x3582987D")
GRASS_PARAMS = ("0x8409A33A",)


# -- mesh records -------------------------------------------------------------

def _pad4(b: bytes) -> bytes:
    return b + b"\0" * (-len(b) % 4)


def mesh_record(name: str, pos: np.ndarray, nrm: np.ndarray, uv: np.ndarray, idx: np.ndarray,
                col: np.ndarray | None = None, uv2: np.ndarray | None = None, custom1: np.ndarray | None = None) -> bytes:
    nb = name.encode()
    nv = len(pos)
    flags = (F_COLOR if col is not None else 0) | (F_UV2 if uv2 is not None else 0) | (F_CUSTOM1 if custom1 is not None else 0)
    parts = [struct.pack("<I", len(nb)), _pad4(nb), struct.pack("<3I", nv, len(idx), flags),
             np.asarray(pos, "<f4").reshape(nv, 3).tobytes(), np.asarray(nrm, "<f4").reshape(nv, 3).tobytes(),
             np.asarray(uv, "<f4").reshape(nv, 2).tobytes()]
    if col is not None:
        parts.append((np.asarray(col, np.float32).reshape(nv, 4) / 255.0).astype("<f4").tobytes())
    if uv2 is not None:
        parts.append(np.asarray(uv2, "<f4").reshape(nv, 2).tobytes())
    if custom1 is not None:
        parts.append(np.asarray(custom1, np.uint8).reshape(nv, 4).tobytes())
    parts.append(np.asarray(idx, "<u4").tobytes())
    return b"".join(parts)


def write_meshes(path: Path, records: list[bytes]) -> int:
    data = MAGIC + struct.pack("<I", len(records)) + b"".join(records)
    path.write_bytes(data)
    return len(data)


def read_meshes(path: Path) -> dict[str, dict]:
    """Inverse of write_meshes (tests, tools)."""
    data = path.read_bytes()
    if data[:4] != MAGIC:
        raise ValueError(f"{path}: not a layer mesh file")
    n = struct.unpack_from("<I", data, 4)[0]
    o = 8
    out = {}
    for _ in range(n):
        ln = struct.unpack_from("<I", data, o)[0]
        o += 4
        name = data[o:o + ln].decode()
        o += ln + (-ln % 4)
        nv, ni, fl = struct.unpack_from("<3I", data, o)
        o += 12
        r: dict = {}
        for key, w, dt in (("pos", 3, "<f4"), ("nrm", 3, "<f4"), ("uv", 2, "<f4")):
            r[key] = np.frombuffer(data, dt, nv * w, o).reshape(nv, w)
            o += nv * w * 4
        if fl & F_COLOR:
            r["col"] = np.rint(np.frombuffer(data, "<f4", nv * 4, o).reshape(nv, 4) * 255.0).astype(np.uint8)
            o += nv * 16
        if fl & F_UV2:
            r["uv2"] = np.frombuffer(data, "<f4", nv * 2, o).reshape(nv, 2)
            o += nv * 8
        if fl & F_CUSTOM1:
            r["custom1"] = np.frombuffer(data, np.uint8, nv * 4, o).reshape(nv, 4)
            o += nv * 4
        r["idx"] = np.frombuffer(data, "<u4", ni, o)
        o += ni * 4
        out[name] = r
    return out


def soup(idx: np.ndarray, *arrays):
    """Indexed arrays -> a triangle soup (every corner its own vertex) and the
    trivial index: the runtime appends a soup per plant / object without
    renumbering indices. None arrays stay None."""
    i = np.asarray(idx, np.int64)
    return (np.arange(len(i)),) + tuple(None if a is None else np.asarray(a)[i] for a in arrays)


def godot_winding(idx: np.ndarray) -> np.ndarray:
    """glTF counter-clockwise front faces -> Godot's clockwise (as Godot's
    glTF importer and build_quest_pack do)."""
    t = np.asarray(idx, np.int64).reshape(-1, 3)
    return t[:, [0, 2, 1]].reshape(-1)


def _color_u8(a: np.ndarray) -> np.ndarray:
    if a.dtype == np.uint8:
        c = a
    elif a.dtype == np.uint16:
        c = (a.astype(np.float64) / 257.0).round().astype(np.uint8)
    else:
        c = np.clip(np.rint(a.astype(np.float64) * 255.0), 0, 255).astype(np.uint8)
    if c.shape[1] == 3:
        c = np.concatenate([c, np.full((len(c), 1), 255, np.uint8)], 1)
    return c


def glb_surfaces(path: Path, lods: tuple[str, ...] | None = None) -> list[dict]:
    """Every surface of a map export glb: {lod, pos, nrm, uv, col, uv2, idx
    (Godot winding), extras}; shadow-only (`:so`) meshes left out."""
    doc, binary = read_glb(path.read_bytes())
    mats = doc.get("materials", [])
    out = []
    for m in doc.get("meshes", []):
        name = m.get("name", "high")
        if name.endswith(":so"):
            continue
        lod = name.split(":")[0]
        if lods is not None and lod not in lods:
            continue
        for p in m["primitives"]:
            at = p["attributes"]
            pos = accessor_array(doc, binary, at["POSITION"]).astype(np.float32)
            nv = len(pos)
            nrm = accessor_array(doc, binary, at["NORMAL"]).astype(np.float32) if "NORMAL" in at else np.tile([0, 1, 0], (nv, 1)).astype(np.float32)
            uv = accessor_array(doc, binary, at["TEXCOORD_0"]).astype(np.float32) if "TEXCOORD_0" in at else np.zeros((nv, 2), np.float32)
            col = _color_u8(accessor_array(doc, binary, at["COLOR_0"])) if "COLOR_0" in at else None
            uv2 = accessor_array(doc, binary, at["TEXCOORD_1"]).astype(np.float32) if "TEXCOORD_1" in at else None
            idx = accessor_array(doc, binary, p["indices"]) if "indices" in p else np.arange(nv)
            ex = mats[p["material"]].get("extras", {}) if "material" in p and p["material"] < len(mats) else {}
            out.append({"lod": lod, "pos": pos, "nrm": nrm, "uv": uv, "col": col, "uv2": uv2,
                        "idx": godot_winding(idx), "extras": ex})
    return out


# -- textures -------------------------------------------------------------------

def texture_png(key: str, out_dir: Path, done: dict) -> str | None:
    """gamedata/textures/<key>.dds (level 0) -> out_dir/<key>.png + VRAM
    compressed import settings; the file name relative to out_dir's parent."""
    if key in done:
        return done[key]
    from PIL import Image

    import build_quest_pack as bqp
    from gta5.charexport import write_texture_import
    rgba = bqp.dds_rgba(bqp.TEX_DIR / f"{key}.dds", None)
    rel = None
    if rgba is not None:
        out_dir.mkdir(parents=True, exist_ok=True)
        png = out_dir / f"{key}.png"
        Image.fromarray(np.ascontiguousarray(rgba), "RGBA").save(png, compress_level=6)
        write_texture_import(png)
        rel = f"{out_dir.name}/{png.name}"
    done[key] = rel
    return rel


def write_array(png: Path, layers: list[np.ndarray], size: int, opaque: list[bool] | None = None) -> None:
    """Layers (RGBA, any size) -> one vertical strip of size x size layers +
    the 2D-array import settings of the pack's pages."""
    from PIL import Image

    import build_quest_pack as bqp
    strip = np.empty((size * len(layers), size, 4), np.uint8)
    for j, img in enumerate(layers):
        im = Image.fromarray(np.ascontiguousarray(img), "RGBA")
        if im.size != (size, size):
            im = im.resize((size, size), Image.BILINEAR if max(im.size) <= size else Image.BOX)
        t = np.asarray(im).copy()
        if opaque is not None and opaque[j]:
            t[:, :, 3] = 255
        strip[j * size:(j + 1) * size] = t
    Image.fromarray(strip, "RGBA").save(png, compress_level=6)
    bqp.write_import(png, len(layers))


# -- cables -------------------------------------------------------------------

def build_cables(src: Path, out: Path, log=print) -> dict:
    if not (src / "index.json").is_file():
        raise FileNotFoundError(f"{src}/index.json (run converter/build_quest_cables.py first)")
    if out.exists():
        shutil.rmtree(out)
    out.mkdir(parents=True)
    n = size = 0
    for f in src.iterdir():
        if f.suffix in (".bin", ".json"):
            shutil.copyfile(f, out / f.name)
            n += 1
            size += f.stat().st_size
    log(f"cables: {n} files, {size / 1e6:.1f} MB")
    return {"files": n, "bytes": size}


# -- grass ----------------------------------------------------------------------

def _params(ex: dict, keep: tuple[str, ...]) -> dict:
    p = ex.get("params", {})
    out = {}
    for k in keep:
        v = p.get(k, p.get(k.lower()))
        if v is not None:
            out[k] = v
    return out


def build_grass(src: Path, models: Path, out: Path, log=print) -> dict:
    """The batch archetypes' `high` / `med` drawables and the fur archetypes'
    grass_fur surfaces (with vertex colour and UV2) -> meshes.bin; their
    textures -> tex/*.png; the desktop tiles copied."""
    if not (src / "index.json").is_file():
        raise FileNotFoundError(f"{src}/index.json (run converter/build_quest_grass.py first)")
    idx = json.loads((src / "index.json").read_text())
    if out.exists():
        shutil.rmtree(out)
    (out / "tex").mkdir(parents=True)
    tiles_bytes = 0
    for f in src.glob("*.bin"):
        shutil.copyfile(f, out / f.name)
        tiles_bytes += f.stat().st_size
    records: list[bytes] = []
    tex_done: dict = {}
    mdesc: dict = {}
    tris = {"batch": 0, "fur": 0}
    for name in idx["names"]:
        glb = models / f"{name}.glb"
        if not glb.is_file():
            continue
        js = models / f"{name}.json"
        lod_dists = json.loads(js.read_text()).get("lod_dists", []) if js.is_file() else []
        surfs = glb_surfaces(glb)
        fur = [s for s in surfs if s["lod"] == "high" and str(s["extras"].get("shader", "")).startswith("grass_fur")]
        d: dict = {"lod0": float(lod_dists[0]) if lod_dists else 9998.0, "lods": {}}
        if fur:
            d["fur"] = []
            radius = 0.0
            for i, s in enumerate(fur):
                rn = f"fur:{name}:{i}"
                col = s["col"] if s["col"] is not None else np.full((len(s["pos"]), 4), 255, np.uint8)
                uv2 = s["uv2"] if s["uv2"] is not None else s["uv"]
                records.append(mesh_record(rn, s["pos"], s["nrm"], s["uv"], s["idx"], col=col, uv2=uv2))
                texs = {k: texture_png(v, out / "tex", tex_done) for k, v in s["extras"].get("textures", {}).items() if k in FUR_SAMPLERS}
                d["fur"].append({"mesh": rn, "tex": {k: v for k, v in texs.items() if v}, "params": _params(s["extras"], FUR_PARAMS),
                                 "key": s["extras"].get("textures", {}).get("DiffuseSampler", "")})
                radius = max(radius, float(np.linalg.norm(s["pos"], axis=1).max()))
                tris["fur"] += len(s["idx"]) // 3
            d["radius"] = radius
        else:
            for lod in ("high", "med", "low"):
                ls = [s for s in surfs if s["lod"] == lod and s["extras"].get("textures", {}).get("DiffuseSampler")]
                out_l = []
                for i, s in enumerate(ls):
                    rn = f"grass:{name}:{lod}:{i}"
                    col = s["col"] if s["col"] is not None else np.full((len(s["pos"]), 4), 255, np.uint8)
                    records.append(mesh_record(rn, s["pos"], s["nrm"], s["uv"], s["idx"], col=col))
                    tx = texture_png(s["extras"]["textures"]["DiffuseSampler"], out / "tex", tex_done)
                    if tx is None:
                        continue
                    out_l.append({"mesh": rn, "tex": {"DiffuseSampler": tx}, "params": _params(s["extras"], GRASS_PARAMS)})
                    tris["batch"] += len(s["idx"]) // 3
                if out_l:
                    d["lods"][lod] = out_l
        if d["lods"] or d.get("fur"):
            mdesc[name] = d
    mesh_bytes = write_meshes(out / "meshes.bin", records)
    tex_bytes = sum(f.stat().st_size for f in (out / "tex").glob("*.png"))
    idx2 = dict(idx)
    idx2["version"] = 2
    idx2["headset"] = {"meshes": "meshes.bin", "models": mdesc}
    (out / "index.json").write_text(json.dumps(idx2, indent=1))
    log(f"grass: {len(mdesc)} archetypes, {len(records)} mesh records ({mesh_bytes / 1e6:.1f} MB; "
        f"{tris['batch']} batch / {tris['fur']} fur triangles), {sum(1 for v in tex_done.values() if v)} textures "
        f"({tex_bytes / 1e6:.1f} MB png), tiles {tiles_bytes / 1e6:.1f} MB")
    return {"archetypes": len(mdesc), "mesh_bytes": mesh_bytes, "tex_bytes": tex_bytes, "tile_bytes": tiles_bytes}


# -- procedural plants and objects ------------------------------------------------

def build_plants(src: Path, out: Path, log=print) -> dict:
    """Plant models (models.bin, GTA axes) -> Godot-axis records "plant:<id>";
    plant textures -> one array (plants_tex.png); procedural object models
    (objs/*.glb: `high`, and `med` where the drawable has one) -> records
    "obj:<name>:<lod>" with each vertex's texture layer in custom1 (layer,
    decal flag), their diffuse textures -> objs_tex.png."""
    from PIL import Image
    if not (src / "index.json").is_file():
        raise FileNotFoundError(f"{src}/index.json (run converter/build_quest_procplants.py first)")
    idx = json.loads((src / "index.json").read_text())
    if out.exists():
        shutil.rmtree(out)
    (out / "t").mkdir(parents=True)
    tiles_bytes = 0
    for f in (src / "t").glob("*.bin"):
        shutil.copyfile(f, out / "t" / f.name)
        tiles_bytes += f.stat().st_size
    records: list[bytes] = []
    # plants
    data = (src / "models.bin").read_bytes()
    if data[:4] != b"QPM1":
        raise ValueError("models.bin: not QPM1")
    n = struct.unpack_from("<I", data, 4)[0]
    o = 8
    pmodels = {}
    for _ in range(n):
        mid, at, nv, ni = struct.unpack_from("<If2I", data, o)
        o += 16
        p = np.frombuffer(data, "<f4", nv * 3, o).reshape(nv, 3)
        o += nv * 12
        nn = np.frombuffer(data, "<f4", nv * 3, o).reshape(nv, 3)
        o += nv * 12
        uv = np.frombuffer(data, "<f4", nv * 2, o).reshape(nv, 2)
        o += nv * 8
        ib = np.frombuffer(data, "<u2", ni, o).astype(np.uint32)
        o += ni * 2 + (-(ni * 2) % 4)
        gp = np.stack([p[:, 0], p[:, 2], -p[:, 1]], 1)     # GTA -> Godot axes (a rotation: winding kept)
        gn = np.stack([nn[:, 0], nn[:, 2], -nn[:, 1]], 1)
        gn /= np.maximum(np.linalg.norm(gn, axis=1, keepdims=True), 1e-9)
        si, sp, sn, su = soup(ib, gp, gn, uv)
        records.append(mesh_record(f"plant:{mid}", sp, sn, su, si))
        pmodels[str(mid)] = {"alpha": at, "height": float(max(p[:, 2].max(), 0.01)), "verts": nv, "tris": ni // 3}
    tex_ids = [int(t) for t in idx.get("textures", [])]
    layers, layer_of = [], {}
    for tid in tex_ids:
        f = src / "tex" / f"txgrass{tid:02d}.png"
        if f.is_file():
            layer_of[str(tid)] = len(layers)
            layers.append(np.asarray(Image.open(f).convert("RGBA")))
    if layers:
        write_array(out / "plants_tex.png", layers, PLANT_TEX)
    # objects
    import build_quest_pack as bqp
    ok = []
    olayers, olayer_of, opaque = [], {}, []
    omodels = {}
    for name in idx.get("object_models", []):
        glb = src / "objs" / f"{name}.glb"
        if not glb.is_file():
            continue
        js = src / "objs" / f"{name}.json"
        lod_dists = json.loads(js.read_text()).get("lod_dists", []) if js.is_file() else []
        surfs = glb_surfaces(glb, ("high", "med"))
        lods = {}
        for lod in ("high", "med"):
            ls = [s for s in surfs if s["lod"] == lod]
            parts = []
            for s in ls:
                ex = s["extras"]
                key = ex.get("textures", {}).get("DiffuseSampler")
                sh = str(ex.get("shader", ""))
                if not key or "shadow" in sh:
                    continue
                if key not in olayer_of:
                    img = bqp.dds_rgba(bqp.TEX_DIR / f"{key}.dds", OBJ_TEX)
                    if img is None:
                        img = bqp.dds_rgba(src / "objs" / "tex" / f"{key}.dds", OBJ_TEX) if (src / "objs" / "tex" / f"{key}.dds").is_file() else None
                    if img is None:
                        continue
                    olayer_of[key] = len(olayers)
                    olayers.append(img)
                    # GTA render bucket 0 = opaque: the texture's alpha is not coverage there
                    opaque.append(int(ex.get("bucket", 0)) == 0)
                nv = len(s["pos"])
                c1 = np.zeros((nv, 4), np.uint8)
                c1[:, 0] = olayer_of[key]
                c1[:, 1] = 255 if "decal" in sh else 0
                parts.append((s, c1))
            if not parts:
                continue
            base = 0
            P, N, U, C, C1, I = [], [], [], [], [], []
            for s, c1 in parts:
                nv = len(s["pos"])
                P.append(s["pos"]); N.append(s["nrm"]); U.append(s["uv"]); C1.append(c1)
                C.append(s["col"] if s["col"] is not None else np.full((nv, 4), 255, np.uint8))
                I.append(np.asarray(s["idx"], np.int64) + base)
                base += nv
            rn = f"obj:{name}:{lod}"
            si, sp, sn, su, sc, sc1 = soup(np.concatenate(I), np.concatenate(P), np.concatenate(N), np.concatenate(U),
                                           np.concatenate(C), np.concatenate(C1))
            records.append(mesh_record(rn, sp, sn, su, si, col=sc, custom1=sc1))
            lods[lod] = {"mesh": rn, "tris": int(sum(len(x) for x in I) // 3)}
        if lods:
            omodels[name] = {"lod0": float(lod_dists[0]) if lod_dists else 9998.0, "lods": lods}
            ok.append(name)
    if len(olayers) > 255:
        raise ValueError(f"{len(olayers)} object textures: more than a byte of layers")
    if olayers:
        write_array(out / "objs_tex.png", olayers, OBJ_TEX, opaque)
    mesh_bytes = write_meshes(out / "meshes.bin", records)
    idx2 = dict(idx)
    idx2["version"] = 3
    idx2["headset"] = {"meshes": "meshes.bin", "plant_models": pmodels, "plant_tex": "plants_tex.png",
                       "plant_layers": layer_of, "plant_tex_size": PLANT_TEX, "objects": omodels,
                       "obj_tex": "objs_tex.png", "obj_layers": len(olayers), "obj_tex_size": OBJ_TEX}
    (out / "index.json").write_text(json.dumps(idx2, indent=1))
    tex_bytes = sum((out / f).stat().st_size for f in ("plants_tex.png", "objs_tex.png") if (out / f).is_file())
    log(f"plants: {len(pmodels)} plant models, {len(layers)} plant texture layers, {len(ok)} object models, "
        f"{len(olayers)} object texture layers, meshes {mesh_bytes / 1e6:.1f} MB, textures {tex_bytes / 1e6:.1f} MB png, "
        f"tiles {tiles_bytes / 1e6:.1f} MB")
    return {"mesh_bytes": mesh_bytes, "tex_bytes": tex_bytes, "tile_bytes": tiles_bytes}


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--out", type=Path, default=GAMEDATA / "quest" / "layers")
    ap.add_argument("--only", default="grass,plants,cables")
    ap.add_argument("--grass", type=Path, default=GAMEDATA / "quest_grass")
    ap.add_argument("--plants", type=Path, default=GAMEDATA / "quest_procplants")
    ap.add_argument("--cables", type=Path, default=GAMEDATA / "quest_cables")
    ap.add_argument("--models", type=Path, default=GAMEDATA / "models" / "map")
    a = ap.parse_args()
    want = set(a.only.split(","))
    t0 = time.time()
    a.out.mkdir(parents=True, exist_ok=True)
    if "cables" in want:
        build_cables(a.cables, a.out / "cables")
    if "grass" in want:
        build_grass(a.grass, a.models, a.out / "grass")
    if "plants" in want:
        build_plants(a.plants, a.out / "plants")
    total = sum(f.stat().st_size for f in a.out.rglob("*") if f.is_file())
    print(f"wrote {a.out} ({total / 1e6:.0f} MB) in {time.time() - t0:.0f}s")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
