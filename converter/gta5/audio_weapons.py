"""Weapon and world SFX (combat round 1, audio round 13) -> ``gamedata/weapons/audio/`` (waves) +
``gamedata/weapons/weapon_audio.json`` (+ the dat54 graphs in ``weapon_sounds.json``).

Everything lands in the weapons pack (about 250 MB), never in the 8 GB audio pack: the round-13 sounds
(impacts, casings, crashes) are new waves, and the weapons pack is the small one to rebuild.

Weapons. weapons.meta ``Audio`` (``AUDIO_ITEM_PISTOL``) -> dat151 ``ItemAudioSettings`` (fallback + per
category: ``player`` first, the second category is the peds') -> dat151 type 17 ``WeaponSettings``, read
by position. The field order is CodeWalker's public RelFile.cs (Dat151Weapon), checked here against the
item types every slot resolves to (sound / SoundSet / int / float) over all 57 items:

    8 FireSound  12 SuppressedFireSound  16 AutoSound  20 ReportSound  24 f32 ReportVolumeDelta (dB)
    28 u32 ReportPredelayDelta (ms)  32 f32 TailEnergyValue  36 EchoSound  40 SuppressedEchoSound
    44 ShellCasingSound  48 SwipeSound  52 GeneralStrikeSound  56 PedStrikeSound  60 HeftSound
    64 PutDownSound  68 RattleSound  72 RattleLandSound  76 PickupSound  80 i32 ShellCasing (material
    casing slot)  84 SafetyOn  88 SafetyOff  92 SpecialWeaponSoundSet  96 BankSound  100 InteriorShotSound
    104 ReloadSounds (SoundSet)  108 IntoCoverSound  112 OutOfCoverSound ...

AutoSound is a RetriggeredOverlappedSound: its start / retrigger / stop children are exported by name
(the runtime fires start on the first shot of a burst, retrigger per shot, stop on release).

Reloads: the weapon's own first-person reload clip (``w_<reload_aim>`` beside the ped's ``reload_aim`` in
the clip dictionary of weapons.json reload_clip) carries audio tags (crTag name 0xB80C6AE8, attribute
0x1B60404D = the event): event hash = the script name of an entry of the WeaponSettings ReloadSounds
SoundSet, at the tag's phase. Both the normal and the ``_empty`` (slide locked) clips are exported.

World. Per materials.dat row's CollisionMaterialSettings (am_base_<name>, else am_base_default): the 16
impact slots in CodeWalker's order (HardImpact, SolidImpact, SoftImpact, ScrapeSound, PedScrapeSound,
BreakSound, DestroySound, SettleSound, BulletImpactSound, AutomaticBulletImpactSound,
ShotgunBulletImpactSound, BigVehicleImpactSound, PedPunch, PedKick, MediumIntensity, HighIntensity), and
the blob's eight shell casing sounds (v30..v37, audio_world.py: SequentialSounds, indexed by
WeaponSettings ShellCasing). Named sounds found by joaat of their names (INFERRED usage, see FORMATS
"Audio round 13"): BULLET_BYS_SOUNDSET (whizz-bys), <class>_DRY_FIRE_MASTER (empty trigger),
GLASS_SMASH, SPEED_WIND_MASTER.

Vehicles. Per exported car (gamedata/audio/engines.json): CarAudioSettings doors / boot / handbrake /
jump land and its VehicleCollisionSettings (dat151 type 1), field order CodeWalker's
Dat151VehicleCollisionSettings checked by item types: 12 SmallScrapeImpact 16 SlowScrapeImpact
20 SlowScrapeLoop 24 RollSound 28 VehOnVehCrashSound 32 HighImpactSweetenerSound 36 f32
SweetenerImpactThreshold 40..84 twelve curves 88..108 fake impact floats 112 / 116 curves
120 VehicleMaterialSettings (CollisionMaterialSettings) 124 DeformationSound 128 ImpactDebris
132 GlassDebris 136 PostImpactDebris 140 / 144 ped collision min / max 148 / 152 collision min / max
156 / 160 vehicle collision min / max 164 vehicle sweetener threshold 168 / 172 scrape min / max
176 / 180 damage min / max 184 TrainImpact 188 TrainImpactLoop 192 WaveImpactLoop 196 FragMaterial
200 WheelFragMaterial.

    python converter/gta5/audio_weapons.py [AUDIO_ITEM_PISTOL ...]   (default: every exported weapon's item)
"""

from __future__ import annotations

import json
import struct
import sys
from pathlib import Path

if __package__ in (None, ""):
    sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
    __package__ = "gta5"

from . import audio_rel as R  # noqa: E402
from .audio_ambient import _sound_subset  # noqa: E402
from .audio_export import Exporter  # noqa: E402
from .audio_index import BASE_RELS, load_game_audio  # noqa: E402
from .hashes import joaat  # noqa: E402
from .paths import REPO_ROOT  # noqa: E402

NULL = 0xE38FCF16
OUT = REPO_ROOT / "gamedata" / "weapons"

# WeaponSettings (dat151 type 17): sound slots and value slots by byte offset (see the docstring)
SLOTS = {"fire": 8, "fire_suppressed": 12, "auto": 16, "report": 20, "echo": 36, "echo_suppressed": 40,
         "shell_casing_sound": 44, "rattle": 68, "rattle_land": 72, "interior_shot": 100}
VALUES = {"report_volume_delta": (24, "<f"), "report_predelay_delta": (28, "<I"), "tail_energy": (32, "<f"),
          "shell_casing": (80, "<i")}
RELOAD_SET = 104
AUDIO_TAG, AUDIO_TAG_EVENT = 0xB80C6AE8, 0x1B60404D

MATERIAL_IMPACTS = ["hard", "solid", "soft", "scrape", "ped_scrape", "break", "destroy", "settle", "bullet",
                    "bullet_auto", "bullet_shotgun", "big_vehicle", "ped_punch", "ped_kick", "medium", "high"]
SHELL_SLOTS = range(30, 38)          # CollisionMaterialSettings blob v30..v37 (audio_world.py)
VC_SOUNDS = {"small_scrape_impact": 12, "slow_scrape_impact": 16, "slow_scrape_loop": 20, "roll": 24,
             "veh_on_veh_crash": 28, "sweetener": 32, "deformation": 124, "impact_debris": 128,
             "glass_debris": 132, "post_impact_debris": 136}
VC_FLOATS = {"sweetener_threshold": 36, "ped_collision": (140, 144), "collision": (148, 152),
             "vehicle_collision": (156, 160), "vehicle_sweetener_threshold": 164, "scrape": (168, 172),
             "damage": (176, 180)}
VC_MATERIAL = 120
CAR_SOUNDS = ("door_open", "door_close", "boot_open", "boot_close", "handbrake", "jump_land", "damaged_jump_land")
DRY_FIRE = ["gun", "pistol", "rifle", "shotgun", "smg", "sniper", "mg", "heavy", "rpg", "minigun", "lmg"]
NAMED = ["glass_smash", "speed_wind_master"]
EXPLOSION_TAGS_EXTRA = ["EXP_TAG_CAR", "EXP_TAG_BIKE", "EXP_TAG_TRUCK", "EXP_TAG_PLANE", "EXP_TAG_BOAT",
                        "EXP_TAG_PETROL_PUMP", "EXP_TAG_ROCKET", "EXP_TAG_GRENADELAUNCHER", "EXP_TAG_BARREL",
                        "EXP_TAG_PROPANE"]

MELEE = ["MELEE_COMBAT_JAB", "MELEE_COMBAT_HOOK", "MELEE_COMBAT_KICK", "MELEE_COMBAT_KNIFE", "MELEE_COMBAT_WOODEN_BAT"]
FRONTEND = {"HUD_FRONTEND_DEFAULT_SOUNDSET": ["DPAD_WEAPON_SCROLL", "NAV_UP_DOWN", "SELECT", "BACK", "ERROR"],
            # the death / arrest flow (respawn_controller.ysc: PLAY_SOUND_FRONTEND names in its sound sets)
            "WastedSounds": ["ScreenFlash", "Bed", "TextHit"], "BustedSounds": ["ScreenFlash", "Bed", "TextHit"],
            "RESPAWN_SOUNDSET": ["Whoosh", "Hit"]}


SIREN_NAMES = {joaat(n): n for n in ("slow", "fast", "warning", "horn", "horn_fast", "horn_slow", "blip")}


def read_weapon_settings(raw: bytes, resolves) -> dict:
    """One WeaponSettings record (raw dat151 bytes) -> {slot: sound hash hex or "", value: number}.
    ``resolves(h)`` says whether a hash is a sound of the loaded tables."""
    rec: dict = {}
    for k, off in SLOTS.items():
        h = struct.unpack_from("<I", raw, off)[0] if off + 4 <= len(raw) else 0
        rec[k] = f"{h:08x}" if h and h != NULL and resolves(h) else ""
    for k, (off, fmt) in VALUES.items():
        v = struct.unpack_from(fmt, raw, off)[0] if off + 4 <= len(raw) else 0
        rec[k] = round(v, 4) if isinstance(v, float) else v
    rs = struct.unpack_from("<I", raw, RELOAD_SET)[0] if RELOAD_SET + 4 <= len(raw) else 0
    rec["reload_set"] = f"{rs:08x}" if rs and rs != NULL else ""
    return rec


def read_vehicle_collisions(raw: bytes, resolves) -> dict:
    """VehicleCollisionSettings (dat151 type 1) -> sounds by role, the impulse / speed ranges, the material."""
    def u(off: int) -> int:
        return struct.unpack_from("<I", raw, off)[0] if off + 4 <= len(raw) else 0

    def f(off: int) -> float:
        return round(struct.unpack_from("<f", raw, off)[0], 4) if off + 4 <= len(raw) else 0.0
    rec: dict = {}
    for k, off in VC_SOUNDS.items():
        h = u(off)
        rec[k] = f"{h:08x}" if h and h != NULL and resolves(h) else ""
    for k, off in VC_FLOATS.items():
        rec[k] = [f(off[0]), f(off[1])] if isinstance(off, tuple) else f(off)
    rec["material"] = f"{u(VC_MATERIAL):08x}"
    return rec


def reload_events(tags, by_event: dict[int, int]) -> list[list]:
    """A weapon clip's audio tags -> [[phase, sound hash hex], ...] for the events its ReloadSounds set plays."""
    out = []
    for t in tags:
        if t.name != AUDIO_TAG:
            continue
        ev = t.attrs.get(AUDIO_TAG_EVENT)
        s = by_event.get(int(ev)) if isinstance(ev, int) else None
        if s and s != NULL:
            out.append([round(max(0.0, t.start), 4), f"{s:08x}"])
    return sorted(out)


def siren_models_from_wanted() -> list[str]:
    """The vehicle models of dispatch.meta's vehicle sets (gamedata/weapons/wanted.json)."""
    p = OUT / "wanted.json"
    if not p.is_file():
        return []
    out: list[str] = []
    for sets in json.loads(p.read_text()).get("dispatch", {}).get("VehicleSets", {}).values():
        for cs in sets:
            vm = cs.get("VehicleModels") if isinstance(cs, dict) else None
            vs = vm.get("Vehicle", []) if isinstance(vm, dict) else (vm or [])
            for v in vs if isinstance(vs, list) else [vs]:
                if v and v.lower() not in out:
                    out.append(v.lower())
    return out


def _reload_clips(weapons: dict, log=print) -> dict[str, dict]:
    """weapon -> {"duration", "normal": tags, "empty": tags} from the weapon's own w_ reload clips."""
    from chars_listing import load_listing as chars_listing  # type: ignore

    from .assets import ArchiveCache
    from .ycd import parse_ycd
    ac = ArchiveCache()
    ycd: dict[str, tuple[str, str]] = {}
    for a, e, _v, _s in chars_listing()["ycd"]:
        ycd.setdefault(e.lower().rsplit("/", 1)[-1][:-4], (a, e))
    dicts: dict = {}
    out: dict[str, dict] = {}
    for w, rec in weapons.items():
        rc = rec.get("reload_clip") or {}
        loc = ycd.get(str(rc.get("dict", "")).lower())
        if not loc:
            continue
        if loc not in dicts:
            try:
                dicts[loc] = parse_ycd(ac.read(loc))
            except Exception as e:  # noqa: BLE001
                log(f"{w}: {loc[1]}: {e}")
                dicts[loc] = None
        d = dicts[loc]
        if d is None:
            continue
        base = "w_" + str(rc.get("clip", "reload_aim"))
        normal = next((c for c in d.clips.values() if c.short_name == base), None)
        empty = next((c for c in d.clips.values() if c.short_name.startswith(base) and c.short_name.endswith("_empty")), None)
        if normal is None:
            continue
        out[w] = {"duration": round(float(normal.duration), 4), "normal": normal.tags,
                  "empty": empty.tags if empty is not None else []}
    return out


def export_weapon_audio(items: list[str], log=print, explosion_tags: list[str] | None = None,
                        siren_models: list[str] | None = None, weapons: dict | None = None,
                        vehicle_models: list[str] | None = None, delta: Path | None = None, delta_name: str = "") -> dict:
    """``delta``: the revolver round's delta directory: the DLC packs' audio objects too (a DLC weapon's
    ItemAudioSettings / WeaponSettings live in its pack's dat151), and only the items and their reloads into
    <delta>/weapon_audio_delta_<name>.json + weapon_sounds_delta_<name>.json, the waves into <delta>/audio
    (indexed by waves_delta_<name>.json); the world / vehicle / frontend tables are left to the full export."""
    base = delta or OUT
    ex = Exporter(out=base / "audio")
    (base / "audio").mkdir(parents=True, exist_ok=True)
    g = load_game_audio(ex.idx, ex.reader, include_dlc=delta is not None)
    raws: dict[int, bytes] = {}
    for top, inner in ex.idx.rels:
        base_rel = top.lower().replace("\\", "/") == "update/update.rpf" and inner.lower().rsplit("/", 1)[-1] in BASE_RELS
        if not base_rel and not (delta is not None and inner.lower().endswith(".dat151.rel")):
            continue
        rf = R.parse_rel(ex.reader.read(top, inner))
        if rf.rel_type == 151:
            for it in rf.items:
                raws[it.hash] = rf.data[it.offset: it.offset + it.length]
    roots: set[int] = set()

    def resolves(h: int) -> bool:
        return h in g.sounds

    def take(h: int) -> str:
        if h and h != NULL and h in g.sounds:
            roots.add(h)
            return f"{h:08x}"
        return ""

    def add(rec: dict) -> None:
        for v in rec.values():
            if isinstance(v, str) and len(v) == 8:
                h = int(v, 16)
                if h in g.sounds:
                    roots.add(h)

    def auto_parts(h_hex: str) -> dict:
        s = g.sounds.get(int(h_hex, 16)) if h_hex else None
        if s is None or s.type_name != "RetriggeredOverlappedSound":
            return {}
        f = s.fields
        return {"start": take(f.get("start_sound", 0)), "retrigger": take(f.get("retrigger_sound", 0)),
                "stop": take(f.get("stop_sound", 0)), "delay_ms": f.get("delay", 0)}

    out: dict[str, dict] = {}
    reload_sets: dict[str, dict[int, int]] = {}
    explosion_tags = sorted(set((explosion_tags or []) + EXPLOSION_TAGS_EXTRA))
    siren_models = siren_models if siren_models is not None else siren_models_from_wanted()
    for item in items:
        o = g.objects.get(joaat(item.lower()))
        if o is None or o.type_name != "ItemAudioSettings":
            log(f"{item}: no ItemAudioSettings")
            continue
        cats = o.fields["weapons"]
        player = next((w["weapon"] for w in cats if w["category"] == joaat("player")), o.fields["fallback"])
        npc = next((w["weapon"] for w in cats if w["category"] != joaat("player")), player)
        raw = raws.get(player)
        if raw is None:
            log(f"{item}: settings {player:08x} not found")
            continue
        rec = {"settings": f"{player:08x}", **read_weapon_settings(raw, resolves)}
        add(rec)
        rec["auto_parts"] = auto_parts(rec["auto"])
        ss = g.sounds.get(int(rec["reload_set"], 16)) if rec["reload_set"] else None
        if ss is not None and ss.type_name == "SoundSet":
            reload_sets[item] = {e["script_name"]: e["sound"] for e in ss.fields["sounds"]}
        if npc != player and raws.get(npc) is not None:
            n = read_weapon_settings(raws[npc], resolves)
            add(n)
            n["auto_parts"] = auto_parts(n["auto"])
            rec["npc"] = {k: n[k] for k in ("fire", "fire_suppressed", "auto", "auto_parts", "report",
                                              "report_volume_delta", "report_predelay_delta", "echo")}
        out[item] = rec
    # reloads per weapon: the weapon clip's audio tags -> the item's ReloadSounds entries
    reloads: dict[str, dict] = {}
    if weapons:
        for w, clips in _reload_clips(weapons, log).items():
            by = reload_sets.get(str(weapons[w].get("audio", "")), {})
            if not by:
                continue
            r = {"duration": clips["duration"], "events": reload_events(clips["normal"], by),
                 "empty": reload_events(clips["empty"], by)}
            for ev in r["events"] + r["empty"]:
                roots.add(int(ev[1], 16))
            reloads[w] = r
    if delta is not None:
        explosion_tags, siren_models, vehicle_models = [], [], []
    # explosions: dat151 "explosions_<tag>" (type 87; offset 8 = the explosion sound, 12 = debris: the two sound
    # slots that resolve in every tag checked -- INFERRED names)
    expl: dict[str, dict] = {}
    for tag in explosion_tags:
        raw = raws.get(joaat("explosions_" + tag.lower().removeprefix("exp_tag_")))
        if raw is None:
            continue
        rec = {}
        for k, off in (("explosion", 8), ("debris", 12)):
            h = struct.unpack_from("<I", raw, off)[0] if off + 4 <= len(raw) else 0
            if take(h):
                rec[k] = f"{h:08x}"
        expl[tag] = rec
    # melee: the action results' Sound (dat151 type 9 MELEE_COMBAT_*, 76 bytes: 18 sound slots at offsets 4..72,
    # all resolving; which slot is which is INFERRED -- all are exported, the runtime picks MELEE_IMPACT_SLOT)
    melee: dict[str, list[str]] = {}
    for n in MELEE:
        raw = raws.get(joaat(n.lower()))
        if raw is None:
            continue
        melee[n] = [take(struct.unpack_from("<I", raw, off)[0]) for off in range(4, len(raw) - 3, 4)]
    # frontend sounds the weapon HUD asks for (PLAY_SOUND name, soundset): SoundSet -> script name -> sound
    front: dict[str, dict] = {}
    for set_name, names in FRONTEND.items():
        ss = g.sounds.get(joaat(set_name.lower()))
        if ss is None or ss.type_name != "SoundSet":
            continue
        for e in ss.fields["sounds"]:
            for n in names:
                if e["script_name"] == joaat(n.lower()) and take(e["sound"]):
                    front.setdefault(set_name, {})[n] = f"{e['sound']:08x}"
    # sirens (round 2): the dispatch vehicles' dat151 CarAudioSettings (named by the model) -> siren_sounds, a
    # SoundSet whose script names are hashed; the names resolved by trying words: slow, fast, warning, horn,
    # horn_fast, horn_slow, blip (two more stay as their hashes)
    sirens: dict[str, dict] = {}
    for model in siren_models:
        o = g.objects.get(joaat(model.lower()))
        h = o.fields.get("siren_sounds") if o is not None and o.type_name == "CarAudioSettings" else None
        ss = g.sounds.get(h) if h else None
        if ss is None or ss.type_name != "SoundSet":
            continue
        rec = {}
        for e in ss.fields["sounds"]:
            if take(e["sound"]):
                rec[SIREN_NAMES.get(e["script_name"], f"{e['script_name']:08x}")] = f"{e['sound']:08x}"
        sirens[model.lower()] = rec
    # world: the materials' bullet impacts, breaks and shell casings
    from .assets import ArchiveCache
    from .audio_world import materials_dat
    materials: dict[str, dict] = {}
    for nm in (materials_dat(ArchiveCache()) if delta is None else []):
        o = g.objects.get(joaat("am_base_" + nm.lower()))
        if o is None or o.type_name != "CollisionMaterialSettings":
            o = g.objects.get(joaat("am_base_default"))
        if o is None:
            continue
        imp, v = o.fields["impacts"], o.fields["v"]
        rec = {k: take(imp[i]) for i, k in enumerate(MATERIAL_IMPACTS) if k in ("bullet", "bullet_auto", "bullet_shotgun", "break")}
        rec["shells"] = [take(v[i]) if i < len(v) and isinstance(v[i], int) else "" for i in SHELL_SLOTS]
        materials[nm.lower()] = rec
    ss = g.sounds.get(joaat("bullet_bys_soundset")) if delta is None else None
    bullet_bys = [take(e["sound"]) for e in ss.fields["sounds"]] if ss is not None and ss.type_name == "SoundSet" else []
    dry = {c: take(joaat(f"{c}_dry_fire_master")) for c in (DRY_FIRE if delta is None else [])}
    dry = {k: v for k, v in dry.items() if v}
    named = {n: take(joaat(n)) for n in (NAMED if delta is None else [])}
    # vehicles: doors, boot, the collision settings and their body material
    vehicles: dict[str, dict] = {}
    for model in vehicle_models or []:
        car = g.objects.get(joaat(model.lower()))
        if car is None or car.type_name != "CarAudioSettings":
            continue
        cf = car.fields
        rec = {k: take(cf.get(k, 0)) for k in CAR_SOUNDS}
        vraw = raws.get(cf.get("vehicle_collisions", 0))
        if vraw is not None:
            vc = read_vehicle_collisions(vraw, resolves)
            add(vc)
            mo = g.objects.get(int(vc["material"], 16))
            if mo is not None and mo.type_name == "CollisionMaterialSettings":
                vc["material_sounds"] = {k: take(mo.fields["impacts"][i]) for i, k in enumerate(MATERIAL_IMPACTS)
                                         if k in ("hard", "solid", "soft", "scrape", "break")}
            rec["collisions"] = vc
        vehicles[model.lower()] = rec
    sounds = _sound_subset(g, roots, ex)
    for v in sounds.values():
        if v and v.get("file"):
            v["file"] = "../weapons/audio/" + v["file"]
    if delta is not None:
        return _write_delta(delta, delta_name, out, reloads, sounds, ex, log)
    (OUT / "weapon_audio.json").write_text(json.dumps({
        "version": 13, "items": out, "reloads": reloads, "explosions": expl, "frontend": front, "melee": melee,
        "sirens": sirens, "materials": materials, "bullet_bys": bullet_bys, "dry_fire": dry, "named": named,
        "vehicles": vehicles}, indent=1))
    (OUT / "weapon_sounds.json").write_text(json.dumps(sounds))
    ex.close()
    res = {"items": len(out), "reloads": len(reloads), "explosions": sorted(expl), "sirens": sorted(sirens),
           "materials": len(materials), "bullet_bys": len(bullet_bys), "dry_fire": sorted(dry), "named": named,
           "vehicles": len(vehicles), "sounds": len(sounds),
           "waves": sum(1 for s in sounds.values() if s and s.get("file"))}
    log(str(res))
    return res


def delta_names(delta: Path, name: str = "") -> dict[str, str]:
    """The file names a weapons delta writes (``name``: the delta's own, else its directory's without "weapons_")."""
    n = name or delta.name.removeprefix("weapons_")
    return {"audio": f"weapon_audio_delta_{n}.json", "sounds": f"weapon_sounds_delta_{n}.json",
            "waves": f"waves_delta_{n}.json"}


def _write_delta(delta: Path, name: str, items: dict, reloads: dict, sounds: dict, ex, log) -> dict:
    names = delta_names(delta, name)
    (delta / names["audio"]).write_text(json.dumps({"version": 13, "items": items, "reloads": reloads}, indent=1))
    (delta / names["sounds"]).write_text(json.dumps(sounds))
    ex.close()
    wj = delta / "audio" / "waves.json"
    if wj.is_file():
        # the waves the weapons pack already has (the shared resident banks) are dropped from the delta: its sounds
        # name them by the same path, which the pack's own waves.json indexes
        index = json.loads(wj.read_text())
        for k, e in list(index.items()):
            f = str(e.get("file", ""))
            if f and (OUT / "audio" / f).is_file():
                (delta / "audio" / f).unlink(missing_ok=True)
                del index[k]
        wj.write_text(json.dumps(index, indent=0))
        # the delta's own wave index under its own name: the weapons pack's waves.json is not replaced on the headset
        wj.replace(delta / "audio" / names["waves"])
    res = {"items": len(items), "reloads": len(reloads), "sounds": len(sounds),
           "waves": sum(1 for s in sounds.values() if s and s.get("file"))}
    log(str(res))
    return res


def _vehicle_models() -> list[str]:
    """Every car the runtime can spawn: the audio export's engines.json (player cars + traffic)."""
    p = REPO_ROOT / "gamedata" / "audio" / "engines.json"
    return sorted(json.loads(p.read_text())) if p.is_file() else []


if __name__ == "__main__" and len(sys.argv) > 2 and sys.argv[1] == "--delta":
    # the revolver round: python converter/gta5/audio_weapons.py --delta <dir>: the delta's weapons (weapons_delta_*.json)
    _d = Path(sys.argv[2])
    _w: dict = {}
    for _f in sorted(_d.glob("weapons_delta*.json")):
        _w.update(json.loads(_f.read_text()).get("weapons", {}))
    export_weapon_audio(sorted({v["audio"] for v in _w.values() if v.get("audio")}), weapons=_w, delta=_d)
elif __name__ == "__main__":
    # default: every Audio item of the exported weapons (gamedata/weapons/weapons.json)
    _w = json.loads((OUT / "weapons.json").read_text()).get("weapons", {}) if (OUT / "weapons.json").is_file() else {}
    # vehicle weapons round (11-07): the armed vehicles' weapons (weapons.py vehicles -> vehicle_weapons.json): their
    # items and their explosions' sounds too
    _vw = json.loads((OUT / "vehicle_weapons.json").read_text()) if (OUT / "vehicle_weapons.json").is_file() else {}
    _w = {**_w, **_vw.get("weapons", {})}
    export_weapon_audio(sys.argv[1:] or sorted({v["audio"] for v in _w.values() if v.get("audio")})
                        or ["AUDIO_ITEM_PISTOL", "AUDIO_ITEM_SMG", "AUDIO_ITEM_ASSAULTRIFLE", "AUDIO_ITEM_PUMPSHOTGUN"],
                        explosion_tags=sorted(({(v.get("thrown") or {}).get("explosion", "") for v in _w.values()}
                                               | set(_vw.get("explosions", {}))) - {""}),
                        weapons=_w, vehicle_models=sorted(set(_vehicle_models()) | set(siren_models_from_wanted())))
