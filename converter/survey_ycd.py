"""Parses every YCD clip dictionary in the install and reports (cache only).

    _tools\\py\\Scripts\\python.exe converter\\survey_ycd.py [--jobs N] [--limit N]

For every ``.ycd`` entry (from ``chars_listing.py``): inflate, parse the clip
dictionary, decode every sequence (all channel types) and evaluate every
track of every animation. Checks per track: values finite; quaternion tracks
have unit length before normalisation (|q| within 0.02 of 1 -- a wrong bit
offset or channel order gives random lengths); clip animation references
resolve; sequences cover the animation's frames. Writes
``<cache>/chars/survey_ycd.json`` with counts and every failure.
"""

from __future__ import annotations

import argparse
import json
import sys
import time
import traceback
from collections import Counter
from concurrent.futures import ProcessPoolExecutor
from pathlib import Path

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parent))

from chars_listing import load_listing  # noqa: E402
from gta5.paths import cache_dir  # noqa: E402

QUAT_TOL = 0.02


def _series(c, n: int) -> np.ndarray:
    from gta5.ycd import _channel_series

    return _channel_series(c, n)


def _survey_group(items: list[tuple[str, str]]) -> dict:
    from gta5.assets import ArchiveCache
    from gta5.ycd import CHANNEL_TYPE_NAMES, FMT_QUAT, parse_ycd

    ac = ArchiveCache()
    st = {"files": 0, "ok": 0, "fail": [], "clips": 0, "clip_types": Counter(), "anims": 0, "sequences": 0,
          "frames": 0, "channels": Counter(), "tracks": Counter(), "formats": Counter(), "quat_bad": [],
          "quat_max_err": 0.0, "nonfinite": [], "missing_anim": 0, "multi_seq_anims": 0,
          "chunk_sizes": Counter(), "root_refs": 0, "bytes": 0, "cached_q2_index3": Counter(),
          "rot_jump_hist": Counter(), "quat4_norm_hist": Counter(),"cached_xyz_over_max": -1.0, "linear_channels": 0}
    for arch, entry in items:
        st["files"] += 1
        where = f"{arch}/{entry}"
        try:
            res = ac.read((arch, entry))
            st["bytes"] += len(res.data)
            cd = parse_ycd(res)
            anims = {id(a): a for a in cd.animations.values()}
            for c in cd.clips.values():
                st["clips"] += 1
                st["clip_types"][c.type] += 1
                for r in c.anims:
                    if r.animation is None:
                        st["missing_anim"] += 1
                    else:
                        anims[id(r.animation)] = r.animation
            for a in anims.values():
                st["anims"] += 1
                st["sequences"] += len(a.sequences)
                st["frames"] += a.frames
                st["multi_seq_anims"] += len(a.sequences) > 1
                for s in a.sequences:
                    st["chunk_sizes"][s.chunk_size] += 1
                    st["root_refs"] += len(s.root_refs)
                    for ch in s.channels:
                        st["channels"][CHANNEL_TYPE_NAMES[ch.type]] += 1
                    for ch in s.channels:
                        if ch.type == 7:
                            # the three stored components must leave room for the rebuilt one
                            parts = [c for c in s.channels if c.track == ch.track and c.component < 3]
                            xyz2 = sum(_series(c, s.num_frames) ** 2 for c in parts)
                            over = float(np.max(xyz2, initial=0.0)) - 1.0
                            st["cached_xyz_over_max"] = max(st["cached_xyz_over_max"], over)
                            if over > QUAT_TOL * 2:
                                st["quat_bad"].append(f"{where}: anim {a.hash:08x} track {ch.track} cached "
                                                      f"|xyz|^2 - 1 = {over:.3f}")
                        if ch.type == 6:
                            st["linear_channels"] += 1
                        if ch.type == 8:
                            st["cached_q2_index3"][any(c.track == ch.track and c.component == 3 for c in s.channels)] += 1
                for i, b in enumerate(a.bone_ids):
                    st["tracks"][b.track] += 1
                    st["formats"][b.format] += 1
                    v = a.evaluate(i, normalize=False)
                    if not np.all(np.isfinite(v)):
                        st["nonfinite"].append(f"{where}: anim {a.hash:08x} track {i}")
                        continue
                    if b.format == FMT_QUAT and len(v) > 1 and b.track == 1:
                        n = v / np.maximum(np.linalg.norm(v, axis=1, keepdims=True), 1e-12)
                        dots = np.clip(np.abs((n[1:] * n[:-1]).sum(1)), 0, 1)
                        jump = float(np.degrees(2 * np.arccos(dots)).max())
                        st["rot_jump_hist"][next(f"<{x}" for x in (2, 5, 15, 45, 90, 181) if jump < x)] += 1
                    if b.format == FMT_QUAT and len(v):
                        err = float(np.abs(np.linalg.norm(v, axis=1) - 1).max())
                        four = any(c.type == 8 and c.track == i for s in a.sequences for c in s.channels)
                        if four:
                            # all four components stored and quantised independently:
                            # their length is data, not a decoding check
                            st["quat4_norm_hist"][next(f"<{x}" for x in (0.005, 0.02, 0.05, 0.2, 9) if err < x)] += 1
                            continue
                        st["quat_max_err"] = max(st["quat_max_err"], err)
                        if err > QUAT_TOL:
                            st["quat_bad"].append(f"{where}: anim {a.hash:08x} track {i} (bone {b.bone_id}, "
                                                  f"track {b.track}) |q|-1 = {err:.3f}")
            st["ok"] += 1
        except Exception as ex:  # noqa: BLE001
            st["fail"].append(f"{where}: {type(ex).__name__}: {ex} | {traceback.format_exc(limit=3)[-300:]}")
    ac.close()
    return st


def merge(a: dict, b: dict) -> dict:
    for k, v in b.items():
        if isinstance(v, Counter):
            a[k].update(v)
        elif isinstance(v, list):
            a[k].extend(v)
        elif k in ("quat_max_err", "cached_xyz_over_max"):
            a[k] = max(a[k], v)
        else:
            a[k] += v
    return a


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--jobs", type=int, default=7)
    ap.add_argument("--limit", type=int, default=0)
    args = ap.parse_args()
    lst = load_listing()["ycd"]
    items = sorted({(a, e) for a, e, _v, _s in lst})
    if args.limit:
        items = items[:: max(1, len(items) // args.limit)][: args.limit]
    groups: dict[str, list] = {}
    for a, e in items:
        groups.setdefault(a, []).append((a, e))
    # split big archives so the pool stays balanced
    chunks = []
    for g in groups.values():
        for i in range(0, len(g), 200):
            chunks.append(g[i : i + 200])
    chunks.sort(key=len, reverse=True)
    t0 = time.time()
    total = None
    with ProcessPoolExecutor(max_workers=args.jobs) as ex:
        for st in ex.map(_survey_group, chunks):
            total = st if total is None else merge(total, st)
            print(f"\r{total['files']}/{len(items)} files, {len(total['fail'])} failures", end="", flush=True)
    print()
    total["seconds"] = round(time.time() - t0, 1)
    out = {k: (dict(sorted(v.items(), key=lambda kv: str(kv[0]))) if isinstance(v, Counter) else v)
           for k, v in total.items()}
    out = {k: ({str(kk): vv for kk, vv in v.items()} if isinstance(v, dict) else v) for k, v in out.items()}
    p = cache_dir() / "chars" / "survey_ycd.json"
    p.parent.mkdir(parents=True, exist_ok=True)
    p.write_text(json.dumps(out, indent=1))
    short = {k: v for k, v in out.items() if not isinstance(v, list)}
    short.update({k: len(v) for k, v in out.items() if isinstance(v, list)})
    print(json.dumps(short, indent=1))
    for k in ("fail", "quat_bad", "nonfinite"):
        for line in out[k][:8]:
            print(k, line)
    print("->", p)


if __name__ == "__main__":
    main()
