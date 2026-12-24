"""YCD clip dictionaries (``crClipDictionary``, resource version 46).

Format knowledge: CodeWalker's public ``GameFiles/Resources/Clip.cs`` and
``Rendering/Renderable.cs`` (read for behaviour, nothing copied), checked
against the player's own files (``survey_ycd.py``). Little-endian, 64-bit PC
layout, RSC7 virtual pointers (see rsc7.py).

Structures (byte offsets)::

    crClipDictionary (0x40, root)
      0x10 u64 0                 0x18 u64 -> AnimationMap
      0x20 u32 0x101             0x28 u64 -> clip buckets (u64 x capacity)
      0x30 u16 bucket capacity   0x32 u16 clip count

    AnimationMap (0x30)
      0x18 u64 -> animation buckets   0x20 u16 capacity, 0x22 u16 count

    map entry (0x20, clips and animations alike)
      0x00 u32 name hash   0x08 u64 -> clip / animation   0x10 u64 -> next entry

    crClip (0x70)
      0x10 u32 type (1 = one animation, 2 = animation list)
      0x18 u64 -> name (e.g. "pack:/walk.clip"), 0x20 u16 length, u16 capacity
      0x38 u64 -> tags   0x40 u64 -> properties
      type 1: 0x50 u64 -> animation, 0x58 f32 start, 0x5C f32 end, 0x60 f32 rate
      type 2: 0x50 u64 -> entries, 0x58 u16 count, 0x60 f32 duration;
              entry (0x18): f32 start, f32 end, f32 rate, u32, u64 -> animation

    crTags (tag list, at the clip's tags pointer)
      0x00 u64 -> tag pointers (u64 x count)   0x08 u16 count
    crTag (0x50; a property with a phase window)
      0x18 u32 tag name hash (0xB80C6AE8 on the weapons' audio events)
      0x20 u64 -> attribute pointers   0x28 u16 attribute count
      0x40 f32 start phase   0x44 f32 end phase (0..1 of the clip)
    attribute (0x30)
      0x08 u32 type (1 float, 0x0C hash)   0x18 u32 name hash   0x20 u32 / f32 value
      (the weapons' audio tags: name 0x1B60404D -> the event's hash, the script
      name of an entry of the weapon's ReloadSounds SoundSet)

    crAnimation (0x60)
      0x10 u8 flags   0x14 u16 frames   0x16 u16 sequence frame limit
      0x18 f32 duration   0x1C u32 hash   0x38 u32 max block size
      0x40 atArray<crSequence*>   0x50 atArray<bone id> (4 bytes each:
      u16 bone tag, u8 format (0 vec3, 1 quaternion, 2 float), u8 track)

    crSequence (0x20 header + data)
      0x00 u32 hash   0x04 u32 data length   0x0C u32 frame data offset
      0x10 u32 root-motion refs offset   0x16 u16 frames   0x18 u16 frame length
      0x1A u16 indirect-quantised ints   0x1C u16 quantised value bits
      0x1E u8 chunk size (64 / 255)      0x1F u8 root-motion ref counts
      0x20 data

Sequence data: channel parameters from byte 0 (in channel order), then the
frame records at ``frame offset`` (``frames`` x ``frame length`` bytes, bit
packed, LSB first), then the channel list: 9 u16 counts (one per channel
type) followed, per type, by one u16 per channel (``track << 2 | component``)
padded to a multiple of four entries, then 6-byte root-motion references.

Channel types (parameters / bits per frame):

    0 static quaternion   x, y, z f32 (w = sqrt(1 - |xyz|^2))          / 0
    1 static vector3      x, y, z f32                                   / 0
    2 static float        f32                                           / 0
    3 raw float           -                                             / 32 (f32 bits)
    4 quantised float     i32 bits, f32 quantum, f32 offset             / bits
    5 indirect quantised  i32 frame bits, i32 value bits, i32 ints,
                          f32 quantum, f32 offset, packed value table   / frame bits (table index)
    6 linear float        i32 ints (incl. header), u32 counts (offset /
                          value / delta bits), f32 quantum, f32 offset,
                          per-chunk start offsets and values, then per
                          frame: delta bits + unary high part + sign
                          (second difference of the quantised value)    / 0
    7/8 cached quaternion one component rebuilt from the other three
                          (component index = the low two bits)         / 0

Value = quantum * q + offset. A track's value per frame is its channels'
components in order (a static vector3 fills three, a static quaternion
four). Sequences hold ``limit + 1`` frames (the last repeats the next
sequence's first); global frame f is frame ``f % limit`` of sequence
``f // limit``. Frame f is at time ``f * duration / (frames - 1)``.

Tracks (bone id ``track``): 0 bone translation (local, replaces the bind
translation), 1 bone rotation (local quaternion xyzw), 2 scale, 5 mover
translation, 6 mover rotation, 7/8 camera, 17/18 UV animation, 24-26 facial
(expression) controls, others are float controls (not skeleton data).
"""

from __future__ import annotations

import bisect
import struct
from dataclasses import dataclass, field

import numpy as np

from .hashes import joaat
from .rpf import Resource
from .rsc7 import ROOT, ResourceError, ResourceReader

YCD_VERSION = 46

# channel types
CH_STATIC_QUAT, CH_STATIC_VEC3, CH_STATIC_FLOAT, CH_RAW_FLOAT = 0, 1, 2, 3
CH_QUANT_FLOAT, CH_INDIRECT_QUANT, CH_LINEAR_FLOAT, CH_CACHED_QUAT1, CH_CACHED_QUAT2 = 4, 5, 6, 7, 8
CHANNEL_TYPE_NAMES = ("static_quat", "static_vec3", "static_float", "raw_float", "quantize_float",
                      "indirect_quantize_float", "linear_float", "cached_quat1", "cached_quat2")

# tracks
TRACK_BONE_TRANSLATION, TRACK_BONE_ROTATION, TRACK_BONE_SCALE = 0, 1, 2
TRACK_MOVER_TRANSLATION, TRACK_MOVER_ROTATION = 5, 6
FMT_VEC3, FMT_QUAT, FMT_FLOAT = 0, 1, 2

CLIP_ANIMATION, CLIP_ANIMATION_LIST = 1, 2


class YcdError(ResourceError):
    pass


# ---------------------------------------------------------------------------
# bit access (LSB-first, little-endian, as the frame records and value tables)


def _getbits(buf: bytes, pos: int, n: int) -> int:
    """n <= 32 bits starting at bit ``pos``; bits past the end read as 0."""
    if n <= 0 or pos < 0:
        return 0
    b = pos >> 3
    v = int.from_bytes(buf[b : b + 5], "little") >> (pos & 7)
    return v & ((1 << n) - 1)


def _bits_vec(arr: np.ndarray, starts: np.ndarray, n: int) -> np.ndarray:
    """Vectorised _getbits: ``arr`` is uint8 padded with >= 8 zero bytes."""
    if n <= 0:
        return np.zeros(len(starts), dtype=np.uint64)
    starts = np.asarray(starts, dtype=np.int64)
    byte = starts >> 3
    sh = (starts & 7).astype(np.uint64)
    idx = byte[:, None] + np.arange(8, dtype=np.int64)[None, :]
    w = arr[np.minimum(idx, len(arr) - 1)].astype(np.uint64)
    word = np.zeros(len(starts), dtype=np.uint64)
    for k in range(8):
        word |= w[:, k] << np.uint64(8 * k)
    return (word >> sh) & np.uint64((1 << n) - 1)


# ---------------------------------------------------------------------------
# data classes


@dataclass
class Channel:
    type: int
    track: int  # index into Animation.bone_ids
    component: int  # slot within the track's value (cached quaternions: 3 / 4)
    quat_index: int = 0  # cached quaternions: which component is rebuilt
    values: np.ndarray | None = None  # (frames,) float32; None for cached quaternions
    static: tuple | None = None  # static channels: their value(s)
    frame_bits: int = 0
    params: dict = field(default_factory=dict)

    @property
    def type_name(self) -> str:
        return CHANNEL_TYPE_NAMES[self.type]


@dataclass
class Sequence:
    hash: int
    num_frames: int
    frame_length: int
    chunk_size: int
    root_motion_counts: int
    channels: list[Channel]
    root_refs: list[bytes] = field(default_factory=list)

    def track_values(self, track: int, fmt: int) -> np.ndarray | None:
        """(num_frames, k) float64 for one track: k = 3 (vec3), 4 (quaternion
        xyzw) or 1 (float). None when this sequence has no channel for it."""
        chs = [c for c in self.channels if c.track == track]
        if not chs:
            return None
        n = self.num_frames
        # Cached quaternion 1 (component 3): the quaternion's component
        # ``quat_index`` is rebuilt from the other three (channels 0..2 in
        # order). Cached quaternion 2 (component 4) comes with all four
        # components stored (component 3 = w, checked on the install), so
        # the stored values are used as they are.
        cached = [c for c in chs if c.type == CH_CACHED_QUAT1]
        chs = [c for c in chs if c.type != CH_CACHED_QUAT2]
        if cached:
            cq = cached[0]
            parts = sorted((c for c in chs if c.component < 3), key=lambda c: c.component)
            if len(parts) != 3 or [c.component for c in parts] != [0, 1, 2]:
                raise YcdError(f"cached quaternion track {track} without three components")
            xyz = np.stack([_channel_series(c, n) for c in parts], 1)
            w = np.sqrt(np.maximum(1.0 - (xyz * xyz).sum(1), 0.0))
            out = np.empty((n, 4))
            others = [i for i in range(4) if i != cq.quat_index]
            out[:, cq.quat_index] = w
            for j, i in enumerate(others):
                out[:, i] = xyz[:, j]
            return out
        cols: list[np.ndarray] = []
        for c in sorted(chs, key=lambda c: c.component):
            if c.type == CH_STATIC_VEC3:
                cols.extend(np.full(n, v) for v in c.static)
            elif c.type == CH_STATIC_QUAT:
                cols.extend(np.full(n, v) for v in c.static)
            else:
                cols.append(_channel_series(c, n))
        k = {FMT_VEC3: 3, FMT_QUAT: 4, FMT_FLOAT: 1}.get(fmt, len(cols))
        arr = np.stack(cols[:k] + [np.zeros(n)] * max(0, k - len(cols)), 1)
        return arr


def _channel_series(c: Channel, n: int) -> np.ndarray:
    if c.values is not None:
        v = c.values.astype(np.float64)
        return v if len(v) == n else np.resize(v, n)
    if c.static is not None:
        return np.full(n, float(c.static[0]))
    raise YcdError(f"channel {c.type_name} has no values")


@dataclass
class BoneTrack:
    bone_id: int  # bone tag (skeleton Bone.tag)
    format: int  # 0 vec3, 1 quaternion, 2 float
    track: int  # 0 translation, 1 rotation, ...


@dataclass
class Animation:
    hash: int
    flags: int
    frames: int
    sequence_frame_limit: int
    duration: float
    bone_ids: list[BoneTrack]
    sequences: list[Sequence]
    max_block: int = 0

    @property
    def fps(self) -> float:
        return (self.frames - 1) / self.duration if self.duration > 0 and self.frames > 1 else 30.0

    def track_index(self, bone_id: int, track: int) -> int:
        for i, b in enumerate(self.bone_ids):
            if b.bone_id == bone_id and b.track == track:
                return i
        return -1

    def evaluate(self, index: int, normalize: bool = True) -> np.ndarray:
        """Every frame of bone-id entry ``index``: (frames, k) float64
        (quaternions normalised unless ``normalize`` is False)."""
        b = self.bone_ids[index]
        lim = max(1, self.sequence_frame_limit)
        out = None
        ns = len(self.sequences)
        for s in range(ns):
            f0 = s * lim
            if f0 >= self.frames:
                break
            seq = self.sequences[s]
            v = seq.track_values(index, b.format)
            # a sequence holds limit + 1 frames; the last one repeats the next
            # sequence's first, except in the final sequence
            want = (self.frames - f0) if s == ns - 1 else min(lim, self.frames - f0)
            if v is None:
                raise YcdError(f"track {index} missing from sequence {s}")
            if len(v) < want:
                raise YcdError(f"sequence {s} has {len(v)} frames, {want} needed")
            if out is None:
                out = np.empty((self.frames, v.shape[1]))
            out[f0 : f0 + want] = v[:want]
        if self.frames and (out is None or ns * lim + (1 if ns else 0) < self.frames):
            raise YcdError(f"{ns} sequences of {lim} frames do not cover {self.frames} frames")
        if out is None:
            k = {FMT_VEC3: 3, FMT_QUAT: 4}.get(b.format, 1)
            out = np.zeros((0, k))
        if b.format == FMT_QUAT and len(out) and normalize:
            # quantisation leaves |q| slightly off 1
            out /= np.maximum(np.linalg.norm(out, axis=1, keepdims=True), 1e-12)
        return out

    def times(self) -> np.ndarray:
        if self.frames <= 1:
            return np.zeros(self.frames)
        return np.arange(self.frames) * (self.duration / (self.frames - 1))


@dataclass
class ClipAnimRef:
    animation: Animation | None
    animation_ptr: int
    start: float
    end: float
    rate: float


@dataclass
class ClipTag:
    name: int
    start: float
    end: float
    attrs: dict[int, float | int]   # attribute name hash -> value (hash attributes as u32, floats as float)


@dataclass
class Clip:
    hash: int
    name: str
    type: int
    anims: list[ClipAnimRef]
    duration: float = 0.0
    tags_ptr: int = 0
    properties_ptr: int = 0
    tags: list[ClipTag] = field(default_factory=list)

    @property
    def short_name(self) -> str:
        n = self.name.replace("\\", "/").rsplit("/", 1)[-1]
        return n.split(".", 1)[0].lower()

    @property
    def animation(self) -> Animation | None:
        return self.anims[0].animation if self.anims else None


@dataclass
class ClipDictionary:
    clips: dict[int, Clip]
    animations: dict[int, Animation]

    def clip(self, name_or_hash: str | int) -> Clip | None:
        h = joaat(name_or_hash) if isinstance(name_or_hash, str) else name_or_hash
        return self.clips.get(h)

    def clip_names(self) -> list[str]:
        return sorted(c.short_name for c in self.clips.values())


# ---------------------------------------------------------------------------
# sequence parsing


def parse_sequence_data(data: bytes, num_frames: int, frame_offset: int, frame_length: int,
                        chunk_size: int, root_counts: int = 0) -> tuple[list[Channel], list[bytes]]:
    """Decodes one crSequence's data block -> (channels with per-frame values, root refs)."""
    n = len(data)
    list_off = frame_offset + frame_length * num_frames
    if list_off + 18 > n:
        raise YcdError(f"channel list at {list_off} beyond data ({n} bytes)")
    counts = struct.unpack_from("<9H", data, list_off)
    pos_ids = list_off + 18
    pos = 0  # channel parameter cursor (bytes)
    channels: list[Channel] = []
    frame_bit = 0
    ones: list[int] | None = None  # set-bit positions, for linear float unary codes
    for t in range(9):
        cnt = counts[t]
        if pos_ids + 2 * cnt > n:
            raise YcdError("channel ids beyond data")
        ids = struct.unpack_from(f"<{cnt}H", data, pos_ids) if cnt else ()
        pos_ids += 2 * cnt
        if cnt % 4:
            pos_ids += 2 * (4 - cnt % 4)
        for cid in ids:
            track, comp = cid >> 2, cid & 3
            c = Channel(t, track, comp)
            if t == CH_STATIC_QUAT:
                x, y, z = struct.unpack_from("<3f", data, pos)
                pos += 12
                c.static = (x, y, z, float(np.sqrt(max(1.0 - (x * x + y * y + z * z), 0.0))))
            elif t == CH_STATIC_VEC3:
                c.static = struct.unpack_from("<3f", data, pos)
                pos += 12
            elif t == CH_STATIC_FLOAT:
                c.static = struct.unpack_from("<f", data, pos)
                pos += 4
            elif t == CH_RAW_FLOAT:
                c.frame_bits = 32
            elif t == CH_QUANT_FLOAT:
                bits, q, o = struct.unpack_from("<iff", data, pos)
                pos += 12
                if not 0 <= bits <= 32:
                    raise YcdError(f"quantised float with {bits} bits")
                c.frame_bits = bits
                c.params = {"quantum": q, "offset": o}
            elif t == CH_INDIRECT_QUANT:
                fb, vb, ni, q, o = struct.unpack_from("<iiiff", data, pos)
                pos += 20
                if not (0 <= fb <= 32 and 0 < vb <= 32 and ni >= 0):
                    raise YcdError(f"indirect quantised float fb={fb} vb={vb} ints={ni}")
                nvals = min((ni * 32) // vb, (1 << fb) - 1)
                table = data[pos : pos + 4 * ni]
                tarr = np.frombuffer(table + b"\0" * 8, dtype=np.uint8)
                qv = _bits_vec(tarr, np.arange(nvals, dtype=np.int64) * vb, vb)
                c.params = {"quantum": q, "offset": o, "table": qv.astype(np.float64) * q + o,
                            "value_bits": vb}
                c.frame_bits = fb
                pos += 4 * ni
            elif t == CH_LINEAR_FLOAT:
                ni, cnts, q, o = struct.unpack_from("<iIff", data, pos)
                if ones is None:
                    ones = np.flatnonzero(np.unpackbits(np.frombuffer(data, dtype=np.uint8),
                                                        bitorder="little")).tolist()
                c.values = _decode_linear(data, pos + 16, num_frames, chunk_size, cnts, q, o, ones)
                c.params = {"quantum": q, "offset": o, "counts": cnts}
                pos += 4 * ni
            elif t in (CH_CACHED_QUAT1, CH_CACHED_QUAT2):
                c.quat_index = comp
                c.component = 3 if t == CH_CACHED_QUAT1 else 4
            if pos > n:
                raise YcdError("channel parameters beyond data")
            c.params["frame_bit"] = frame_bit
            frame_bit += c.frame_bits
            channels.append(c)
    if frame_bit > frame_length * 8:
        raise YcdError(f"channels need {frame_bit} bits per frame, frame length is {frame_length} bytes")
    if pos > frame_offset:
        raise YcdError(f"channel parameters ({pos} bytes) overlap the frame data at {frame_offset}")
    # per-frame channels, vectorised over frames
    if num_frames and frame_bit:
        arr = np.frombuffer(data + b"\0" * 8, dtype=np.uint8)
        base = (frame_offset + frame_length * np.arange(num_frames, dtype=np.int64)) * 8
        for c in channels:
            if not c.frame_bits:
                continue
            raw = _bits_vec(arr, base + c.params["frame_bit"], c.frame_bits)
            if c.type == CH_RAW_FLOAT:
                c.values = raw.astype(np.uint32).view(np.float32).copy()
            elif c.type == CH_QUANT_FLOAT:
                c.values = (raw.astype(np.float64) * c.params["quantum"] + c.params["offset"]).astype(np.float32)
            elif c.type == CH_INDIRECT_QUANT:
                table = c.params["table"]
                if len(table) == 0:
                    c.values = np.full(num_frames, c.params["offset"], dtype=np.float32)
                else:
                    idx = raw.astype(np.int64)
                    if idx.max(initial=0) >= len(table):
                        raise YcdError(f"indirect index {int(idx.max())} >= table of {len(table)}")
                    c.values = table[idx].astype(np.float32)
    for c in channels:
        if c.type in (CH_INDIRECT_QUANT, CH_QUANT_FLOAT) and c.values is None:
            c.values = np.full(num_frames, c.params.get("offset", 0.0), dtype=np.float32)
        if c.type == CH_RAW_FLOAT and c.values is None:
            c.values = np.zeros(num_frames, dtype=np.float32)
    # root-motion references (6 bytes each) follow the channel ids
    refs = []
    nref = ((root_counts >> 4) & 0xF) + (root_counts & 0xF)
    for k in range(nref):
        refs.append(bytes(data[pos_ids + 6 * k : pos_ids + 6 * k + 6]))
    return channels, refs


def _decode_linear(data: bytes, bit_start_byte: int, num_frames: int, chunk_size: int,
                   counts: int, quantum: float, offset: float, ones: list[int] | None = None) -> np.ndarray:
    """Linear float channel: per chunk of ``chunk_size`` frames a start value
    and a bit offset to its deltas; per frame a second difference coded as
    ``delta_bits`` low bits, a unary high part (zeros ended by a one) and a
    sign bit when non-zero."""
    c1, c2, c3 = counts & 0xFF, (counts >> 8) & 0xFF, (counts >> 16) & 0xFF
    if chunk_size <= 0:
        raise YcdError("linear float with chunk size 0")
    nch = (chunk_size + num_frames - 1) // chunk_size
    bit = bit_start_byte * 8
    stream_end = len(data) * 8
    p = bit
    offs = []
    for _ in range(nch):
        offs.append(_getbits(data, p, c1))
        p += c1
    vals = []
    for _ in range(nch):
        vals.append(_getbits(data, p, c2))
        p += c2
    delta_base = bit + nch * (c1 + c2)
    if ones is None:  # positions of every set bit, for the unary scans
        ones = np.flatnonzero(np.unpackbits(np.frombuffer(data, dtype=np.uint8), bitorder="little")).tolist()
    q = [0] * num_frames
    nones = len(ones)
    nbytes = len(data)
    m3 = (1 << c3) - 1
    for i in range(nch):
        p = offs[i] + delta_base
        value = vals[i]
        inc = 0
        f0 = i * chunk_size
        k = bisect.bisect_left(ones, p)
        last = min(chunk_size, num_frames - f0)
        for j in range(last):
            q[f0 + j] = value
            if j + 1 >= chunk_size:
                break
            if c3:
                b = p >> 3
                delta = (int.from_bytes(data[b : b + 5], "little") >> (p & 7)) & m3
                p += c3
            else:
                delta = 0
            so = p
            while k < nones and ones[k] < so:
                k += 1
            if k < nones:
                p = ones[k] + 1
                k += 1
            else:
                p = stream_end
            delta |= (p - so - 1) << c3
            if delta:
                b = p >> 3
                if b < nbytes and (data[b] >> (p & 7)) & 1:
                    delta = -delta
                p += 1
            inc += delta
            value += inc
    return (np.asarray(q, dtype=np.float64) * quantum + offset).astype(np.float32)


# ---------------------------------------------------------------------------
# dictionary / clip / animation readers


def read_sequence(rr: ResourceReader, p: int, version: int = YCD_VERSION) -> Sequence:
    if version >= 46:
        h, dlen, _u8, foff, _rmo, _u14, nfr, flen, _iq, _qb, chunk, rmc = rr.unpack("<IIIIIHHHHHBB", p)
        data = rr.bytes_at(p + 0x20, dlen)
    else:
        # version 43 (four old destruction YCDs): the same header without the
        # leading hash, data at +0x1C
        dlen, _u4, foff, _rmo, _u10, nfr, flen, _iq, _qb, chunk, rmc = rr.unpack("<IIIIHHHHHBB", p)
        h = 0
        data = rr.bytes_at(p + 0x1C, dlen)
    chans, refs = parse_sequence_data(data, nfr, foff, flen, chunk, rmc)
    return Sequence(h, nfr, flen, chunk, rmc, chans, refs)


def read_animation(rr: ResourceReader, p: int, h: int = 0, version: int = YCD_VERSION) -> Animation:
    flags, _u11, _u12, frames, limit, dur, ah = rr.unpack("<BBHHHfI", p + 0x10)
    (maxb, _usage) = rr.unpack("<II", p + 0x38)
    sp, sc, _scap = rr.unpack("<QHH", p + 0x40)
    bp, bc, _bcap = rr.unpack("<QHH", p + 0x50)
    seqs = [read_sequence(rr, int(q), version) for q in (rr.array(sp, "<u8", sc) if sc else []) if int(q)]
    bones = []
    if bc:
        raw = rr.array(bp, np.dtype([("id", "<u2"), ("fmt", "u1"), ("track", "u1")]), bc)
        bones = [BoneTrack(int(r["id"]), int(r["fmt"]), int(r["track"])) for r in raw]
    return Animation(h or ah, flags, frames, limit, dur, bones, seqs, maxb)


def _map_entries(rr: ResourceReader, buckets_p: int, capacity: int) -> list[tuple[int, int]]:
    """(name hash, target pointer) of every entry of a bucketed hash map."""
    out = []
    if not buckets_p or not capacity:
        return out
    for q in rr.array(buckets_p, "<u8", capacity):
        e = int(q)
        guard = 0
        while e and guard < 100000:
            h, _u4, tp, nxt = rr.unpack("<IIQQ", e)
            out.append((h, tp))
            e = nxt
            guard += 1
    return out


def read_clip(rr: ResourceReader, p: int, h: int, anims_by_ptr: dict[int, Animation],
              version: int = YCD_VERSION) -> Clip:
    ctype, = rr.unpack("<I", p + 0x10)
    np_, nlen, _ncap = rr.unpack("<QHH", p + 0x18)
    tags_p, props_p = rr.unpack("<QQ", p + 0x38)
    name = rr.string(np_) if np_ else ""

    def anim_at(ap: int) -> Animation | None:
        if not ap:
            return None
        a = anims_by_ptr.get(ap)
        if a is None:
            a = read_animation(rr, ap, version=version)
            anims_by_ptr[ap] = a
        return a

    refs: list[ClipAnimRef] = []
    duration = 0.0
    if ctype == CLIP_ANIMATION:
        ap, st, en, rate = rr.unpack("<Qfff", p + 0x50)
        refs.append(ClipAnimRef(anim_at(ap), ap, st, en, rate))
        duration = (en - st) / rate if rate else en - st
    elif ctype == CLIP_ANIMATION_LIST:
        ep, ec, _ec2, _u, duration = rr.unpack("<QHHIf", p + 0x50)
        for k in range(ec):
            st, en, rate, _u0, ap = rr.unpack("<fffIQ", ep + 0x18 * k)
            refs.append(ClipAnimRef(anim_at(ap), ap, st, en, rate))
    else:
        raise YcdError(f"clip type {ctype}")
    return Clip(h, name, ctype, refs, duration, tags_p, props_p, read_tags(rr, tags_p))


ATTR_FLOAT, ATTR_HASH = 1, 0x0C


def read_tags(rr: ResourceReader, tags_p: int) -> list[ClipTag]:
    """A clip's tags (crTags at ``tags_p``; layout in the module docstring). Unreadable lists give []."""
    out: list[ClipTag] = []
    if not tags_p or not rr.valid(tags_p, 0x10):
        return out
    lp, n = rr.unpack("<QH", tags_p)
    if not lp or n > 4096 or not rr.valid(lp, 8 * n):
        return out
    for k in range(n):
        (tp,) = rr.unpack("<Q", lp + 8 * k)
        if not rr.valid(tp, 0x50):
            continue
        (name,) = rr.unpack("<I", tp + 0x18)
        ap, an = rr.unpack("<QH", tp + 0x20)
        start, end = rr.unpack("<ff", tp + 0x40)
        attrs: dict[int, float | int] = {}
        if ap and an < 256 and rr.valid(ap, 8 * an):
            for j in range(an):
                (q,) = rr.unpack("<Q", ap + 8 * j)
                if not rr.valid(q, 0x24):
                    continue
                (atype,) = rr.unpack("<I", q + 0x08)
                (aname,) = rr.unpack("<I", q + 0x18)
                attrs[aname] = rr.unpack("<f", q + 0x20)[0] if atype == ATTR_FLOAT else rr.unpack("<I", q + 0x20)[0]
        out.append(ClipTag(name, float(start), float(end), attrs))
    return out


def parse_ycd(res: Resource) -> ClipDictionary:
    if res.version not in (YCD_VERSION, 43):
        raise YcdError(f"YCD resource version {res.version}, expected {YCD_VERSION}")
    rr = ResourceReader.of(res)
    (amap_p,) = rr.unpack("<Q", ROOT + 0x18)
    cp, ccap, ccount = rr.unpack("<QHH", ROOT + 0x28)
    anims_by_ptr: dict[int, Animation] = {}
    animations: dict[int, Animation] = {}
    if amap_p:
        ap, acap, _acount = rr.unpack("<QHH", amap_p + 0x18)
        for h, tp in _map_entries(rr, ap, acap):
            if tp:
                a = anims_by_ptr.get(tp) or read_animation(rr, tp, h, res.version)
                a.hash = h
                anims_by_ptr[tp] = a
                animations[h] = a
    clips: dict[int, Clip] = {}
    for h, tp in _map_entries(rr, cp, ccap):
        if tp:
            clips[h] = read_clip(rr, tp, h, anims_by_ptr, res.version)
    if len(clips) != ccount:
        raise YcdError(f"{len(clips)} clips found, header says {ccount}")
    return ClipDictionary(clips, animations)
