"""Synthetic YCD clip dictionaries for tests (no game data).

An independent *encoder* for the layouts documented in gta5/ycd.py: every
channel type is written from known values, so the reader can be checked
against the numbers that went in.
"""

from __future__ import annotations

import struct
from dataclasses import dataclass, field

import numpy as np

from gta5.hashes import joaat
from gta5.rpf import Resource

from synth_resources import ResBuilder


class BitWriter:
    """LSB-first bit stream."""

    def __init__(self) -> None:
        self.bits: list[int] = []

    def write(self, v: int, n: int) -> None:
        for i in range(n):
            self.bits.append((v >> i) & 1)

    def tobytes(self, pad_to: int = 1) -> bytes:
        b = self.bits + [0] * ((-len(self.bits)) % (8 * pad_to))
        out = bytearray(len(b) // 8)
        for i, bit in enumerate(b):
            out[i >> 3] |= bit << (i & 7)
        return bytes(out)


def bit_count(v: int) -> int:
    return max(int(v).bit_length(), 0)


@dataclass
class SynthChannel:
    """One channel: ``type`` (0..8), the track it belongs to, its component
    slot (cached quaternions: the rebuilt component index) and its data."""

    type: int
    track: int
    comp: int
    values: np.ndarray | None = None  # per-frame values (float types)
    static: tuple = ()
    quantum: float = 0.001
    offset: float = 0.0
    params: dict = field(default_factory=dict)


def quantise(values: np.ndarray, quantum: float, offset: float) -> np.ndarray:
    return np.round((np.asarray(values, dtype=np.float64) - offset) / quantum).astype(np.int64)


def _linear_stream(q: np.ndarray, chunk: int) -> tuple[int, int, int, bytes]:
    """Encodes quantised values as linear-float chunks -> (c1, c2, c3, bitstream)."""
    n = len(q)
    nch = (n + chunk - 1) // chunk
    starts, deltas = [], []
    for i in range(nch):
        seg = q[i * chunk : (i + 1) * chunk]
        starts.append(int(seg[0]))
        d, prev_inc = [], 0
        for j in range(1, len(seg)):
            inc = int(seg[j] - seg[j - 1])
            d.append(inc - prev_inc)
            prev_inc = inc
        deltas.append(d)
    c3 = max([bit_count(abs(x)) for d in deltas for x in d] + [0])
    c3 = max(0, c3 - 1)  # leave the top bit to the unary part
    # delta stream per chunk and its bit offset
    streams = []
    for d in deltas:
        bw = BitWriter()
        for x in d:
            a = abs(x)
            bw.write(a & ((1 << c3) - 1), c3)
            for _ in range(a >> c3):
                bw.write(0, 1)
            bw.write(1, 1)
            if x:
                bw.write(1 if x < 0 else 0, 1)
        streams.append(bw.bits)
    offs, o = [], 0
    for s in streams:
        offs.append(o)
        o += len(s)
    c1 = max(1, bit_count(max(offs)))
    c2 = max(1, bit_count(max(starts)))
    bw = BitWriter()
    for v in offs:
        bw.write(v, c1)
    for v in starts:
        bw.write(v, c2)
    for s in streams:
        bw.bits.extend(s)
    return c1, c2, c3, bw.tobytes(4)


def build_sequence_data(channels: list[SynthChannel], num_frames: int, chunk: int = 64,
                        root_refs: list[bytes] = ()) -> tuple[bytes, int, int]:
    """-> (data, frame offset, frame length) of one crSequence."""
    by_type: list[list[SynthChannel]] = [[] for _ in range(9)]
    for c in channels:
        by_type[c.type].append(c)
    params = bytearray()
    frame_fields: list[tuple[SynthChannel, int, np.ndarray]] = []  # channel, bits, per-frame ints
    for t in range(9):
        for c in by_type[t]:
            if t in (0, 1):
                params += struct.pack("<3f", *c.static[:3])
            elif t == 2:
                params += struct.pack("<f", c.static[0])
            elif t == 3:
                raw = np.asarray(c.values, dtype=np.float32).view(np.uint32).astype(np.int64)
                frame_fields.append((c, 32, raw))
            elif t == 4:
                q = quantise(c.values, c.quantum, c.offset)
                bits = max(1, bit_count(int(q.max())))
                params += struct.pack("<iff", bits, c.quantum, c.offset)
                frame_fields.append((c, bits, q))
            elif t == 5:
                q = quantise(c.values, c.quantum, c.offset)
                table = sorted(set(int(x) for x in q))
                vb = max(3, bit_count(max(table)))
                fb = max(2, bit_count(len(table)))
                bw = BitWriter()
                for v in table:
                    bw.write(v, vb)
                tb = bw.tobytes(4)
                ni = len(tb) // 4
                params += struct.pack("<iiiff", fb, vb, ni, c.quantum, c.offset) + tb
                index = np.array([table.index(int(x)) for x in q], dtype=np.int64)
                frame_fields.append((c, fb, index))
            elif t == 6:
                q = quantise(c.values, c.quantum, c.offset)
                c1, c2, c3, stream = _linear_stream(q, chunk)
                ni = 4 + len(stream) // 4
                params += struct.pack("<iIff", ni, c1 | c2 << 8 | c3 << 16, c.quantum, c.offset) + stream
    frame_bits = sum(b for _, b, _ in frame_fields)
    frame_len = (frame_bits + 7) // 8
    frame_len += (-frame_len) % 4 if frame_len else 0
    frame_offset = len(params) + ((-len(params)) % 4)
    bw = BitWriter()
    for f in range(num_frames):
        for _c, bits, vals in frame_fields:
            bw.write(int(vals[f]), bits)
        bw.bits.extend([0] * (frame_len * 8 * (f + 1) - len(bw.bits)))
    frames = bw.tobytes() if num_frames and frame_len else b""
    data = bytearray(params) + b"\0" * (frame_offset - len(params)) + frames
    counts = [len(by_type[t]) for t in range(9)]
    data += struct.pack("<9H", *counts)
    for t in range(9):
        ids = [(c.track << 2) | (c.comp & 3) for c in by_type[t]]
        ids += [0] * ((-len(ids)) % 4)
        data += struct.pack(f"<{len(ids)}H", *ids)
    for r in root_refs:
        data += r
    return bytes(data), frame_offset, frame_len


def write_sequence(rb: ResBuilder, channels: list[SynthChannel], num_frames: int, chunk: int = 64,
                   root_refs: list[bytes] = (), root_counts: int = 0, version: int = 46) -> int:
    data, foff, flen = build_sequence_data(channels, num_frames, chunk, root_refs)
    if version < 46:  # no leading hash, data at +0x1C
        p = rb.alloc(0x1C + len(data))
        rb.put(p, "<IIIIHHHHHBB", len(data), 0, foff, 0x1C + len(data), 0, num_frames, flen, 0, 0, chunk,
               root_counts)
        rb.sys[(p & 0xFFFFFFF) + 0x1C : (p & 0xFFFFFFF) + 0x1C + len(data)] = data
        return p
    p = rb.alloc(0x20 + len(data))
    rb.put(p, "<IIIIIHHHHHBB", 0x1234, len(data), 0, foff, 0x20 + len(data), 0, num_frames, flen, 0, 0,
           chunk, root_counts)
    rb.sys[(p & 0xFFFFFFF) + 0x20 : (p & 0xFFFFFFF) + 0x20 + len(data)] = data
    return p


def write_animation(rb: ResBuilder, bone_ids: list[tuple[int, int, int]], sequences: list[int],
                    frames: int, limit: int, duration: float) -> int:
    """``bone_ids``: (bone tag, format, track)."""
    p = rb.alloc(0x60)
    rb.put(p, "<II", 0, 1)
    rb.put(p + 0x10, "<BBHHHfI", 16, 1, 0, frames, limit, duration, 0)
    sp = rb.alloc(8 * len(sequences))
    for i, s in enumerate(sequences):
        rb.put(sp + 8 * i, "<Q", s)
    rb.put(p + 0x40, "<QHH", sp, len(sequences), len(sequences))
    bp = rb.alloc(4 * len(bone_ids))
    for i, (b, fmt, tr) in enumerate(bone_ids):
        rb.put(bp + 4 * i, "<HBB", b, fmt, tr)
    rb.put(p + 0x50, "<QHH", bp, len(bone_ids), len(bone_ids))
    return p


def _hash_map(rb: ResBuilder, entries: list[tuple[int, int]], capacity: int) -> int:
    buckets = rb.alloc(8 * capacity)
    heads: dict[int, int] = {}
    for h, target in entries:
        e = rb.alloc(0x20)
        b = h % capacity
        rb.put(e, "<IIQQ", h, 0, target, heads.get(b, 0))
        heads[b] = e
    for b, e in heads.items():
        rb.put(buckets + 8 * b, "<Q", e)
    return buckets


def make_ycd(build_anims, clip_specs: list[tuple[str, str, float, float, float]], capacity: int = 7) -> Resource:
    """``build_anims(rb) -> {anim name: pointer}``; ``clip_specs``: (clip
    name, anim name, start, end, rate)."""
    rb = ResBuilder()
    root = rb.alloc(0x40)
    anims = build_anims(rb)
    clip_entries = []
    for cname, aname, st, en, rate in clip_specs:
        c = rb.alloc(0x70)
        rb.put(c, "<II", 0, 1)
        rb.put(c + 0x10, "<I", 1)
        nm = f"pack:/{cname}.clip"
        rb.put(c + 0x18, "<QHH", rb.string(nm), len(nm), len(nm) + 1)
        rb.put(c + 0x28, "<Q", 0x50000000)
        rb.put(c + 0x50, "<Qfff", anims[aname], st, en, rate)
        clip_entries.append((joaat(cname), c))
    amap = rb.alloc(0x30)
    rb.put(amap, "<II", 0, 1)
    ab = _hash_map(rb, [(joaat(n), p) for n, p in anims.items()], capacity)
    rb.put(amap + 0x18, "<QHHII", ab, capacity, len(anims), 0x1000000, 1)
    cb = _hash_map(rb, clip_entries, capacity)
    rb.put(root, "<II", 0, 1)
    rb.put(root + 0x18, "<QII", amap, 0x101, 0)
    rb.put(root + 0x28, "<QHHI", cb, capacity, len(clip_entries), 0x1000000)
    return rb.resource("synth.ycd", 46)
