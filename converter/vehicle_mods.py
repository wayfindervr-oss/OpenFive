"""The vehicles' mod kits and their parts (shops round 10-27: Los Santos Customs), from the player's install.

    _tools\\py\\Scripts\\python.exe converter\\vehicle_mods.py [model ...]     (default: every exported vehicle)

For each exported vehicle (gamedata/vehicles/<model>/vehicle.json) with mod kits (carvariations kits -> carcols Kits,
CVehicleKit): gamedata/vehicles/<model>/mods.json and one glb per visible mod part under mods/ (its high LOD in its
bone's frame, the materials as the vehicle's own: vehexport.material_desc, textures into the vehicle's tex/ folder).

Also gamedata/vehicles/palette.json: the carcols colour table (the paint natives' indices).

mods.json:
    {"kits": [{"name", "id", "type", "mods": {slot: [part, ...]}, "stats": {slot: [stat, ...]}, "slot_names",
               "livery_names"}], "source"}
    part  {"model", "label", "vmt", "bone", "turn_off": [bone names], "linked": [{"model", "bone", "glb"}],
           "weight", "glb" ("" when the part has no model in the install), "materials": {name: desc}}
    stat  {"vmt", "modifier", "identifier" (horns: the sound's hash), "weight"}

Slots are the script's mod types (SET_VEHICLE_MOD's modType: the natives' public docs): 0 spoiler .. 10 roof as
eVehicleModType; the engine / brakes / gearbox / horn / suspension / armour stat types are 11-16, nitrous 17, turbo
18, subwoofer 19, tyre smoke 20, hydraulics 21, xenon 22, wheels 23 / 24; Benny's VMT_PLTHOLDER .. VMT_LIVERY_MOD
25-48 (INFERRED mapping by the docs' order). A part's index within its slot is the kit order, as the game lists them.

The base game's kits are PSO (carcols.ymt) whose field names are hashed (mapped here by their values: see FIELDS)
and whose bone fields are eVehicleModBone numbers; DLC kits are XML with names. Bone numbers -> names: INFERRED from
the skeletons of the vehicles using them (BONE_NAMES; FORMATS "Shops round 10-27").
"""

from __future__ import annotations

import argparse
import json
import sys
from pathlib import Path

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parent))

from gta5.paths import REPO_ROOT  # noqa: E402

ROOT = REPO_ROOT / "gamedata" / "vehicles"
## eVehicleModType order (carcols' type names: VMT_*; PSO kits store the index)
VMT = ["VMT_SPOILER", "VMT_BUMPER_F", "VMT_BUMPER_R", "VMT_SKIRT", "VMT_EXHAUST", "VMT_CHASSIS", "VMT_GRILL",
       "VMT_BONNET", "VMT_WING_L", "VMT_WING_R", "VMT_ROOF", "VMT_PLTHOLDER", "VMT_PLTVANITY", "VMT_INTERIOR1",
       "VMT_INTERIOR2", "VMT_INTERIOR3", "VMT_INTERIOR4", "VMT_INTERIOR5", "VMT_SEATS", "VMT_STEERING", "VMT_KNOB",
       "VMT_PLAQUE", "VMT_ICE", "VMT_TRUNK", "VMT_HYDRO", "VMT_ENGINEBAY1", "VMT_ENGINEBAY2", "VMT_ENGINEBAY3",
       "VMT_CHASSIS2", "VMT_CHASSIS3", "VMT_CHASSIS4", "VMT_CHASSIS5", "VMT_DOOR_L", "VMT_DOOR_R", "VMT_LIVERY_MOD",
       "VMT_LIGHTBAR", "VMT_ENGINE", "VMT_BRAKES", "VMT_GEARBOX", "VMT_HORN", "VMT_SUSPENSION", "VMT_ARMOUR",
       "VMT_NITROUS", "VMT_TURBO", "VMT_SUBWOOFER", "VMT_TYRE_SMOKE", "VMT_HYDRAULICS", "VMT_XENON_LIGHTS",
       "VMT_WHEELS", "VMT_WHEELS_REAR_OR_HYDRAULICS"]
## the script's slot (SET_VEHICLE_MOD modType) of each eVehicleModType
SCRIPT_SLOT = {**{i: i for i in range(11)}, **{11 + i: 25 + i for i in range(24)}, 35: 49,
               36: 11, 37: 12, 38: 13, 39: 14, 40: 15, 41: 16, 42: 17, 43: 18, 44: 19, 45: 20, 46: 21, 47: 22,
               48: 23, 49: 24}
## PSO CVehicleModVisible / CVehicleModStat / CVehicleModLink field hashes -> names (identified by their values:
## the menu labels, the bone lists, the type ranges, 1.0 audio factors, the weights)
FIELDS = {"0xF64BE75E": "modShopLabel", "0xE365E0F7": "linkedModels", "0xE05A6B59": "turnOffBones",
          "0x3165B05D": "type", "0x10D24723": "bone", "0xC0C3B6E5": "collisionBone", "0x8B75A5A2": "cameraPos",
          "0x25EE1D98": "audioApply", "0x9C0E774C": "weight", "0xAC66D900": "turnOffExtra",
          "0xEEABE449": "identifier", "0x65484F47": "modifier"}
## eVehicleModBone numbers -> skeleton bone names: INFERRED from the skeletons of the vehicles whose base kits use them
## (every vehicle using 56 has "exhaust", 57 "exhaust_2"; 385 + i is misc_<a + i>: the common names left; the bumper
## mods of buffalo hide 420 / 423 = the extras under its bumpers, extra_1 / extra_4: 419 + n is extra_n)
BONE_NAMES = {0: "chassis", 48: "bodyshell", 49: "bumper_f", 50: "bumper_r", 51: "wing_rf", 52: "wing_lf", 53: "bonnet",
              54: "boot", 56: "exhaust", 57: "exhaust_2", 58: "exhaust_3", 59: "exhaust_4",
              **{385 + i: "misc_" + chr(ord("a") + i) for i in range(26)}, **{420 + i: f"extra_{i + 1}" for i in range(14)}}


def _field(d: dict, name: str):
    if name in d:
        return d[name]
    for h, n in FIELDS.items():
        if n == name and h in d:
            return d[h]
    return None


def _one(v):
    """A scalar field given twice in the game's own meta (growler's grow_bucketd2_smod has <weight> twice) comes back
    as a list; the game's reader keeps the last one."""
    return v[-1] if isinstance(v, list) and v else (None if isinstance(v, list) else v)


def _list(v) -> list:
    if v is None or v == "":
        return []
    return list(v) if isinstance(v, (list, tuple)) else [v]


def vmt_index(v) -> int:
    if isinstance(v, int):
        return v
    s = str(v or "").upper()
    return VMT.index(s) if s in VMT else -1


def bone_name(v) -> str:
    if isinstance(v, int):
        return BONE_NAMES.get(v, "")
    return str(v or "").lower()


def model_name(v, names: dict) -> str:
    if isinstance(v, int):
        return names.get(v, f"0x{v:08x}")
    return str(v or "").lower()


def kit_doc(kit: dict, names: dict) -> dict:
    """One CVehicleKit -> the runtime's kit (slots by the script's mod type, kit order within a slot)."""
    mods: dict[str, list] = {}
    for vm in _list(kit.get("visibleMods")):
        if not isinstance(vm, dict):
            continue
        t = vmt_index(_one(_field(vm, "type")))
        if t < 0:
            continue
        slot = str(SCRIPT_SLOT.get(t, t))
        part = {"model": model_name(vm.get("modelName"), names), "label": str(_one(_field(vm, "modShopLabel")) or ""),
                "vmt": VMT[t], "bone": bone_name(_one(_field(vm, "bone"))) or "chassis",
                "turn_off": [b for b in (bone_name(x) for x in _list(_field(vm, "turnOffBones"))) if b],
                "linked": [model_name(x, names) for x in _list(_field(vm, "linkedModels"))],
                "weight": int(_one(_field(vm, "weight")) or 0), "turn_off_extra": bool(_one(_field(vm, "turnOffExtra")))}
        mods.setdefault(slot, []).append(part)
    links = {}
    for lm in _list(kit.get("linkMods")):
        if isinstance(lm, dict):
            links[model_name(lm.get("modelName"), names)] = bone_name(_field(lm, "bone")) or "chassis"
    for parts in mods.values():
        for p in parts:
            p["linked"] = [{"model": m, "bone": links.get(m, p["bone"])} for m in p["linked"]]
    stats: dict[str, list] = {}
    for sm in _list(kit.get("statMods")):
        if not isinstance(sm, dict):
            continue
        t = vmt_index(_field(sm, "type"))
        if t < 0:
            continue
        ident = _field(sm, "identifier")
        stats.setdefault(str(SCRIPT_SLOT.get(t, t)), []).append(
            {"vmt": VMT[t], "modifier": _field(sm, "modifier"), "identifier": ident if ident not in ("", None) else 0,
             "weight": int(_field(sm, "weight") or 0)})
    kn = kit.get("kitName")
    return {"name": names.get(kn, str(kn)) if isinstance(kn, int) else str(kn), "id": int(kit.get("id") or 0),
            "type": kit.get("kitType"), "mods": mods, "stats": stats,
            "slot_names": [str(x) for x in _list(kit.get("slotNames"))],
            "livery_names": [str(x) for x in _list(kit.get("liveryNames"))]}


def export_part(name: str, ctx, out_dir: Path, tex_dir: Path) -> tuple[str, dict]:
    """A mod part's high LOD (its bone's frame, Godot axes) -> mods/<name>.glb; -> (glb path or "", materials)."""
    from gta5.drawable import parse_yft
    from gta5.export import geometry_arrays, normal_map_rgba
    from gta5.gltf import ELEMENT_ARRAY_BUFFER, GltfBuilder
    from gta5.hashes import joaat
    from gta5.vehexport import _prim_attrs, material_desc, write_png
    loc = ctx.files.locate(name + ".yft") or ctx.idx.locate("yft", joaat(name))
    if loc is None:
        return "", {}
    d = parse_yft(ctx.ac.read(loc)).drawable
    lod = "high" if "high" in d.lods else next(iter(d.lods), None)
    if lod is None:
        return "", {}
    g = GltfBuilder()
    mats: dict = {}
    mat_index: dict = {}

    def lookup(tn: str):
        if d.embedded_textures is not None:
            t = d.embedded_textures.get(tn)
            if t is not None:
                return t
        for c in ctx.chain:
            td = ctx.files.ytd(c)
            if td is not None:
                t = td.get(tn)
                if t is not None:
                    return t
        return None

    def material(si: int) -> int:
        if si in mat_index:
            return mat_index[si]
        desc = material_desc(d.shaders[si])
        for slot, tn in desc.pop("tex_names", {}).items():
            if tn.lower() in ("givemechecker", "nonexistingtexture"):
                continue
            t = lookup(tn)
            if t is None:
                continue
            fn = f"{t.name.lower()}{'_n' if 'normal' in slot else ''}.png"
            if not (tex_dir / fn).is_file():
                write_png(tex_dir / fn, normal_map_rgba(t) if "normal" in slot else t.decode(0))
            desc[slot] = fn
        mname = f"mod_{name}_{si}"
        mats[mname] = desc
        mat_index[si] = g.material({"name": mname})
        return mat_index[si]

    prims = []
    for m in d.lods[lod]:
        if not m.is_visible:
            continue
        for geo in m.geometries:
            if geo.vertex_count == 0 or geo.index_count == 0:
                continue
            xf = None if m.has_skin else d.model_transform(m)
            arrs = geometry_arrays(d, xf, geo)
            attrs = _prim_attrs(g, arrs)
            idx = geo.indices.astype(np.uint32 if geo.vertex_count > 65535 else np.uint16)
            prims.append({"attributes": attrs, "indices": g.accessor(idx, target=ELEMENT_ARRAY_BUFFER),
                          "material": material(geo.shader_index), "mode": 4})
    if not prims:
        return "", {}
    mesh = g.mesh(name, prims)
    g.node({"name": name, "mesh": mesh})
    out_dir.mkdir(parents=True, exist_ok=True)
    # (read at run time with GLTFDocument, not imported: Godot's import would add a scene per part to the pack)
    (out_dir / ".gdignore").touch()
    (out_dir / f"{name}.glb").write_bytes(g.to_glb())
    return f"mods/{name}.glb", mats


class _Ctx:
    def __init__(self) -> None:
        from gta5.assets import ArchiveCache, AssetIndex
        from gta5.vehexport import VehicleFiles
        from vehicles import build_database, dlclist
        from vehicles_listing import load_listing
        self.ac = ArchiveCache()
        listing = load_listing()
        self.db, _ = build_database(self.ac, listing)
        self.files = VehicleFiles(self.ac, listing, dlclist(self.ac))
        self.idx = AssetIndex.load_or_build()
        self.names = dict(self.idx.names)
        self.chain: list[str] = []


def export_vehicle_mods(model: str, ctx: _Ctx, root: Path = ROOT, log=print) -> dict | None:
    from gta5.vehexport import texture_chain
    var = ctx.db.variations.get(model)
    vdir = root / model
    if var is None or not var.kits or not (vdir / "vehicle.json").is_file():
        return None
    vm = ctx.db.vehicles.get(model)
    ctx.chain = texture_chain(ctx.db, (vm.txd if vm else "") or model) + ["vehshare"]
    kits = []
    done: dict[str, tuple[str, dict]] = {}
    for kn in var.kits:
        kit = ctx.db.kits.get(str(kn).lower())
        if kit is None:
            continue
        kd = kit_doc(kit, ctx.names)
        for parts in kd["mods"].values():
            for p in parts:
                for ent in [p] + p["linked"]:
                    nm = ent["model"]
                    if nm not in done:
                        try:
                            done[nm] = export_part(nm, ctx, vdir / "mods", vdir / "tex")
                        except Exception as e:  # noqa: BLE001
                            log(f"  {model}: part {nm} failed: {e}")
                            done[nm] = ("", {})
                    ent["glb"], ent["materials"] = done[nm]
        kits.append(kd)
    doc = {"model": model, "kits": kits, "source": "carvariations kits -> carcols Kits (CVehicleKit); <model>_mods.rpf parts"}
    (vdir / "mods.json").write_text(json.dumps(doc, indent=1))
    n = sum(len(v) for k in kits for v in k["mods"].values())
    log(f"{model}: {len(kits)} kits, {n} parts ({sum(1 for v in done.values() if v[0])} models), "
        f"{sum(len(v) for k in kits for v in k['stats'].values())} stat mods")
    return doc


def export_palette(ctx: _Ctx, root: Path = ROOT) -> int:
    """The whole carcols colour table (SET_VEHICLE_COLOURS' indices) -> gamedata/vehicles/palette.json, entries as the
    vehicles' own "palette" (vehexport._combo_palette)."""
    out = {}
    for i, c in enumerate(ctx.db.colours):
        if c is not None and c.rgb is not None:
            out[str(i)] = {"index": i, "rgb": list(c.rgb), "name": (c.name or "").strip(), "metallic": c.metallic}
    (root / "palette.json").write_text(json.dumps(out, separators=(",", ":")))
    return len(out)


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("models", nargs="*")
    a = ap.parse_args(argv)
    ctx = _Ctx()
    print(f"palette: {export_palette(ctx)} colours -> {ROOT / 'palette.json'}")
    models = a.models or sorted(json.loads((ROOT / "index.json").read_text()))
    for m in models:
        export_vehicle_mods(m.lower(), ctx)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
