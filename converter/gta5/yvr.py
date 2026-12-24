"""Vehicle recordings (``carrec.rpf/<set><nnn>.yvr``; roadmap step 4).

A recording is what the game plays back with START_PLAYBACK_RECORDED_VEHICLE:
a list of timed vehicle states sampled while the scene was recorded.

Layout (RSC7, resource version 1; field roles from CodeWalker's public
``YvrFile.cs``, read for behaviour only, and checked against the data, see
``check_recording``)::

    0x00  resource file base (vft, page map pointer)
    0x10  u64 pointer to entries, u16 count, u16 capacity, u32 pad
    entry (0x20 bytes):
    0x00  u32  time (ms from the start)
    0x04  3 x s16 velocity (m/s x 32767 / 120)
    0x0A  3 x s8  right vector (x 127)
    0x0D  3 x s8  forward vector (x 127)  (CodeWalker calls it "top"; the data
                                           shows it is the direction of travel)
    0x10  s8  steering angle (radians x 20)
    0x11  s8  throttle (-100..100, negative = reverse)
    0x12  u8  brake (0..100)
    0x13  u8  handbrake (0 / 1)
    0x14  3 x f32 position (GTA world, the vehicle's origin)

The vehicle's up vector is right x forward. Between samples the game
interpolates; ``Recording.sample`` interpolates position (cubic Hermite with
the stored velocities) and orientation (slerp).
"""

from __future__ import annotations

import struct
from dataclasses import dataclass

import numpy as np

from .rsc7 import ResourceError

VELOCITY_SCALE = 32767.0 / 120.0
VECTOR_SCALE = 127.0
STEER_SCALE = 20.0
ENTRY = struct.Struct("<I3h3b3bbbBB3f")
assert ENTRY.size == 0x20


@dataclass
class Recording:
    name: str
    time: np.ndarray        # (n,) seconds
    position: np.ndarray    # (n, 3) GTA world
    velocity: np.ndarray    # (n, 3) m/s
    right: np.ndarray       # (n, 3) unit
    forward: np.ndarray     # (n, 3) unit
    steer: np.ndarray       # (n,) radians
    throttle: np.ndarray    # (n,) -1..1
    brake: np.ndarray       # (n,) 0..1
    handbrake: np.ndarray   # (n,) 0 / 1

    @property
    def duration(self) -> float:
        return float(self.time[-1]) if len(self.time) else 0.0

    @property
    def up(self) -> np.ndarray:
        u = np.cross(self.right, self.forward)
        return u / np.maximum(np.linalg.norm(u, axis=1, keepdims=True), 1e-9)

    def to_rows(self) -> list[list[float]]:
        """Compact rows for the engine: t, pos xyz, vel xyz, right xyz, fwd xyz, steer, throttle, brake, handbrake."""
        rows = []
        for i in range(len(self.time)):
            rows.append([round(float(self.time[i]), 4), *(round(float(x), 4) for x in self.position[i]),
                         *(round(float(x), 3) for x in self.velocity[i]), *(round(float(x), 4) for x in self.right[i]),
                         *(round(float(x), 4) for x in self.forward[i]), round(float(self.steer[i]), 4),
                         round(float(self.throttle[i]), 2), round(float(self.brake[i]), 2), int(self.handbrake[i])])
        return rows


def parse_yvr(res, name: str = "") -> Recording:
    """``res``: an RSC7 resource (``rpf.Resource``: ``system`` bytes)."""
    if getattr(res, "version", 1) != 1:
        raise ResourceError(f"yvr version {res.version}, expected 1")
    s = bytes(res.system)
    ptr, count, cap = struct.unpack_from("<QHH", s, 0x10)
    if count == 0:
        raise ResourceError("yvr without entries")
    if ptr >> 28 != 5 or count > cap:
        raise ResourceError(f"yvr entries pointer 0x{ptr:X} count {count} capacity {cap}")
    off = ptr & 0x0FFFFFFF
    if off + count * ENTRY.size > len(s):
        raise ResourceError("yvr entries run past the system block")
    rows = [ENTRY.unpack_from(s, off + i * ENTRY.size) for i in range(count)]
    a = np.array(rows, dtype=np.float64)
    right = a[:, 4:7] / VECTOR_SCALE
    fwd = a[:, 7:10] / VECTOR_SCALE
    right /= np.maximum(np.linalg.norm(right, axis=1, keepdims=True), 1e-9)
    fwd /= np.maximum(np.linalg.norm(fwd, axis=1, keepdims=True), 1e-9)
    return Recording(name, a[:, 0] / 1000.0, a[:, 14:17], a[:, 1:4] / VELOCITY_SCALE, right, fwd,
                     a[:, 10] / STEER_SCALE, a[:, 11] / 100.0, a[:, 12] / 100.0, a[:, 13])


def check_recording(r: Recording) -> dict:
    """Self-consistency of the decoded fields (the evidence for the layout):

    * velocity scale: the stored velocities against the position differences
      (median ratio of speeds where the vehicle moves > 1 m/s);
    * forward: the cosine between the forward vector and the direction of
      travel (positive when driving forwards);
    * frame: |right . forward| (orthogonal) and the stored vector lengths.
    """
    out: dict = {"entries": len(r.time), "duration": r.duration}
    if len(r.time) < 3:
        return out
    dt = np.diff(r.time)
    ok = dt > 1e-4
    dp = np.diff(r.position, axis=0)[ok] / dt[ok, None]
    vmid = 0.5 * (r.velocity[1:] + r.velocity[:-1])[ok]
    sp, sv = np.linalg.norm(dp, axis=1), np.linalg.norm(vmid, axis=1)
    mv = (sp > 1.0) & (sv > 1.0)
    out["speed_ratio_median"] = float(np.median(sv[mv] / sp[mv])) if mv.any() else None
    fwd_mid = r.forward[1:][ok]
    cos = np.sum(fwd_mid[mv] * dp[mv], axis=1) / np.maximum(sp[mv], 1e-9)
    out["forward_travel_cos_median"] = float(np.median(cos)) if mv.any() else None
    out["forward_travel_cos_p10"] = float(np.percentile(cos, 10)) if mv.any() else None
    out["right_dot_forward_max"] = float(np.max(np.abs(np.sum(r.right * r.forward, axis=1))))
    out["max_speed"] = float(sv.max()) if len(sv) else 0.0
    out["sample_dt_median"] = float(np.median(dt))
    return out
