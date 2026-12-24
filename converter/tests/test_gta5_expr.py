"""Expression interpreter (gta5/exprvm.py) and YED stream parsing on synthetic
programs (no game data)."""

from __future__ import annotations

import math
import struct

import numpy as np

from gta5.exprvm import TrackStore, euler_to_quat, quat_to_euler, run_expression
from gta5.facial import bake_facial
from gta5.yed import ExprTrack, Expression, Instr, Stream, parse_stream


def expr(instrs, tracks) -> Expression:
    return Expression("t", 0, tracks, [Stream(0, 8, instrs + [Instr(0x00)])])


def bone(op, ti, track=0, fmt=0, comp=0):
    return Instr(op, track_index=ti, track=track, format=fmt, component=comp)


TR = [ExprTrack(100, 0, 0, False), ExprTrack(100, 1, 1, False), ExprTrack(100, 2, 0, False),
      ExprTrack(7, 24, 2, True), ExprTrack(8, 26, 1, True)]
DEF = {(100, 0): np.array([0.1, 0.2, 0.3, 0.0]), (100, 1): np.array([0.0, 0.0, math.sin(0.3), math.cos(0.3)]),
       (100, 2): np.array([1.0, 1.0, 1.0, 0.0])}


def run(instrs, inputs=None):
    st = TrackStore(DEF)
    for k, v in (inputs or {}).items():
        st.values[k] = np.asarray(v, dtype=np.float64)
    depth = run_expression(expr(instrs, TR), st)
    return st, depth


def test_mad_chain_and_offset_set():
    # translation offset = 0.5 * control + 0.25 on every axis, written relative to the default
    prog = [Instr(0x05, value=0.5), bone(0x07, 3, 24, 2, 0), Instr(0x05, value=0.25), Instr(0x3B), bone(0x28, 0)]
    st, d = run(prog, {(7, 24): [0.4, 0, 0, 0]})
    assert d == [0]
    assert np.allclose(st.values[(100, 0)][:3], [0.1 + 0.45, 0.2 + 0.45, 0.3 + 0.45])


def test_clamp_idiom_and_guard():
    # x; 0.3; GreaterThan; 0x2C +3; Pop; push 0.3; Jump +0; Pop -> min(x, 0.3), then the guard
    def clamp(x):
        prog = [bone(0x07, 3, 24, 2, 0), Instr(0x05, value=0.3), Instr(0x35), Instr(0x2C, target=3), Instr(0x01),
                Instr(0x05, value=0.3), Instr(0x2B, target=2), Instr(0x01), bone(0x07, 3, 24, 2, 0),
                bone(0x27, 2, 2, 0, 1)]
        st, d = run(prog, {(7, 24): [x, 0, 0, 0]})
        assert d == [0]
        return st.values[(100, 2)][1]
    assert abs(clamp(0.1) - 0.1) < 1e-9 and abs(clamp(0.9) - 0.3) < 1e-9
    guard = [Instr(0x20, track_index=0), Instr(0x2C, target=2), Instr(0x01), Instr(0x04), bone(0x27, 2, 2, 0, 0)]
    st, d = run(guard)
    assert d == [0] and st.values[(100, 2)][0] == 1.0


def _blend_instr(op, weights, offsets, thresholds=None):
    """One source (track 3, component 0); nw = 1 or 2 segments, same for x/y/z."""
    nw = 1 if thresholds is None else 2
    vals = np.zeros(((6 + 9 * (nw - 1)), 4))
    for ax in range(3):
        vals[ax][0] = weights[0]
        vals[3 + ax][0] = offsets[0]
        if nw == 2:
            vals[6 + ax][0] = thresholds
            vals[9 + ax][0] = weights[1]
            vals[12 + ax][0] = offsets[1]
    return Instr(op, blend={"sources": [(3, 0), (3, 0), (3, 0), (3, 0)], "weights_per_source": nw, "values": vals})


def test_blend_piecewise_and_quaternion():
    bl = _blend_instr(0x44, (2.0, 0.5), (0.0, 0.75), thresholds=0.5)  # slope 2 below 0.5, 0.5 above (+0.75)
    for x, want in ((0.25, 0.5), (1.0, 1.25)):
        st, d = run([bl, bone(0x28, 0)], {(7, 24): [x, 0, 0, 0]})
        assert d == [0] and np.allclose(st.values[(100, 0)][:3], np.array([0.1, 0.2, 0.3]) + want)
    # BlendQuaternion: the sum read as Euler angles (q = Rz Ry Rx); absolute set
    bq = _blend_instr(0x45, (1.0,), (0.0,))
    st, _ = run([bq, bone(0x26, 1, 1, 1)], {(7, 24): [0.2, 0, 0, 0]})
    assert np.allclose(st.values[(100, 1)], euler_to_quat(np.array([0.2, 0.2, 0.2])))


def test_euler_round_trip():
    e = np.array([0.3, -0.4, 1.1, 0.0])
    assert np.allclose(quat_to_euler(euler_to_quat(e))[:3], e[:3], atol=1e-9)


def test_parse_stream_layout():
    # PushFloat 1.5, PushVector, TrackGetComp, BlendVector(4 sources, nw 1), End
    d2 = struct.pack("<f", 1.5) + struct.pack("<HHBBBB", 3, 7, 24, 2, 0, 0)
    vals = np.arange(6 * 4, dtype=np.float32).reshape(6, 4)
    blend = struct.pack("<IIII", 16 + 16 + vals.nbytes, 4, 1, 0) + struct.pack("<8H", 3, 0, 3, 4, 3, 8, 3, 0) + vals.tobytes()
    d1 = struct.pack("<4f", 1, 2, 3, 4) + blend
    d3 = bytes([0x05, 0x0B, 0x07, 0x44, 0x00])
    raw = struct.pack("<IIIHH", 0xABC, len(d1), len(d2), len(d3), 4) + d1 + d2 + d3
    s, n = parse_stream(raw, 0)
    assert n == len(raw) and [i.op for i in s.instrs] == [0x05, 0x0B, 0x07, 0x44, 0x00]
    assert s.instrs[0].value == 1.5 and s.instrs[1].vector == (1.0, 2.0, 3.0, 4.0)
    assert s.instrs[2].track_index == 3 and s.instrs[2].track == 24
    assert s.instrs[3].blend["sources"][1] == (3, 4) and np.array_equal(s.instrs[3].blend["values"], vals)


def test_bake_neutral_clip_is_bind_pose():
    from gta5.drawable import Bone, Skeleton
    from gta5.ycd import Clip, ClipAnimRef, Animation, BoneTrack, Sequence, Channel

    sk = Skeleton([Bone("FACIAL_x", 100, 0, -1, 0, (0, 0, math.sin(0.3), math.cos(0.3)), (0.1, 0.2, 0.3), (1, 1, 1))])
    bl = _blend_instr(0x44, (0.5,), (0.0,))
    e = expr([bl, bone(0x28, 0)], TR)
    zero = Channel(2, 0, 0, static=(0.0,))
    a = Animation(0, 0, 4, 64, 0.1, [BoneTrack(7, 2, 24)], [Sequence(0, 4, 0, 64, 0, [zero])])
    clip = Clip(0, "pack:/x.clip", 1, [ClipAnimRef(a, 0, 0.0, 0.1, 1.0)])
    b = bake_facial(sk, [e], clip)
    assert b.depths_ok and b.inputs == 1
    assert np.allclose(b.bones["FACIAL_x"][0], [0.1, 0.2, 0.3])


def test_gaze_rig_records_lid_answer():
    # a lid that rises 0.5 x the eye-look control's pitch (component 1); yaw does nothing
    from gta5.drawable import Bone, Skeleton
    from gta5.facial import gaze_rig, GAZE_CONTROL

    sk = Skeleton([Bone("FACIAL_L_lid", 100, 0, -1, 0, (0, 0, math.sin(0.3), math.cos(0.3)), (0.1, 0.2, 0.3), (1, 1, 1))])
    tr = list(TR) + [ExprTrack(GAZE_CONTROL[0], GAZE_CONTROL[1], 2, True)]
    bl = _blend_instr(0x44, (0.5,), (0.0,))
    bl.blend["sources"] = [(5, 4)] * 4  # component 1 (byte offset 4)
    rig = gaze_rig(sk, [expr([bl, bone(0x28, 0)], tr)])
    lid = rig["bones"]["FACIAL_L_lid"]
    assert sorted(lid) == ["pos_pitch_neg", "pos_pitch_pos"]
    assert np.allclose(lid["pos_pitch_pos"], [0.25] * 3) and np.allclose(lid["pos_pitch_neg"], [-0.25] * 3)
    assert "deg_per_unit" not in rig


def test_gaze_rig_y_up():
    from gta5.charexport import gaze_rig_to_y_up

    q = [math.sin(0.1), 0, 0, math.cos(0.1)]  # about GTA x
    out = gaze_rig_to_y_up({"probe": 0.5, "bones": {"b": {"rot_yaw_pos": q, "pos_yaw_pos": [0, 1, 2]}}})
    assert np.allclose(out["bones"]["b"]["pos_yaw_pos"], [0, 2, -1])
    assert np.allclose(out["bones"]["b"]["rot_yaw_pos"], q)
