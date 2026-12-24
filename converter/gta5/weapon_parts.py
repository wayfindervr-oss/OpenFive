"""A weapon's moving parts (combat round 6): the slide, bolt, pump, hammer, trigger, safety and magazine bones of
its skeleton, animated by the game's own weapon clips.

Every firearm drawable (``w_pi_pistol.ydr`` ...) is skinned rigidly to its skeleton: each vertex has one blend
weight of 1 on one bone (checked over the story set: ``Gun_Main_Bone`` the frame, ``Gun_Cock1`` the pistol slide /
the rifle charging handle / the shotgun pump, ``Gun_Hammer``, ``Gun_Trigger_Pr`` / ``Gun_Trigger``, ``Gun_Safety``;
the magazine is a component hung on ``WAPClip``). The export keeps that skin (``gta5.export.drawable_to_gltf``
``skin=True``) so the bones can move.

The clips come from the weapon's own clip sets in ``weaponanimations.meta`` (the FirstPerson set, then Default;
``WeaponClipSetHash`` then ``WeaponClipSetStreamedHash``; each clip set's fallbacks in ``clip_sets.ymt``): the
weapon-object clips carry a ``w_`` prefix and tracks for the weapon skeleton's bone tags (the ped's own clips in
the same dictionary have none):

    w_fire              one shot (the slide's blowback and return, the hammer, the trigger)
    w_dryfire           the trigger on an empty weapon
    w_reload_aim        the reload (magazine out and in on WAPClip)
    w_reload_aim_empty  the reload from empty (the slide released from lock-back)
    w_idle              the weapon's resting pose where it has one (revolvers)

Each clip's tracks for the moving bones are sampled at the clip's own frames, as local (parent-relative)
translation and rotation in Godot axes (the same conversion as the skin's joint nodes: ``charexport.to_y_up`` /
``quat_to_y_up``), so the engine sets them straight on the imported Skeleton3D's bones.
"""

from __future__ import annotations

from dataclasses import dataclass

import numpy as np

from .charexport import quat_to_y_up, to_y_up
from .ycd import FMT_QUAT, TRACK_BONE_ROTATION, TRACK_BONE_TRANSLATION, Clip

## Bones that hold the weapon (where the hand, the effects and the attachments sit): never moved by a part clip.
HOLD_BONES = {"Gun_Root", "Gun_GripR", "Gun_GripL", "Gun_Main_Bone", "Gun_Muzzle", "Gun_VFX_Eject", "NM_Butt_Marker",
              "WAPSupp", "WAPFlshLasr", "WAPScop", "WAPScop_2", "WAPScope", "WAPGrip", "WAPCover", "gun_vfx_projtrail"}

## Engine key -> the clip names tried in order.
CLIPS = {
    "fire": ("w_fire", "w_fire_recoil", "w_fire_med"),
    "dryfire": ("w_dryfire",),
    "reload": ("w_reload_aim",),
    "reload_empty": ("w_reload_aim_empty",),
    "idle": ("w_idle",),
}

POS_EPS = 2e-4   # m: a translation channel counts as moving beyond this from the bone's rest
ROT_EPS = 0.004  # |dq| (about 0.5 deg)


@dataclass
class PartTrack:
    bone: str
    pos: np.ndarray | None  # (frames, 3) Godot axes, local
    rot: np.ndarray | None  # (frames, 4) xyzw Godot axes, local


def _rest(sk) -> dict[str, tuple[np.ndarray, np.ndarray]]:
    out = {}
    for b in sk.bones:
        if b.name:
            out[b.name] = (np.asarray(b.translation, np.float64), np.asarray(b.rotation, np.float64))
    return out


## Engine key -> clip-set search order: the weapon's own fire clips live in its third-person (Default) set (the
## first-person core sets fall back to the generic rifle set), the reloads in the first-person streamed set.
SET_ORDER = {
    "fire": ("Default", "FirstPerson"),
    "dryfire": ("Default", "FirstPerson"),
    "reload": ("FirstPerson", "Default"),
    "reload_empty": ("FirstPerson", "Default"),
    "idle": ("Default", "FirstPerson"),
}
## A track counts as drawn on this skeleton when it reaches the bone's rest at some frame (the weapon at rest:
## a shot's start and end, the magazine seated): within REST_POS m / REST_ROT |dq|.
REST_POS = 0.0015
REST_ROT = 0.01


def _qmul(a: np.ndarray, b: np.ndarray) -> np.ndarray:
    ax, ay, az, aw = np.moveaxis(a, -1, 0)
    bx, by, bz, bw = np.moveaxis(b, -1, 0)
    return np.stack([aw * bx + ax * bw + ay * bz - az * by, aw * by - ax * bz + ay * bw + az * bx,
                     aw * bz + ax * by - ay * bx + az * bw, aw * bw - ax * bx - ay * by - az * bz], -1)


def _qinv(q: np.ndarray) -> np.ndarray:
    return q * np.array([-1.0, -1.0, -1.0, 1.0])


def _qdist(v: np.ndarray, q: np.ndarray) -> np.ndarray:
    return np.minimum(np.linalg.norm(v - q, axis=1), np.linalg.norm(v + q, axis=1))


def clip_tracks(clip: Clip, sk) -> tuple[float, float, list[PartTrack], list[str]]:
    """(duration, fps, tracks, anchored bones) of a weapon clip on skeleton ``sk``: only the part bones that move
    (``HOLD_BONES`` never). A track that reaches the bone's rest at some frame is taken as it is (the clip was drawn
    on this weapon). One that never does was drawn on another weapon's skeleton (a clip set shared through its
    fallbacks, or a model changed after the clip): its motion is carried over relative to its LAST frame, where
    the game's weapon clips end with the weapon at rest (rest x last^-1 x value; INFERRED). Those bones are
    listed as anchored."""
    ref = clip.anims[0]
    a = ref.animation
    if a is None:
        return float(clip.duration), 30.0, [], []
    t = a.times()
    sel = np.flatnonzero((t >= ref.start - 1e-4) & (t <= ref.end + 1e-4))
    if len(sel) == 0:
        sel = np.arange(a.frames)
    tags = {b.tag: b.name for b in sk.bones if b.name}
    rest = _rest(sk)
    found: dict[str, PartTrack] = {}
    anchored: set[str] = set()
    for i, b in enumerate(a.bone_ids):
        name = tags.get(b.bone_id)
        if name is None or name in HOLD_BONES or b.track not in (TRACK_BONE_TRANSLATION, TRACK_BONE_ROTATION):
            continue
        v = a.evaluate(i)[sel]
        rp, rq = rest[name]
        pt = found.setdefault(name, PartTrack(name, None, None))
        if b.track == TRACK_BONE_ROTATION and b.format == FMT_QUAT:
            if float(_qdist(v, rq).min()) > REST_ROT:
                v = _qmul(np.broadcast_to(rq, v.shape), _qmul(np.broadcast_to(_qinv(v[-1]), v.shape), v))
                anchored.add(name)
            if float(_qdist(v, rq).max()) > ROT_EPS:
                q = quat_to_y_up(v)
                for k in range(1, len(q)):
                    if np.dot(q[k], q[k - 1]) < 0:
                        q[k] = -q[k]
                pt.rot = q
        elif b.track == TRACK_BONE_TRANSLATION:
            v = v[:, :3]
            if float(np.linalg.norm(v - rp, axis=1).min()) > REST_POS:
                v = rp + (v - v[-1])
                anchored.add(name)
            if float(np.linalg.norm(v - rp, axis=1).max()) > POS_EPS:
                pt.pos = to_y_up(v)
    dur = float((ref.end - ref.start) / (ref.rate if ref.rate else 1.0))
    fps = (len(sel) - 1) / dur if dur > 0 and len(sel) > 1 else 30.0
    tracks = [p for p in found.values() if p.pos is not None or p.rot is not None]
    return dur, fps, tracks, sorted(anchored & {p.bone for p in tracks})


def tracks_json(dur: float, fps: float, tracks: list[PartTrack], src: str, anchored: list[str] = ()) -> dict:
    def r(arr: np.ndarray) -> list:
        return [round(float(x), 5) for x in arr.reshape(-1)]

    return {"src": src, "anchored": list(anchored), "duration": round(dur, 4), "fps": round(fps, 3),
            "bones": {p.bone: {k: r(v) for k, v in (("pos", p.pos), ("rot", p.rot)) if v is not None} for p in tracks}}
