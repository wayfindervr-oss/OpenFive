"""Vehicle engine sound data: CarAudioSettings -> GranularEngineAudioSettings
-> dat54 GranularSound -> grain banks in ``streamed_vehicles_granular*/``.

Structure (data, checked on the install):

* ``CarAudioSettings`` (game object named like the vehicle model) points at
  ``VehicleEngineAudioSettings`` (loop-based engine) and
  ``GranularEngineAudioSettings``. The granular one names a player
  ``GranularSound`` (``engine_accel``) and an NPC one (``npc_engine_accel``).
* A ``GranularSound`` has 6 (container, wave) files with per-file settings:
  [engine accel, exhaust accel, engine decel, exhaust decel, engine idle,
  exhaust idle] (``output_buffer`` 0 = engine, 1 = exhaust; ``clock_index``
  0 = the rev clock, 1 = the idle clock), per-file volumes (mB) and two
  clocks (min_hz, max_hz). NPC sounds leave the decel files empty.
* Each wave is PCM with a ``granulargrains`` table: one grain per engine
  cycle, ``(start sample, cycle frequency in Hz)`` (grain length =
  rate / Hz, checked), sorted along a recorded rev sweep, plus
  ``granularloops``: runs of grain indices to cycle through while holding
  a steady rev (``style`` 2, ``joaat("loop")``).

The synthesis itself is inferred (no public description): rev fraction ->
target cycle frequency on the rev clock -> the nearest grain (or the loop
around it while steady), resampled by target/grain frequency and joined at
cycle boundaries; idle bank cross-faded in at the bottom of the range. See
scripts/audio/engine_granular.gd.

With the AWC key both bank sets decode: the player banks (6 files) play on the vehicle the
player drives, the NPC banks (accel + idle, no decel) on traffic, as the game does. The
runtime model (revs, volumes, the engine's other sounds) is in scripts/audio/engine_granular.gd
and FORMATS.md "Audio round 5".
"""

from __future__ import annotations

import json
import sys
from pathlib import Path

if __package__ in (None, ""):
    sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
    __package__ = "gta5"

from . import audio_awc as A  # noqa: E402
from .audio_export import Exporter, write_audio  # noqa: E402
from .audio_index import load_game_audio  # noqa: E402
from .hashes import joaat  # noqa: E402

# the drivable showcase vehicles + the traffic models of the exported population areas
DEFAULT_MODELS = ("tailgater", "buffalo2", "bagger", "bodhi2", "infernus", "asea", "premier", "stanier",
                  "washington", "taxi", "intruder", "emperor", "baller")
ROLES = ("engine_accel", "exhaust_accel", "engine_decel", "exhaust_decel", "engine_idle", "exhaust_idle")


def _bank(ex: Exporter, container: str, wave: int) -> dict | None:
    f = ex.awc(container)
    if f is None:
        return None
    s = f.stream(wave & 0x1FFFFFFF)
    if s is None or not s.grains:
        return None
    try:
        pcm = f.decode(s)
    except A.AwcKeyRequired:
        return None
    fname = f"{container}__{wave & 0x1FFFFFFF:08x}.wav"
    path = ex.out / fname
    if not path.is_file():
        write_audio(path, pcm, s.rate)
    return {
        "file": fname, "rate": s.rate, "samples": s.samples, "headroom": s.headroom,
        "grains": [[g.sample, round(g.pitch, 4)] for g in s.grains],
        "loops": [l.grains for l in s.loops],
    }


def _granular(ex: Exporter, gs) -> dict | None:
    f = gs.fields
    banks = {}
    for i, (fl, ch) in enumerate(zip(f["files"], f["channels"])):
        cont = ex.idx.container_name(fl["container"]) if fl["container"] else None
        if cont is None:
            continue
        b = _bank(ex, cont, fl["wave"])
        if b is None:
            return None  # encrypted (or broken) -> caller tries the next option
        b.update({"buffer": ch["output_buffer"], "clock": ch["clock_index"], "volume_mb": f["channel_volumes"][i],
                  "max_loop_proportion": ch["max_loop_proportion"]})
        banks[ROLES[i]] = b
    if not banks:
        return None
    return {
        "banks": banks,
        "clocks": [list(c) for c in f["clock"]],
        "loop_rand_rate": f["loop_rand_rate"], "loop_rand_pitch": f["loop_rand_pitch"],
        "header": {k: v for k, v in gs.header.items() if k in ("volume", "pitch", "category", "volume_curve_scale")},
    }


# CarAudioSettings / VehicleEngineAudioSettings sounds the runtime plays besides the
# granular engine (exported as dat54 graphs into vehicle_sounds.json)
ENGINE_SOUNDS = ("ignition", "engine_startup", "engine_shutdown", "start_loop", "gear_trans_loop",
                 "induction_loop", "turbo_whine", "exhaust_pops", "dump_valve", "cooling_fan", "revs_off_loop")
CAR_SOUNDS = ("door_open", "door_close", "boot_open", "boot_close", "handbrake", "startup_revs", "shutdown_sound",
              "indicator_on", "indicator_off", "suspension_up", "suspension_down", "jump_land", "wind_noise",
              "roll_sound", "reverse_warning")
NULL_SOUND = 0xE38FCF16  # joaat("null_sound"): the empty WrapperSound every unused slot names
SETTINGS = (
    "master_volume", "engine_vol_pre", "exhaust_vol_pre", "accel_vol_pre", "decel_vol_pre", "idle_vol_pre",
    "engine_revs_vol_pre", "exhaust_revs_vol_pre", "engine_throttle_vol_pre", "exhaust_throttle_vol_pre",
    "engine_vol_post", "exhaust_vol_post", "engine_revs_vol_post", "exhaust_revs_vol_post",
    "engine_throttle_vol_post", "exhaust_throttle_vol_post", "engine_idle_vol_post", "exhaust_idle_vol_post",
    "engine_clutch_atten_post", "exhaust_clutch_atten_post", "exhaust_proximity_vol_post",
    "min_rpm_override", "max_rpm_override", "gear_wobble_length", "gear_wobble_length_var", "gear_wobble_speed",
    "gear_wobble_speed_var", "gear_wobble_pitch", "gear_wobble_pitch_var", "gear_wobble_volume",
    "gear_wobble_volume_var", "rev_limiter_grains_play", "rev_limiter_grains_skip",
    "startup_revs_boost_engine", "startup_revs_boost_exhaust")


def _granular_for(ex: Exporter, g, e: dict, keys: tuple[str, ...]) -> tuple[dict | None, str]:
    for key in keys:
        gs = g.sounds.get(e[key])
        if gs is not None and gs.type_name == "GranularSound":
            res = _granular(ex, gs)
            if res is not None:
                return res, ("npc" if key.startswith("npc") else "player")
    return None, ""


def export_engines(models: list[str], sounds: bool = True) -> dict:
    """engines.json[model]: the player granular banks ("banks", NPC banks when the player ones
    are missing), the NPC banks ("npc", what the game plays on traffic), the
    GranularEngineAudioSettings volumes ("settings"), the VehicleEngineAudioSettings /
    CarAudioSettings sound slots ("sounds": role -> dat54 hash in vehicle_sounds.json) with the
    transmission / idle pitch ranges ("engine")."""
    from .audio_ambient import _sound_subset

    ex = Exporter()
    g = load_game_audio(ex.idx, ex.reader)
    out: dict = {}
    roots: set[int] = set()
    for m in models:
        car = g.objects.get(joaat(m))
        if car is None or car.type_name != "CarAudioSettings":
            out[m] = {"error": "no CarAudioSettings"}
            continue
        ge = g.objects.get(car.fields["granular_engine"])
        if ge is None:
            out[m] = {"error": "no granular engine"}
            continue
        e = ge.fields
        res, source = _granular_for(ex, g, e, ("engine_accel", "npc_engine_accel"))
        if res is None:
            out[m] = {"error": "granular banks encrypted"}
            continue
        res["source"] = source
        npc, _ = _granular_for(ex, g, e, ("npc_engine_accel",))
        if npc is not None and source == "player":
            res["npc"] = {k: npc[k] for k in ("banks", "clocks")}
        res["settings"] = {k: e[k] for k in SETTINGS if k in e}
        cf = car.fields
        res["car"] = {k: cf[k] for k in ("revs_inc_smooth", "revs_dec_smooth", "gear_smooth", "gear_smooth_time",
                                         "max_rolloff_player", "max_rolloff_npc", "volume_category",
                                         "brake_squeak_factor", "min_susp_comp", "max_susp_comp") if k in cf}
        snd: dict = {}
        eng = g.objects.get(cf["engine"])
        if eng is not None and eng.type_name == "VehicleEngineAudioSettings":
            ef = eng.fields
            res["engine"] = {k: ef[k] for k in (
                "master_volume", "gear_trans_min_pitch", "gear_trans_max_pitch", "gt_throttle_volume",
                "induction_min_pitch", "induction_max_pitch", "turbo_min_pitch", "turbo_max_pitch",
                "idle_min_pitch", "idle_max_pitch", "master_transmission_volume", "master_turbo_volume")}
            snd.update({k: ef[k] for k in ENGINE_SOUNDS if ef.get(k) and ef[k] != NULL_SOUND})
        snd.update({k: cf[k] for k in CAR_SOUNDS if cf.get(k) and cf[k] != NULL_SOUND})
        res["sounds"] = {k: f"{v:08x}" for k, v in snd.items()}
        roots |= set(snd.values())
        out[m] = res
    ex.out.mkdir(parents=True, exist_ok=True)
    p = ex.out / "engines.json"
    old = json.loads(p.read_text()) if p.is_file() else {}
    old.update(out)
    p.write_text(json.dumps(old))
    if sounds and roots:
        vp = ex.out / "vehicle_sounds.json"
        vs = json.loads(vp.read_text()) if vp.is_file() else {}
        vs.update(_sound_subset(g, roots, ex))
        vp.write_text(json.dumps(vs))
    ex.close()
    return {m: (v.get("error") or f"{v['source']} banks {sorted(v['banks'])}"
                + (f", npc {sorted(v['npc']['banks'])}" if "npc" in v else "") + f", sounds {sorted(v['sounds'])}")
            for m, v in out.items()}


def _main() -> None:
    import argparse

    ap = argparse.ArgumentParser(description="Export granular engine banks for vehicles.")
    ap.add_argument("models", nargs="*", default=[])
    a = ap.parse_args()
    if not a.models:
        # the showcase vehicles + every traffic model of the exported population areas
        a.models = list(DEFAULT_MODELS)
        from .paths import REPO_ROOT

        pj = REPO_ROOT / "gamedata" / "population" / "population.json"
        if pj.is_file():
            a.models += [m for m in json.loads(pj.read_text()).get("vehicles", []) if m not in a.models]
    for k, v in export_engines(a.models).items():
        print(f"{k:12s} {v}")


if __name__ == "__main__":
    _main()
