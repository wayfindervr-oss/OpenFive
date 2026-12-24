"""Weapons from the player's install (roadmap step 6, combat & police).

    _tools\\py\\Scripts\\python.exe converter\\weapons_listing.py          # file listing (cache)
    _tools\\py\\Scripts\\python.exe converter\\weapons.py survey          # parse every weapon meta file
    _tools\\py\\Scripts\\python.exe converter\\weapons.py export [--weapons WEAPON_PISTOL,...]
        -> gamedata/weapons/weapons.json (story weapons: data + model + bones), gamedata/weapons/models/<model>.glb
    _tools\\py\\Scripts\\python.exe converter\\weapons.py meta            # data fields only (models kept)

Merge order: ``common.rpf`` (base), then ``update.rpf/common`` (the title update's copy wins), then the
packs' copies in dlclist order (``update.rpf/dlc_patch/<pack>`` replaces the pack's own). A record replaces
an earlier one of the same name. The story set (``STORY``) is the base game's single-player arsenal.
Models: the weapon's ``Model`` drawable (``<model>.ydr``, the ``_hi`` variant when present) from the
newest ``weapons.rpf`` that holds it; its skeleton's named bones (``gun_muzzle``, ``gun_gripr`` ...) are
written with the weapon (the muzzle and grip points). Everything written is derived from the player's
files: gitignored.
"""

from __future__ import annotations

import argparse
import json
import sys
import time
from pathlib import Path

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parent))

from gta5.assets import ArchiveCache  # noqa: E402
from gta5.cameras import parse_scope_cameras  # noqa: E402
from gta5.drawable import parse_ydr  # noqa: E402
from gta5.export import drawable_to_gltf  # noqa: E402
from gta5.paths import REPO_ROOT  # noqa: E402
from gta5.peds import dlc_rank  # noqa: E402
from gta5.weapons import _f, parse_components_meta, parse_weapons_meta, weapon  # noqa: E402
from gta5.ytd import parse_ytd  # noqa: E402
from weapons_listing import load_listing  # noqa: E402

OUT = REPO_ROOT / "gamedata" / "weapons"
# the base game's single-player arsenal (the weapon wheel's story weapons); DLC weapons later
STORY = [
    "WEAPON_KNIFE", "WEAPON_NIGHTSTICK", "WEAPON_HAMMER", "WEAPON_BAT", "WEAPON_CROWBAR", "WEAPON_GOLFCLUB",
    "WEAPON_PISTOL", "WEAPON_COMBATPISTOL", "WEAPON_APPISTOL", "WEAPON_PISTOL50",
    "WEAPON_MICROSMG", "WEAPON_SMG", "WEAPON_ASSAULTSMG",
    "WEAPON_ASSAULTRIFLE", "WEAPON_CARBINERIFLE", "WEAPON_ADVANCEDRIFLE",
    "WEAPON_MG", "WEAPON_COMBATMG",
    "WEAPON_PUMPSHOTGUN", "WEAPON_SAWNOFFSHOTGUN", "WEAPON_ASSAULTSHOTGUN", "WEAPON_BULLPUPSHOTGUN",
    "WEAPON_STUNGUN", "WEAPON_SNIPERRIFLE", "WEAPON_HEAVYSNIPER",
    "WEAPON_GRENADELAUNCHER", "WEAPON_RPG", "WEAPON_MINIGUN",
    "WEAPON_GRENADE", "WEAPON_STICKYBOMB", "WEAPON_SMOKEGRENADE", "WEAPON_MOLOTOV",
]


def dlclist(ac: ArchiveCache) -> list[str]:
    import re
    t = ac.read(("update/update.rpf", "common/data/dlclist.xml")).decode("utf-8", "replace")
    return [m.split("/")[-2].lower() for m in re.findall(r"<Item>([^<]+)</Item>", t)]


def _order(entries: list[list], dl: list[str]) -> list[list]:
    """Base, then the title update's copy, then packs in dlclist order (dlc_patch after the pack)."""
    def key(e):
        a, p = e[0].lower(), e[1].lower()
        if a == "common.rpf":
            return (0, 0)
        if a == "update/update.rpf" and p.startswith("common/"):
            return (1, 0)
        return (2, dlc_rank(a + "/" + p, dl), 1 if "dlc_patch" in p else 0)
    return sorted(entries, key=key)


# set by gather(): SlotNavigateOrder per list (the base weapons.meta's, the packs' slots merged in by OrderNumber)
NAVIGATE_ORDER: list[list[str]] = []


def gather(ac: ArchiveCache, listing: dict, dl: list[str]) -> tuple[dict, dict, dict, list]:
    infos: dict[str, dict] = {}
    ammo: dict[str, dict] = {}
    comps: dict[str, dict] = {}
    report = []
    nav: list[dict[str, float]] = []
    metas = [e for e in listing["meta"] if e[1].lower().split("/")[-1].startswith(("weapon", "weapons"))]
    for e in _order(metas, dl):
        name = e[1].lower().split("/")[-1]
        try:
            data = ac.read((e[0], e[1]))
            if name.startswith("weaponcomponents"):
                c = parse_components_meta(data)
                comps.update(c)
                report.append((e[0], e[1], "components", len(c)))
            elif name.startswith("weapons") or name.startswith("weapon") and "animations" not in name and "archetypes" not in name:
                m = parse_weapons_meta(data)
                for li, rows in enumerate(m.navigate_order):
                    while len(nav) <= li:
                        nav.append({})
                    nav[li].update({n: o for o, n in rows})
                infos.update(m.infos)
                ammo.update(m.ammo)
                report.append((e[0], e[1], "weapons", len(m.infos), len(m.ammo)))
        except Exception as ex:  # noqa: BLE001
            report.append((e[0], e[1], "ERROR", str(ex)))
    NAVIGATE_ORDER[:] = [sorted(d, key=lambda n: (d[n], n)) for d in nav]
    return infos, ammo, comps, report


def survey() -> int:
    ac = ArchiveCache()
    listing = load_listing()
    dl = dlclist(ac)
    infos, ammo, comps, report = gather(ac, listing, dl)
    errors = [r for r in report if r[2] == "ERROR"]
    for r in errors:
        print("ERROR", r)
    missing = [w for w in STORY if w not in infos]
    no_model = [w for w in STORY if w in infos and not infos[w].get("Model")]
    print(f"{len(report)} files ({len(errors)} errors): {len(infos)} weapon infos, {len(ammo)} ammo infos, "
          f"{len(comps)} components; story set {len(STORY)}: missing {missing}, without model {no_model}")
    for w in ("WEAPON_PISTOL", "WEAPON_CARBINERIFLE", "WEAPON_PUMPSHOTGUN"):
        if w in infos:
            d = weapon(infos[w], ammo, comps)
            print(w, {k: d[k] for k in ("model", "clip_size", "damage", "time_between_shots", "range", "ammo", "ammo_max")})
    return 1 if errors or missing else 0


def _bones(d) -> dict:
    """Named bones of a weapon drawable (Godot axes: x, z, -y), in the drawable's frame."""
    out = {}
    sk = d.skeleton
    if sk is None:
        return out
    A = sk.absolute()
    for b, m in zip(sk.bones, A):
        if not b.name:
            continue
        p = np.asarray(m)[:3, 3]
        r = np.asarray(m)[:3, :3]
        fwd = r[:, 1]  # the bone's +Y (GTA forward)
        bx, bz = r[:, 0], r[:, 2]  # its +X and +Z: the full frame (effects played on a bone use its matrix)
        out[b.name] = {"pos": [float(p[0]), float(p[2]), float(-p[1])], "fwd": [float(fwd[0]), float(fwd[2]), float(-fwd[1])],
                       "x": [float(bx[0]), float(bx[2]), float(-bx[1])], "z": [float(bz[0]), float(bz[2]), float(-bz[1])]}
    return out


class PaletteBaked:
    """The default tint baked into a weapon's diffuse: the weapon palette shaders keep a grey detail in RGB and a
    palette column in alpha (u = alpha, v = the tint row of the *_Dpal texture). Colour = detail x palette[row 0, u];
    the multiply and row 0 = the default (black) tint are INFERRED from the textures (grey RGB, dark palette)."""

    def __init__(self, t, pal, row: int = 0) -> None:
        self.t, self.pal, self.row = t, pal, row
        self.name = t.name

    def decode(self, level: int = 0) -> np.ndarray:
        img = self.t.decode(level).astype(np.float32)
        p = self.pal.decode(0).astype(np.float32)  # (rows, 128, 4)
        u = np.clip((img[:, :, 3] / 255.0 * (p.shape[1] - 1) + 0.5).astype(np.int32), 0, p.shape[1] - 1)
        col = p[min(self.row, p.shape[0] - 1)][u]
        out = np.empty(img.shape, dtype=np.uint8)
        out[:, :, :3] = np.clip(img[:, :, :3] * col[:, :, :3] / 255.0 + 0.5, 0, 255)
        out[:, :, 3] = 255
        return out


class ReloadClips:
    """The game's reload length: the first-person ``reload_aim`` clip of the weapon's clip set.
    ``weaponanimations.meta`` set FirstPerson (its Fallback chain down to Default) -> the weapon's
    WeaponClipSetStreamedHash, then WeaponClipSetHash -> clip_sets.ymt (with each set's fallbackId) -> the first
    clip dictionary holding ``reload_aim`` -> its duration (s). The game plays it at AnimReloadRate."""

    SET = "FirstPerson"

    def __init__(self, ac: ArchiveCache, dlc: bool = False) -> None:
        import xml.etree.ElementTree as ET

        from chars_listing import load_listing as chars_listing  # type: ignore
        from gta5 import population as pop
        from gta5.hashes import joaat
        from gta5.meta import Pso

        self.ac, self.joaat = ac, joaat
        root = ET.fromstring(ac.read(("update/update.rpf", "common/data/ai/weaponanimations.meta")).decode("utf-8", "replace"))
        self.sets: dict[str, tuple[str, dict]] = {}
        self._merge_sets(root)
        # the revolver round: the DLC packs' weaponanimations.meta add their weapons to the sets (mpapartment's
        # WEAPON_REVOLVER in FirstPerson ...), in pack order after the title update's base file
        if dlc:
            from weapons_listing import load_listing as weapons_listing  # type: ignore
            L = weapons_listing()
            dl = dlclist(ac)
            for e in _order([e for e in L["meta"] if "weaponanimations" in e[1].lower()
                             and not (e[0] == "update/update.rpf" and e[1].lower() == "common/data/ai/weaponanimations.meta")
                             and e[0] != "common.rpf"], dl):
                try:
                    self._merge_sets(ET.fromstring(ac.read((e[0], e[1])).decode("utf-8", "replace")))
                except Exception as ex:  # noqa: BLE001
                    print("weaponanimations:", e[:2], ex)
        self.clipsets = pop.parse_clip_sets(Pso(ac.read(("update/update.rpf", "x64/data/anim/clip_sets/clip_sets.ymt"))))
        self.ycd: dict[int, tuple[str, str]] = {}
        for a, e, _v, _s in chars_listing()["ycd"]:
            self.ycd.setdefault(joaat(e.lower().rsplit("/", 1)[-1][:-4]), (a, e))
        self._dicts: dict = {}

    def _merge_sets(self, root) -> None:
        sets = root.find("WeaponAnimationsSets")
        for it in (sets if sets is not None else []):
            wa = it.find("WeaponAnimations")
            w = {x.get("key"): {c.tag: (c.text or "").strip() for c in x} for x in (wa if wa is not None else [])}
            key = it.get("key")
            fb, have = self.sets.get(key, ("", {}))
            have = dict(have)
            have.update(w)
            self.sets[key] = (it.findtext("Fallback") or fb, have)

    def _dicts_of(self, h: int):
        """The clip dictionaries a clip set hash reads, its fallbacks after it; a set not in clip_sets.ymt (the DLC
        packs' sets) reads the dictionary of the same name."""
        if h and h not in self.clipsets:
            loc = self.ycd.get(h)
            if loc:
                yield loc
            return
        hops = 0
        while h and h in self.clipsets and hops < 16:
            loc = self.ycd.get(self.clipsets[h].dictionary)
            if loc:
                yield loc
            h, hops = self.clipsets[h].fallback, hops + 1

    def find_all(self, weapon: str, names: tuple[str, ...], sets: tuple[str, ...] = ("FirstPerson", "Default"),
                 keys: tuple[str, ...] = ("WeaponClipSetHash", "WeaponClipSetStreamedHash")):
        """Combat round 6: every clip of ``names`` in the weapon's clip sets, in search order (each set in ``sets``
        with its Fallback chain, each name, each clip-set key, each clip set's fallbacks): (Clip, "dict/clip")."""
        from gta5.ycd import parse_ycd

        seen_clips = set()
        for set_ in sets:
            s, seen = set_, set()
            while s and s not in seen:
                seen.add(s)
                fb, w = self.sets.get(s, ("", {}))
                if w.get(weapon, {}).get("WeaponClipSetHash"):
                    break
                s = fb
            ent = self.sets[s][1][weapon] if s in self.sets and weapon in self.sets[s][1] else {}
            for name in names:
                for key in keys:
                    c = ent.get(key, "")
                    for loc in self._dicts_of(self.joaat(c.lower()) if c else 0):
                        if loc not in self._dicts:
                            self._dicts[loc] = parse_ycd(self.ac.read(loc))
                        cl = self._dicts[loc].clip(name)
                        src = loc[1].rsplit("/", 1)[-1][:-4] + "/" + name
                        if cl is not None and src not in seen_clips:
                            seen_clips.add(src)
                            yield cl, src

    def clip(self, weapon: str, name: str = "reload_aim",
             keys: tuple[str, ...] = ("WeaponClipSetStreamedHash", "WeaponClipSetHash")) -> dict | None:
        from gta5.ycd import parse_ycd

        s, seen = self.SET, set()
        while s and s not in seen:
            seen.add(s)
            fb, w = self.sets.get(s, ("", {}))
            if w.get(weapon, {}).get("WeaponClipSetHash"):
                break
            s = fb
        ent = self.sets[s][1][weapon] if s in self.sets and weapon in self.sets[s][1] else {}
        for key in keys:
            c = ent.get(key, "")
            for loc in self._dicts_of(self.joaat(c.lower()) if c else 0):
                if loc not in self._dicts:
                    self._dicts[loc] = parse_ycd(self.ac.read(loc))
                cl = self._dicts[loc].clip(name)
                if cl is not None:
                    return {"set": s, "clip_set": c, "dict": loc[1].rsplit("/", 1)[-1][:-4], "clip": name,
                            "duration": round(float(cl.duration), 4)}
        return None


def part_clips(rc: ReloadClips, weapon: str, sk) -> dict:
    """Combat round 6 (gta5/weapon_parts.py): the weapon's own clips' moving-bone tracks, keyed fire / dryfire /
    reload / reload_empty / idle; {} when the weapon has none."""
    from gta5.weapon_parts import CLIPS, SET_ORDER, clip_tracks, tracks_json

    out = {}
    if sk is None:
        return out
    for key, names in CLIPS.items():
        # the first clip in the search order (SET_ORDER: the weapon's own set before the shared fallbacks)
        for cl, src in rc.find_all(weapon, names, SET_ORDER[key]):
            dur, fps, tracks, anchored = clip_tracks(cl, sk)
            if tracks:
                out[key] = tracks_json(dur, fps, tracks, src, anchored)
            break
    return out


def _export_model(ac: ArchiveCache, by_file: dict, dl: list[str], model: str, hi: bool, extra_txd: str = "",
                  skin: bool = False, out: Path | None = None) -> dict | None:
    """A weapon or component drawable -> gamedata/weapons/models/<model>.glb (palette tint baked); the record's
    glb / drawable_source / bones / bb / missing_textures. The Quest set: the standard drawable and textures
    (the PC "_hi" / "+hi" variants with --hi). ``extra_txd``: a second dictionary searched (the weapon's own,
    for components)."""
    src = (_newest(by_file.get(f"{model}_hi.ydr", []), dl) if hi else None) or _newest(by_file.get(f"{model}.ydr", []), dl)
    if src is None:
        return None
    d = parse_ydr(ac.read((src[0], src[1])))
    txds = [t for t in ((f"{model}+hi.ytd",) if hi else ()) + (f"{model}.ytd",) + ((extra_txd,) if extra_txd else ())
            if t in by_file]
    tds = [parse_ytd(ac.read(tuple(_newest(by_file[t], dl)[:2]))) for t in txds]

    def raw(tex: str):
        if d.embedded_textures is not None and d.embedded_textures.get(tex) is not None:
            return d.embedded_textures.get(tex)
        for td in tds:
            t = td.get(tex)
            if t is not None:
                return t
        return None

    # weapon_*_palette shaders: the diffuse alpha indexes a column of TextureSamplerDiffPal
    pals = {s.textures()["DiffuseSampler"].lower(): s.textures()["TextureSamplerDiffPal"]
            for s in d.shaders if "palette" in s.name and "TextureSamplerDiffPal" in s.textures()
            and "DiffuseSampler" in s.textures()}

    def lookup(tex: str):
        # the palette shaders' diffuse goes out raw (grey detail, palette column in alpha): WeaponMaterials looks
        # the tint row up at run time (the shop's tints), from the palette the material's extras carry
        return raw(tex)

    # skin: the weapon's own skeleton kept (combat round 6: the moving parts; gta5/weapon_parts.py)
    g, rep = drawable_to_gltf(d, lookup, lod="high", name=model, material_extras=_spec_extras, skin=skin)
    ((out or OUT) / "models" / f"{model}.glb").write_bytes(g.to_glb())
    return {"glb": f"models/{model}.glb", "drawable_source": [src[0], src[1]] + txds, "bones": _bones(d),
            "bb": [list(d.bb_min), list(d.bb_max)], "missing_textures": sorted(set(rep.textures_missing)),
            "skinned": bool(g.doc.get("skins")), "_skeleton": d.skeleton}


def _spec_extras(g, sh, lookup) -> dict:
    """The weapon shaders' specular (weapon_normal_spec_detail_palette, normal_spec_decal ...): SpecSampler as its
    own image, specularIntensityMult / specularFalloffMult / specularFresnel / bumpiness / specMapIntMask, as the
    material's glTF extras "qc_spec" (HeldWeapon builds the weapon material from them; scripts/combat/
    weapon_materials.gd). Without it every weapon drew at the exporter's flat roughness 0.75: the black guns read
    khaki-grey from the broad reflection of the ground."""
    from gta5.export import _png

    texs = sh.textures()
    out: dict = {}
    # headset round 11-02: the emissive shaders' emissiveMultiplier (weapon_emissivestrong_alpha: 8.0 on every scope's
    # reticle), "qc_emissive": the reflex / scope reticle is drawn at diffuse x this (WeaponScope), as the game's HDR
    em = sh.param("emissiveMultiplier") if "emissive" in sh.name.lower() else None
    if em is not None and em.values is not None and len(em.values):
        out["qc_emissive"] = float(em.values[0][0])
    if "TextureSamplerDiffPal" in texs and "DiffuseSampler" in texs:
        # weapon_*_palette: the diffuse alpha indexes a column of the palette (one row per tint: 0..7 the game's
        # eight tints, 30/31 liveries); the colour is detail x palette[row, column] (the multiply INFERRED)
        pt = lookup(texs["TextureSamplerDiffPal"])
        if pt is not None:
            pi = g.image_png(f"pal:{pt.name}", _png(pt.decode(0)), pt.name)
            out["qc_palette"] = {"texture": pi}
    if "SpecSampler" not in texs:
        return out
    t = lookup(texs["SpecSampler"])
    if t is None:
        return out
    ti = g.image_png(f"spec:{t.name}", _png(t.decode(0)), t.name)
    p = {q.name: (q.values[0].tolist() if q.values is not None else None) for q in sh.params if q.type}

    def f(name: str, default: float) -> float:
        v = p.get(name)
        return float(v[0]) if v else default

    mask = p.get("specMapIntMask") or [1.0, 0.0, 0.0, 0.0]
    out["qc_spec"] = {"texture": ti, "intensity": f("specularIntensityMult", 1.0), "falloff": f("specularFalloffMult", 40.0),
                      "fresnel": f("specularFresnel", 0.75), "bumpiness": f("bumpiness", 1.0),
                      "mask": [float(x) for x in mask[:3]]}
    return out


def _newest(entries: list[list], dl: list[str]) -> list | None:
    if not entries:
        return None
    return sorted(entries, key=lambda e: dlc_rank(e[0].lower(), dl))[-1]


def export(names: list[str], hi: bool = False, delta: Path | None = None) -> int:
    """``delta``: a delta directory (the revolver round: build/weapons_revolver) instead of gamedata/weapons: only the
    named weapons and their components into <delta>/weapons_delta_<name>.json (name: the directory's without "weapons_") (+ their models in <delta>/models and the
    DLC shop items, shop_weapon.meta, as "shop"); gamedata/weapons/weapons.json is left as it is."""
    out_dir = delta or OUT
    ac = ArchiveCache()
    # (a delta rebuilds the listing, ~2 s: it needs the DLC weapon files, weapon*.meta, which a cache written by an
    # older pattern lacks)
    listing = load_listing(rebuild=delta is not None)
    dl = dlclist(ac)
    infos, ammo, comps, _ = gather(ac, listing, dl)
    by_file: dict[str, list[list]] = {}
    for e in listing["models"]:
        by_file.setdefault(e[1].lower().split("/")[-1], []).append(e)
    (out_dir / "models").mkdir(parents=True, exist_ok=True)
    doc = {"weapons": {}, "components": {}, "source": "weapons.meta (title update + packs), weapons.rpf"}
    t0 = time.time()
    rc: ReloadClips | None = None
    for w in names:
        if w not in infos:
            print("missing", w)
            continue
        rec = weapon(infos[w], ammo, comps)
        firearm = rec.get("group") not in ("GROUP_MELEE", "GROUP_THROWN", "GROUP_UNARMED", "")
        if rec.get("clip_size", 0) > 0 and firearm:
            rc = rc or ReloadClips(ac, dlc=delta is not None)
            rec["reload_clip"] = rc.clip(w)
        model = rec["model"]
        if model:
            m = _export_model(ac, by_file, dl, model, hi, skin=firearm, out=out_dir)
            if m is None:
                print(w, "no drawable", model)
            else:
                sk = m.pop("_skeleton", None)
                rec.update(m)
                if firearm:
                    rc = rc or ReloadClips(ac, dlc=delta is not None)
                    rec["parts"] = part_clips(rc, w, sk)
        # the weapon's own components (weaponcomponents.meta) with their models: default clip, scope ...
        for c in rec.get("components", []):
            cn = c["name"]
            if cn in doc["components"] or cn not in comps:
                continue
            crec = {k: v for k, v in comps[cn].items()}
            cm = str(crec.get("Model", "")).lower()
            if cm and crec.get("CreateObject", True):
                m = _export_model(ac, by_file, dl, cm, hi, extra_txd=f"{model}.ytd", out=out_dir)
                if m is not None:
                    m.pop("_skeleton", None)
                    crec.update(m)
            doc["components"][cn] = crec
        doc["weapons"][w] = rec
        print(f"{w}: {model} clip {rec['clip_size']} dmg {rec['damage']} tbs {rec['time_between_shots']} "
              f"bones {len(rec.get('bones', {}))} reload {(rec.get('reload_clip') or {}).get('duration')} "
              f"{'' if rec.get('glb') else '(no model)'}")
    if delta is not None:
        scope_cameras(ac, doc["components"])
        doc["source"] = "weapons delta: " + ", ".join(doc["weapons"]) + " (DLC metas, weapons.rpf)"
        doc["shop"] = {w: v for w, v in shop_items(ac, listing, dl).items() if w in doc["weapons"]}
        # the weapons' own text (their DLC pack's: the name, the descriptions, the components' names)
        import re as _re
        packs = set()
        for r in doc["weapons"].values():
            for part in (r.get("drawable_source") or [""])[:1]:
                m = _re.search(r"(?:dlcpacks|dlc_patch)/([a-z0-9_]+)", part.lower())
                if m:
                    packs.add(m.group(1))
        labels = []
        for w, r in doc["weapons"].items():
            hn = str(r.get("human_name", ""))
            labels += [hn, hn + "_DESC", str(doc["shop"].get(w, {}).get("label", ""))]
        for c in doc["components"].values():
            labels += [str(c.get("LocName", "")), str(c.get("LocDesc", ""))]
        doc["text"] = delta_text(packs, labels) if packs else {}
        print("text:", len(doc["text"]), "labels from", sorted(packs))
        delta.mkdir(parents=True, exist_ok=True)
        (delta / f"weapons_delta_{delta.name.removeprefix('weapons_')}.json").write_text(json.dumps(doc, indent=1))
        print(f"{len(doc['weapons'])} weapons -> {delta} ({time.time() - t0:.0f} s)")
        return 0
    doc["slot_navigate_order"] = NAVIGATE_ORDER
    doc["explosions"] = explosions(ac, list(doc["weapons"].values()))
    scope_cameras(ac, doc["components"])
    OUT.mkdir(parents=True, exist_ok=True)
    (OUT / "weapons.json").write_text(json.dumps(doc, indent=1))
    print(f"{len(doc['weapons'])} weapons -> {OUT} ({time.time() - t0:.0f} s)")
    return 0


def parse_shop_weapon_meta(text: str) -> dict[str, dict]:
    """A DLC shop_weapon.meta (WEAPON_SHOP_INFO_METADATA_FILE): weapon -> {price, ammo_price, lock, label,
    components: {component: price}}. ``lock`` is the item's content lock (lockHash, e.g. CU_WEP_REVOLVER)."""
    import xml.etree.ElementTree as ET

    out: dict[str, dict] = {}
    root = ET.fromstring(text)
    items = root.find("weaponShopItems")
    for it in (items if items is not None else []):
        name = (it.findtext("nameHash") or "").strip()
        if not name:
            continue

        def val(tag: str) -> int:
            e = it.find(tag)
            return int(float(e.get("value", "0"))) if e is not None else 0

        comps = {}
        wc = it.find("weaponComponents")
        for c in (wc if wc is not None else []):
            cn = (c.findtext("componentName") or "").strip()
            ce = c.find("cost")
            if cn:
                comps[cn] = int(float(ce.get("value", "0"))) if ce is not None else 0
        out[name] = {"price": val("cost"), "ammo_price": val("ammoCost"), "lock": (it.findtext("lockHash") or "").strip(),
                     "label": (it.findtext("textLabel") or "").strip(), "components": comps}
    return out


def shop_items(ac: ArchiveCache, listing: dict, dl: list[str]) -> dict[str, dict]:
    """Every pack's shop_weapon.meta merged in pack order (a later pack's item replaces an earlier one)."""
    out: dict[str, dict] = {}
    metas = [e for e in listing["meta"] if e[1].lower().split("/")[-1].startswith("shop_weapon")]
    for e in _order(metas, dl):
        try:
            out.update(parse_shop_weapon_meta(ac.read((e[0], e[1])).decode("utf-8", "replace")))
        except Exception as ex:  # noqa: BLE001
            print("shop_weapon:", e[:2], ex)
    return out


def delta_text(packs: set[str], labels: list[str], language: str = "american") -> dict[str, str]:
    """The labels' text (``<joaat hex>`` -> string) from the given DLC packs' ``<language>dlc.rpf`` global table: a
    DLC weapon's name and descriptions live in its own (multiplayer) pack, which the story text db leaves out."""
    from gta5.gfx_text import parse_gxt2
    from gta5.hashes import joaat
    from gta5.keys import load_keys
    from gta5.paths import gta5_dir
    from gta5.rpf import RpfArchive, find_install_rpfs, walk

    want = {joaat(x.lower()): x for x in labels if x}
    out: dict[str, str] = {}
    keys = load_keys()
    root = gta5_dir()
    for p in find_install_rpfs(root):
        rel = str(p.relative_to(root)).replace("\\", "/")
        rl = rel.lower()
        if not any(f"dlcpacks/{k}/" in rl or f"dlc_patch/{k}" in rl for k in packs) and not rl.startswith("update/update"):
            continue
        with RpfArchive.open(str(p), keys, display_path=rel) as a:
            for sub in walk(a, on_error=lambda *_: None):
                sp = sub.path.lower()
                if sp.rsplit("/", 1)[-1] != f"{language}dlc.rpf" or not any(k in sp for k in packs):
                    continue
                for e in sub.files():
                    if e.ext != "gxt2" or e.name.lower() != "global.gxt2":
                        continue
                    for h, s in parse_gxt2(sub.read(e)).items():
                        if h in want:
                            out[f"{h:08x}"] = s
    return out


def explosions(ac: ArchiveCache, recs: list[dict]) -> dict:
    """The explosion tags the exported thrown weapons use: explosion.ymt fields + their explosionfx.dat row."""
    from gta5.explosions import parse_explosion_ymt, parse_explosionfx
    fx = parse_explosionfx(ac.read(("update/update.rpf", "common/data/effects/explosionfx.dat")).decode("utf-8", "replace"))
    tags = parse_explosion_ymt(ac.read(("update/update.rpf", "x64/data/metadata/explosion.ymt")), list(fx))
    out = {}
    for r in recs:
        t = (r.get("thrown") or {}).get("explosion", "")
        if t and t in tags:
            out[t] = dict(tags[t], vfx=fx.get(tags[t]["vfxTagHashName"], {}))
    # combat round 4: a vehicle blowing up (scripts/combat/vehicle_hits.gd); the cheats round: the explosive ammo /
    # melee cheats' explosion (scripts/combat/cheat_ammo.gd)
    for t in VEHICLE_EXPLOSIONS + CHEAT_EXPLOSIONS:
        if t in tags:
            out[t] = dict(tags[t], vfx=fx.get(tags[t]["vfxTagHashName"], {}))
    return out


def scope_cameras(ac: ArchiveCache, components: dict) -> None:
    """combat round 5: each scope component's aim camera zoom (cameras.ymt BaseFov, the zoom helper's MinFov /
    MaxFov) as "camera" (scripts/combat/weapon_scope.gd)."""
    names = sorted({str(c.get("CameraHash", "")) for c in components.values()
                    if c.get("_type") == "CWeaponComponentScopeInfo" and c.get("CameraHash")})
    if not names:
        return
    cams = parse_scope_cameras(ac.read(("update/update.rpf", "x64/data/metadata/cameras.ymt")), names)
    for c in components.values():
        f = cams.get(str(c.get("CameraHash", "")))
        if f:
            c["camera"] = f
    print("scope cameras:", cams)


## the explosion tags of the vehicles' own deaths (a car, a bike, a truck, the petrol tank)
VEHICLE_EXPLOSIONS = ["EXP_TAG_CAR", "EXP_TAG_BIKE", "EXP_TAG_TRUCK", "EXP_TAG_PETROL_TANK", "EXP_TAG_BOAT",
                      "EXP_TAG_PLANE", "EXP_TAG_HELI"]
## the cheats round: the bullet-sized explosion of the explosive ammo and explosive melee cheats (INFERRED tag)
CHEAT_EXPLOSIONS = ["EXP_TAG_BULLET"]


def update_meta() -> int:
    """Re-reads the metas and refreshes every exported weapon's data fields in weapons.json in place (models,
    bones and reload clips kept): for data-only changes without re-exporting the models."""
    ac = ArchiveCache()
    infos, ammo, comps, _ = gather(ac, load_listing(), dlclist(ac))
    path = OUT / "weapons.json"
    doc = json.loads(path.read_text())
    for w, rec in doc["weapons"].items():
        if w in infos:
            rec.update(weapon(infos[w], ammo, comps))
    doc["slot_navigate_order"] = NAVIGATE_ORDER
    doc["explosions"] = explosions(ac, list(doc["weapons"].values()))
    for cn, crec in doc.get("components", {}).items():
        if cn in comps:
            crec.update({k: v for k, v in comps[cn].items()})
    scope_cameras(ac, doc.get("components", {}))
    path.write_text(json.dumps(doc, indent=1))
    print(f"{len(doc['weapons'])} weapons updated, navigate order lists {len(NAVIGATE_ORDER)}")
    return 0


def _tag(name: object) -> str:
    s = str(name or "")
    return "" if s in ("", "DONTCARE", "NONE") else "EXP_TAG_" + s


def vehicle_weapon(info: dict, ammo: dict[str, dict]) -> dict:
    """Vehicle weapons round (11-07): a VEHICLE_WEAPON_* CWeaponInfo -> the fields the runtime fires it with
    (scripts/vehicles/vehicle_weapons.gd): weapon()'s plus the vehicle ones, and the projectile (CAmmoProjectileInfo /
    CAmmoRocketInfo: speed, life, gravity, drag, homing rates, the explosion per what it hits, the trail)."""
    rec = weapon(info, ammo, {})
    am_name = rec["ammo"]
    am = ammo.get(am_name, {})
    ex = info.get("Explosion") or {}
    rec.update({
        "explosion": _tag(ex.get("Default")),          # an instant-hit weapon's explosion at the hit (the Lazer's cannon)
        "alternate_wait": _f(info, "AlternateWaitTime", -1.0),   # the a / b muzzles' alternation (s)
        "vehicle_reload_time": _f(info, "VehicleReloadTime", -1.0),
        "bullet_direction_offset": _f(info, "BulletDirectionOffsetInDegrees"),
        "spin_up": _f(info, "SpinUpTime"), "spin": _f(info, "SpinTime"), "spin_down": _f(info, "SpinDownTime"),
        "projectile_force": _f(info, "ProjectileForce"),
        "vehicle_data": info.get("VehicleWeaponHash", ""),
        "rumble": [_f(info, "RumbleDuration"), _f(info, "RumbleIntensity")],
    })
    proj: dict = {}
    if am.get("_type") in ("CAmmoProjectileInfo", "CAmmoRocketInfo"):
        aex = am.get("Explosion") or {}
        proj = {
            "type": am["_type"], "model": str(am.get("Model", "")).lower(),
            "flags": str(am.get("AmmoFlags", "")).split(), "projectile_flags": str(am.get("ProjectileFlags", "")).split(),
            "life_time": _f(am, "LifeTime", -1.0), "launch_speed": _f(am, "LaunchSpeed"),
            "separation_time": _f(am, "SeparationTime"), "time_to_reach_target": _f(am, "TimeToReachTarget"),
            "gravity_factor": _f(am, "GravityFactor", 1.0), "damping": _f(am, "Damping"),
            "explosion": {k: _tag(aex.get(k)) for k in ("Default", "HitCar", "HitTruck", "HitBike", "HitBoat", "HitPlane")},
            "trail_fx": am.get("TrailFx", ""), "disturb_fx": am.get("DisturbFxDefault", ""),
            "forward_drag": _f(am, "ForwardDragCoeff"), "side_drag": _f(am, "SideDragCoeff"),
            "time_before_homing": _f(am, "TimeBeforeHoming", -1.0), "proximity_radius": _f(am, "ProximityRadius"),
            "pitch_rate": _f(am, "PitchChangeRate"), "yaw_rate": _f(am, "YawChangeRate"), "roll_rate": _f(am, "RollChangeRate"),
        }
    rec["projectile"] = proj
    return rec


def vehicle_slots(veh_dir: Path) -> dict[str, list[dict]]:
    """The exported vehicles' weapon slots (handling.meta CVehicleWeaponHandlingData uWeaponHash / WeaponSeats /
    turret limits), from their vehicle.json: model -> [{slot, weapon, seat}] (+ "turret")."""
    out: dict[str, list[dict]] = {}
    for vj in sorted(veh_dir.glob("*/vehicle.json")):
        try:
            d = json.loads(vj.read_text())
        except (OSError, ValueError):
            continue
        for s in (d.get("handling") or {}).get("sub", []) or []:
            if s.get("type") != "CVehicleWeaponHandlingData":
                continue
            hashes = s.get("uWeaponHash") or []
            seats = s.get("WeaponSeats") or []
            rows = [{"slot": i, "weapon": str(w), "seat": int(seats[i]) if i < len(seats) else 0}
                    for i, w in enumerate(hashes) if str(w)]
            if rows:
                out[vj.parent.name] = rows
                turret = {k: s.get(k) for k in ("fTurretSpeed", "fTurretPitchMin", "fTurretPitchMax",
                                                 "fTurretPitchForwardMin") if k in s}
                if turret:
                    out[vj.parent.name].append({"turret": turret})
    return out


def export_vehicle_weapons() -> int:
    """vehicle_weapons.json: every weapon an exported vehicle's handling names, its explosions (explosion.ymt +
    explosionfx.dat, as the thrown weapons'), and the vehicles' slots."""
    ac = ArchiveCache()
    infos, ammo, _, _ = gather(ac, load_listing(), dlclist(ac))
    slots = vehicle_slots(REPO_ROOT / "gamedata" / "vehicles")
    names = sorted({r["weapon"] for rows in slots.values() for r in rows if "weapon" in r})
    doc: dict = {"weapons": {}, "vehicles": slots, "source": "weapons.meta (title update + packs), handling.meta"}
    for n in names:
        if n not in infos:
            print("missing", n)
            continue
        doc["weapons"][n] = vehicle_weapon(infos[n], ammo)
    from gta5.explosions import parse_explosion_ymt, parse_explosionfx
    fx = parse_explosionfx(ac.read(("update/update.rpf", "common/data/effects/explosionfx.dat")).decode("utf-8", "replace"))
    tags = parse_explosion_ymt(ac.read(("update/update.rpf", "x64/data/metadata/explosion.ymt")), list(fx))
    want = {r["explosion"] for r in doc["weapons"].values()} | {
        t for r in doc["weapons"].values() for t in ((r.get("projectile") or {}).get("explosion") or {}).values()}
    doc["explosions"] = {t: dict(tags[t], vfx=fx.get(tags[t]["vfxTagHashName"], {})) for t in sorted(want - {""}) if t in tags}
    OUT.mkdir(parents=True, exist_ok=True)
    (OUT / "vehicle_weapons.json").write_text(json.dumps(doc, indent=1))
    for n, r in doc["weapons"].items():
        p = r.get("projectile") or {}
        print(f"{n}: {r['fire_type']} dmg {r['damage']} tbs {r['time_between_shots']} range {r['range']} "
              f"{'proj ' + str(p.get('launch_speed')) + ' ' + str(p.get('explosion', {}).get('Default')) if p else ''}")
    print(f"{len(doc['weapons'])} vehicle weapons, {len(slots)} armed vehicles, {len(doc['explosions'])} explosion tags")
    return 0


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("cmd", choices=("survey", "export", "meta", "vehicles"))
    ap.add_argument("--weapons", default=",".join(STORY))
    ap.add_argument("--hi", action="store_true", help="the PC high-detail drawables / textures")
    ap.add_argument("--delta", default="", help="export only --weapons into this delta directory (weapons_delta_<name>.json + models)")
    a = ap.parse_args()
    if a.cmd == "survey":
        return survey()
    if a.cmd == "meta":
        return update_meta()
    if a.cmd == "vehicles":
        return export_vehicle_weapons()
    return export([w.strip().upper() for w in a.weapons.split(",") if w.strip()], a.hi, Path(a.delta) if a.delta else None)


if __name__ == "__main__":
    raise SystemExit(main())
