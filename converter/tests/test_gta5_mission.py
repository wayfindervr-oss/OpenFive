"""Mission assets: vehicle recordings (YVR) and mission clip export, on synthetic data."""

from __future__ import annotations

import math
import struct
from types import SimpleNamespace

import numpy as np
import pytest

from gta5.missionclips import clip_length, clip_to_tres
from gta5.rsc7 import ResourceError
from gta5.ycd import FMT_QUAT, FMT_VEC3, TRACK_BONE_ROTATION, TRACK_MOVER_ROTATION, TRACK_MOVER_TRANSLATION, BoneTrack, Clip, ClipAnimRef
from gta5.yvr import ENTRY, VELOCITY_SCALE, check_recording, parse_yvr


def _yvr(entries: list[tuple]) -> SimpleNamespace:
    """A version-1 resource: file base, entries list at 0x10, entries at 0x20."""
    head = struct.pack("<QQ", 0, 0) + struct.pack("<QHHI", 0x50000020, len(entries), len(entries), 0)
    body = b"".join(ENTRY.pack(*e) for e in entries)
    return SimpleNamespace(version=1, system=head + body)


def _drive(n=20, speed=10.0, heading_deg=30.0, dt=0.1):
    """A vehicle driving straight at `speed` along `heading` (0 = +Y, to the left)."""
    h = math.radians(heading_deg)
    fwd = (-math.sin(h), math.cos(h), 0.0)
    right = (math.cos(h), math.sin(h), 0.0)
    out = []
    for i in range(n):
        p = [5000.0 + fwd[0] * speed * dt * i, -5000.0 + fwd[1] * speed * dt * i, 80.0]
        v = [round(c * speed * VELOCITY_SCALE) for c in fwd]
        out.append((int(i * dt * 1000), *v, *(round(c * 127) for c in right), *(round(c * 127) for c in fwd),
                    6, 100, 0, 0, *p))
    return out


def test_yvr_fields_and_checks():
    r = parse_yvr(_yvr(_drive()), "synthetic001")
    assert len(r.time) == 20 and r.duration == pytest.approx(1.9)
    assert r.position[1, 0] < r.position[0, 0] and r.position[1, 1] > r.position[0, 1]  # heading 30: -x, +y
    assert np.allclose(np.linalg.norm(r.velocity, axis=1), 10.0, atol=0.01)
    assert r.steer[0] == pytest.approx(0.3) and r.throttle[0] == pytest.approx(1.0)
    assert np.allclose(r.up, [0, 0, 1], atol=0.02)  # up = right x forward
    c = check_recording(r)
    assert c["speed_ratio_median"] == pytest.approx(1.0, abs=0.01)
    assert c["forward_travel_cos_median"] == pytest.approx(1.0, abs=0.001)
    assert c["right_dot_forward_max"] < 0.02
    rows = r.to_rows()
    assert len(rows) == 20 and len(rows[0]) == 17


def test_yvr_rejects_bad_resources():
    with pytest.raises(ResourceError):
        parse_yvr(_yvr([]))
    bad = _yvr(_drive(3))
    bad.version = 2
    with pytest.raises(ResourceError):
        parse_yvr(bad)


class _Anim:
    """Stands in for ycd.Animation: fixed per-track values at `frames` frames over `duration`."""

    def __init__(self, tracks: list[tuple[BoneTrack, np.ndarray]], duration: float):
        self.bone_ids = [t for t, _ in tracks]
        self._v = [v for _, v in tracks]
        self.frames = len(self._v[0])
        self.duration = duration

    @property
    def fps(self) -> float:
        return (self.frames - 1) / self.duration

    def times(self) -> np.ndarray:
        return np.arange(self.frames) * (self.duration / (self.frames - 1))

    def evaluate(self, i: int) -> np.ndarray:
        return self._v[i]


def test_clip_to_tres_mover_and_list_merge():
    n = 31  # 1 s at 30 fps
    yaw = np.linspace(0.0, math.pi / 2, n)
    q = np.stack([np.zeros(n), np.zeros(n), np.sin(yaw / 2), np.cos(yaw / 2)], 1)  # about GTA z
    mover_p = np.stack([np.linspace(0, 2, n), np.zeros(n), np.ones(n)], 1)
    body = _Anim([(BoneTrack(0, FMT_VEC3, TRACK_MOVER_TRANSLATION), mover_p),
                  (BoneTrack(0, FMT_QUAT, TRACK_MOVER_ROTATION), q),
                  (BoneTrack(11816, FMT_QUAT, TRACK_BONE_ROTATION), q)], 1.0)
    detail = _Anim([(BoneTrack(11816, FMT_QUAT, TRACK_BONE_ROTATION), q[::-1][:11].copy()), # already given: dropped
                    (BoneTrack(57597, FMT_QUAT, TRACK_BONE_ROTATION), q[:11]),
                    (BoneTrack(9999, FMT_QUAT, TRACK_BONE_ROTATION), q[:11])], 1.0)  # 10 fps, no such bone
    clip = Clip(1, "pack:/main_test.clip", 2, [ClipAnimRef(body, 1, 0.0, 1.0, 1.0), ClipAnimRef(detail, 2, 0.0, 1.0, 1.0)], 1.0)
    text, info = clip_to_tres(clip, {11816: "SKEL_Pelvis", 57597: "SKEL_Spine0"})
    assert clip_length(clip) == pytest.approx(1.0)
    assert info["tracks"] == 2 and info["dropped_tracks"] == 1 and info["mover"]
    assert info["fps"] == pytest.approx(30.0)  # the body animation's rate
    assert info["mover_start"][:3] == [0.0, 0.0, 1.0] and info["mover_end"][:3] == [2.0, 0.0, 1.0]
    assert info["mover_end"][3] == pytest.approx(90.0, abs=0.01)  # turned left a quarter
    assert 'NodePath("Skeleton3D:SKEL_Pelvis")' in text and 'NodePath("Skeleton3D:SKEL_Spine0")' in text
    # Godot axes: GTA (2, 0, 1) -> (2, 1, -0)
    pos_line = next(l for l in text.splitlines() if l.startswith("metadata/mover_pos"))
    vals = [float(x) for x in pos_line.split("(", 1)[1].rstrip(")").split(",")]
    assert vals[-3:] == pytest.approx([2.0, 1.0, 0.0])


def test_object_clip_keeps_its_own_bones():
    """A vehicle's clip (only the root among ped bones) keeps its bone tracks, named from the vehicles' skeletons or
    tag_<n>; a ped's clip still drops bones no ped has (missions round 19: tr3's boom misc_e, tag 58618)."""
    n = 11
    yaw = np.linspace(0.0, -math.pi / 2 * 89 / 90, n)
    q = np.stack([np.zeros(n), np.zeros(n), np.sin(yaw / 2), np.cos(yaw / 2)], 1)
    root = np.tile([0.0, 0.0, 0.0, 1.0], (n, 1))
    boom = _Anim([(BoneTrack(0, FMT_QUAT, TRACK_BONE_ROTATION), root),
                  (BoneTrack(58618, FMT_QUAT, TRACK_BONE_ROTATION), q),
                  (BoneTrack(4242, FMT_QUAT, TRACK_BONE_ROTATION), q)], 1.0)
    clip = Clip(1, "pack:/hit_boom.clip", 1, [ClipAnimRef(boom, 1, 0.0, 1.0, 1.0)], 1.0)
    peds = {0: "SKEL_ROOT", 11816: "SKEL_Pelvis"}
    text, info = clip_to_tres(clip, peds, object_names={58618: "misc_e"})
    assert info["object_tracks"] == 2 and info["dropped_tracks"] == 0 and info["tracks"] == 3
    assert 'NodePath("Skeleton3D:misc_e")' in text and 'NodePath("Skeleton3D:tag_4242")' in text
    # the boom's last key: -89 deg about GTA z = about Godot +y
    line = next(l for l in text.splitlines() if l.startswith("tracks/1/keys"))
    vals = [float(x) for x in line.split("(", 1)[1].rstrip(")").split(",")]
    qy = vals[-4:]  # the last key (t, 1, x, y, z, w): its quaternion x, y, z, w
    assert qy[1] == pytest.approx(math.sin(math.radians(-89) / 2), abs=1e-4)
    # a ped's clip with the same stray bone: dropped as before
    ped = _Anim([(BoneTrack(11816, FMT_QUAT, TRACK_BONE_ROTATION), q), (BoneTrack(58618, FMT_QUAT, TRACK_BONE_ROTATION), q)], 1.0)
    text2, info2 = clip_to_tres(Clip(2, "pack:/ped.clip", 1, [ClipAnimRef(ped, 1, 0.0, 1.0, 1.0)], 1.0), peds,
                                object_names={58618: "misc_e"})
    assert info2["object_tracks"] == 0 and info2["dropped_tracks"] == 1 and "misc_e" not in text2
    # a tag both skeletons have (8874: a ped's and a vehicle's extra_1) does not make a vehicle's clip a ped's
    shared = _Anim([(BoneTrack(8874, FMT_QUAT, TRACK_BONE_ROTATION), q), (BoneTrack(58618, FMT_QUAT, TRACK_BONE_ROTATION), q)], 1.0)
    text3, info3 = clip_to_tres(Clip(3, "pack:/mast.clip", 1, [ClipAnimRef(shared, 1, 0.0, 1.0, 1.0)], 1.0),
                                {**peds, 8874: "extra_1"}, object_names={58618: "misc_e", 8874: "extra_1"})
    assert info3["object_tracks"] == 2 and 'Skeleton3D:misc_e' in text3


def test_door_window_from_door_tags():
    """Doors round 11-30: a vehicle clip's Door tags (Start 1 where the ped takes the door, 0 where it lets go) become
    its door window, metadata door = [start, end] phases; clips without the pair carry none."""
    from gta5.missionclips import TAG_DOOR, TAG_DOOR_START, door_window
    from gta5.ycd import ClipTag

    n = 11
    q = np.tile([0.0, 0.0, 0.0, 1.0], (n, 1))
    body = _Anim([(BoneTrack(11816, FMT_QUAT, TRACK_BONE_ROTATION), q)], 1.1)
    tags = [ClipTag(0x1EFF20B5, 0.12, 1.0, {0xA7C897B9: 0}),            # another tag
            ClipTag(TAG_DOOR, 0.758, 0.758, {TAG_DOOR_START: 0}),         # out of order on purpose
            ClipTag(TAG_DOOR, 0.455, 0.455, {TAG_DOOR_START: 1}),
            ClipTag(0x7EA9DFC4, 0.857, 1.0, {0x7EA9DFC4: 0x77682801})]
    clip = Clip(1, "pack:/d_close_in.clip", 1, [ClipAnimRef(body, 1, 0.0, 1.0, 1.0)], 1.1, tags=tags)
    assert door_window(clip) == pytest.approx((0.455, 0.758))
    text, info = clip_to_tres(clip, {11816: "SKEL_Pelvis"})
    assert info["door"] == [0.455, 0.758]
    line = next(l for l in text.splitlines() if l.startswith("metadata/door"))
    vals = [float(x) for x in line.split("(", 1)[1].rstrip(")").split(",")]
    assert vals == pytest.approx([0.455, 0.758])
    # only a Start = 1 tag, or none: no window
    lone = Clip(2, "pack:/d_locked.clip", 1, [ClipAnimRef(body, 1, 0.0, 1.0, 1.0)], 1.1,
                tags=[ClipTag(TAG_DOOR, 0.3, 0.3, {TAG_DOOR_START: 1})])
    assert door_window(lone) is None
    text2, info2 = clip_to_tres(Clip(3, "pack:/get_in.clip", 1, [ClipAnimRef(body, 1, 0.0, 1.0, 1.0)], 1.1), {11816: "SKEL_Pelvis"})
    assert "door" not in info2 and "metadata/door" not in text2


def test_vehicle_bone_names(tmp_path):
    from gta5.missionclips import vehicle_bone_names
    import json as _json
    (tmp_path / "tr3").mkdir()
    (tmp_path / "tr3" / "vehicle.json").write_text(_json.dumps({"bones": [{"name": "chassis", "tag": 0}, {"name": "misc_e", "tag": 58618}]}))
    assert vehicle_bone_names(tmp_path) == {0: "chassis", 58618: "misc_e"}
