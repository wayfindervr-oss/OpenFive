"""Our side of the real-game audio rows, and the blind pairs for the fidelity critic.

The rows are bar/shots_audio.csv (captured by tools/gta5_capture/QuestCityCapture.3.cs with
``audio_capture.py follow`` recording each row into bar/audio_ref/<row>.wav, plus
bar/audio_ref/<row>_log.csv: listener position, game clock, radio track / play time, vehicle
speed / rpm / gear / inputs every 50-250 ms).

    python converter\\gta5\\audio_pairs.py plan             # each row -> our audio_render.gd arguments (or the gap)
    python converter\\gta5\\audio_pairs.py ours [--only a,b] # render our side -> build/audio_ours/<row>.wav
    python converter\\gta5\\audio_pairs.py blind --round 5   # bar/blind/audio_r5/pNN/{A,B}.wav + prompt.md;
                                                            # key -> _tools/cache/audio/blind_key_audio_r5.json
    python converter\\gta5\\audio_pairs.py metrics           # per row: loudness / spectrum / onset differences

Our side reproduces the same moment: the same place (the listener position the game logged),
the same game minute, the same radio track and play position (``--force`` / ``--at`` from the
first log row), the same vehicle and the same input script (``--drive``, identical timings to
the capture's DRIVE script). Rows our runtime cannot reproduce yet are listed with the reason
(``plan``) and left out of the blind set.

Blind pairs: both files trimmed to the same length from the row's start (the radio rows are
aligned by cross-correlation first, the game's recorder starts a few ms after "audio_start"),
written as 48 kHz float WAV with no metadata, levels untouched (no normalisation: loudness is
part of what the critic judges); A / B drawn with ``secrets``; the key lives outside the blind
folder; the prompt names the moment (place, hour, weather, what plays), never the source.
"""

from __future__ import annotations

import csv
import json
import math
import os
import secrets
import shutil
import subprocess
import sys
from dataclasses import dataclass, field
from pathlib import Path

if __package__ in (None, ""):
    sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
    __package__ = "gta5"

from .paths import REPO_ROOT, cache_dir, godot_exe  # noqa: E402

BAR = REPO_ROOT / "bar"
REF = BAR / "audio_ref"
OURS = REPO_ROOT / "build" / "audio_ours"
GODOT = godot_exe()
CACHE = cache_dir() / "audio"

# GTA.Weather names (the rows) -> weather.xml types (our timecycle / WeatherAudioSettings)
WEATHER = {"extrasunny": "EXTRASUNNY", "clear": "CLEAR", "clouds": "CLOUDS", "smog": "SMOG", "foggy": "FOGGY",
           "overcast": "OVERCAST", "raining": "RAIN", "thunderstorm": "THUNDER", "clearing": "CLEARING",
           "neutral": "NEUTRAL", "snowing": "SNOW", "blizzard": "BLIZZARD", "snowlight": "SNOWLIGHT",
           "christmas": "XMAS", "halloween": "HALLOWEEN"}
# player model hash (the log's "model": joaat player_zero / _one / _two) -> character
CHARACTERS = {"0d7114c9": "michael", "9b22dbaf": "franklin", "9b810fa2": "trevor"}

PLACES = {"legion": "Legion Square", "vespucci": "Vespucci Beach", "grove": "Grove Street", "sandy": "Sandy Shores",
          "pier": "Del Perro Pier", "beach": "Del Perro Beach", "veh": "LSIA runway"}


@dataclass
class Row:
    name: str
    x: float
    y: float
    z: str
    heading: float
    hour: int
    minute: int
    weather: str
    spec: str
    seconds: int
    log: list[dict] = field(default_factory=list)
    pos: tuple[float, float, float] | None = None
    model: str = ""

    @property
    def kind(self) -> str:
        return self.spec.split(":")[0].split("~")[0].lower()


def read_rows(path: Path = BAR / "shots_audio.csv") -> list[Row]:
    out = []
    with path.open(newline="") as f:
        for r in csv.DictReader(f):
            w = r["weather"]
            if "+audio:" not in w:
                continue
            weather, spec = w.split("+audio:", 1)
            spec, secs = spec.rsplit("@", 1)
            row = Row(r["name"], float(r["x"]), float(r["y"]), r["z"], float(r["rot_z"]), int(r["hour"]),
                      int(r["minute"]), weather, spec, int(secs))
            _read_log(row)
            out.append(row)
    return out


def _read_log(row: Row) -> None:
    p = REF / f"{row.name}_log.csv"
    if not p.is_file():
        return
    lines = p.read_text().splitlines()
    if lines and lines[0].startswith("# pos"):
        v = lines[0].split()
        row.pos = (float(v[2]), float(v[3]), float(v[4]))
        if "model" in v:
            row.model = v[v.index("model") + 1]
        lines = lines[1:]
    row.log = list(csv.DictReader(lines))


RENDER_MAX_S = 60.0
PREROLL = 12.0  # seconds the scene runs before our recording starts (the capture rows settle 1-3 s; the traffic fills its 50-120 m ring)


def _bed(row: Row, z: float, population: bool = True) -> list[str]:
    """The place's own ambience and weather under every row, as the game hears it."""
    # the step-5 peds and traffic (where the population data has an area: Legion, Grove), heard
    # through the NPC engines and road noise: the game's rows had its live traffic
    args = [f"--ambience={row.x},{row.y},{z:.2f}", f"--minute={row.hour * 60 + row.minute}",
            f"--weather={WEATHER.get(row.weather.lower(), row.weather.upper())}"]
    # (round 10 left it off under the radio rows for a "hang": it was Godot's exit, after the save -
    # audio_render now leaves without the teardown)
    if population:
        args.append("--population")
    if "~wind" in row.spec:
        args.append("--wind=" + row.spec.split("~wind")[1].split(":")[0])
    return args


def _rpm_log(row: Row) -> list[str]:
    """The capture row's own engine (rpm / throttle / speed every 50 ms) for the engine to replay:
    the same moment as the game's, gear changes and all (the vehicle step owns the gearbox)."""
    p = REF / f"{row.name}_log.csv"
    return [f"--rpm-log={p}"] if p.is_file() and any(float(r.get("rpm", 0) or 0) > 0 for r in row.log) else []


def our_args(row: Row) -> tuple[list[str] | None, str]:
    """audio_render.gd arguments for the row, or (None, why not). Every row renders with the
    place's ambience (the listener position the capture logged) and a pre-roll."""
    k = row.kind
    # long rows are rendered (and compared) to RENDER_MAX_S or their window: a population render past
    # ~100 s of Legion falls behind real time and stalls
    secs = f"--seconds={min(row.seconds, RENDER_MAX_S, WINDOWS.get(row.name, (0.0, 1e9))[1] + 1.0):g}"
    pre = f"--preroll={PREROLL:g}"
    z = row.pos[2] if row.pos else None
    if z is None:
        return None, "needs the capture log (listener position)"
    if k == "amb":
        return [*_bed(row, z), secs, pre], ""
    if k in ("radio", "carradio"):
        station = row.spec.split(":")[-1].lower()
        first = next((r for r in row.log if r.get("track_sound_hash", "00000000") != "00000000"), None)
        if first is None:
            return None, "the capture log has no radio track"
        at = int(first["track_ms"]) - int(first["t_ms"])  # play position at the row's start
        args = [f"--radio={station}", f"--force={first['track_sound_hash']}", f"--at={at}", f"--hour={row.hour}", secs, pre,
                *_bed(row, z)]
        # what the game played after that track (the log's later track sounds, in order): the same programme
        seq: list[str] = []
        for r in row.log:
            h = r.get("track_sound_hash", "00000000")
            if h != "00000000" and h != first["track_sound_hash"] and (not seq or seq[-1] != h):
                seq.append(h)
        if seq:
            args.append("--force-seq=" + ",".join(seq))
        if k == "carradio":
            args += [f"--engine={row.spec.split(':')[1]}", "--idle", "--seat", "--incar", *_rpm_log(row)]
        return args, ""
    if k == "veh":
        _, model, mode = row.spec.split(":")
        args = [f"--drive={model}", secs, pre, f"--place={row.x:g},{row.y:g},{row.heading:g}", *_bed(row, z),
                *_rpm_log(row)]
        if mode == "idle":
            args.append("--script=idle")
        return args, ""
    if k == "walk":
        args = [f"--walk={row.x},{row.y},{z:.2f},{row.heading:g}", secs, pre, *_bed(row, z + 1.6)]
        if row.model in CHARACTERS:
            args.append(f"--character={CHARACTERS[row.model]}")
        return args, ""
    if k == "line":
        p = row.spec.split(":")
        # the conversation filename (its takes are <filename>_01, _02 ...: a random take, as the game picks)
        return [f"--line={_speech_awc(p[3])}:{p[3]}", secs, pre, *_bed(row, z)], ""
    return None, f"unknown row kind {k}"


def _speech_awc(root: str) -> str:
    """The ss_* bank a line's takes are in (speech.json / speech_ids.json, see audio_speech.py)."""
    blk = root.split("_")[0].lower()
    return f"ss_ac/{blk}"


def plan() -> list[tuple[str, str]]:
    out = []
    for r in read_rows():
        a, why = our_args(r)
        ref = "recorded" if (REF / f"{r.name}.wav").is_file() else "not recorded"
        out.append((r.name, (" ".join(a) if a else "GAP: " + why) + f"  [{ref}]"))
    return out


def render_ours(only: list[str] | None = None, jobs: int = 4) -> list[Path]:
    """Renders run in real time (the audio clock), so `jobs` of them run side by side (headless,
    no GPU)."""
    from concurrent.futures import ThreadPoolExecutor

    OURS.mkdir(parents=True, exist_ok=True)
    todo = []
    for r in read_rows():
        if only and r.name not in only:
            continue
        a, why = our_args(r)
        if a is None:
            print(f"{r.name}: skipped ({why})")
            continue
        todo.append((r, a))

    def one(item):
        r, a = item
        out = OURS / f"{r.name}.wav"
        if out.is_file():
            out.unlink()
        cmd = [str(GODOT), "--headless", "--audio-driver", "Dummy", "--path", str(REPO_ROOT), "--script",
               "res://scripts/audio/audio_render.gd", "--", *a, f"--out={out.as_posix()}"]
        res = None
        for _attempt in range(2):   # a population render now and then stalls side by side: once more
            try:
                res = subprocess.run(cmd, capture_output=True, text=True, timeout=max(240, (r.seconds + PREROLL) * 4))
            except subprocess.TimeoutExpired:
                res = None
            if out.is_file():
                break
        ok = out.is_file()
        if res is None:
            res = subprocess.CompletedProcess(cmd, 1, "", "timed out")
        print(f"{r.name}: {'ok' if ok else 'FAILED'} {' '.join(a)}", flush=True)
        if not ok:
            print(res.stdout[-2000:], res.stderr[-2000:])
        return out if ok else None

    with ThreadPoolExecutor(max(1, jobs)) as ex:
        return [p for p in ex.map(one, todo) if p is not None]


def _align(game, ours, sr: int) -> int:
    """Lag (samples) of `ours` inside `game` by cross-correlation of the first 20 s (radio rows:
    the same samples on both sides), searched within +-2 s."""
    import numpy as np

    n = min(len(game), len(ours), 20 * sr)
    a = game[:n].mean(axis=1)
    b = ours[:n].mean(axis=1)
    m = 1 << int(math.ceil(math.log2(2 * n)))
    c = np.fft.irfft(np.fft.rfft(a, m) * np.conj(np.fft.rfft(b, m)), m)
    lim = 2 * sr
    lags = np.concatenate([np.arange(0, lim), np.arange(-lim, 0)])
    vals = np.concatenate([c[:lim], c[-lim:]])
    return int(lags[int(np.argmax(vals))])


def _prompt_line(r: Row, seconds: float | None = None) -> str:
    place = next((v for k, v in PLACES.items() if k in r.name), f"{r.x:.0f}, {r.y:.0f}")
    k = r.kind
    what = {"amb": "street ambience", "radio": "a radio station on foot", "carradio": "the car radio in a parked car",
            "veh": "a vehicle engine (" + r.spec.split(":")[-1] + ")", "walk": "footsteps", "line": "a line of dialogue"}[k]
    return f"{place}, {r.hour:02d}:{r.minute:02d}, {r.weather}: {what}, {seconds if seconds is not None else r.seconds:.0f} s"


# The capture of 2026-10-13 (bar/audio_ref): rows left out of the blind set, and the clean window
# (seconds of the recording) of the rows kept only in part. From audio_glitch.py (zero runs),
# the radio rows' alignment against our sample-exact render (lag jumps = lost capture data) and
# the rows' logs.
EXCLUDE = {
    "aud_line_arm1": "no line is heard in the game's take (re-recorded 2026-10-14 06:15: the natives all ran and "
                     "the conversation was ongoing, but the 8 s hold a flat -51..-55 dB plaza bed, no speech)",
}
WINDOWS = {
    "aud_radio_18_90s_rock": (0.0, 16.0),       # 40 ms of digital silence at 16.34 s (capture gap)
    "aud_carradio_01_class_rock": (0.0, 58.0),  # 10 lag jumps of 8-36 ms from 60 s on (lost capture data)
    "aud_veh_tailgater_drive": (0.0, 21.0),     # the game's car speeds up under the brake from 22 s (left the runway)
    "aud_veh_infernus_drive": (0.0, 21.0),      # same
}


def make_blind(round_no: int) -> Path:
    import numpy as np
    import soundfile as sf

    out = BAR / "blind" / f"audio_r{round_no}"
    if out.exists():
        shutil.rmtree(out)
    out.mkdir(parents=True)
    key: dict = {}
    prompt = [f"# Audio blind round {round_no}", "",
              "Each folder holds A.wav and B.wav: the same moment, one recorded from GTA V, one from the engine",
              "under test. Levels are as played (not normalised). For each pair: which is the original, how sure,",
              "and every difference you can hear (level, tone, timing, missing or extra sounds, mix, space).", ""]
    rows = [r for r in read_rows() if (REF / f"{r.name}.wav").is_file() and (OURS / f"{r.name}.wav").is_file()
            and r.name not in EXCLUDE]
    secrets.SystemRandom().shuffle(rows)
    for i, r in enumerate(rows, 1):
        g, sr = sf.read(str(REF / f"{r.name}.wav"), dtype="float32", always_2d=True)
        o, sr2 = sf.read(str(OURS / f"{r.name}.wav"), dtype="float32", always_2d=True)
        if sr2 != sr:
            raise SystemExit(f"{r.name}: rates differ ({sr} vs {sr2}); render ours at the capture's rate")
        o = o[:, :2] if o.shape[1] >= 2 else np.repeat(o, 2, axis=1)
        g = g[:, :2] if g.shape[1] >= 2 else np.repeat(g, 2, axis=1)
        lag = _align(g, o, sr) if r.kind in ("radio", "carradio") else 0
        if lag > 0:
            g = g[lag:]
        elif lag < 0:
            o = o[-lag:]
        n = min(len(g), len(o))
        if r.name in WINDOWS:
            a0, a1 = (int(t * sr) for t in WINDOWS[r.name])
            g, o = g[a0:a1], o[a0:a1]
            n = min(len(g), len(o))
        pid = f"p{i:02d}"
        d = out / pid
        d.mkdir()
        game_is_a = secrets.randbits(1) == 1
        sf.write(str(d / "A.wav"), (g if game_is_a else o)[:n], sr, subtype="FLOAT")
        sf.write(str(d / "B.wav"), (o if game_is_a else g)[:n], sr, subtype="FLOAT")
        key[pid] = {"row": r.name, "original": "A" if game_is_a else "B", "lag_samples": lag, "seconds": round(n / sr, 2)}
        prompt.append(f"* {pid}: {_prompt_line(r, n / sr)}")
    (out / "prompt.md").write_text("\n".join(prompt) + "\n")
    CACHE.mkdir(parents=True, exist_ok=True)
    kp = CACHE / f"blind_key_audio_r{round_no}.json"
    kp.write_text(json.dumps(key, indent=1))
    print(f"{len(rows)} pairs in {out}; key {kp}")
    return out


def metrics() -> list[dict]:
    from .audio_capture import compare, metrics as m

    res = []
    for r in read_rows():
        a, b = REF / f"{r.name}.wav", OURS / f"{r.name}.wav"
        if a.is_file() and b.is_file():
            d = compare(m(b), m(a))
            res.append({"row": r.name, **{k: d[k] for k in ("lufs_diff", "spectral_distance_db", "centroid_diff_hz",
                                                           "onset_rate_diff")}})
    return res


def _main() -> None:
    import argparse

    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    sub = ap.add_subparsers(dest="cmd", required=True)
    sub.add_parser("plan")
    s = sub.add_parser("ours")
    s.add_argument("--only", default="")
    s.add_argument("--jobs", type=int, default=4)
    s = sub.add_parser("blind")
    s.add_argument("--round", type=int, default=5)
    sub.add_parser("metrics")
    a = ap.parse_args()
    if a.cmd == "plan":
        for n, t in plan():
            print(f"{n:30s} {t}")
    elif a.cmd == "ours":
        render_ours([x for x in a.only.split(",") if x], a.jobs)
    elif a.cmd == "blind":
        make_blind(a.round)
    elif a.cmd == "metrics":
        for r in metrics():
            print(json.dumps(r))


if __name__ == "__main__":
    _main()
