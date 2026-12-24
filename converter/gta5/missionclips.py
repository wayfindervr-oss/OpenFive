"""Whole clip dictionaries for mission scripts (TASK_PLAY_ANIM, synchronized scenes).

Output (derived from the player's files, gitignored): ``gamedata/anims/``

* ``<dict>/<clip>.tres``: a Godot ``Animation`` per clip: bone tracks
  ``Skeleton3D:<bone>`` (``position_3d`` / ``rotation_3d``, axis-converted
  like every ped clip, gta5/charexport.py), at the animation's own frames,
  between the clip's start and end, divided by its rate. Animation-list
  clips (type 2: animations played together, e.g. body and face) are merged
  track by track. The mover (root motion, tracks 5 / 6) is kept as
  metadata ``mover_t`` / ``mover_pos`` / ``mover_rot`` (Godot axes): where
  the entity's root is, relative to the scene origin, at each key. That is
  how the game places entities in synchronized scenes. A clip with "Door" tags (the vehicles' enter / exit clips)
  keeps its door window as metadata ``door`` = [start, end] phases (door_window).
* ``index.json``: per dictionary its source file and per clip the file,
  length, frame rate, track counts, whether it has a mover, and the mover at
  the start and end (in GTA axes, for checking against scripts' coordinates).

Bone names come from the tags of the exported peds' skeletons (tags are the
same on every ped skeleton). In a ped's clip, tracks of bones no ped has are
left out and counted. A clip with no ped bone besides the root (tag 0, which
a vehicle's chassis shares) is an object's or a vehicle's clip (missions
round 19: family1's onyacht_hitbyboom_boom swings the boat trailer tr3's
boom bone misc_e, tag 58618): its other tracks are kept, named from the
exported vehicles' skeletons (vehicle bone tags are the same on every
vehicle) or ``tag_<n>`` when no exported model has the tag; the runtime
(scripts/script_vm/entity_bones.gd) matches them to the entity's bones by
name or tag.
"""

from __future__ import annotations

import json
import re
from pathlib import Path

import numpy as np

from .charexport import _fmt, quat_to_y_up, to_y_up
from .drawable import quat_matrix
from .paths import REPO_ROOT
from .ycd import (FMT_QUAT, TRACK_BONE_ROTATION, TRACK_BONE_TRANSLATION, TRACK_MOVER_ROTATION,
                  TRACK_MOVER_TRANSLATION, Clip, ClipDictionary)

OUT = REPO_ROOT / "gamedata" / "anims"


def safe_name(n: str) -> str:
    return re.sub(r"[^a-z0-9_@.-]+", "_", n.lower())


def clip_length(clip: Clip) -> float:
    if clip.type == 1 and clip.anims:
        r = clip.anims[0]
        return float((r.end - r.start) / (r.rate if r.rate else 1.0))
    return float(clip.duration)


def _ref_frames(ref):
    a = ref.animation
    t = a.times()
    sel = np.flatnonzero((t >= ref.start - 1e-4) & (t <= ref.end + 1e-4))
    if len(sel) == 0:
        sel = np.arange(a.frames)
    return sel, (t[sel] - ref.start) / (ref.rate if ref.rate else 1.0)


def _yaw(q: np.ndarray) -> float:
    """GTA heading (degrees, 0 = +Y, growing to the left) of a rotation."""
    f = quat_matrix(q)[:, 1]
    return float(np.degrees(np.arctan2(-f[0], f[1])))


def _keys(times: np.ndarray, v: np.ndarray) -> list[str]:
    if np.allclose(v, v[0], atol=1e-6):
        times, v = times[:1], v[:1]
    flat: list[str] = []
    for tt, vv in zip(times, v):
        flat.append(_fmt(float(tt)))
        flat.append("1")
        flat.extend(_fmt(float(x)) for x in vv)
    return flat


def is_object_clip(clip: Clip, tag_to_name: dict[int, str], object_names: dict[int, str] | None = None) -> bool:
    """True when the clip animates no ped bone besides the root (tag 0) and bones a vehicle has too (a tag on both
    skeletons, e.g. 8874 extra_1): an object's or a vehicle's clip."""
    obj = object_names or {}
    has_other = False
    for ref in clip.anims:
        a = ref.animation
        if a is None:
            continue
        for b in a.bone_ids:
            if b.track not in (TRACK_BONE_TRANSLATION, TRACK_BONE_ROTATION) or b.bone_id == 0:
                continue
            if b.bone_id in tag_to_name and b.bone_id not in obj:
                return False
            has_other = True
    return has_other


TAG_DOOR = 0xBEF83F1B        # joaat("door"): a vehicle clip's door window
TAG_DOOR_START = 0x84DC271F  # joaat("start"): 1 where the ped takes the door, 0 where it lets go


def door_window(clip: Clip) -> tuple[float, float] | None:
    """The clip's door window (doors round 11-30): the phases (0..1) of its first "Door" tag with Start = 1 and the
    first Door tag with Start = 0 after it. The vehicles' enter / exit clips carry them (veh@std@ds@enter_exit:
    d_open_out 0.368 -> 0.895, d_close_in 0.455 -> 0.758, get_out 0.071 -> 0.286, d_close_out 0.116 -> 0.36); the
    runtime swings the door over that window (VehicleDriver.door_at). None when the clip has no such pair."""
    doors = sorted((t for t in clip.tags if t.name == TAG_DOOR and TAG_DOOR_START in t.attrs), key=lambda t: t.start)
    start = next((t.start for t in doors if int(t.attrs[TAG_DOOR_START]) == 1), None)
    if start is None:
        return None
    end = next((t.start for t in doors if int(t.attrs[TAG_DOOR_START]) == 0 and t.start >= start), None)
    if end is None:
        return None
    return float(start), float(end)


def clip_to_tres(clip: Clip, tag_to_name: dict[int, str], loop: bool = False,
                 object_names: dict[int, str] | None = None) -> tuple[str, dict]:
    length = clip_length(clip)
    lines: list[str] = []
    ti = 0
    seen: set[tuple[int, int]] = set()
    dropped = 0
    kept_object = 0
    obj = is_object_clip(clip, tag_to_name, object_names)
    mover_t = mover_p = mover_r = None
    fps = 0.0
    for ref in clip.anims:
        a = ref.animation
        if a is None:
            continue
        if fps == 0.0:
            fps = a.fps  # the body animation's rate (list clips add e.g. a 10 fps detail animation)
        sel, times = _ref_frames(ref)
        for i, b in enumerate(a.bone_ids):
            if b.track == TRACK_MOVER_TRANSLATION and mover_p is None:
                mover_p = a.evaluate(i)[sel][:, :3]
                mover_t = times
                continue
            if b.track == TRACK_MOVER_ROTATION and b.format == FMT_QUAT and mover_r is None:
                mover_r = a.evaluate(i)[sel]
                if mover_t is None:
                    mover_t = times
                continue
            if b.track not in (TRACK_BONE_TRANSLATION, TRACK_BONE_ROTATION) or (b.bone_id, b.track) in seen:
                continue
            name = tag_to_name.get(b.bone_id)
            if obj and b.bone_id != 0 and (name is None or b.bone_id in (object_names or {})):
                name = (object_names or {}).get(b.bone_id) or f"tag_{b.bone_id}"
                kept_object += 1
            if name is None:
                dropped += 1
                continue
            seen.add((b.bone_id, b.track))
            v = a.evaluate(i)[sel]
            if b.track == TRACK_BONE_ROTATION and b.format == FMT_QUAT:
                v = quat_to_y_up(v)
                for k in range(1, len(v)):
                    if np.dot(v[k], v[k - 1]) < 0:
                        v[k] = -v[k]
                kind = "rotation_3d"
            else:
                v = to_y_up(v[:, :3])
                kind = "position_3d"
            lines += [f'tracks/{ti}/type = "{kind}"', f"tracks/{ti}/imported = false", f"tracks/{ti}/enabled = true",
                      f'tracks/{ti}/path = NodePath("Skeleton3D:{name}")', f"tracks/{ti}/interp = 1",
                      f"tracks/{ti}/loop_wrap = true", f"tracks/{ti}/keys = PackedFloat32Array({', '.join(_keys(times, v))})"]
            ti += 1
    fps = fps or 30.0
    info: dict = {"length": length, "tracks": ti, "dropped_tracks": dropped, "object_tracks": kept_object, "fps": fps,
                  "type": clip.type,
                  "anims": len(clip.anims), "mover": mover_p is not None or mover_r is not None, "source_clip": clip.name}
    tail = [f'metadata/source_clip = "{clip.name}"', f"metadata/fps = {_fmt(fps)}"]
    dw = door_window(clip)
    if dw is not None:
        tail.append(f"metadata/door = PackedFloat32Array({_fmt(dw[0])}, {_fmt(dw[1])})")
        info["door"] = [round(dw[0], 4), round(dw[1], 4)]
    if mover_t is not None:
        n = len(mover_t)
        p = mover_p if mover_p is not None else np.zeros((n, 3))
        r = mover_r if mover_r is not None else np.tile([0.0, 0.0, 0.0, 1.0], (n, 1))
        m = min(len(p), len(r), n)
        p, r, tt = p[:m], r[:m], mover_t[:m]
        rq = quat_to_y_up(r)
        for k in range(1, len(rq)):
            if np.dot(rq[k], rq[k - 1]) < 0:
                rq[k] = -rq[k]
        py = to_y_up(p)
        tail += [f"metadata/mover_t = PackedFloat32Array({', '.join(_fmt(float(x)) for x in tt)})",
                 f"metadata/mover_pos = PackedVector3Array({', '.join(_fmt(float(x)) for x in py.reshape(-1))})",
                 f"metadata/mover_rot = PackedFloat32Array({', '.join(_fmt(float(x)) for x in rq.reshape(-1))})"]
        # in GTA axes, for checks against the scripts' own coordinates
        info["mover_start"] = [round(float(x), 4) for x in p[0]] + [round(_yaw(r[0]), 2)]
        info["mover_end"] = [round(float(x), 4) for x in p[-1]] + [round(_yaw(r[-1]), 2)]
    head = ['[gd_resource type="Animation" format=3]', "", "[resource]", f'resource_name = "{clip.short_name}"',
            f"length = {_fmt(max(length, 1e-3))}", f"loop_mode = {1 if loop else 0}", f"step = {_fmt(1.0 / fps)}"]
    return "\n".join(head + lines + tail) + "\n", info


def vehicle_bone_names(vehicles_dir: Path | None = None) -> dict[int, str]:
    """Bone tag -> name over the exported vehicles' skeletons (gamedata/vehicles/<model>/vehicle.json)."""
    vd = vehicles_dir or (REPO_ROOT / "gamedata" / "vehicles")
    out: dict[int, str] = {}
    for p in sorted(vd.glob("*/vehicle.json")):
        try:
            bones = json.loads(p.read_text(encoding="utf-8")).get("bones", [])
        except (OSError, ValueError):
            continue
        for b in bones:
            out.setdefault(int(b["tag"]), str(b["name"]))
    return out


def export_dictionary(name: str, cd: ClipDictionary, tag_to_name: dict[int, str], out: Path = OUT,
                      source: tuple[str, str] | None = None, object_names: dict[int, str] | None = None) -> dict:
    d = out / safe_name(name)
    d.mkdir(parents=True, exist_ok=True)
    doc: dict = {"source": list(source) if source else None, "clips": {}}
    for h, clip in sorted(cd.clips.items()):
        cname = clip.short_name or f"#{h}"
        text, info = clip_to_tres(clip, tag_to_name, object_names=object_names)
        fn = d / f"{safe_name(cname.lstrip('#') if cname.startswith('#') else cname)}.tres"
        fn.write_text(text)
        info["file"] = str(fn.relative_to(out)).replace("\\", "/")
        info["hash"] = h
        doc["clips"][cname] = info
    return doc


def write_index(out: Path, dictionaries: dict) -> None:
    p = out / "index.json"
    old = json.loads(p.read_text()).get("dictionaries", {}) if p.is_file() else {}
    old.update(dictionaries)
    p.write_text(json.dumps({"dictionaries": dict(sorted(old.items()))}, indent=1))
