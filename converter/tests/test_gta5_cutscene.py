"""Cutscene files (gta5/cutfile.py): synthetic PSO fixtures only; the install survey is cutsurvey.py."""

from __future__ import annotations

import struct

import pytest

from gta5.cutfile import (clip_hash, cut_models, event_name, finalize_hash, kind_of, name_objects, parse_cut,
                          partial_hash)
from gta5.hashes import joaat, meta_hash
from tests.synth import PsoBuilder

P_I32, P_F32, P_VEC3, P_STRING, P_STRUCT, P_ARRAY = 5, 7, 9, 11, 12, 13


def _ptr(block: int, off: int = 0) -> int:
    return block | (off << 12)


def _cut_pso() -> bytes:
    """A cutscene with a ped ("Franklin", player_one), the camera, one camera-cut event at 1.5 s."""
    b = PsoBuilder()
    # objects
    ped = bytearray(64)
    struct.pack_into(">i", ped, 8, 3)  # iObjectId
    struct.pack_into(">I", ped, 40, joaat("player_one"))  # StreamingName
    struct.pack_into(">I", ped, 44, joaat("Franklin"))  # cHandle
    struct.pack_into(">I", ped, 48, partial_hash("player_one"))  # AnimStreamingBase
    ped_b = b.add_block(meta_hash("rage__cutfPedModelObject"), bytes(ped))
    cam = bytearray(48)
    struct.pack_into(">i", cam, 8, 2)
    struct.pack_into(">I", cam, 40, partial_hash("exportcamera"))
    cam_b = b.add_block(meta_hash("rage__cutfCameraObject"), bytes(cam))
    objs = struct.pack(">II", _ptr(cam_b), 0) + struct.pack(">II", _ptr(ped_b), 0)
    objs_b = b.add_block(meta_hash("rage__cutfCutsceneFile2"), objs)  # pointer cells: any block type
    # event args + event
    args = bytearray(32)
    struct.pack_into(">3f", args, 16, 1.0, 2.0, 3.0)  # vPosition
    args_b = b.add_block(meta_hash("rage__cutfCameraCutEventArgs"), bytes(args))
    ev = bytearray(32)
    struct.pack_into(">fiii", ev, 0, 1.5, 43, 0, 2)  # fTime, iEventId, iEventArgsIndex, iObjectId
    ev_b = b.add_block(meta_hash("rage__cutfObjectIdEvent"), bytes(ev))
    args_list_b = b.add_block(meta_hash("rage__cutfCutsceneFile2"), struct.pack(">II", _ptr(args_b), 0))
    ev_list_b = b.add_block(meta_hash("rage__cutfCutsceneFile2"), struct.pack(">II", _ptr(ev_b), 0))
    # root
    root = bytearray(96)
    struct.pack_into(">f", root, 0, 60.0)  # fTotalDuration
    struct.pack_into(">3f", root, 16, -1908.9, -573.5, 18.1)  # vOffset
    struct.pack_into(">f", root, 32, 320.0)  # fRotation
    struct.pack_into(">ii", root, 36, 0, 1799)  # iRangeStart, iRangeEnd
    for off, blk, n in ((48, objs_b, 2), (64, ev_list_b, 1), (80, args_list_b, 1)):
        struct.pack_into(">IIH", root, off, _ptr(blk), 0, n)
    root_b = b.add_block(meta_hash("rage__cutfCutsceneFile2"), bytes(root))
    b.add_struct("rage__cutfPedModelObject", 64, [
        ("iObjectId", P_I32, 0, 8, 0), ("StreamingName", P_STRING, 7, 40, 0), ("cHandle", P_STRING, 7, 44, 0),
        ("AnimStreamingBase", 6, 0, 48, 0), ("bFaceAndBodyAreMerged", 0, 0, 52, 0)])
    b.add_struct("rage__cutfCameraObject", 48, [("iObjectId", P_I32, 0, 8, 0), ("AnimStreamingBase", 6, 0, 40, 0)])
    b.add_struct("rage__cutfCameraCutEventArgs", 32, [("vPosition", P_VEC3, 0, 16, 0)])
    b.add_struct("rage__cutfObjectIdEvent", 32, [
        ("fTime", P_F32, 0, 0, 0), ("iEventId", P_I32, 0, 4, 0), ("iEventArgsIndex", P_I32, 0, 8, 0),
        ("iObjectId", P_I32, 0, 12, 0)])
    b.add_struct("rage__cutfCutsceneFile2", 96, [
        ("fTotalDuration", P_F32, 0, 0, 0), ("vOffset", P_VEC3, 0, 16, 0), ("fRotation", P_F32, 0, 32, 0),
        ("iRangeStart", P_I32, 0, 36, 0), ("iRangeEnd", P_I32, 0, 40, 0),
        ("ARRAYINFO", P_STRUCT, 3, 0, 0), ("pCutsceneObjects", P_ARRAY, 0, 48, 5),
        ("ARRAYINFO", P_STRUCT, 3, 0, 0), ("pCutsceneEventList", P_ARRAY, 0, 64, 7),
        ("ARRAYINFO", P_STRUCT, 3, 0, 0), ("pCutsceneEventArgsList", P_ARRAY, 0, 80, 9)])
    return b.build(root_b)


def test_parse_cut_objects_events() -> None:
    cf = parse_cut(_cut_pso(), "synthetic")
    assert cf.duration == pytest.approx(60.0)
    assert cf.rotation == pytest.approx(320.0)
    assert cf.clip_start() == 0.0 and cf.clip_end() == pytest.approx(60.0)
    assert sorted(cf.objects) == [2, 3]
    ped = cf.objects[3]
    assert ped.kind == "ped" and ped.model == joaat("player_one") and ped.handle == joaat("Franklin")
    assert cf.objects[2].kind == "camera"
    (ev,) = cf.events
    assert ev.name == "CAMERA_CUT" and ev.time == pytest.approx(1.5) and ev.object_id == 2
    assert ev.args["vPosition"] == pytest.approx([1.0, 2.0, 3.0])
    assert name_objects(cf, ["player_one_dual-0", "exportcamera-0"]) == 2
    assert ped.name == "player_one" and cf.objects[2].name == "exportcamera"
    strings = {joaat("player_one"): ["Player_One", ["model"]]}
    assert cut_models(_cut_pso(), strings) == {"ped": ["player_one"]}


def test_clip_hash_continues_partial_hash() -> None:
    assert finalize_hash(partial_hash("player_zero_dual-1")) == joaat("player_zero_dual-1")
    assert clip_hash(partial_hash("player_zero"), 1, dual=True) == joaat("player_zero_dual-1")
    assert clip_hash(partial_hash("exportcamera"), 47) == joaat("exportcamera-47")


def test_names() -> None:
    assert kind_of("rage__cutfPedModelObject") == "ped"
    assert kind_of("rage__cutfBlockingBoundsObject") == "blocking_bounds"
    assert kind_of("rage__cutfCameraCutEventArgs") == "camera_cut"
    assert event_name(43) == "CAMERA_CUT" and event_name(999) == "EVENT_999"


def test_qcs_roundtrip(tmp_path) -> None:
    import numpy as np

    from gta5.cutexport import _Blob, _keys, read_qcs, write_qcs

    blob = _Blob()
    t = np.array([0.0, 1 / 30, 2 / 30])
    moving = _keys(t, np.array([[0, 0, 0], [1, 0, 0], [2, 0, 0]], dtype=float))
    still = _keys(t, np.array([[0, 0, 0, 1]] * 3, dtype=float))
    assert moving.shape == (3, 5) and still.shape == (1, 6)  # constant tracks keep one key
    a = blob.add(moving)
    b = blob.add(still)
    header = {"clips": {"3": {"tracks": [["pos", "SKEL_ROOT", *a], ["rot", "SKEL_ROOT", *b]]}}}
    p = tmp_path / "0.qcs"
    write_qcs(p, header, blob)
    h, f = read_qcs(p)
    assert h == header
    off, n = h["clips"]["3"]["tracks"][0][2:]
    assert np.allclose(f[off:off + n].reshape(-1, 5)[:, 2], [0, 1, 2])
