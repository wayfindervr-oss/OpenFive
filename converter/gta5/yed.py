"""YED expression dictionaries (``crExpressions``, resource version 25):
only what maps facial clip tracks to bones. The expression bytecode
(streams) that the game runs every frame is not interpreted.

Format knowledge: CodeWalker's public ``GameFiles/Resources/Expression.cs``
(behaviour only, nothing copied), checked on the protagonists' files.

    pgDictionary<crExpressions> (0x40, root)
      0x20 atArray<u32 name hash>   0x30 atArray<crExpressions*>
    crExpressions (0x90)
      0x20 atArray<stream*>   0x30 atArray<track>   0x40 springs   0x50 variables
      0x60 u64 -> name, u16 length, u16 capacity
    track (4 bytes): u16 bone tag, u8 track, u8 flags (low 7 bits: format
      0 vec3 / 1 quaternion / 2 float; bit 7: an input track)

The tracks list is runs of one output (bit 7 clear: a bone and the track it
writes, e.g. FACIAL_L_eyelidUpper rotation) followed by the input tracks the
facial clips animate for it (bit 7 set: clip bone id + track 24 float / 25
vec3 / 26 quaternion). ``input_map`` gives (clip bone id, track) -> output.
"""

from __future__ import annotations

from dataclasses import dataclass, field

import struct

import numpy as np

from .hashes import joaat
from .rpf import Resource
from .rsc7 import ROOT, ResourceReader


@dataclass
class ExprTrack:
    bone_id: int
    track: int
    format: int
    is_input: bool


# opcodes (names after CodeWalker's ExpressionInstrType; meaning: see eval in exprvm.py)
OPS = {
    0x00: "End", 0x01: "Pop", 0x02: "Dup", 0x03: "Push0", 0x04: "Push1", 0x05: "PushFloat",
    0x06: "TrackGet", 0x07: "TrackGetComp", 0x08: "TrackGetOffset", 0x09: "TrackGetOffsetComp",
    0x0A: "TrackGetBoneTransform", 0x0B: "PushVector", 0x0E: "DefineSpring", 0x0F: "VectorAbs",
    0x10: "VectorNeg", 0x11: "VectorRcp", 0x12: "VectorSqrt", 0x1B: "VectorNeg3", 0x1C: "VectorSquare",
    0x1D: "VectorDeg2Rad", 0x1E: "VectorRad2Deg", 0x1F: "VectorSaturate", 0x20: "TrackValid",
    0x21: "FromEuler", 0x22: "ToEuler", 0x23: "Unk23", 0x26: "TrackSet", 0x27: "TrackSetComp",
    0x28: "TrackSetOffset", 0x29: "TrackSetOffsetComp", 0x2A: "TrackSetBoneTransform", 0x2B: "Jump",
    0x2C: "JumpIfTrue", 0x2D: "JumpIfFalse", 0x2E: "VectorAdd", 0x2F: "VectorSub", 0x30: "VectorMul",
    0x31: "VectorMin", 0x32: "VectorMax", 0x33: "QuatMul", 0x35: "VectorGreaterThan",
    0x36: "VectorLessThan", 0x37: "VectorGreaterEqual", 0x38: "VectorLessEqual", 0x39: "VectorClamp",
    0x3A: "VectorLerp", 0x3B: "VectorMad", 0x3C: "QuatSlerp", 0x3D: "ToVector", 0x3E: "LookAt",
    0x3F: "PushTime", 0x40: "VectorTransform", 0x42: "GetVariable", 0x43: "SetVariable",
    0x44: "BlendVector", 0x45: "BlendQuaternion", 0x46: "PushDeltaTime", 0x48: "VectorEqual",
    0x49: "VectorNotEqual",
}
BONE_OPS = {0x06, 0x07, 0x08, 0x09, 0x0A, 0x20, 0x23, 0x26, 0x27, 0x28, 0x29, 0x2A}


@dataclass
class Instr:
    op: int
    # bone ops: track index, bone tag, track, format, component, use defaults
    track_index: int = 0
    bone_id: int = 0
    track: int = 0
    format: int = 0
    component: int = 0
    use_defaults: bool = False
    value: float = 0.0  # PushFloat
    vector: tuple = (0.0, 0.0, 0.0, 0.0)  # PushVector / LookAt offset
    variable: int = 0  # Get/SetVariable hash
    target: int = 0  # jumps: instruction index
    blend: dict | None = None  # BlendVector / BlendQuaternion
    raw: bytes = b""

    @property
    def name(self) -> str:
        return OPS.get(self.op, f"op{self.op:02X}")


@dataclass
class Stream:
    name_hash: int
    depth: int
    instrs: list[Instr]


def parse_stream(b: bytes, off: int) -> tuple[Stream, int]:
    """One stream at ``off`` -> (stream, byte length). Instruction operands:
    blend, vector, spring and look-at data in data1 (16-byte aligned), small
    operands (bone refs 8 B, variables 8 B, jumps 12 B, floats 4 B) in data2,
    one opcode byte per instruction in data3."""
    h, l1, l2, l3, depth = struct.unpack_from("<IIIHH", b, off)
    d1 = b[off + 16: off + 16 + l1]
    d2 = b[off + 16 + l1: off + 16 + l1 + l2]
    d3 = b[off + 16 + l1 + l2: off + 16 + l1 + l2 + l3]
    p1 = p2 = 0
    out: list[Instr] = []
    for op in d3:
        ins = Instr(op)
        if op in BONE_OPS:
            ins.track_index, ins.bone_id, ins.track, ins.format, ins.component, ud = struct.unpack_from("<HHBBBB", d2, p2)
            ins.use_defaults = bool(ud)
            p2 += 8
        elif op in (0x42, 0x43):
            ins.variable, _vi = struct.unpack_from("<II", d2, p2)
            p2 += 8
        elif op in (0x2B, 0x2C, 0x2D):
            _a, _b, ins.target = struct.unpack_from("<III", d2, p2)
            p2 += 12
        elif op == 0x05:
            (ins.value,) = struct.unpack_from("<f", d2, p2)
            p2 += 4
        elif op == 0x0B:
            ins.vector = struct.unpack_from("<4f", d1, p1)
            p1 += 16
        elif op == 0x0E:
            ins.raw = d1[p1: p1 + 176]
            p1 += 176
        elif op == 0x3E:
            ins.vector = struct.unpack_from("<4f", d1, p1)
            ins.raw = d1[p1: p1 + 32]
            p1 += 32
        elif op in (0x44, 0x45):
            blen, cnt, nw, _u = struct.unpack_from("<IIII", d1, p1)
            infos = [struct.unpack_from("<HH", d1, p1 + 16 + 4 * i) for i in range(cnt)]
            nvals = (cnt // 4) * (6 + 9 * (nw - 1))
            vo = p1 + 16 + 4 * cnt
            vals = np.frombuffer(d1, dtype="<f4", count=4 * nvals, offset=vo).reshape(nvals, 4).copy() if nvals else np.zeros((0, 4))
            ins.blend = {"sources": infos, "weights_per_source": nw, "values": vals}
            p1 += blen
        out.append(ins)
    return Stream(h, depth, out), 16 + l1 + l2 + l3


@dataclass
class Expression:
    name: str
    name_hash: int
    tracks: list[ExprTrack] = field(default_factory=list)
    streams: list[Stream] = field(default_factory=list)
    variables: list[int] = field(default_factory=list)

    def input_map(self) -> dict[tuple[int, int], ExprTrack]:
        out: dict[tuple[int, int], ExprTrack] = {}
        target: ExprTrack | None = None
        for t in self.tracks:
            if not t.is_input:
                target = t
            elif t.bone_id != 0 and target is not None:
                out[(t.bone_id, t.track)] = target
        return out


def parse_yed(res: Resource) -> dict[int, Expression]:
    rr = ResourceReader.of(res)
    hp, hc, _ = rr.unpack("<QHH", ROOT + 0x20)
    ep, ec, _ = rr.unpack("<QHH", ROOT + 0x30)
    hashes = [int(x) for x in rr.array(hp, "<u4", hc)] if hc else []
    out: dict[int, Expression] = {}
    for i, q in enumerate(rr.array(ep, "<u8", ec) if ec else []):
        q = int(q)
        if not q:
            continue
        tp, tc, _ = rr.unpack("<QHH", q + 0x30)
        np_, nl, _ = rr.unpack("<QHH", q + 0x60)
        name = rr.string(np_) if np_ else ""
        streams = []
        sp, sc, _ = rr.unpack("<QHH", q + 0x20)
        for sq in (rr.array(sp, "<u8", sc) if sc else []):
            sq = int(sq)
            if not sq:
                continue
            h0, l1, l2, l3, dp = rr.unpack("<IIIHH", sq)
            raw = rr.bytes_at(sq, 16 + l1 + l2 + l3)
            streams.append(parse_stream(raw, 0)[0])
        vp, vc, _ = rr.unpack("<QHH", q + 0x50)
        variables = [int(x) for x in rr.array(vp, "<u4", vc)] if vc else []
        tracks = []
        if tc:
            raw = rr.array(tp, np.dtype([("b", "<u2"), ("t", "u1"), ("f", "u1")]), tc)
            tracks = [ExprTrack(int(r["b"]), int(r["t"]), int(r["f"]) & 0x7F, bool(int(r["f"]) & 0x80)) for r in raw]
        h = hashes[i] if i < len(hashes) else joaat(name)
        out[h] = Expression(name, h, tracks, streams, variables)
    return out
