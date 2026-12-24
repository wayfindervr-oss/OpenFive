"""World audio data for the runtime (audio round 6) -> ``gamedata/audio/world_audio.json``
(+ the dat54 graphs it names in ``world_sounds.json``, waves exported):

* ``materials``: materials.dat row -> the CollisionMaterialSettings ``am_base_<name>``
  (177 of 213 rows; the rest fall back to DEFAULT): hardness, impulse range, footstep
  SoundSet (walk / run / land), tyre sounds (main / side skid, fast / detail tyre roll,
  tyre bump, roll), impacts (hard / solid / soft), scrape, ped scuff and slide, wet copy.
  Blob layout (dat151 type 5) read from the data: the 16 impact slots, then hardness (u8),
  impulse min / max, scalar, 6 scrape / roll speeds, bullet scaling, footstep impact SoundSet
  (v11), hardness / loudness, footstep ShoeAudioSettings (v14), 4 scalings, then 25 hashes
  (ski, animal, wet material, 4 curves, fast tyre roll v26, detail tyre roll v27, main skid
  v28, side skid v29, 8 shell casings, roll v38, rain loop v39, tyre bump v40, ...), checked
  by the referenced item types over all 408 items (FORMATS "Audio round 6").
* ``shoes``: the 15 ShoeAudioSettings (shoe_trainers, shoe_dress_shoes, shoe_heels ...;
  names recovered by joaat) -> walk, dirty walk, creaky walk, glassy walk, run, dirty run,
  creaky run, glassy run, wet walk, wet run, soft walk, scuff, land.
* ``weather``: weather type -> WeatherAudioSettings (strength, blustery, temperature,
  time-of-day factor, whistle volume, the bed / gust sound, wind sounds); named weather
  sounds: rain_heavy_master, rain_puddle_master.
* ``vehicles``: per exported model, the CarAudioSettings horn (first of its SoundHashList),
  NPC road noise (+ highway).
* ``radio``: RADIO_SOUNDSET change_station: its dat10 synth rendered (audio_synth.py) to
  ``synth/change_station.wav`` with the ModularSynthSound's header volume and category.

    python -m gta5.audio_world
"""

from __future__ import annotations

import json
import sys
from pathlib import Path

if __package__ in (None, ""):
    sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
    __package__ = "gta5"

from .audio_export import Exporter, export_categories, write_audio  # noqa: E402
from .audio_index import load_game_audio  # noqa: E402
from .hashes import joaat  # noqa: E402

NULL = 0xE38FCF16
SHOE_NAMES = ["shoe_scuba_flippers", "shoe_clown_shoes", "shoe_heavy_boots", "shoe_barefoot", "shoe_heels",
              "shoe_flip_flops", "shoe_cowboy_boots", "shoe_golf_shoes", "shoe_rubber_boots", "shoe_dress_shoes",
              "shoe_trainers", "shoe_rubber", "shoe_high_heels"]
SHOE_SLOTS = ["walk", "dirty_walk", "creaky_walk", "glassy_walk", "run", "dirty_run", "creaky_run", "glassy_run",
              "wet_walk", "wet_run", "soft_walk", "scuff", "land"]
WEATHER_NAMES = ["extrasunny", "clear", "clouds", "overcast", "rain", "clearing", "thunder", "smog", "foggy",
                 "xmas", "snow", "snowlight", "blizzard", "halloween", "neutral"]
FOOT_SET_SLOTS = {"walk": joaat("walk"), "run": joaat("run"), "land": joaat("land")}


def _h(v: int) -> str:
    return f"{v:08x}" if v and v != NULL else ""


def materials_dat(ac) -> list[str]:
    for loc in (("update/update.rpf", "common/data/materials/materials.dat"), ("common.rpf", "data/materials/materials.dat")):
        try:
            txt = ac.read(loc).decode("utf-8", "replace")
            break
        except FileNotFoundError:
            continue
    rows = [ln.split()[0] for ln in txt.splitlines() if ln.strip() and not ln.strip().startswith("#")]
    return rows[1:]   # the first line is the file's version number


def export_world(log=print) -> dict:
    from .assets import ArchiveCache
    from .audio_ambient import _sound_subset
    from .audio_synth import SynthUnsupported, synth_from_item

    ex = Exporter()
    g = load_game_audio(ex.idx, ex.reader)
    ac = ArchiveCache()
    roots: set[int] = set()

    def take(h: int) -> str:
        if h and h != NULL and h in g.sounds:
            roots.add(h)
            return f"{h:08x}"
        return ""

    def soundset(h: int) -> dict:
        s = g.sounds.get(h)
        if s is None or s.type_name != "SoundSet":
            return {}
        by = {i["script_name"]: i["sound"] for i in s.fields["sounds"]}
        return {k: take(by.get(v, 0)) for k, v in FOOT_SET_SLOTS.items()}

    names = materials_dat(ac)
    default = g.objects.get(joaat("am_base_default"))
    mats = []
    for row, nm in enumerate(names):
        o = g.objects.get(joaat("am_base_" + nm.lower()))
        src = "am_base_" + nm.lower()
        if o is None or o.type_name != "CollisionMaterialSettings":
            o, src = default, "am_base_default"
        v, imp = o.fields["v"], o.fields["impacts"]
        mats.append({
            "row": row, "name": nm, "settings": src, "hardness": v[0], "impulse": [v[1], v[2]],
            "footstep_set": soundset(v[11]), "footstep_loudness": v[13], "footstep_scaling": v[12],
            "skid": take(v[28]), "side_skid": take(v[29]), "tyre_roll_fast": take(v[26]), "tyre_roll_detail": take(v[27]),
            "tyre_bump": take(v[40]), "roll": take(v[38]), "impact_hard": take(imp[0]), "impact_solid": take(imp[1]),
            "impact_soft": take(imp[2]), "scrape": take(imp[3]), "ped_scrape": take(imp[4]), "wet": _h(v[21]),
            "scrape_speed": [v[5], v[4]], "roll_speed": [v[8], v[7]],
        })
    shoes = {}
    for nm in SHOE_NAMES:
        o = g.objects.get(joaat(nm))
        if o is not None:
            shoes[nm] = {k: take(s) for k, s in zip(SHOE_SLOTS, o.fields["sounds"])}
    weather = {}
    ref = next((o for o in g.objects.values() if o.type_name == "WeatherTypeAudioReference"), None)
    wn = {joaat(n): n for n in WEATHER_NAMES}
    for t in (ref.fields["types"] if ref else []):
        o = g.objects.get(t["settings"])
        if o is None or t["weather_type"] not in wn:
            continue
        v = o.fields["v"]
        weather[wn[t["weather_type"]]] = {
            "strength": v[0], "blustery": v[1], "temperature": v[2], "tod_temperature": v[3], "whistle_volume": v[4],
            "bed": take(v[5]), "wind": [take(s) for s in o.fields["wind_sounds"] if take(s)]}
    named = {n: take(joaat(n)) for n in ("rain_heavy_master", "rain_puddle_master")}
    # THUNDER_SOUNDS (the soundset the game code plays in thunderstorms): its STRIKE (close
    # lightning: crack + rumble pairs) and ROLL (distant rolls) slots, matched by name hash
    ts = g.sounds.get(joaat("thunder_sounds"))
    tby = {i["script_name"]: i["sound"] for i in ts.fields["sounds"]} if ts is not None else {}
    named["thunder_strike"] = take(tby.get(joaat("strike"), 0))
    named["thunder_roll"] = take(tby.get(joaat("roll"), 0))
    vehicles = {}
    engines = json.loads((ex.out / "engines.json").read_text()) if (ex.out / "engines.json").is_file() else {}
    for m in engines:
        car = g.objects.get(joaat(m))
        if car is None or car.type_name != "CarAudioSettings":
            continue
        cf = car.fields
        hl = g.sounds.get(cf["horn_sounds"])
        horns = [take(s) for s in (hl.fields.get("sounds", []) if hl is not None else [])]
        vehicles[m] = {"horn": next((x for x in horns if x), ""), "road_noise": take(cf.get("npc_road_noise", 0)),
                       "road_noise_highway": take(cf.get("npc_road_noise_highway", 0))}
    # radio retune: RADIO_SOUNDSET change_station -> WrapperSound -> ModularSynthSound -> dat10 synth
    radio = {}
    rs = g.sounds.get(joaat("radio_soundset"))
    cs = next((i["sound"] for i in rs.fields["sounds"] if i["script_name"] == joaat("change_station")), 0) if rs else 0
    w = g.sounds.get(cs)
    ms = g.sounds.get(w.fields.get("child", 0)) if w is not None else None
    if ms is not None and ms.type_name == "ModularSynthSound":
        from . import audio_rel as R
        top, inner = next(r for r in ex.idx.rels if "optamp.dat10" in r[1].lower())
        rf = R.parse_rel(ex.reader.read(top, inner))
        it = next((i for i in rf.items if i.hash == ms.fields["synth"]), None)
        if it is not None:
            try:
                pcm = synth_from_item(it.fields).render(2.0)
                p = ex.out / "synth" / "change_station.wav"
                p.parent.mkdir(parents=True, exist_ok=True)
                # stored at -6 dB (the synth peaks above full scale), given back in volume_mb
                write_audio(p, (pcm * 0.5).clip(-1, 1) * 32767, 48000)
                hd = {**(w.header or {})}
                vol = float(hd.get("volume", 0)) + float((ms.header or {}).get("volume", 0)) + 602.0
                radio["change_station"] = {"file": "synth/change_station.wav", "volume_mb": vol,
                                           "category": f"{int(hd.get('category', 0) or (ms.header or {}).get('category', 0)):08x}",
                                           "seconds": round(len(pcm) / 48000, 4)}
            except SynthUnsupported as e:
                log(f"change_station synth: {e}")
    sounds = _sound_subset(g, roots, ex)
    out = {"version": 1, "materials": mats, "shoes": shoes, "weather": weather, "named": named, "vehicles": vehicles,
           "radio": radio}
    (ex.out / "world_audio.json").write_text(json.dumps(out))
    (ex.out / "world_sounds.json").write_text(json.dumps(sounds))
    export_categories(g)
    ex.close()
    res = {"materials": len(mats), "with_own_settings": sum(1 for m in mats if m["settings"] != "am_base_default"),
           "shoes": len(shoes), "weather": len(weather), "vehicles": len(vehicles), "sounds": len(sounds),
           "waves": sum(1 for s in sounds.values() if s and s.get("file")), "radio": list(radio)}
    log(str(res))
    return res


if __name__ == "__main__":
    export_world()
