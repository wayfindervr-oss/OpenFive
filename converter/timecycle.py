"""Timecycle keyframes (``common/data/timecycle/w_<weather>.xml``, the update
copy first) -> one environment snapshot for a time of day.

    _tools\\py\\Scripts\\python.exe converter\\timecycle.py --weather clear --time 14:00

Each variable holds 13 keyframes, one per ``<sample>`` of
``common/data/levels/gta5/time.xml``: hours 00, 05, 06, 07, 10, 12, 16, 17,
18, 19, 20, 21, 22, each with a ``duration`` (hours the key is held before it
starts blending; 4 for the 00:00 key, 0 otherwise). The blend into the next key
runs from hour + duration to the next key's hour; the 22:00 key blends into
the 00:00 key at 24 h. This is CodeWalker's Timecycle.SetTime rule. (Rounds
1-3 assumed 00 ... 13 ... 24 h with a 24 h key equal to 00 h: wrong for the
12:00, 22:00 and 00-05 keys.) Both regions (GLOBAL, URBAN) are written.
``visualsettings.dat`` static values (sky.*, etc.) are added too.

Output (derived from the player's files, gitignored):
``gamedata/scenes/timecycle_<weather>_<hhmm>.json``.
"""

from __future__ import annotations

import argparse
import json
import re
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

from gta5 import mapindex  # noqa: E402
from gta5.assets import ArchiveCache  # noqa: E402
from gta5.paths import REPO_ROOT  # noqa: E402

# time.xml <sample hour= duration=> (the defaults when time.xml is not read)
SAMPLE_HOURS = [0, 5, 6, 7, 10, 12, 16, 17, 18, 19, 20, 21, 22]
SAMPLE_DURATIONS = [4, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]


def parse_time_xml(text: str) -> dict:
    """common/data/levels/gta5/time.xml: keyframe samples (hour, duration) and
    the sun / moon orbit settings (suninfo sun_roll / sun_yaw, mooninfo
    moon_roll / wobble)."""
    def attrs(tag: str) -> dict[str, float]:
        m = re.search(rf"<{tag}\b([^>]*)/?>", text)
        out: dict[str, float] = {}
        if m:
            for k, v in re.findall(r'(\w+)="([^"]*)"', m.group(1)):
                try:
                    out[k] = float(v)
                except ValueError:
                    pass
        return out
    samples = [[float(h), float(d)] for h, d in
               re.findall(r'<sample\b[^>]*\bhour="([\d.]+)"[^>]*\bduration="([\d.]+)"', text)]
    return {"samples": samples, "sun": attrs("suninfo"), "moon": attrs("mooninfo")}


def segment(hour: float, hours: list[float], durations: list[float]) -> tuple[int, int, float]:
    """(key, next key, blend) at ``hour`` under the time.xml rule."""
    h = hour % 24.0
    n = len(hours)
    for i in range(n):
        last = i == n - 1
        nxt_h = hours[0] + 24.0 if last else hours[i + 1]
        if (hours[i] <= h < nxt_h) or last:
            if last and h < hours[i]:
                h += 24.0   # before the first key: still in the last segment
            rng = (nxt_h - hours[i]) - durations[i]
            t = (h - (hours[i] + durations[i])) / rng if rng > 1e-6 else 1.0
            return i, (0 if last else i + 1), min(max(t, 0.0), 1.0)
    return 0, 0, 0.0


def find(data_files, name: str):
    """Prefer the title-update copy, then the base game."""
    cands = [(a, e) for n, a, e in data_files if n == name and ("timecycle" in e or name.endswith(".dat"))
             and "dlcpacks" not in a and "dlc_patch" not in e]
    cands.sort(key=lambda l: 0 if l[0].startswith("update/") else 1)
    return cands[0] if cands else None


def parse(text: str) -> dict[str, dict[str, list[float]]]:
    out = {}
    for rm in re.finditer(r'<region name="(\w+)">(.*?)</region>', text, re.S):
        vals = {}
        for m in re.finditer(r"<(\w+)>([^<]*)</\1>", rm.group(2)):
            v = m.group(2).split()
            try:
                vals[m.group(1)] = [float(x) for x in v]
            except ValueError:
                continue
        out[rm.group(1)] = vals
    return out


def sample(vals: list[float], hour: float, hours: list[float] | None = None,
           durations: list[float] | None = None) -> float:
    hours = hours or SAMPLE_HOURS
    durations = durations or SAMPLE_DURATIONS
    if len(vals) != len(hours):
        return vals[0] if vals else 0.0
    i, j, t = segment(hour, hours, durations)
    return vals[i] * (1 - t) + vals[j] * t


def visual_settings(text: str) -> dict[str, float]:
    out = {}
    for line in text.splitlines():
        line = line.split("#", 1)[0].strip()
        parts = line.split()
        if len(parts) == 2:
            try:
                out[parts[0]] = float(parts[1])
            except ValueError:
                pass
    return out


def build(weather: str, hour: int, minute: int) -> Path:
    _y, _e, data_files = mapindex.load()
    ac = ArchiveCache()
    loc = find(data_files, f"w_{weather.lower()}.xml")
    if loc is None:
        raise FileNotFoundError(f"w_{weather.lower()}.xml")
    regions = parse(ac.read(loc).decode("utf-8", "replace"))
    t = hour + minute / 60.0
    doc = {"weather": weather, "hour": hour, "minute": minute, "source": "/".join(loc),
           "sample_hours": SAMPLE_HOURS,
           "regions": {r: {k: round(sample(v, t), 6) for k, v in vals.items()} for r, vals in regions.items()}}
    vs = find(data_files, "visualsettings.dat")
    if vs:
        doc["visualsettings"] = visual_settings(ac.read(vs).decode("utf-8", "replace"))
    out = REPO_ROOT / "gamedata" / "scenes" / f"timecycle_{weather.lower()}_{hour:02d}{minute:02d}.json"
    out.parent.mkdir(parents=True, exist_ok=True)
    out.write_text(json.dumps(doc, indent=0))
    return out


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--weather", default="clear")
    ap.add_argument("--time", default="14:00")
    a = ap.parse_args()
    h, m = (int(x) for x in a.time.split(":"))
    print(build(a.weather, h, m))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
