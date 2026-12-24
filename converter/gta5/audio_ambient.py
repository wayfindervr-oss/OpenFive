"""Ambient zones, ambient rules and static emitters (game.dat151) -> runtime JSON.

* ``AmbientZoneList`` -> ``AmbientZone``: an activation zone and a positioning
  zone (box / sphere / line; centre, size, post-rotation offset, size scale,
  rotation angle in degrees), built-up factor, ped density, wind, an
  environment rule, a list of ``AmbientRule`` s and directional ambiences.
* ``AmbientRule``: child sound, category, position, weight, min/max distance
  (inner = playback bound, outer = activation bound), active minutes of the
  day (min_time..max_time, 0..1440), minimum repeat time (+ variance, s),
  spawn height, explicit spawn type, instance limits and conditions on game
  variables.
* ``StaticEmitterList`` -> ``StaticEmitter``: fixed world emitters (radios in
  shops, alarms, machinery): child sound or radio station, position,
  min/max distance, emitted volume (mB), LPF/HPF, active minutes.

Sounds are exported as the subset of the dat54 graph they reference
(``sounds`` table: hash -> type + fields + children), and every
``SimpleSound`` wave is exported to gamedata/audio when it can be decoded.

Interpretation notes (inferred, see FORMATS.md "Audio: ambience"): a zone is
active while the listener is inside its activation zone; its rules spawn
their sound at a random point between min_dist and max_dist from the
listener (inside the positioning zone) every repeat interval, within their
minutes of the day.
"""

from __future__ import annotations

import json
import sys
from pathlib import Path

if __package__ in (None, ""):
    sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
    __package__ = "gta5"

from . import audio_rel as R  # noqa: E402
from .audio_export import Exporter, wave_key  # noqa: E402
from .audio_index import load_game_audio  # noqa: E402

SHAPES = {0: "box", 1: "sphere", 2: "line"}


def _v(t) -> list[float]:
    return [round(float(x), 3) for x in t[:3]]


SYNTH_LOOP_S = 30.0     # a continuous synth (no STOP) is rendered this long and played as a loop
SYNTH_XFADE_S = 2.0     # ... its end cross-faded into its start (noise-based beds: no audible seam)
SYNTH_ONESHOT_S = 20.0  # longest one-shot render (synths that STOP)
SYNTH_VARIANTS = 3      # one-shot synths: renders with different random seeds (RANDOM / NOISE opcodes)
SYNTH_STORE_DB = -6.0   # renders are stored 6 dB down (synth outputs run above full scale), given back in gain_db
SYNTH_VERSION = 1       # bump when the interpreter changes what it renders
_synth_cache: dict = {}


def _dat10(ex: Exporter) -> dict:
    if "items" not in _synth_cache:
        top, inner = next(r for r in ex.idx.rels if "optamp.dat10" in r[1].lower())
        rf = R.parse_rel(ex.reader.read(top, inner))
        _synth_cache["items"] = {i.hash: i for i in rf.items}
    return _synth_cache["items"]


def render_synth_sound(ex: Exporter, f: dict) -> dict:
    """A ModularSynthSound's dat10 synth (with its SynthPreset's variables) rendered to
    gamedata/audio/synth/: {"files": [...], "loops": bool, "gain_db"} or {"synth_error": ...}."""
    import numpy as np

    from .audio_export import write_audio
    from .audio_synth import RATE, SynthUnsupported, preset_variables, synth_from_item

    key = (f["synth"], f["preset"])
    if key in _synth_cache:
        return _synth_cache[key]
    # renders already on disk (synth/synths.json, written below): reused across exports
    man_p = ex.out / "synth" / "synths.json"
    if "disk" not in _synth_cache:
        _synth_cache["disk"] = json.loads(man_p.read_text()) if man_p.is_file() else {}
    dk = f"{f['synth']:08x}_{f['preset']:08x}"
    old = _synth_cache["disk"].get(dk)
    if old and all((ex.out / x).is_file() for x in old.get("files", [])) and old.get("version") == SYNTH_VERSION:
        _synth_cache[key] = old
        return old
    items = _dat10(ex)
    it = items.get(f["synth"])
    res: dict
    if it is None or it.type_name != "Synth":
        res = {"synth_error": "synth not found"}
    else:
        pre = items.get(f["preset"])
        var = preset_variables(pre.fields if pre is not None and pre.type_name == "SynthPreset" else None)
        try:
            s0 = synth_from_item(it.fields, var, seed=1)
            limit = float(f.get("time_limit", -1.0))
            # a synth that has not stopped by the loop length is a continuous bed
            pcm = s0.render(SYNTH_LOOP_S + SYNTH_XFADE_S + 4.0)
            loops = not s0.stopped and limit <= 0
            if not loops and limit > 0:
                pcm = pcm[:int(limit * RATE)]
            files = []
            gain = 10 ** (SYNTH_STORE_DB / 20)
            base = f"synth/{f['synth']:08x}_{f['preset']:08x}"
            if loops:
                n = int(SYNTH_LOOP_S * RATE)
                x = int(SYNTH_XFADE_S * RATE)
                full = pcm[int(4.0 * RATE):]   # skip its attack
                body = full[:n].copy()
                t = np.linspace(0.0, 1.0, x)
                body[:x] = body[:x] * np.sqrt(t) + full[n:n + x] * np.sqrt(1.0 - t)
                p = ex.out / (base + ".ogg")
                write_audio(p, np.clip(body * gain, -1, 1) * 32767, RATE)
                files.append(base + ".ogg")
            else:
                for v in range(SYNTH_VARIANTS):
                    s = synth_from_item(it.fields, var, seed=1 + v) if v else s0
                    x = pcm if v == 0 else s.render(SYNTH_ONESHOT_S)
                    if limit > 0:
                        x = x[:int(limit * RATE)]
                    name = f"{base}_{v}.wav"
                    write_audio(ex.out / name, np.clip(x * gain, -1, 1) * 32767, RATE)
                    files.append(name)
            res = {"files": files, "loops": loops, "gain_db": -SYNTH_STORE_DB}
        except SynthUnsupported as e:
            res = {"synth_error": str(e)}
    _synth_cache[key] = res
    if "files" in res:
        _synth_cache["disk"][dk] = {**res, "version": SYNTH_VERSION}
        man_p.parent.mkdir(parents=True, exist_ok=True)
        man_p.write_text(json.dumps(_synth_cache["disk"]))
    return res


def _sound_subset(g, roots: set[int], ex: Exporter | None) -> dict:
    out: dict = {}
    stack = list(roots)
    while stack:
        h = stack.pop()
        if h in out or not h:
            continue
        it = g.sounds.get(h)
        if it is None:
            out[h] = None
            continue
        d = {"type": it.type_name, "header": {k: v for k, v in (it.header or {}).items() if k != "flags"},
             "children": R.sound_children(it)}
        f = it.fields
        if it.type_name == "SimpleSound":
            cont = ex.idx.container_name(f["container"]) if ex else None
            d["container"] = cont
            d["wave"] = f["wave"] & 0x1FFFFFFF
            if ex is not None and cont:
                w = ex.export(cont, [f["wave"]])
                d["file"] = w.file if w else ""
        elif it.type_name == "RandomizedSound":
            d["weights"] = [v["weight"] for v in f["variations"]]
        elif it.type_name == "LoopingSound":
            d["loop_count"] = f["loop_count"]
        elif it.type_name in ("EnvelopeSound",):
            d.update({k: f[k] for k in ("attack", "decay", "sustain", "hold", "release")})
        elif it.type_name == "ParameterTransformSound":
            d["transforms"] = [{"input": f"{t['input']:08x}", "in": [t["in_min"], t["in_max"]],
                                "outputs": [{"type": o["type"], "output": o["output"], "out": [o["out_min"], o["out_max"]],
                                             "points": [list(pt) for pt in o["points"]]} for o in t["outputs"]]}
                               for t in f["transforms"]]
        elif it.type_name == "RetriggeredOverlappedSound":
            d.update({k: f[k] for k in ("loop_count", "delay", "delay_var")})
            # which child starts, repeats and ends the sound (the children list holds all three, in field order)
            d.update({k: f"{f[k]:08x}" for k in ("start_sound", "retrigger_sound", "stop_sound") if f.get(k)})
        elif it.type_name == "VariableBlockSound":
            d["variables"] = {f"{v['name']:08x}": v["value"] for v in f.get("variables", [])}
        elif it.type_name == "MathOperationSound":
            d["ops"] = [[o["op"], o["imm1"], f"{o['param1']:08x}", o["imm2"], f"{o['param2']:08x}", o["imm3"],
                         f"{o['param3']:08x}", f"{o['output']:08x}"] for o in f.get("ops", [])]
        elif it.type_name == "TwinLoopSound":
            d.update({k: f[k] for k in ("min_swap", "max_swap", "min_xfade", "max_xfade") if k in f})
        elif it.type_name == "ModularSynthSound" and ex is not None:
            d.update(render_synth_sound(ex, f))
        out[h] = d
        stack.extend(d["children"])
    return {f"{k:08x}": v for k, v in out.items()}


OCEAN_SOUNDSET = "ocean_beach_soundset"
OCEAN_SLOTS = ("ocean_left", "ocean_right", "wave_start_left", "wave_start_right", "wave_break_left",
               "wave_break_right", "wave_end_left", "wave_end_right", "waves_recede_left", "waves_recede_right",
               "out_in_ocean")


def export_shore(g) -> dict:
    """ShoreLineList -> ShoreLineOceanAudioSettings (a polyline along the shore in x, y, its
    wave distances / heights) and the sounds of OCEAN_BEACH_SOUNDSET by slot name (the game
    code names the set and its slots; matched by their hashes)."""
    from .hashes import joaat

    ocean = []
    for o in g.objects.values():
        if o.type_name != "ShoreLineOceanAudioSettings" or not o.parsed:
            continue
        f = o.fields
        ocean.append({"hash": f"{o.hash:08x}", "type": f["ocean_type"], "next": f"{f['next']:08x}",
                      "points": [[round(p[0], 2), round(p[1], 2)] for p in f["points"]],
                      "wave_start": [f["wave_start_dist"], f["wave_start_height"]],
                      "wave_breaks": [f["wave_breaks_dist"], f["wave_breaks_height"]],
                      "wave_end": [f["wave_end_dist"], f["wave_end_height"]], "recede_height": f["recede_height"]})
    ss = g.sounds.get(joaat(OCEAN_SOUNDSET))
    by = {i["script_name"]: i["sound"] for i in ss.fields["sounds"]} if ss is not None else {}
    sounds = {k: (f"{by[joaat(k)]:08x}" if joaat(k) in by else "") for k in OCEAN_SLOTS}
    return {"ocean": ocean, "sounds": sounds}


def export_ambient(export_waves: bool = True) -> dict:
    ex = Exporter()
    g = load_game_audio(ex.idx, ex.reader)
    zones, rules, emitters = [], {}, []
    zone_hashes: list[int] = []
    for o in g.objects.values():
        if o.type_name == "AmbientZoneList":
            zone_hashes += [z for z in o.fields["zones"] if z not in zone_hashes]
    for zh in zone_hashes:
        z = g.objects.get(zh)
        if z is None or z.type_name != "AmbientZone" or not z.parsed:
            continue
        f = z.fields
        zones.append({
            "hash": f"{zh:08x}", "flags": f["flags"], "shape": SHAPES.get(f["shape"], str(f["shape"])),
            "act": {"centre": _v(f["act_centre"]), "size": _v(f["act_size"]), "offset": _v(f["act_post_rot_offset"]),
                    "scale": _v(f["act_size_scale"]), "rot": f["act_rotation"]},
            "pos": {"centre": _v(f["pos_centre"]), "size": _v(f["pos_size"]), "offset": _v(f["pos_post_rot_offset"]),
                    "scale": _v(f["pos_size_scale"]), "rot": f["pos_rotation"]},
            "built_up": f["built_up_factor"], "ped_density": [f["min_ped_density"], f["max_ped_density"]],
            "wind": [f["min_wind"], f["max_wind"]], "environment_rule": f"{f['environment_rule']:08x}",
            "rules": [f"{r:08x}" for r in f["rules"]], "num_rules_to_play": f["num_rules_to_play"],
            "dir_ambiences": [[f"{d['name']:08x}", d["volume"]] for d in f["dir_ambiences"]],
        })
        for rh in f["rules"]:
            r = g.objects.get(rh)
            if r is None or r.type_name != "AmbientRule":
                continue
            rf = r.fields
            rules[f"{rh:08x}"] = {
                "flags": rf["flags"], "position": _v(rf["position"]), "sound": f"{rf['child']:08x}",
                "category": f"{rf['category']:08x}", "weight": rf["weight"], "min_dist": rf["min_dist"],
                "max_dist": rf["max_dist"], "minutes": [rf["min_time"], rf["max_time"]],
                "repeat_s": [rf["min_repeat"], rf["min_repeat_var"]], "spawn_height": rf["spawn_height"],
                "explicit_spawn": rf["explicit_spawn"], "max_local": rf["max_local"], "max_global": rf["max_global"],
                "conditions": [[f"{c['name']:08x}", c["value"], c["type"]] for c in rf["conditions"]],
            }
    for o in g.objects.values():
        if o.type_name == "StaticEmitter" and o.parsed:
            f = o.fields
            emitters.append({
                "hash": f"{o.hash:08x}", "flags": f["flags"], "sound": f"{f['child']:08x}",
                "radio_station": f"{f['radio_station']:08x}", "position": _v(f["position"]),
                "min_dist": f["min_dist"], "max_dist": f["max_dist"], "volume_mb": f["emitted_volume"],
                "lpf": f["lpf"], "hpf": f["hpf"], "rolloff": f["rolloff"], "minutes": [f["min_time"], f["max_time"]],
                "interior": f"{f['interior']:08x}", "room": f"{f['room']:08x}",
                # phantom sounds round: the emitter's AlarmSettings (an alarm's emitter, silent until the alarm starts)
                "alarm": f"{f['alarm']:08x}",
            })
    # DirectionalAmbience (the zones' continuous beds): four sounds, one per compass direction
    # (north, east, south, west), played around the listener; instance volume scale
    directional = {}
    for zn in zones:
        for dh, _vol in zn["dir_ambiences"]:
            o = g.objects.get(int(dh, 16))
            if o is None or o.type_name != "DirectionalAmbience" or dh in directional:
                continue
            f = o.fields
            directional[dh] = {"sounds": [f"{x:08x}" for x in f["sounds"]], "volume_scale": f["instance_volume_scale"],
                               "smoothing": f["smoothing"]}
    roots = {int(r["sound"], 16) for r in rules.values()} | {int(e["sound"], 16) for e in emitters}
    roots |= {int(x, 16) for d in directional.values() for x in d["sounds"] if int(x, 16)}
    shore = export_shore(g)
    roots |= {int(x, 16) for x in shore["sounds"].values() if x}
    sounds = _sound_subset(g, roots, ex if export_waves else None)
    out = {"version": 3, "zones": zones, "rules": rules, "emitters": emitters, "directional": directional,
           "shore": shore, "sounds": sounds}
    ex.out.mkdir(parents=True, exist_ok=True)
    (ex.out / "ambient.json").write_text(json.dumps(out))
    files = sum(1 for s in sounds.values() if s and s.get("file"))
    simple = sum(1 for s in sounds.values() if s and s["type"] == "SimpleSound")
    ex.close()
    return {"zones": len(zones), "rules": len(rules), "emitters": len(emitters), "sounds": len(sounds),
            "simple_sounds": simple, "decoded_waves": files, "need_key": ex.skipped_key}


def emitter_alarms(g) -> dict[str, str]:
    """StaticEmitter hash -> its AlarmSettings hash (hex; "00000000" = none)."""
    return {f"{o.hash:08x}": f"{o.fields['alarm']:08x}" for o in g.objects.values()
            if o.type_name == "StaticEmitter" and o.parsed}


def add_alarms(data: dict, alarms: dict[str, str]) -> int:
    """Adds the "alarm" field to an exported ambient.json's emitters (the phantom sounds round's delta: the 8 GB
    audio pack is not rebuilt for it). Returns how many emitters belong to an alarm."""
    n = 0
    for e in data["emitters"]:
        e["alarm"] = alarms.get(e["hash"], "00000000")
        n += e["alarm"] != "00000000"
    return n


def patch_alarms(src: Path, dst: Path) -> dict:
    ex = Exporter()
    g = load_game_audio(ex.idx, ex.reader)
    data = json.loads(src.read_text())
    n = add_alarms(data, emitter_alarms(g))
    dst.parent.mkdir(parents=True, exist_ok=True)
    dst.write_text(json.dumps(data))
    ex.close()
    return {"emitters": len(data["emitters"]), "alarm_emitters": n, "out": str(dst)}


def zones_at(x: float, y: float, z: float, data: dict) -> list[dict]:
    """Zones whose activation box/sphere contains the point (rotation about Z, degrees)."""
    import math

    out = []
    for zn in data["zones"]:
        a = zn["act"]
        c = a["centre"]
        dx, dy, dz = x - c[0], y - c[1], z - c[2]
        if zn["shape"] == "sphere":
            if dx * dx + dy * dy + dz * dz <= (a["size"][0] * a["scale"][0]) ** 2:
                out.append(zn)
            continue
        ang = math.radians(a["rot"])
        lx = dx * math.cos(-ang) - dy * math.sin(-ang)
        ly = dx * math.sin(-ang) + dy * math.cos(-ang)
        hx, hy, hz = (a["size"][i] * (a["scale"][i] or 1.0) * 0.5 for i in range(3))
        if abs(lx) <= hx and abs(ly) <= hy and abs(dz) <= hz:
            out.append(zn)
    return out


def _main() -> None:
    import argparse

    ap = argparse.ArgumentParser(description="Export ambient zones, rules and static emitters.")
    ap.add_argument("--no-waves", action="store_true")
    ap.add_argument("--at", default="", help="x,y,z: list the zones active at a game position")
    ap.add_argument("--patch-alarms", nargs=2, metavar=("SRC", "DST"), default=None,
                    help="copy an exported ambient.json to DST with the emitters' alarm field added (no re-export)")
    a = ap.parse_args()
    if a.patch_alarms:
        print(patch_alarms(Path(a.patch_alarms[0]), Path(a.patch_alarms[1])))
        return
    print(export_ambient(not a.no_waves))
    if a.at:
        from .audio_export import gamedata_audio

        data = json.loads((gamedata_audio() / "ambient.json").read_text())
        x, y, z = (float(v) for v in a.at.split(","))
        for zn in zones_at(x, y, z, data):
            print(zn["hash"], zn["shape"], zn["act"]["centre"], zn["act"]["size"], "rules", len(zn["rules"]))


if __name__ == "__main__":
    _main()
