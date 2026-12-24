"""Facial animation: a facial clip's control tracks run through the ped's
component expressions (gta5/exprvm.py) frame by frame, giving FACIAL_* bone
transforms that can be played like any other clip.

* expressions: the ped's expression dictionary (``p_m_zero.yed`` for
  player_zero ...; the ``update`` patch copy wins), the expression named after
  each worn component drawable (``head_000_r.expr`` ...);
* clips: ``facials@<expr dict>@base`` (``mood_normal_1``: an animation list of
  the body-control animation (tracks 134-140) and the facial controls: track
  24 floats, 25 vec3, 26 quaternions, keyed by control ids that the
  expression's input tracks name);
* bones: the expression's outputs on the head rig (FACIAL_*), bind values
  from the ped skeleton as defaults. Body bones the expressions read stay at
  their bind values here (facial outputs do not depend on them).
"""

from __future__ import annotations

from dataclasses import dataclass

import numpy as np

from .drawable import Skeleton
from .exprvm import TrackStore, run_expression
from .yed import Expression
from .ycd import FMT_FLOAT, FMT_QUAT, Clip


@dataclass
class FacialBake:
    times: np.ndarray  # (n,)
    bones: dict[str, dict[int, np.ndarray]]  # bone name -> track (0 T, 1 R, 2 S) -> (n, 3|4)
    inputs: int  # facial control tracks the clip fed in
    depths_ok: bool


def skeleton_defaults(sk: Skeleton) -> dict[tuple[int, int], np.ndarray]:
    d = {}
    for b in sk.bones:
        d[(b.tag, 0)] = np.array([*b.translation, 0.0])
        d[(b.tag, 1)] = np.array(b.rotation, dtype=np.float64)
        d[(b.tag, 2)] = np.array([*b.scale, 0.0])
    return d


def _clip_samples(clip: Clip, fps: float = 30.0):
    """(times, per animation list of ((bone id, track) -> (n, k) values))."""
    length = clip.duration if clip.duration > 0 else max(r.end - r.start for r in clip.anims)
    n = max(2, int(round(length * fps)) + 1)
    times = np.linspace(0.0, length, n)
    feeds = {}
    for r in clip.anims:
        a = r.animation
        if a is None:
            continue
        at = a.times()
        idx = np.clip(np.searchsorted(at, r.start + times * (r.rate or 1.0)), 0, a.frames - 1)
        for i, b in enumerate(a.bone_ids):
            v = a.evaluate(i)[idx]
            if b.format == FMT_FLOAT:
                v = np.concatenate([v[:, :1], np.zeros((n, 3))], 1)
            elif b.format != FMT_QUAT:
                v = np.concatenate([v[:, :3], np.zeros((n, 1))], 1)
            feeds[(b.bone_id, b.track)] = v
    return times, feeds


GAZE_CONTROL = (23080, 25)  # the both-eyes look control of the facial rig (x: yaw, y: pitch)
GAZE_PROBE = 0.5


def gaze_rig(sk: Skeleton, expressions: list[Expression], bone_prefix: str = "FACIAL_") -> dict:
    """How the face answers the eye-look control: run the expressions with the
    control at +-0.5 on each axis and record every FACIAL_* bone that moves
    (local rotation delta bind^-1 * q and translation delta, GTA axes). The
    response is linear in the control (checked: eyeballs 7.5 / 15 deg at
    0.25 / 0.5, lids 3 / 6 deg). The eyeballs' angle per unit (pitch 30 deg,
    yaw 33-40 deg) converts a look direction into the control."""
    from .exprvm import quat_inv, quat_mul

    defaults = skeleton_defaults(sk)
    names = {b.tag: b.name for b in sk.bones}
    out: dict = {"control": list(GAZE_CONTROL), "probe": GAZE_PROBE, "bones": {}}
    for axis, comp in (("yaw", 0), ("pitch", 1)):
        for sign in (1, -1):
            st = TrackStore(defaults)
            v = np.zeros(4)
            v[comp] = sign * GAZE_PROBE
            st.values[GAZE_CONTROL] = v
            for e in expressions:
                run_expression(e, st)
            for (tag, trk), val in st.values.items():
                name = names.get(tag)
                if name is None or not name.startswith(bone_prefix) or trk not in (0, 1):
                    continue
                d = defaults[(tag, trk)]
                if trk == 1:
                    dq = quat_mul(quat_inv(d), val)
                    if np.degrees(2 * np.arctan2(np.linalg.norm(dq[:3]), abs(dq[3]))) < 0.05:
                        continue
                    key, delta = "rot", [float(x) for x in dq]
                else:
                    dt = val[:3] - d[:3]
                    if np.linalg.norm(dt) < 5e-5:
                        continue
                    key, delta = "pos", [float(x) for x in dt]
                b = out["bones"].setdefault(name, {})
                b[f"{key}_{axis}_{'pos' if sign > 0 else 'neg'}"] = delta
    for side in ("L", "R"):
        bn = f"FACIAL_{side}_eyeball"
        for axis in ("yaw", "pitch"):
            q = out["bones"].get(bn, {}).get(f"rot_{axis}_pos")
            if q is not None:
                ang = float(np.degrees(2 * np.arctan2(np.linalg.norm(q[:3]), abs(q[3]))))
                out.setdefault("deg_per_unit", {})[axis] = ang / GAZE_PROBE
    return out


def bake_facial(sk: Skeleton, expressions: list[Expression], clip: Clip, fps: float = 30.0,
                bone_prefix: str = "FACIAL_") -> FacialBake:
    defaults = skeleton_defaults(sk)
    names = {b.tag: b.name for b in sk.bones}
    times, feeds = _clip_samples(clip, fps)
    inputs = {(t.bone_id, t.track) for e in expressions for t in e.tracks if t.is_input}
    fed = [k for k in feeds if k in inputs]
    out: dict[str, dict[int, list]] = {}
    ok = True
    for fi in range(len(times)):
        store = TrackStore(defaults)
        for k in fed:
            store.values[k] = feeds[k][fi]
        for e in expressions:
            ok &= all(d == 0 for d in run_expression(e, store, float(times[fi])))
        for (tag, trk) in store.written:
            name = names.get(tag)
            if name is None or not name.startswith(bone_prefix) or trk not in (0, 1, 2):
                continue
            out.setdefault(name, {}).setdefault(trk, []).append(store.values[(tag, trk)][: 4 if trk == 1 else 3])
    bones = {n: {t: np.array(v) for t, v in tr.items() if len(v) == len(times)} for n, tr in out.items()}
    return FacialBake(times, bones, len(fed), ok)
