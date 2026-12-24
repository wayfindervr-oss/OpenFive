"""Headset round 11-02: the map's UV animations (synthetic clips; no game data)."""

from __future__ import annotations

import sys
from dataclasses import dataclass
from pathlib import Path

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

import build_quest_pack as bqp  # noqa: E402
from uv_anims import build_table, clip_tracks, uv_clip_name  # noqa: E402


@dataclass
class _Bone:
    bone_id: int
    track: int


class _Anim:
    """Stands in for gta5.ycd.Animation: per-track frame values."""

    def __init__(self, rows: dict[int, np.ndarray]) -> None:
        self.bone_ids = [_Bone(0, t) for t in rows]
        self._rows = list(rows.values())

    def evaluate(self, i: int, normalize: bool = True) -> np.ndarray:
        return self._rows[i]


def test_clip_name() -> None:
    assert uv_clip_name("P_Ferris_Wheel_Amo_P", 2) == "p_ferris_wheel_amo_p_uv_2"


def test_clip_tracks_and_table() -> None:
    # the ferris wheel's pattern: UV0 = (1, 0, u), UV1 = (0, 1, v), u / v stepping in sixteenths
    u = np.array([[1.0, 0.0, 0.4375], [1.0, 0.0, 0.5], [1.0, 0.0, 0.5625]])
    v = np.array([[0.0, 1.0, 1.4375], [0.0, 1.0, 1.4375], [0.0, 1.0, 1.5]])
    tr = clip_tracks(_Anim({17: u, 18: v}))
    assert tr == {"frames": 3, "uv0": [1.0, 0.0], "uv1": [0.0, 1.0], "u": [0.4375, 0.5, 0.5625], "v": [1.4375, 1.4375, 1.5]}
    assert clip_tracks(_Anim({1: np.zeros((3, 4))})) is None   # a bone clip: no UV tracks
    doc = build_table([("p_ferris_wheel_amo_p", 2, "p_ferris_wheel_amo_p_uv_2", 47.43, tr),
                       ("p_ferris_wheel_amo_l", 2, "p_ferris_wheel_amo_l_uv_2", 47.43, tr),
                       ("a_sign", 0, "shared_uv", 2.0, tr), ("b_sign", 1, "shared_uv", 2.0, tr)])
    assert len(doc["slots"]) == 3   # one slot per clip, shared by every archetype naming it
    assert doc["surfaces"]["a_sign"]["0"] == doc["surfaces"]["b_sign"]["1"]
    assert doc["slots"][doc["surfaces"]["p_ferris_wheel_amo_p"]["2"]]["clip"] == "p_ferris_wheel_amo_p_uv_2"


def test_pack_code() -> None:
    # above the timed masks (-(16 + i), i < 31), exact in a half float
    assert bqp.uv_anim_z(0) == -64.0
    assert bqp.uv_anim_z(1900) == np.float16(-1964.0)
    assert bqp.uv_anim_z(0) < bqp.timed_z(30) < -2.0
