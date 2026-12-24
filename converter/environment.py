"""Environment data for the Quest path (roadmap step 2): time of day, weather,
night lighting, water. Everything comes from the player's own files.

    _tools\\py\\Scripts\\python.exe converter\\environment.py                 # all stages
    _tools\\py\\Scripts\\python.exe converter\\environment.py --stage timecycle|lights|textures|pack
    _tools\\py\\Scripts\\python.exe converter\\environment.py --stage terrainshadow   # needs the quest pack's build cache

Sources (FORMATS.md, "Environment"):

* ``common/data/levels/gta5/weather.xml`` (update copy first): weather types
  (Sun, Cloud, Wind, Rain, Snow, Fog, Lightning, particle setting names,
  timecycle file) and the weather cycle (type, TimeMult);
* ``common/data/timecycle/w_<type>.xml``: the 13 keyframes of every variable
  for every weather type (GLOBAL region);
* ``common/data/visualsettings.dat``: static values (distant lights, LOD
  light ranges, emissive night hours, puddles, rain particle count, exposure);
* ``common/data/effects/vfxlightningsettings.xml``: lightning bursts;
* ``common/data/levels/gta5/weather/*_emitter_*.xml`` / ``*_render_*.xml``:
  rain and snow particle boxes, speeds, sizes, colours;
* LOD lights (``lodlights_*.ymap`` CMapData.LODLightsSOA + their parent
  ``distlodlights_*.ymap`` DistantLODLightsSOA): every map light of the
  island (position, colour, intensity, range, cone, hours);
* textures: ``graphics.ytd`` (distant_light, corona, water bump/noise,
  puddle mask, puddle ripples, lightning), ``skydome.ytd`` (moon, stars).

Output (derived from the player's files, gitignored): ``gamedata/env/``
(environment.json, lights.bin, tex/*.png) and ``build/questcity_env.pck``.
"""

from __future__ import annotations

import argparse
import json
import math
import os
import re
import subprocess
import sys
import time
from pathlib import Path

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parent))

import timecycle as tcy  # noqa: E402
from gta5.hashes import meta_hash  # noqa: E402
from gta5.paths import REPO_ROOT, godot_exe, work_dir  # noqa: E402

ENV_DIR = REPO_ROOT / "gamedata" / "env"
TEX_OUT = ENV_DIR / "tex"
BUILD_DIR = REPO_ROOT / "build"
PACK_PATH = BUILD_DIR / "questcity_env.pck"
GODOT = godot_exe()
if (not GODOT.is_file() and not os.environ.get("QC_GODOT") and work_dir() is None
        and len(REPO_ROOT.parents) > 2 and REPO_ROOT.parent.name == "worktrees"):  # a worktree: the shared tools of the main checkout
    GODOT = REPO_ROOT.parents[2] / "_tools" / "godot" / GODOT.name

# engine constants the data does not carry (documented in FORMATS.md)
# one weather-cycle TimeMult unit, in game minutes (1 game hour = 2 real minutes)
CYCLE_UNIT_MINUTES = 60.0
# the change from one cycle entry to the next is blended over this many game minutes
TRANSITION_MINUTES = 60.0


def to_godot(p) -> list[float]:
    return [float(p[0]), float(p[2]), float(-p[1])]


# ---------------------------------------------------------------------------
# weather.xml


def _strip_comments(t: str) -> str:
    return re.sub(r"<!--.*?-->", "", t, flags=re.S)


def _num(v: str):
    if v in ("true", "false"):
        return v == "true"
    try:
        return float(v)
    except ValueError:
        return v


def parse_weather_xml(text: str) -> dict:
    """-> {"types": [{name, params{...}, drop, mist, ground, timecycle, clouds}],
    "cycle": [[name, time_mult], ...], "gpufx": {name: {...}}}"""
    t = _strip_comments(text)
    out: dict = {"types": [], "cycle": [], "gpufx": {}}
    sec = t.split("<WeatherTypes>", 1)[1].split("</WeatherTypes>", 1)[0] if "<WeatherTypes>" in t else ""
    for it in re.findall(r"<Item>(.*?)</Item>", sec, re.S):
        nm = re.search(r"<Name>\s*([^<\s]+)\s*</Name>", it)
        if not nm:
            continue
        params = {k: _num(v) for k, v in re.findall(r'<(\w+)\s+value="([^"]*)"\s*/>', it)}
        texts = dict((k, v.strip()) for k, v in re.findall(r"<(\w+)>([^<]+)</\1>", it))
        tcf = texts.get("TimeCycleFilename", "")
        out["types"].append({
            "name": nm.group(1).upper(),
            "params": params,
            "drop": texts.get("DropSettingName", "-"),
            "mist": texts.get("MistSettingName", "-"),
            "ground": texts.get("GroundSettingName", "-"),
            "timecycle": tcf.replace("\\", "/").rsplit("/", 1)[-1].lower(),
            "clouds": texts.get("CloudSettingsName", ""),
        })
    sec = t.split("<WeatherCycles>", 1)[1].split("</WeatherCycles>", 1)[0] if "<WeatherCycles>" in t else ""
    for it in re.findall(r"<Item>(.*?)</Item>", sec, re.S):
        cn = re.search(r"<CycleName>\s*([^<\s]+)\s*</CycleName>", it)
        tm = re.search(r'<TimeMult\s+value="([^"]*)"', it)
        if cn:
            out["cycle"].append([cn.group(1).upper(), float(tm.group(1)) if tm else 1.0])
    sec = t.split("<WeatherGpuFx>", 1)[1].split("</WeatherGpuFx>", 1)[0] if "<WeatherGpuFx>" in t else ""
    for it in re.findall(r"<Item>(.*?)</Item>", sec, re.S):
        nm = re.search(r"<Name>\s*([^<\s]+)\s*</Name>", it)
        if not nm:
            continue
        d = {k: _num(v) for k, v in re.findall(r'<(\w+)\s+value="([^"]*)"\s*/>', it)}
        d.update({k: v.strip() for k, v in re.findall(r"<(\w+)>([^<]+)</\1>", it)})
        d.pop("Name", None)
        out["gpufx"][nm.group(1)] = d
    return out


def cycle_stats(cycle: list, unit_minutes: float = CYCLE_UNIT_MINUTES) -> dict:
    """Weather probabilities from the cycle (share of cycle time per type),
    the mean stay of each type, and next-type frequencies."""
    total = sum(m for _, m in cycle) or 1.0
    share: dict[str, float] = {}
    stays: dict[str, list] = {}
    nxt: dict[str, dict[str, int]] = {}
    for i, (n, m) in enumerate(cycle):
        share[n] = share.get(n, 0.0) + m / total
        stays.setdefault(n, []).append(m * unit_minutes)
        nn = cycle[(i + 1) % len(cycle)][0]
        if nn != n:
            nxt.setdefault(n, {})
            nxt[n][nn] = nxt[n].get(nn, 0) + 1
    return {"total_units": total, "cycle_minutes": total * unit_minutes,
            "probability": {k: round(v, 5) for k, v in sorted(share.items(), key=lambda kv: -kv[1])},
            "mean_stay_minutes": {k: round(sum(v) / len(v), 1) for k, v in stays.items()},
            "next": nxt}


def weather_at(cycle: list, game_minutes: float, unit_minutes: float = CYCLE_UNIT_MINUTES,
               transition: float = TRANSITION_MINUTES) -> tuple[str, str, float]:
    """(current, next, blend 0..1) at an absolute game time: the cycle runs
    entry by entry (TimeMult units each) and wraps; the last ``transition``
    minutes of an entry blend into the next one. Mirrors quest_weather.gd."""
    total = sum(m for _, m in cycle) * unit_minutes
    t = game_minutes % total
    for i, (n, m) in enumerate(cycle):
        d = m * unit_minutes
        if t < d:
            nn = cycle[(i + 1) % len(cycle)][0]
            tr = min(transition, d)
            f = (t - (d - tr)) / tr if t > d - tr and nn != n else 0.0
            return n, nn, max(0.0, min(1.0, f))
        t -= d
    return cycle[-1][0], cycle[0][0], 0.0


# ---------------------------------------------------------------------------
# generic attribute XML (particle settings, lightning)


def parse_attr_xml(text: str) -> dict:
    """Flatten ``<tag value="v"/>`` and ``<tag x= y= z= w=/>`` and ``<tag>text</tag>``
    elements into {path: value}; nested paths are joined with '.'. Repeated
    item lists keep the first item only (enough for the settings used)."""
    t = _strip_comments(text)
    out: dict = {}
    stack: list[str] = []
    seen_items: dict[str, int] = {}
    for m in re.finditer(r"<(/?)([\w:]+)([^>]*?)(/?)>([^<]*)", t):
        close, tag, attrs, selfclose, tail = m.groups()
        if tag.startswith("?"):
            continue
        if close:
            if stack:
                stack.pop()
            continue
        path = ".".join(stack[1:] + [tag]) if stack else tag
        av = dict(re.findall(r'(\w+)="([^"]*)"', attrs))
        if tag == "Item":
            k = ".".join(stack[1:])
            seen_items[k] = seen_items.get(k, 0) + 1
        skip = any(seen_items.get(".".join(stack[1:i + 1]), 0) > 1 for i in range(len(stack)))
        if not skip:
            if "value" in av:
                out[path] = _num(av["value"])
            elif any(k in av for k in ("x", "y", "z", "w")):
                out[path] = [float(av[k]) for k in ("x", "y", "z", "w") if k in av]
            elif not selfclose and tail.strip() and "content" not in av:
                out[path] = _num(tail.strip())
            elif "content" in av and tail.strip():
                out[path] = [float(x) for x in tail.split()]
        if not selfclose:
            stack.append(tag)
    return out


# ---------------------------------------------------------------------------
# timecycle


def blend_frames(a: dict, b: dict, f: float) -> dict:
    """Blend two sampled timecycle frames (weather transition)."""
    return {k: a[k] * (1 - f) + b.get(k, a[k]) * f for k in a}


def sample_frame(tc: dict[str, list[float]], hour: float) -> dict[str, float]:
    """All variables of one weather at ``hour`` (wraps at 24; time.xml key layout)."""
    h = hour % 24.0
    return {k: tcy.sample(v, h) for k, v in tc.items()}


# ---------------------------------------------------------------------------
# LOD lights


# one light = 17 float32 (lights.bin): Godot position xyz, direction xyz,
# colour rgb (sRGB 0..1), intensity, falloff (m), falloff exponent,
# cone inner / outer (deg; capsule: extent in m), corona intensity,
# hour flags (24 bits), state (flags byte | category << 8)
LIGHT_FLOATS = 17
# value scales of the quantised LOD light fields, matched against the
# drawables' own CLightAttr (prop_streetlight_01: intensity 32 = byte 170,
# cone inner 10 deg = byte 14, prop_wall_light_01a: intensity 8 = byte 42)
LOD_INTENSITY_SCALE = 48.0 / 255.0
LOD_ANGLE_SCALE = 180.0 / 255.0
LOD_CORONA_SCALE = 1.0 / 32.0
STATE_STREETLIGHT = 0x01   # timeAndStateFlags bit 24
CATEGORY_NAMES = ("small", "medium", "large")


def decode_lod_lights(direction: np.ndarray, falloff, falloff_exp, time_state, cone_inner, cone_outer, corona,
                      position: np.ndarray, rgbi, category: int) -> np.ndarray:
    """LODLightsSOA (+ the parent's DistantLODLightsSOA) -> (n, 17) float32.
    timeAndStateFlags: bits 0-23 hours on, bit 24 street light, bits 26-28
    light type (1 point, 2 spot, 4 capsule); RGBI: intensity byte << 24 | r << 16
    | g << 8 | b."""
    n = len(position)
    out = np.zeros((n, LIGHT_FLOATS), np.float32)
    pos = np.asarray(position, np.float64).reshape(n, 3)
    d = np.asarray(direction, np.float64).reshape(n, 3)
    out[:, 0], out[:, 1], out[:, 2] = pos[:, 0], pos[:, 2], -pos[:, 1]
    out[:, 3], out[:, 4], out[:, 5] = d[:, 0], d[:, 2], -d[:, 1]
    c = np.asarray(rgbi, np.uint32)
    out[:, 6] = ((c >> 16) & 0xFF) / 255.0
    out[:, 7] = ((c >> 8) & 0xFF) / 255.0
    out[:, 8] = (c & 0xFF) / 255.0
    out[:, 9] = ((c >> 24) & 0xFF) * LOD_INTENSITY_SCALE
    out[:, 10] = np.asarray(falloff, np.float32)
    out[:, 11] = np.asarray(falloff_exp, np.float32)
    ts = np.asarray(time_state, np.uint32)
    typ = (ts >> 26) & 7
    out[:, 12] = np.asarray(cone_inner, np.float32) * LOD_ANGLE_SCALE
    co = np.asarray(cone_outer, np.float32)
    # capsules keep the raw extent byte (metres / 4 assumed: the extent field)
    out[:, 13] = np.where(typ == 4, co / 4.0, co * LOD_ANGLE_SCALE)
    out[:, 14] = np.asarray(corona, np.float32) * LOD_CORONA_SCALE
    out[:, 15] = (ts & 0xFFFFFF).astype(np.float32)
    out[:, 16] = ((ts >> 24) & 0xFF).astype(np.float32) + float(category) * 256.0
    return out


def light_type(state: float) -> int:
    return (int(state) & 0xFF) >> 2 & 7


def light_on(hour_flags: float, hour: float) -> bool:
    return bool((int(hour_flags) >> (int(math.floor(hour)) % 24)) & 1)


def _field(sv, name: str):
    from gta5.meta import label
    return sv.values.get(name, sv.values.get(label(meta_hash(name))))


def _vec_array(c, a) -> np.ndarray:
    raw = c.array_bytes(a, 12)
    return np.frombuffer(raw, "<f4").reshape(-1, 3)


def lights_stage(log=print) -> dict:
    """Every LOD light of the active map (story-mode setup), whole island."""
    import build_scene as bs
    from gta5.meta import Meta
    ms = bs.MapState()
    by_hash = {ms.ymaps[i]["hash"]: i for i in ms.active}
    parts = []
    files = 0
    for i in ms.active:
        y = ms.ymaps[i]
        if not y["name"].startswith(("lodlights_", "hei_lodlights_")) and "lodlights" not in y["name"]:
            continue
        if y["name"].startswith(("distlodlights", "hei_distlodlights")) or "distantlights" in y["name"]:
            continue
        if y["flags"] & 1 or "prologue" in y["name"]:
            continue  # script-requested IPL groups (North Yankton prologue): not the story-mode island
        pi = by_hash.get(y["parent"])
        if pi is None:
            continue
        r = ms.ac.read(tuple(y["loc"]))
        m = Meta(r.system, r.graphics)
        lod = _field(m.root(), "LODLightsSOA")
        rp = ms.ac.read(tuple(ms.ymaps[pi]["loc"]))
        mp = Meta(rp.system, rp.graphics)
        dist = _field(mp.root(), "DistantLODLightsSOA")
        if lod is None or dist is None:
            continue
        pos = _vec_array(mp, _field(dist, "position"))
        if not len(pos):
            continue
        rgbi = mp.array(_field(dist, "RGBI"))
        d = _vec_array(m, _field(lod, "direction"))
        if len(d) != len(pos):
            log(f"  {y['name']}: {len(d)} LOD lights for {len(pos)} positions, skipped")
            continue
        arr = decode_lod_lights(d, m.array(_field(lod, "falloff")), m.array(_field(lod, "falloffExponent")),
                                m.array(_field(lod, "timeAndStateFlags")), m.array(_field(lod, "coneInnerAngle")),
                                m.array(_field(lod, "coneOuterAngleOrCapExt")), m.array(_field(lod, "coronaIntensity")),
                                pos, rgbi, int(_field(dist, "category") or 0))
        parts.append(arr)
        files += 1
    lights = np.concatenate(parts) if parts else np.zeros((0, LIGHT_FLOATS), np.float32)
    # identical lights from overlapping pack copies: keep one per position + colour
    key = np.round(lights[:, [0, 1, 2, 6, 7, 8]] * 100).astype(np.int64)
    _, keep = np.unique(key, axis=0, return_index=True)
    lights = lights[np.sort(keep)]
    # spatial order (512 m tiles) so the runtime grid is built in one pass
    tile = np.floor(lights[:, 0] / 512.0) * 100000 + np.floor(lights[:, 2] / 512.0)
    lights = lights[np.argsort(tile, kind="stable")]
    ENV_DIR.mkdir(parents=True, exist_ok=True)
    (ENV_DIR / "lights.bin").write_bytes(lights.astype("<f4").tobytes())
    st = lights[:, 16].astype(np.int64)
    types = ((st & 0xFF) >> 2) & 7
    stats = {"files": files, "lights": int(len(lights)),
             "street": int(((st & STATE_STREETLIGHT) != 0).sum()),
             "types": {str(t): int((types == t).sum()) for t in np.unique(types)},
             "categories": {CATEGORY_NAMES[c] if c < 3 else str(c): int((st >> 8 == c).sum()) for c in np.unique(st >> 8)},
             "hour_masks": {f"0x{int(k):06x}": int(v) for k, v in zip(*np.unique(lights[:, 15], return_counts=True))
                            if v > 200}}
    log(f"lights: {stats}")
    return stats


# ---------------------------------------------------------------------------
# HD lights: the LOD lights' own drawables (CLightAttr), index-aligned side table

# lights_hd.bin: HD_FLOATS float32 per lights.bin light (same order):
#   0 matched (1 = an HD drawable light was found at the LOD light's position),
#   1 corona size, 2 corona intensity, 3 corona z bias (CLightAttr 0x5C / 0x6C / 0x70),
#   4 HD time flags (bits 0-23 hours), 5 intensity, 6 falloff (m), 7 falloff exponent,
#   8 cone inner, 9 cone outer (deg), 10 flags bits 0-23, 11 flags bits 24-31,
#   12 match distance (m), 13 the entity's lodDist (m: the HD light exists while its entity is drawn)
# The LOD light's corona byte is ~8 x the HD corona intensity (CLightAttr 0x6C), and 0 where the HD
# corona size is 0 (23,191 lights; island-wide, step 2 round 19): lights.bin keeps byte / 32.
HD_FLOATS = 14
HD_MATCH_TOL = 0.25   # m: the LOD light's position against the HD light's world position
HD_SEARCH = 24.0      # m: entities whose origin is within this of the LOD light are searched
HD_CELL = 32.0
HD_LOD_LEVELS = (0, 5)   # LODTYPES_DEPTH_HD, LODTYPES_DEPTH_ORPHANHD


class _ArchLights:
    """Archetype hash -> [(local position, direction, CLightAttr)], read lights-only (cached by file)."""

    def __init__(self, ac, idx) -> None:
        self.ac, self.idx = ac, idx
        self._arch: dict[int, list] = {}
        self._file: dict[tuple, dict] = {}
        self.reads = 0
        self.errors = 0

    def _read(self, loc: tuple, kind: str) -> dict:
        if loc not in self._file:
            from gta5.drawable import resource_lights
            try:
                self._file[loc] = resource_lights(self.ac.read(loc), kind)
            except Exception:  # noqa: BLE001
                self.errors += 1
                self._file[loc] = {}
            self.reads += 1
            if len(self._file) > 4096:   # bounded: dictionaries are shared by neighbours, single files are not
                self._file.pop(next(iter(self._file)))
        return self._file[loc]

    def get(self, h: int) -> list:
        if h in self._arch:
            return self._arch[h]
        out: list = []
        arch = self.idx.archetypes.get(h)
        if arch is not None and arch.get("kind") != "mlo":
            if arch.get("drawable_dictionary"):
                from gta5.assets import _priority
                locs = sorted(self.idx.files.get("ydd", {}).get(arch["drawable_dictionary"], []),
                              key=lambda l: (_priority(l[0]), l[0]))
                for loc in locs:
                    d = self._read(tuple(loc), "ydd")
                    if h in d:
                        out = d[h]
                        break
            else:
                for key in ([arch["asset_name"]] if arch.get("asset_name") else []) + [h]:
                    loc = self.idx.locate("ydr", key)
                    if loc:
                        out = self._read(tuple(loc), "ydr").get(0, [])
                        break
                    loc = self.idx.locate("yft", key)
                    if loc:
                        out = self._read(tuple(loc), "yft").get(0, [])
                        break
        self._arch[h] = out
        return out


def match_hd_lights(lod: np.ndarray, ents: np.ndarray, arch_lights, tol: float = HD_MATCH_TOL,
                    search: float = HD_SEARCH, log=print) -> np.ndarray:
    """For every LOD light (lights.bin rows, Godot coordinates) the CLightAttr of
    the HD entity light at its position: the nearest entity light of the same
    type within ``tol`` m among the entities (mapindex.ENTITY_DTYPE rows) whose
    origin is within ``search`` m. ``arch_lights(h)`` -> [(local pos, local dir,
    LightAttr)]. Returns (n, HD_FLOATS) float32 (row 0 = 0: no match)."""
    from gta5.drawable import quat_matrix
    n = len(lod)
    out = np.zeros((n, HD_FLOATS), np.float32)
    # LOD light positions back to GTA (x, -z, y)
    lp = np.stack([lod[:, 0], -lod[:, 2], lod[:, 1]], 1).astype(np.float64)
    ltype = ((lod[:, 16].astype(np.int64) & 0xFF) >> 2) & 7
    grid: dict[tuple, list[int]] = {}
    epos = ents["pos"].astype(np.float64)
    for k in range(len(ents)):
        grid.setdefault((int(epos[k, 0] // HD_CELL), int(epos[k, 1] // HD_CELL)), []).append(k)
    world: dict[int, list] = {}   # entity row -> [(world pos, type, light)]

    def ent_lights(k: int) -> list:
        if k not in world:
            ls = arch_lights(int(ents["archetype"][k]))
            if not ls:
                world[k] = []
            else:
                q = ents["rot"][k].astype(np.float64)
                M = quat_matrix((-q[0], -q[1], -q[2], q[3])) @ np.diag([ents["scale_xy"][k], ents["scale_xy"][k], ents["scale_z"][k]])
                world[k] = [(epos[k] + M @ p, la.light_type, la) for p, _d, la in ls]
        return world[k]

    reach = int(math.ceil(search / HD_CELL))
    t0 = time.time()
    for i in range(n):
        p = lp[i]
        cx, cy = int(p[0] // HD_CELL), int(p[1] // HD_CELL)
        best = (tol, None, -1)
        cands = []
        for dx in range(-reach, reach + 1):
            for dy in range(-reach, reach + 1):
                for k in grid.get((cx + dx, cy + dy), ()):
                    d2 = float(((epos[k, :2] - p[:2]) ** 2).sum())
                    if d2 <= search * search:
                        cands.append((d2, k))
        cands.sort()
        for _d2, k in cands:
            for wp, typ, la in ent_lights(k):
                if typ != ltype[i]:
                    continue
                d = float(np.linalg.norm(wp - p))
                if d < best[0]:
                    best = (d, la, k)
            if best[1] is not None and best[0] < 0.02:
                break
        la = best[1]
        if la is not None:
            out[i] = (1.0, la.corona_size, la.corona_intensity, la.corona_z_bias, float(la.time_flags & 0xFFFFFF),
                      la.intensity, la.falloff, la.falloff_exponent, la.cone_inner, la.cone_outer,
                      float(la.flags & 0xFFFFFF), float((la.flags >> 24) & 0xFF), best[0],
                      float(ents["lod_dist"][best[2]]))
        if i and i % 5000 == 0:
            log(f"  hd lights: {i} / {n}, matched {int(out[:i, 0].sum())}, {time.time() - t0:.0f} s")
    return out


def hdlights_stage(log=print, near: tuple[float, float, float] | None = None) -> dict:
    """lights_hd.bin: per LOD light of lights.bin its HD drawable light's CLightAttr
    (corona size / intensity / z bias, time flags, ...). ``near`` = (x, y, r)
    GTA: only the LOD lights within r m (a test run; the others stay unmatched)."""
    import build_scene as bs
    ms = bs.MapState()
    lights = np.frombuffer((ENV_DIR / "lights.bin").read_bytes(), "<f4").reshape(-1, LIGHT_FLOATS)
    rows = []
    for yi in ms.active:
        y = ms.ymaps[yi]
        if y["flags"] & 1 or "prologue" in y["name"]:
            continue
        e = ms.entities(yi)
        rows.append(e[np.isin(e["lod_level"], HD_LOD_LEVELS) & (e["mlo"] == 0)])
    ents = np.concatenate(rows)
    sel = np.arange(len(lights))
    if near is not None:
        gx, gy, r = near
        sel = np.nonzero((lights[:, 0] - gx) ** 2 + (-lights[:, 2] - gy) ** 2 <= r * r)[0]
        ents = ents[((ents["pos"][:, 0] - gx) ** 2 + (ents["pos"][:, 1] - gy) ** 2) <= (r + HD_SEARCH + 50) ** 2]
    al = _ArchLights(ms.ac, ms.idx)
    t0 = time.time()
    out = np.zeros((len(lights), HD_FLOATS), np.float32)
    out[sel] = match_hd_lights(lights[sel], ents, al.get, log=log)
    if near is None:
        (ENV_DIR / "lights_hd.bin").write_bytes(out.astype("<f4").tobytes())
    m = out[sel, 0] > 0
    lt = ((lights[sel, 16].astype(np.int64) & 0xFF) >> 2) & 7
    hrs_l = lights[sel, 15].astype(np.int64)
    hrs_h = out[sel, 4].astype(np.int64)
    stats = {"lights": int(len(sel)), "entities": int(len(ents)), "matched": int(m.sum()),
             "matched_by_type": {str(t): [int((m & (lt == t)).sum()), int((lt == t).sum())] for t in (1, 2, 4)},
             "hours_differ": int((m & (hrs_l != hrs_h)).sum()),
             "hour_pairs": {f"0x{a:06x}->0x{b:06x}": int(c) for (a, b), c in
                            zip(*np.unique(np.stack([hrs_l[m], hrs_h[m]], 1), axis=0, return_counts=True))
                            if a != b and c >= 20} if m.any() else {},
             "corona_intensity_mean": round(float(out[sel][m, 2].mean()), 3) if m.any() else 0.0,
             "corona_size_mean": round(float(out[sel][m, 1].mean()), 3) if m.any() else 0.0,
             "archetypes_read": al.reads, "read_errors": al.errors, "seconds": round(time.time() - t0, 1)}
    log(f"hd lights: {stats}")
    return stats


# ---------------------------------------------------------------------------
# textures

TEXTURES = {
    ("update/update.rpf", "x64/textures/graphics.ytd"): ["distant_light", "corona", "waterbump", "waterbump2",
                                                         "waternoise", "puddle_layout", "lightning", "cloudnoise", "waterfog",
                                                         # boats round 2: the water foam map, the boats' wake (BoatWake)
                                                         "waterfoam",
                                                         # the sun's lens flare elements (lensflare.json nTexture 0-3)
                                                         "flare_animorphic", "flare_artefact", "flare_chromatic",
                                                         "flare_corona"],
    # the weather GPU particles' own textures (weather.xml gpufx diffuseName): snow 2 x 2 flakes, rain 1 x 4 streaks,
    # mist 1 x 2 puffs, rain_anim the ground splashes (render settings textureRowsColsStartEnd)
    ("x64a.rpf", "textures/fxweather.ytd"): ["snow", "rain", "mist", "rain_anim"],
    ("x64a.rpf", "textures/skydome.ytd"): ["moon-new", "starfield"],
}


# particle textures: ptxFxList (YPT) +0x20 -> its texture dictionary
PTFX_TEXTURES = {
    ("update/update.rpf/x64/patch/data/effects/ptfx.rpf", "core.ypt"): ["ptfx_snow_flake"],
}
# Detail maps (round 5, pack v8 spec): normal_spec_detail's DetailSampler
# names ENV_* textures that live in the road / district txds, not in the
# drawables' own chain (e.g. dt1_rd1_r1_28: IM_Road_001 -> ENV_NOISE_CONCRETE,
# detailSettings (1.35, 0, 7.5, 8)). 128 x 128 ATI2 (BC5): two channels.
# Copied from the first ytd that holds them; written to gamedata/env/detail/
# (the desktop side path; pack v8 carries them as a shared array).
DETAIL_TEXTURES = {
    ("x64i.rpf/levels/gta5/_citye/downtown_01/fwy_02.rpf", "fwy_02_road.ytd"): ["env_noise_concrete", "env_smooth_concrete2"],
}
DETAIL_OUT = ENV_DIR / "detail"


def detail_stage(ac, log=print) -> list[str]:
    from PIL import Image
    from gta5.ytd import parse_ytd
    DETAIL_OUT.mkdir(parents=True, exist_ok=True)
    out = []
    for loc, names in DETAIL_TEXTURES.items():
        td = parse_ytd(ac.read(loc))
        for n in names:
            t = td.get(n)
            if t is None:
                log(f"  detail texture {n} missing in {loc[1]}")
                continue
            Image.fromarray(t.decode(0), "RGBA").save(DETAIL_OUT / f"{n}.png")
            out.append(n)
    log(f"detail: {out}")
    return out


DECAL_TEXTURES = {
    ("update/update.rpf", "x64/textures/fxdecal.ytd"): ["fxdecal_footprints"],
}


def ypt_textures(res):
    """Texture dictionary of a particle effects list (YPT): pointer at +0x20."""
    from gta5.rsc7 import ROOT, ResourceReader
    from gta5.ytd import read_texture_dictionary
    rr = ResourceReader.of(res)
    (p,) = rr.unpack("<Q", ROOT + 0x20)
    return read_texture_dictionary(rr, p)


def textures_stage(ac, log=print) -> list[str]:
    from PIL import Image
    from gta5.ytd import parse_ytd
    TEX_OUT.mkdir(parents=True, exist_ok=True)
    out = []
    for loc, names in TEXTURES.items():
        td = parse_ytd(ac.read(loc))
        for n in names:
            t = td.get(n)
            if t is None:
                log(f"  texture {n} missing in {loc[1]}")
                continue
            Image.fromarray(t.decode(0), "RGBA").save(TEX_OUT / f"{n}.png")
            out.append(n)
        # puddle ripple animation: 64 frames of 32x32 normals -> one 8x8 atlas
        frames = sorted((t for t in td.textures if t.name.lower().startswith("puddlenormal_")), key=lambda t: t.name)
        if frames:
            atlas = np.zeros((8 * 32, 8 * 32, 4), np.uint8)
            for k, t in enumerate(frames[:64]):
                atlas[(k // 8) * 32:(k // 8) * 32 + 32, (k % 8) * 32:(k % 8) * 32 + 32] = t.decode(0)
            Image.fromarray(atlas, "RGBA").save(TEX_OUT / "puddle_ripples.png")
            out.append(f"puddle_ripples ({len(frames)} frames)")
    from gta5.ytd import parse_ytd as _pytd
    for loc, names in list(PTFX_TEXTURES.items()) + list(DECAL_TEXTURES.items()):
        try:
            td = ypt_textures(ac.read(loc)) if loc[1].endswith(".ypt") else _pytd(ac.read(loc))
        except Exception as ex:  # noqa: BLE001
            log(f"  {loc[1]}: {ex}")
            continue
        for n in names:
            t = td.get(n)
            if t is None:
                log(f"  texture {n} missing in {loc[1]}")
                continue
            Image.fromarray(t.decode(0), "RGBA").save(TEX_OUT / f"{n}.png")
            out.append(n)
    log(f"textures: {out}")
    return out


# ---------------------------------------------------------------------------
# lens flares (common/data/lensflare_<m|f|t>.xml: one CLensFlareSettings per protagonist)

LENSFLARE_FILES = {"michael": "lensflare_m.xml", "franklin": "lensflare_f.xml", "trevor": "lensflare_t.xml"}
# nTexture -> graphics.ytd texture (the elements' fields say which: 0 carries fAnimorphicScaleFactorU and sits on the
# light, 1 the ghosts along the axis with nSubGroup 1-4 = the 2 x 2 cells of flare_artefact, 2 fDistanceInnerOffset
# (rings round the light, the spectrum texture), 3 the white disc on the light)
LENSFLARE_TEXTURES = ["flare_animorphic", "flare_artefact", "flare_chromatic", "flare_corona"]
_UNSET = -4.3e8   # 0xCDCDCDCD as float: fields the tool left uninitialised


def parse_lensflare_xml(text: str) -> dict:
    """CLensFlareSettings -> {"settings": {name: value}, "elements": [{field: value}]} (colour 0xAABBGGRR ->
    [r, g, b] 0..1; uninitialised floats -> 0). The byte order is read off the pier 19:30 reference: its reddish ghost
    (dist -1.42, radius ~45 px of 990) is lensflare_t.xml's element at -1.420 (size 0.045, 0xFF002FFF), red as
    0xAABBGGRR and blue as 0xAARRGGBB."""
    t = _strip_comments(text)
    elements = []
    for blk in re.findall(r"<Item>\s*(<fDistFromLight.*?)</Item>", t, flags=re.S):
        e: dict = {}
        for k, v in re.findall(r'<(\w+) value="([^"]*)"', blk):
            if k == "color":
                c = int(v, 16)
                e["color"] = [round((c & 255) / 255.0, 4), round(((c >> 8) & 255) / 255.0, 4), round(((c >> 16) & 255) / 255.0, 4)]
            elif v in ("true", "false"):
                e[k] = v == "true"
            else:
                x = float(v)
                e[k] = 0.0 if x < _UNSET else x
        elements.append(e)
    tail = t.rsplit("</arrFlareTypeFX>", 1)[-1]
    settings = {k: float(v) for k, v in re.findall(r'<(\w+) value="([^"]*)"', tail)}
    return {"settings": settings, "elements": elements}


def lensflare_stage(ac, log=print) -> dict:
    """gamedata/env/lensflare.json: the three protagonists' sun flares (update copy first)."""
    out: dict = {"textures": LENSFLARE_TEXTURES, "flares": {}}
    for who, fn in LENSFLARE_FILES.items():
        text = _read_any(ac, [("update/update.rpf", f"common/data/{fn}"), ("common.rpf", f"data/{fn}")])
        if text is None:
            log(f"  lens flare {fn} missing")
            continue
        out["flares"][who] = parse_lensflare_xml(text)
        out["flares"][who]["source"] = fn
    ENV_DIR.mkdir(parents=True, exist_ok=True)
    (ENV_DIR / "lensflare.json").write_text(json.dumps(out, indent=1))
    st = {k: len(v["elements"]) for k, v in out["flares"].items()}
    log(f"lens flares: {st}")
    return st


# ---------------------------------------------------------------------------
# timecycle + weather + settings -> environment.json


def _find(data_files, name: str):
    return tcy.find(data_files, name)


def _read_any(ac, locs: list) -> str | None:
    for loc in locs:
        try:
            return ac.read(loc).decode("utf-8", "replace")
        except Exception:  # noqa: BLE001
            continue
    return None


PARTICLE_FILES = ["rainstorm_emitter_drop", "rainstorm_render_drop", "thunder_emitter_drop", "thunder_render_drop",
                  "snowlight_emitter_drop", "snowlight_render_drop", "snowheavy_emitter_drop", "snowheavy_render_drop",
                  "blizzard_emitter_drop", "blizzard_render_drop", "rainstorm_emitter_mist", "rainstorm_render_mist",
                  "snowheavy_emitter_mist", "snowheavy_render_mist", "blizzard_emitter_mist", "blizzard_render_mist"]


def tc_mod_files(data_files) -> list[tuple[str, str]]:
    """Every timecycle_mods_*.xml among the mounted data files (rows [file name, archive, path]), in load order:
    common.rpf, then update.rpf, then DLC packs (alphabetical), each by file name."""
    def rank(a: str) -> int:
        a = a.lower()
        return 0 if a.startswith("common.rpf") else (1 if a.startswith("update/update.rpf") else 2)
    out = []
    for row in data_files:
        if len(row) == 3 and re.fullmatch(r"timecycle_mods_\d+\.xml", str(row[0]).lower()):
            out.append((rank(row[1]), str(row[1]), str(row[0]), (row[1], row[2])))
    return [loc for *_k, loc in sorted(out)]


def parse_tc_modifiers(text: str, names: set[str] | None = None) -> dict:
    """timecycle_mods_*.xml: ``<modifier name=..>`` with ``<var>value strength</var>``
    rows (the game lerps the frame towards ``value`` by ``strength`` times the
    modifier's own strength) -> {name: {var: [value, strength]}}."""
    out = {}
    for m in re.finditer(r'<modifier name="([^"]+)"[^>]*>(.*?)</modifier>', text, re.S):
        if names is not None and m.group(1).strip().lower() not in names:
            continue
        rows = {}
        for k, v in re.findall(r"<(\w+)>([^<]*)</\1>", m.group(2)):
            try:
                f = [float(x) for x in v.split()]
            except ValueError:
                continue
            if len(f) == 2:
                rows[k] = f
        out[m.group(1).strip().lower()] = rows
    return out


# Timecycle regions (round 6): every w_*.xml has a GLOBAL and an URBAN region.
# How the game picks the region is not documented (time.xml lists
# <region name="URBAN"/>); the environment references support URBAN at Legion
# Square (popzone area PBOX: SNOW 18:00 +0.9 -> +0.3 EV, mean error 28.3 ->
# 26.6) and GLOBAL at the pier / beach (URBAN made them worse). The urban
# weight is 1 inside the popzone.ipl boxes of these areas (hypothesis, to be
# widened as references come in).
# Exposure round (10-25): the city's popzone areas, not PBOX alone. With the URBAN keys the night rows outside
# PBOX matched (Grove Street 23:00 -0.45 / -0.50 EV -> +0.07 / -0.16, Vespucci 23:00 -0.18 -> +0.06, Del Perro
# 23:00 -0.26 -> +0.08; fast preset) and Legion itself under the GLOBAL keys fell to -0.75 EV at 23:00 / 03:00:
# the city's night lift (light_natural_amb_* x 3.5-4 at 23:00) is the URBAN region's. Hills, desert, the
# mountains, Sandy Shores, Grapeseed and Paleto stay GLOBAL (INFERRED: no rule in popzone.ipl / zonebind.ymt).
URBAN_AREAS = ("PBOX", "LegSqu", "Downt", "DTVine", "WVine", "Vine", "Alta", "Burton", "Hawick", "Rockf", "Morn",
               "Richm", "Golf", "Movie", "Koreat", "LosPuer", "Mirr", "East_V", "DelPe", "DeLBe", "Beach", "Vesp",
               "VCana", "DelSol", "Murri", "LMesa", "STRAW", "RANCHO", "ChamH", "Davis", "Banning", "Elysian",
               "Termina", "ZP_ORT", "AirP", "Cypre", "EBuro", "TEXTI", "SKID", "Stad")


def parse_popzone_boxes(text: str, areas) -> list[list[float]]:
    """popzone.ipl ``zone`` rows: name, x0, y0, z0, x1, y1, z1, area, flag
    -> [[x0, y0, x1, y1], ...] (GTA x, y) of the zones whose area is listed."""
    want = {a.upper() for a in areas}
    out = []
    for line in text.splitlines():
        f = [x.strip() for x in line.split(",")]
        if len(f) >= 8 and f[7].upper() in want:
            try:
                out.append([float(f[1]), float(f[2]), float(f[4]), float(f[5])])
            except ValueError:
                pass
    return out


def timecycle_stage(ac, data_files, log=print) -> dict:
    wx = _read_any(ac, [("update/update.rpf", "common/data/levels/gta5/weather.xml"),
                        ("common.rpf", "data/levels/gta5/weather.xml")])
    if wx is None:
        raise FileNotFoundError("weather.xml")
    w = parse_weather_xml(wx)
    weathers = {}
    var_names: list[str] = []
    for wt in w["types"]:
        fn = wt["timecycle"] or f"w_{wt['name'].lower()}.xml"
        loc = _find(data_files, fn)
        if loc is None:
            log(f"  {wt['name']}: timecycle {fn} not found")
            continue
        regions = tcy.parse(ac.read(loc).decode("utf-8", "replace"))
        g = regions.get("GLOBAL") or next(iter(regions.values()))
        weathers[wt["name"]] = {"source": "/".join(loc), "vars": g, "urban": regions.get("URBAN", {})}
        for k in g:
            if k not in var_names:
                var_names.append(k)
    ref = weathers.get("CLEAR") or next(iter(weathers.values()))
    tc_out = {}
    for name, d in weathers.items():
        rows = []
        for k in var_names:
            v = d["vars"].get(k) or ref["vars"].get(k) or [0.0]
            if len(v) != len(tcy.SAMPLE_HOURS):
                v = [v[0]] * len(tcy.SAMPLE_HOURS)
            rows.append([round(x, 6) for x in v])
        urows = []
        for i, k in enumerate(var_names):
            u = d["urban"].get(k)
            urows.append([round(x, 6) for x in u] if u and len(u) == len(tcy.SAMPLE_HOURS) else rows[i])
        tc_out[name] = {"source": d["source"], "keys": rows, "keys_urban": urows}
    vs_loc = _find(data_files, "visualsettings.dat")
    vs = tcy.visual_settings(ac.read(vs_loc).decode("utf-8", "replace")) if vs_loc else {}
    lightning = _read_any(ac, [("common.rpf", "data/effects/vfxlightningsettings.xml")])
    particles = {}
    for pf in PARTICLE_FILES:
        t = _read_any(ac, [("update/update.rpf", f"common/data/levels/gta5/weather/{pf}.xml"),
                           ("common.rpf", f"data/levels/gta5/weather/{pf}.xml")])
        if t:
            particles[pf] = parse_attr_xml(t)
    lt = parse_attr_xml(lightning) if lightning else {}
    # round 6e: every modifier, not only the lightning ones: the interiors'
    # rooms (interiors.json rooms[].timecycle / timecycle2) and the map's
    # modifier boxes name them, and the room's light comes from them
    mods: dict = {}
    # step 2 round 32: every timecycle_mods file, not one per name: update.rpf's timecycle_mods_1.xml lacks modifiers
    # common.rpf's still defines (the water_refmap_* the map's boxes name), and the DLC packs add their own. Base
    # (common.rpf) first, then update.rpf, then the DLC packs: a later file's modifier replaces an earlier one of the same name
    for loc in tc_mod_files(data_files):
        mods.update(parse_tc_modifiers(ac.read(loc).decode("utf-8", "replace")))
    wt = _read_any(ac, [("update/update.rpf", "common/data/watertune.xml"), ("common.rpf", "data/watertune.xml")])
    pz = _read_any(ac, [("update/update.rpf", "common/data/levels/gta5/popzone.ipl"), ("common.rpf", "data/levels/gta5/popzone.ipl")])
    urban_zones = parse_popzone_boxes(pz, URBAN_AREAS) if pz else []
    tx = _read_any(ac, [("update/update.rpf", "common/data/levels/gta5/time.xml"), ("common.rpf", "data/levels/gta5/time.xml")])
    time_doc = tcy.parse_time_xml(tx) if tx else {"samples": [], "sun": {}, "moon": {}}
    if len(time_doc["samples"]) != len(tcy.SAMPLE_HOURS):
        log(f"  time.xml: {len(time_doc['samples'])} samples, using the default layout")
        time_doc["samples"] = [[float(h), float(d)] for h, d in zip(tcy.SAMPLE_HOURS, tcy.SAMPLE_DURATIONS)]
    stats = cycle_stats(w["cycle"])
    doc = {
        "version": 1,
        "sample_hours": [h for h, _d in time_doc["samples"]],
        "sample_durations": [d for _h, d in time_doc["samples"]],
        "time": time_doc,
        "urban_areas": list(URBAN_AREAS),
        "urban_zones": urban_zones,
        "vars": var_names,
        "timecycle": tc_out,
        "weather_types": w["types"],
        "weather_cycle": w["cycle"],
        "weather_stats": stats,
        "gpufx": w["gpufx"],
        "cycle_unit_minutes": CYCLE_UNIT_MINUTES,
        "transition_minutes": TRANSITION_MINUTES,
        "visualsettings": vs,
        "lightning": lt,
        "tc_modifiers": mods,
        "particles": particles,
        "watertune": parse_attr_xml(wt) if wt else {},
    }
    ENV_DIR.mkdir(parents=True, exist_ok=True)
    (ENV_DIR / "environment.json").write_text(json.dumps(doc, separators=(",", ":")))
    log(f"timecycle: {len(tc_out)} weathers x {len(var_names)} variables; cycle {len(w['cycle'])} entries, "
        f"{stats['total_units']:.0f} units; probabilities {stats['probability']}; modifiers {sorted(mods)}")
    return doc


# ---------------------------------------------------------------------------
# cloud hats (step 2 round 9; gta5/clouds.py)

CLOUD_RPF = "x64b.rpf/levels/gta5/cloudhats/v_clouds.rpf"
# the texture dictionaries of v_clouds.rpf (asset index listing)
CLOUD_YTDS = ["alt_vlight", "cloudhat_alt_heavy", "cloudhat_alt_light", "cloudhat_alt_med", "cloudhat_cirro",
              "cloudhat_cirrus", "cloudhat_clear01", "cloudhat_cloudy", "cloudhat_contrails", "cloudhat_horizon",
              "cloudhat_nimbus", "cloudhat_puffs", "cloudhat_rain", "cloudhat_shower", "cloudhat_stormy01",
              "cloudhat_test"]
CLOUD_DIR = ENV_DIR / "clouds"
# the clouds_* shaders' texture parameters: density / transmittance (name hash, the label
# is not in our dictionary) and the normal map
CLOUD_TEX_DENSITY = 0xE43044D6


def clouds_stage(ac, log=print) -> dict:
    """gamedata/env/clouds/: clouds.json (fragments, cloud settings, per-drawable
    meshes and texture names) and the textures as PNG."""
    from PIL import Image
    from gta5 import clouds as cl
    from gta5.drawable import parse_ydr, param_label, shader_label
    from gta5.ytd import parse_ytd
    xml = _read_any(ac, [("update/update.rpf", "common/data/clouds.xml"), ("common.rpf", "data/clouds.xml")])
    kf = _read_any(ac, [("update/update.rpf", "common/data/cloudkeyframes.xml"), ("common.rpf", "data/cloudkeyframes.xml")])
    if xml is None or kf is None:
        raise FileNotFoundError("clouds.xml / cloudkeyframes.xml")
    hats = cl.parse_clouds_xml(xml)
    keys = cl.parse_cloud_keyframes(kf)
    CLOUD_DIR.mkdir(parents=True, exist_ok=True)
    textures: dict = {}
    for y in CLOUD_YTDS:
        try:
            td = parse_ytd(ac.read((CLOUD_RPF, y + ".ytd")))
        except Exception as e:  # noqa: BLE001
            log(f"  clouds: {y}.ytd: {e}")
            continue
        for n, t in td.by_name().items():
            textures.setdefault(n.lower(), t)
    meshes: dict = {}
    written: set[str] = set()
    for f in hats["frags"]:
        for la in f["layers"]:
            fn = la["filename"].lower()
            if not fn or fn in meshes:
                continue
            try:
                d = parse_ydr(ac.read((CLOUD_RPF, fn + ".ydr")))
            except Exception as e:  # noqa: BLE001
                log(f"  clouds: {fn}.ydr: {e}")
                continue
            if d.embedded_textures is not None:
                for n, t in d.embedded_textures.by_name().items():
                    textures.setdefault(n.lower(), t)
            parts = []
            for g in d.geometries("high"):
                sh = d.shaders[g.shader_index]
                tex = {}
                for p in sh.params:
                    if p.texture:
                        tex["density" if p.name_hash == CLOUD_TEX_DENSITY else param_label(p.name_hash)] = p.texture.lower()
                a = g.attributes()
                uv = a.get("texcoord0")
                col = a.get("colour0")
                parts.append({
                    "shader": shader_label(sh.name_hash),
                    "textures": tex,
                    # GTA axes (x east, y north, z up), the drawable's own frame
                    "position": [round(float(x), 5) for x in g.positions.reshape(-1)],
                    "normal": [round(float(x), 4) for x in a["normal"][:, :3].reshape(-1)] if a.get("normal") is not None else [],
                    "tangent": [round(float(x), 4) for x in a["tangent"][:, :4].reshape(-1)] if a.get("tangent") is not None else [],
                    "uv": [round(float(x), 5) for x in uv[:, :2].reshape(-1)] if uv is not None else [],
                    "colour": [round(float(x), 4) for x in col[:, :4].reshape(-1)] if col is not None else [],
                    "indices": [int(i) for i in g.indices.reshape(-1)],
                })
                for tn in tex.values():
                    t = textures.get(tn)
                    if t is not None and tn not in written:
                        Image.fromarray(t.decode(0), "RGBA").save(CLOUD_DIR / f"{tn}.png")
                        written.add(tn)
            meshes[fn] = parts
    doc = {"version": 1, **hats, "keyframes": keys, "meshes": meshes}
    (CLOUD_DIR / "clouds.json").write_text(json.dumps(doc, separators=(",", ":")))
    log(f"clouds: {len(hats['frags'])} fragments, {len(keys['settings'])} settings, {len(meshes)} drawables, "
        f"{len(written)} textures")
    return {"frags": len(hats["frags"]), "settings": sorted(keys["settings"]), "drawables": len(meshes), "textures": len(written)}


# ---------------------------------------------------------------------------
# vehicle lights (night lights round 1)

# carcols vehicleLightSettings: its PSO carries hashed member names; the members are named here by their order in
# CodeWalker's public carcols XML (indicator, intensity, size, size_far, intensity_far confirmed by joaat; the rest by
# position and value: the tail light red, the indicator orange, the head light white with a vehiclelight_* texture)
VEH_LIGHT_MEMBERS = ["indicator", "rearIndicatorCorona", "frontIndicatorCorona", "tailLight", "tailLightCorona",
                     "tailLightMiddleCorona", "headLight", "headLightCorona", "reversingLight", "reversingLightCorona"]
VEH_LIGHT_FIELDS = ["intensity", "falloffMax", "falloffExponent", "innerConeAngle", "outerConeAngle", "emmissiveBoost",
                    "color", "textureName", "mirrorTexture"]
VEH_CORONA_FIELDS = ["size", "size_far", "intensity", "intensity_far", "color", "numCoronas", "distBetweenCoronas",
                     "distBetweenCoronas_far", "xRotation", "yRotation", "zRotation", "zBias", "pullCoronaIn"]
# graphics.ytd's head light projector textures (the update's copy first)
VEH_LIGHT_TEXTURES = ["vehiclelight_car_standard70s", "vehiclelight_car_standardmodern", "vehiclelight_car_oldsquare",
                      "vehiclelight_car_antique", "vehiclelight_car_led1", "vehiclelight_car_led2", "vehiclelight_car_utility",
                      "vehiclelight_bike_sport", "vehiclelight_bike_round", "vehiclelight_bike_square",
                      "vehiclelight_bike_oldround", "vehiclelight_bicycle", "vehiclelight_misc_roundlight",
                      "vehiclelight_misc_squarelight", "vehiclelight_misc_searchlight", "vehiclelight_misc_searchlight2"]
VEH_LIGHT_TEX_YTDS = [("update/update.rpf", "x64/textures/graphics.ytd"), ("x64a.rpf", "textures/graphics.ytd")]


def vehicle_light_settings(entry: dict, tex_names: dict[int, str]) -> dict:
    """One carcols vehicleLightSettings (PSO dict, hashed members in order) -> named fields."""
    out: dict = {"id": int(entry.get("id", -1)), "name": str(entry.get("name", ""))}
    # (the XML files of the DLC packs carry the names; the PSO files hashes, in this order)
    named = any(k in entry for k in VEH_LIGHT_MEMBERS)
    members = [entry.get(n) for n in VEH_LIGHT_MEMBERS] if named else [v for v in entry.values() if isinstance(v, dict)]
    for name, m in zip(VEH_LIGHT_MEMBERS, members):
        if not isinstance(m, dict):
            continue
        fields = VEH_CORONA_FIELDS if name.endswith("Corona") else VEH_LIGHT_FIELDS
        if any(f in m for f in fields if f not in ("intensity", "color", "size")):
            d = {f: m[f] for f in fields if f in m}
        else:
            d = dict(zip(fields, [v for k, v in m.items() if k != "_type"]))
        if "textureName" in d:
            t = d["textureName"]
            d["textureName"] = (t.lower() if isinstance(t, str) else tex_names.get(int(t), "")) if t else ""
        if "color" in d:
            c = int(d["color"], 0) if isinstance(d["color"], str) else int(d["color"])
            d["color"] = [((c >> 16) & 255) / 255.0, ((c >> 8) & 255) / 255.0, (c & 255) / 255.0]
        out[name] = d
    return out


def beam_fit(rgb: "np.ndarray", cone_deg: float = 60.0) -> dict:
    """A head light projector texture (sRGB, H x W x 3, 0-255) as a round spot: its linear luminance by angle off the
    beam axis (the texture spanning the cone's tan square, centred on the axis: INFERRED mapping) fitted with Godot's
    spot cone level x (1 - rim^p), rim = (1 - cos a) / (1 - cos outer): level, outer (deg), p. For lights that cannot
    take the texture as a projector (Godot's projector gave no light on the Mobile renderer here)."""
    lum = ((rgb.astype(np.float64) / 255.0) ** 2.2).mean(axis=2)
    h, w = lum.shape
    yy, xx = np.mgrid[0:h, 0:w]
    r = np.hypot((xx + 0.5) / w - 0.5, (yy + 0.5) / h - 0.5) * 2.0 * math.tan(math.radians(cone_deg))
    ang = np.degrees(np.arctan(r))
    bins = np.arange(0.0, cone_deg, 2.5)
    prof = np.array([lum[(ang >= b) & (ang < b + 2.5)].mean() for b in bins])
    mid = np.radians(bins + 1.25)
    best = (1e9, 0.0, cone_deg, 1.0)
    for outer in np.arange(20.0, cone_deg + 0.1, 1.0):
        rim = np.clip((1.0 - np.cos(mid)) / (1.0 - math.cos(math.radians(outer))), 0.0, 1.0)
        for pw in np.arange(0.2, 6.01, 0.1):
            shape = 1.0 - rim ** pw
            level = float((prof * shape).sum() / max((shape * shape).sum(), 1e-9))
            err = float(((level * shape - prof) ** 2).sum())
            if err < best[0]:
                best = (err, level, float(outer), float(pw))
    return {"level": round(best[1], 4), "outer": best[2], "p": round(best[3], 2), "lobe": beam_lobe(rgb, cone_deg)}


def beam_lobe(rgb: "np.ndarray", cone_deg: float = 60.0) -> float:
    """The projector texture's fall below the beam axis, as a cos-power lobe cos(a)^n (vehicles round 10-26: the
    headlight on the road looked "like it was coming from the ground at the bottom of the car"). The radial fit above
    averages whole rings (the bright vertical streak lifts them) and keeps ~0.9 of the light 30 deg off the axis: the
    road just ahead of the bumper, where N.L is largest, came out brightest. The texture's own central columns (the
    middle fifth) below its centre, by angle under the axis (the same tan mapping as beam_fit), normalised to their
    peak, least-squares fitted with cos(a)^n over 0..45 deg. oldsquare: half the light ~12 deg below the axis."""
    lum = ((rgb.astype(np.float64) / 255.0) ** 2.2).mean(axis=2)
    h, w = lum.shape
    col = lum[:, w * 2 // 5: w * 3 // 5].mean(axis=1)
    t = ((np.arange(h) + 0.5) / h - 0.5) * 2.0 * math.tan(math.radians(cone_deg))
    below = t >= 0.0   # (texture rows run top to bottom: the lower half is below the axis)
    ang = np.arctan(t[below])
    prof = col[below]
    peak = float(prof.max()) if prof.size else 0.0
    if peak <= 1e-6:
        return 1.0
    prof = prof / peak
    keep = ang <= math.radians(45.0)
    best = (1e18, 1.0)
    for n in np.arange(0.5, 120.01, 0.5):
        err = float(((np.cos(ang[keep]) ** n - prof[keep]) ** 2).sum())
        if err < best[0]:
            best = (err, float(n))
    return round(best[1], 1)


def vehlights_stage(ac, log=print) -> dict:
    """gamedata/env/vehicle_lights.json: every vehicleLightSettings by id, each model's id, and the head light projector
    textures' beam fits (beam_fit) by texture name."""
    from gta5.hashes import joaat
    from gta5.ytd import parse_ytd
    import vehicles as veh
    from vehicles_listing import load_listing
    db, _st = veh.build_database(ac, load_listing())
    tex_names = {joaat(n): n for n in VEH_LIGHT_TEXTURES}
    settings = {str(i): vehicle_light_settings(e, tex_names) for i, e in sorted(db.lights.items()) if i >= 0}
    models = {m: int(v.light_settings) for m, v in sorted(db.variations.items())}
    ENV_DIR.mkdir(parents=True, exist_ok=True)
    wrote = []
    beams: dict[str, dict] = {}
    ytds = [parse_ytd(ac.read(loc)) for loc in VEH_LIGHT_TEX_YTDS]
    for n in VEH_LIGHT_TEXTURES:
        for td in ytds:
            t = td.get(n)
            if t is not None:
                # (the texture itself is not written: the runtime takes its beam fit only)
                beams[n] = beam_fit(t.decode(0)[..., :3])
                wrote.append(n)
                break
    (ENV_DIR / "vehicle_lights.json").write_text(json.dumps({"settings": settings, "models": models, "beams": beams}, indent=0))
    untextured = sum(1 for s in settings.values() if not s.get("headLight", {}).get("textureName"))
    st = {"settings": len(settings), "models": len(models), "textures": len(wrote), "untextured_heads": untextured}
    log(f"vehicle lights: {st}")
    return st


# ---------------------------------------------------------------------------
# pack


def terrainshadow_stage(log=print) -> dict:
    """gamedata/env/terrain_shadow.bin: the low sun's terrain shadow heights per slice hour (gta5/terrainshadow.py),
    from the quest pack's manifest (gamedata/quest/manifest.json) and its LOD cells' meshes in the pack build cache
    (_tools/cache/quest_build/m). Not part of "all": it needs a built quest pack."""
    from gta5 import terrainshadow
    from gta5.paths import cache_dir
    man = REPO_ROOT / "gamedata" / "quest" / "manifest.json"
    mesh = cache_dir() / "quest_build" / "m"
    if not man.is_file() or not mesh.is_dir():
        raise SystemExit(f"terrainshadow: needs {man} and {mesh} (build the quest pack first)")
    roll = 122.0
    envj = ENV_DIR / "environment.json"
    if envj.is_file():
        roll = float(json.loads(envj.read_text()).get("time", {}).get("sun", {}).get("sun_roll", roll))
    st = terrainshadow.build(man, mesh, ENV_DIR / "terrain_shadow.bin", roll=roll, log=log)
    log(f"[terrainshadow] {st}")
    return st


def pack_stage(log=print) -> None:
    """build/questcity_env.pck (gamedata/env, raw files: loaded at runtime
    without the import step) via converter/godot/env_pack.gd."""
    BUILD_DIR.mkdir(parents=True, exist_ok=True)
    gi = ENV_DIR / ".gdignore"
    if not gi.exists():
        gi.write_text("")  # raw files, read with FileAccess / Image at runtime
    r = subprocess.run([str(GODOT), "--headless", "--path", str(REPO_ROOT), "--script", "res://converter/godot/env_pack.gd",
                        "--", f"--pack={PACK_PATH}"], capture_output=True, text=True, errors="replace")
    for ln in (r.stdout + r.stderr).splitlines():
        if "[env_pack]" in ln or "ERROR" in ln and "XR" not in ln:
            log("  " + ln)
    if r.returncode != 0:
        raise SystemExit("env_pack failed")


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--stage", default="all", choices=["all", "timecycle", "lights", "hdlights", "textures", "flare", "detail", "clouds", "vehlights",
                                                         "terrainshadow", "pack"])
    ap.add_argument("--near", nargs=3, type=float, help="hdlights test: GTA x y radius (nothing written)")
    a = ap.parse_args()
    t0 = time.time()
    from gta5 import mapindex
    from gta5.assets import ArchiveCache
    ac = ArchiveCache()
    report = {}
    if a.stage in ("all", "timecycle"):
        _y, _e, data_files = mapindex.load()
        doc = timecycle_stage(ac, data_files)
        report["weather"] = doc["weather_stats"]
    if a.stage in ("all", "textures"):
        report["textures"] = textures_stage(ac)
    if a.stage in ("all", "textures", "flare"):
        report["lensflare"] = lensflare_stage(ac)
    if a.stage == "detail":
        report["detail"] = detail_stage(ac)
    if a.stage in ("all", "clouds"):
        report["clouds"] = clouds_stage(ac)
    if a.stage in ("all", "vehlights"):
        report["vehlights"] = vehlights_stage(ac)
    if a.stage in ("all", "lights"):
        report["lights"] = lights_stage()
    if a.stage in ("all", "lights", "hdlights"):
        st = hdlights_stage(near=tuple(a.near) if a.near else None)
        if not a.near:
            report["hdlights"] = st
    if a.stage == "terrainshadow":
        report["terrainshadow"] = terrainshadow_stage()
    if a.stage in ("all", "pack"):
        pack_stage()
    if report:
        ENV_DIR.mkdir(parents=True, exist_ok=True)
        old = {}
        rp = ENV_DIR / "report.json"
        if rp.is_file():
            old = json.loads(rp.read_text())
        old.update(report)
        rp.write_text(json.dumps(old, indent=1))
    print(f"done in {time.time() - t0:.0f}s")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
