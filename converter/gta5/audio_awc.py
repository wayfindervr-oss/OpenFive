"""AWC audio containers (GTA V PC) -> PCM.

Layout learned from CodeWalker's public ``AwcFile.cs`` (read for behaviour,
nothing copied; see THIRD_PARTY.md) and checked against the user's install.
All little-endian on PC (big-endian ``TADA`` files are console only).

    header  u32 magic 'ADAT' (0x54414441), u16 version (1), u16 flags,
            i32 stream_count, i32 data_offset (= end of the chunk table)
    flags   0xFF00 | bit0 chunk indices present | bit1 single-channel data
            encrypted | bit2 multichannel | bit3 multichannel blocks encrypted
    [u16 first_chunk_index[stream_count]]          if bit0
    u32 stream_info[stream_count]   id = v & 0x1FFFFFFF (joaat(name) masked),
                                    chunk_count = v >> 29
    u64 chunk_info[sum(chunk_count)] offset = v & 0x0FFFFFFF,
                                    size = (v >> 28) & 0x0FFFFFFF, type = v >> 56

Chunk types are the low byte of ``joaat(name)`` (data 0x55, format 0xFA,
animation 0x5C, peak 0x36, mid 0x68, gesture 0x2B, granulargrains 0x5A,
granularloops 0xD9, markers 0xBD, streamformat 0x48, seektable 0xA3).

Single-channel files: every stream has its own ``format`` (20 or 24 bytes:
u32 samples, i32 loop_point, u16 rate, i16 headroom, u16 loop_begin,
u16 loop_end, u16 play_end, u8 play_begin, u8 codec, [u32 peak]) and ``data``.

Multichannel files (bit2): one "source" stream (id 0) holds ``streamformat``
(u32 block_count, u32 block_size, u32 channel_count, then per channel
u32 id, u32 samples, i16 headroom, u16 rate, u8 codec, u8, u16), ``seektable``
(u32 first sample of each block) and ``data``. ``data`` is cut into
``block_size`` blocks; each block = per channel (i32 start_frame,
i32 frame_count, i32, i32 sample_count, i32, i32), then per channel
``frame_count`` x i32 frame sample offsets, zero padding to 0x800, then per
channel ``frame_count`` x 2048-byte frames. The other streams carry only
markers/peak etc. and map to channels by id.

Codecs on PC: 0 = PCM s16le, 4 = IMA ADPCM in 2048-byte frames (u8 step index,
u8 pad, s16 predictor, then 2044 bytes = 4088 nibbles, low nibble first).

Encryption (``RSXXTEA``: XXTEA with the key word XORed with 0x7B3A207F, key
``PC_AWC_KEY``, 4 x u32): the whole file when the magic does not read
``ADAT``, else the single-channel ``data`` chunks (bit1) or every multichannel
block separately (bit3). The key is not in any public hash list; see
``audio_keys.py`` for how it is supplied.
"""

from __future__ import annotations

import struct
from dataclasses import dataclass, field
from typing import Iterable, Sequence

import numpy as np

try:  # numba makes XXTEA and ADPCM fast; the pure-python fallback is for tests.
    from numba import njit
except Exception:  # pragma: no cover
    def njit(*a, **k):  # type: ignore[no-redef]
        if a and callable(a[0]):
            return a[0]
        return lambda f: f

from .hashes import joaat

AWC_MAGIC = 0x54414441
AWC_MAGIC_BE = 0x41444154

FLAG_CHUNK_INDICES = 1
FLAG_SINGLE_ENCRYPT = 2
FLAG_MULTICHANNEL = 4
FLAG_MULTI_ENCRYPT = 8

CHUNK_NAMES = (
    "data", "format", "animation", "peak", "mid", "gesture", "granulargrains",
    "granularloops", "markers", "streamformat", "seektable",
)
CHUNK_TYPES: dict[int, str] = {joaat(n) & 0xFF: n for n in CHUNK_NAMES}
CHUNK_TYPES[0x5C] = "animation"  # CodeWalker notes the hash byte does not match for this one

CODEC_PCM = 0
CODEC_ADPCM = 4
CODEC_XMA2 = 5  # Xbox 360 codec; one PC file has it (dlc_vinewood/vw_counterfeit_chips, 8 streams)
CODEC_NAMES = {CODEC_PCM: "pcm", CODEC_ADPCM: "adpcm", CODEC_XMA2: "xma2"}

ADPCM_FRAME = 2048
ADPCM_FRAME_SAMPLES = 4088

XXTEA_DELTA = 0x9E3779B9
RS_XOR = 0x7B3A207F


class AwcError(Exception):
    pass


class AwcKeyRequired(AwcError):
    """Raised when encrypted data is met and no AWC key was given."""


# --------------------------------------------------------------------------
# RSXXTEA
# --------------------------------------------------------------------------


@njit(cache=True)
def _rsxxtea_decrypt_words(v: np.ndarray, key: np.ndarray) -> None:
    n = v.shape[0]
    rounds = 6 + 52 // n
    s = np.uint32((rounds * XXTEA_DELTA) & 0xFFFFFFFF)
    y = v[0]
    while rounds > 0:
        e = (s >> np.uint32(2)) & np.uint32(3)
        for p in range(n - 1, -1, -1):
            z = v[p - 1] if p > 0 else v[n - 1]
            mx = (((z >> np.uint32(5)) ^ (y << np.uint32(2))) + ((y >> np.uint32(3)) ^ (z << np.uint32(4)))) ^ (
                (s ^ y) + (key[(np.uint32(p) & np.uint32(3)) ^ e] ^ z ^ np.uint32(RS_XOR))
            )
            v[p] = v[p] - mx
            y = v[p]
        s = s - np.uint32(XXTEA_DELTA)
        rounds -= 1


@njit(cache=True)
def _rsxxtea_encrypt_words(v: np.ndarray, key: np.ndarray) -> None:
    n = v.shape[0]
    rounds = 6 + 52 // n
    s = np.uint32(0)
    z = v[n - 1]
    while rounds > 0:
        s = s + np.uint32(XXTEA_DELTA)
        e = (s >> np.uint32(2)) & np.uint32(3)
        for p in range(n):
            y = v[p + 1] if p < n - 1 else v[0]
            mx = (((z >> np.uint32(5)) ^ (y << np.uint32(2))) + ((y >> np.uint32(3)) ^ (z << np.uint32(4)))) ^ (
                (s ^ y) + (key[(np.uint32(p) & np.uint32(3)) ^ e] ^ z ^ np.uint32(RS_XOR))
            )
            v[p] = v[p] + mx
            z = v[p]
        rounds -= 1


def _key_array(key: Sequence[int] | bytes) -> np.ndarray:
    if isinstance(key, (bytes, bytearray)):
        if len(key) != 16:
            raise AwcError("AWC key must be 16 bytes")
        return np.frombuffer(bytes(key), dtype="<u4").astype(np.uint32)
    k = np.asarray(list(key), dtype=np.uint32)
    if k.shape != (4,):
        raise AwcError("AWC key must be 4 x u32")
    return k


def rsxxtea_decrypt(data: bytes, key: Sequence[int] | bytes) -> bytes:
    """Decrypts whole 32-bit words (a trailing partial word is left as is)."""
    n = len(data) // 4
    if n < 2:
        return bytes(data)
    v = np.frombuffer(data, dtype="<u4", count=n).astype(np.uint32)
    _rsxxtea_decrypt_words(v, _key_array(key))
    return v.astype("<u4").tobytes() + bytes(data[n * 4 :])


def rsxxtea_encrypt(data: bytes, key: Sequence[int] | bytes) -> bytes:
    n = len(data) // 4
    if n < 2:
        return bytes(data)
    v = np.frombuffer(data, dtype="<u4", count=n).astype(np.uint32)
    _rsxxtea_encrypt_words(v, _key_array(key))
    return v.astype("<u4").tobytes() + bytes(data[n * 4 :])


# --------------------------------------------------------------------------
# IMA ADPCM (2048-byte frames)
# --------------------------------------------------------------------------

IMA_INDEX = np.array([-1, -1, -1, -1, 2, 4, 6, 8, -1, -1, -1, -1, 2, 4, 6, 8], dtype=np.int32)
IMA_STEP = np.array(
    [
        7, 8, 9, 10, 11, 12, 13, 14, 16, 17, 19, 21, 23, 25, 28, 31, 34, 37, 41, 45,
        50, 55, 60, 66, 73, 80, 88, 97, 107, 118, 130, 143, 157, 173, 190, 209, 230,
        253, 279, 307, 337, 371, 408, 449, 494, 544, 598, 658, 724, 796, 876, 963,
        1060, 1166, 1282, 1411, 1552, 1707, 1878, 2066, 2272, 2499, 2749, 3024, 3327,
        3660, 4026, 4428, 4871, 5358, 5894, 6484, 7132, 7845, 8630, 9493, 10442,
        11487, 12635, 13899, 15289, 16818, 18500, 20350, 22385, 24623, 27086, 29794,
        32767,
    ],
    dtype=np.int32,
)


@njit(cache=True)
def _adpcm_decode(src: np.ndarray, nsamples: int, idx_t: np.ndarray, step_t: np.ndarray) -> np.ndarray:
    out = np.zeros(nsamples, dtype=np.int16)
    w = 0
    pos = 0
    n = src.shape[0]
    while pos + 4 <= n and w < nsamples:
        step_index = np.int32(src[pos])
        if step_index > 88:
            step_index = 88
        pred = np.int32(np.int16(np.uint16(src[pos + 2]) | (np.uint16(src[pos + 3]) << np.uint16(8))))
        end = min(pos + ADPCM_FRAME, n)
        p = pos + 4
        while p < end and w < nsamples:
            b = np.int32(src[p])
            for half in range(2):
                nib = (b & 0xF) if half == 0 else (b >> 4)
                step = step_t[step_index]
                diff = (((nib & 7) * 2 + 1) * step) >> 3
                if nib & 8:
                    pred -= diff
                else:
                    pred += diff
                if pred > 32767:
                    pred = 32767
                elif pred < -32768:
                    pred = -32768
                step_index += idx_t[nib]
                if step_index < 0:
                    step_index = 0
                elif step_index > 88:
                    step_index = 88
                if w < nsamples:
                    out[w] = pred
                    w += 1
            p += 1
        pos += ADPCM_FRAME
    return out


def decode_xma2(data: bytes, rate: int, nsamples: int) -> np.ndarray:
    """XMA2 (2048-byte packets) -> int16, through FFmpeg's decoder (PyAV, LGPL, run time
    dependency). The packets are wrapped in a RIFF/WAVE with an XMA2WAVEFORMATEX
    (tag 0x166). FFmpeg returns 768 samples fewer than the format chunk states on these
    streams; the tail is padded with silence to the stated length."""
    import io

    import av  # optional: only this one file needs it

    blocks = max(1, len(data) // 2048)
    ext = struct.pack("<HIIIIIIIBBH", 1, 0x4, nsamples, 2048, 0, nsamples, 0, 0, 0, 4, blocks)
    fmt = struct.pack("<HHIIHHH", 0x166, 1, rate, rate * 2, 2048, 16, len(ext)) + ext
    body = b"fmt " + struct.pack("<I", len(fmt)) + fmt + b"data" + struct.pack("<I", len(data)) + data
    blob = b"RIFF" + struct.pack("<I", 4 + len(body)) + b"WAVE" + body
    with av.open(io.BytesIO(blob), format="wav") as c:
        st = c.streams.audio[0]
        parts = [fr.to_ndarray()[0] for fr in c.decode(st)]
    x = np.concatenate(parts) if parts else np.zeros(0, np.float32)
    x = np.clip(np.round(x[:nsamples] * 32767.0), -32768, 32767).astype(np.int16)
    return np.pad(x, (0, nsamples - len(x)))


def decode_adpcm(data: bytes, nsamples: int) -> np.ndarray:
    src = np.frombuffer(data, dtype=np.uint8)
    return _adpcm_decode(src, int(nsamples), IMA_INDEX, IMA_STEP)


@njit(cache=True)
def _adpcm_encode(pcm: np.ndarray, idx_t: np.ndarray, step_t: np.ndarray) -> np.ndarray:
    n = pcm.shape[0]
    frames = (n + ADPCM_FRAME_SAMPLES - 1) // ADPCM_FRAME_SAMPLES
    out = np.zeros(frames * ADPCM_FRAME, dtype=np.uint8)
    pred = np.int32(0)
    step_index = np.int32(0)
    i = 0
    for f in range(frames):
        base = f * ADPCM_FRAME
        out[base] = np.uint8(step_index)
        p16 = np.uint16(np.int16(pred))
        out[base + 2] = np.uint8(p16 & 0xFF)
        out[base + 3] = np.uint8(p16 >> 8)
        for k in range(ADPCM_FRAME - 4):
            byte = 0
            for half in range(2):
                s = np.int32(pcm[i]) if i < n else 0
                i += 1
                step = step_t[step_index]
                delta = s - pred
                nib = 0
                if delta < 0:
                    nib = 8
                    delta = -delta
                q = (delta * 4) // step
                if q > 7:
                    q = 7
                nib |= q
                diff = (((nib & 7) * 2 + 1) * step) >> 3
                if nib & 8:
                    pred -= diff
                else:
                    pred += diff
                if pred > 32767:
                    pred = 32767
                elif pred < -32768:
                    pred = -32768
                step_index += idx_t[nib]
                if step_index < 0:
                    step_index = 0
                elif step_index > 88:
                    step_index = 88
                byte |= nib << (4 * half)
            out[base + 4 + k] = np.uint8(byte)
    return out


def encode_adpcm(pcm: np.ndarray) -> bytes:
    """Test helper: PCM s16 -> AWC ADPCM frames (same decoder rules)."""
    return _adpcm_encode(np.asarray(pcm, dtype=np.int16), IMA_INDEX, IMA_STEP).tobytes()


# --------------------------------------------------------------------------
# Container
# --------------------------------------------------------------------------


@dataclass
class AwcChunk:
    type: int
    offset: int
    size: int

    @property
    def name(self) -> str:
        return CHUNK_TYPES.get(self.type, f"0x{self.type:02X}")


@dataclass
class AwcFormat:
    samples: int
    loop_point: int
    rate: int
    headroom: int
    loop_begin: int
    loop_end: int
    play_end: int
    play_begin: int
    codec: int
    peak: int | None = None


@dataclass
class AwcChannelFormat:
    id: int
    samples: int
    headroom: int
    rate: int
    codec: int


@dataclass
class AwcMarker:
    name: int  # joaat of the marker name (trackid, beat, dj, rockout, tempo, ...)
    value: int  # raw u32: usually a float, sometimes a hash or an id
    sample: int

    @property
    def value_f(self) -> float:
        return struct.unpack("<f", struct.pack("<I", self.value))[0]


@dataclass
class AwcGrain:
    sample: int
    pitch: float  # CodeWalker: "duration..? rpm..?"; behaves like a per-grain rate
    peak_lo: int
    peak_hi: int


@dataclass
class AwcGranularLoop:
    style: int
    hash: int
    grains: list[int]


@dataclass
class AwcStream:
    id: int  # 29-bit name hash (joaat(name) & 0x1FFFFFFF)
    chunks: list[AwcChunk]
    format: AwcFormat | None = None
    channel: AwcChannelFormat | None = None  # multichannel member
    channel_index: int = -1
    markers: list[AwcMarker] = field(default_factory=list)
    peak: np.ndarray | None = None
    grains: list[AwcGrain] = field(default_factory=list)
    grains_param: float = 0.0
    loops: list[AwcGranularLoop] = field(default_factory=list)
    midi: bytes | None = None
    animation: bytes | None = None
    gestures: int = 0

    def chunk(self, name: str) -> AwcChunk | None:
        for c in self.chunks:
            if c.name == name:
                return c
        return None

    @property
    def samples(self) -> int:
        if self.format is not None:
            return self.format.samples
        if self.channel is not None:
            return self.channel.samples
        return 0

    @property
    def rate(self) -> int:
        if self.format is not None:
            return self.format.rate
        if self.channel is not None:
            return self.channel.rate
        return 0

    @property
    def codec(self) -> int:
        if self.format is not None:
            return self.format.codec
        if self.channel is not None:
            return self.channel.codec
        return -1

    @property
    def headroom(self) -> int:
        if self.format is not None:
            return self.format.headroom
        if self.channel is not None:
            return self.channel.headroom
        return 0

    @property
    def is_audio(self) -> bool:
        return self.samples > 0 and self.rate > 0


@dataclass
class AwcBlockChannel:
    start_frame: int
    frame_count: int
    sample_count: int
    frame_offsets: np.ndarray
    data: bytes


@dataclass
class AwcFile:
    version: int
    flags: int
    streams: list[AwcStream]
    data: bytes  # decrypted file image
    whole_encrypted: bool = False
    block_count: int = 0
    block_size: int = 0
    channels: list[AwcChannelFormat] = field(default_factory=list)
    seek_table: list[int] = field(default_factory=list)
    source: AwcStream | None = None
    _key: np.ndarray | None = field(default=None, repr=False)
    _blocks: list[list[AwcBlockChannel]] | None = field(default=None, repr=False)

    @property
    def multichannel(self) -> bool:
        return bool(self.flags & FLAG_MULTICHANNEL)

    @property
    def encrypted(self) -> bool:
        return self.whole_encrypted or bool(self.flags & (FLAG_SINGLE_ENCRYPT | FLAG_MULTI_ENCRYPT))

    def stream(self, name_or_id: str | int) -> AwcStream | None:
        sid = name_or_id if isinstance(name_or_id, int) else joaat(name_or_id)
        sid &= 0x1FFFFFFF
        for s in self.streams:
            if s.id == sid:
                return s
        return None

    def audio_streams(self) -> list[AwcStream]:
        return [s for s in self.streams if s.is_audio]

    # -- multichannel blocks ------------------------------------------------
    def blocks(self) -> list[list[AwcBlockChannel]]:
        if self._blocks is not None:
            return self._blocks
        src = self.source
        if src is None:
            raise AwcError("not a multichannel file")
        dc = src.chunk("data")
        if dc is None:
            raise AwcError("multichannel source has no data chunk")
        raw = self.data[dc.offset : dc.offset + dc.size]
        nch = len(self.channels)
        out: list[list[AwcBlockChannel]] = []
        for b in range(self.block_count):
            blk = raw[b * self.block_size : (b + 1) * self.block_size]
            if not blk:
                break
            if (self.flags & FLAG_MULTI_ENCRYPT) and not self.whole_encrypted:
                if self._key is None:
                    raise AwcKeyRequired("multichannel blocks are encrypted")
                blk = rsxxtea_decrypt(blk, self._key)
            p = 0
            heads = []
            for _c in range(nch):
                sf, fc, _u1, sc, _u2, _u3 = struct.unpack_from("<6i", blk, p)
                p += 24
                heads.append((sf, fc, sc))
            offs = []
            for _sf, fc, _sc in heads:
                offs.append(np.frombuffer(blk, dtype="<i4", count=fc, offset=p).copy())
                p += 4 * fc
            p += (0x800 - p % 0x800) % 0x800
            chans = []
            for (sf, fc, sc), fo in zip(heads, offs):
                n = fc * ADPCM_FRAME
                chans.append(AwcBlockChannel(sf, fc, sc, fo, bytes(blk[p : p + n])))
                p += n
            out.append(chans)
        self._blocks = out
        return out

    # -- decoding -------------------------------------------------------------
    def stream_bytes(self, s: AwcStream) -> bytes:
        """Encoded (decrypted) bytes of one audio stream."""
        if s.channel is not None and self.multichannel:
            parts = [blk[s.channel_index].data for blk in self.blocks() if s.channel_index < len(blk)]
            return b"".join(parts)
        dc = s.chunk("data")
        if dc is None:
            raise AwcError(f"stream 0x{s.id:08X} has no data chunk")
        b = self.data[dc.offset : dc.offset + dc.size]
        if (self.flags & FLAG_SINGLE_ENCRYPT) and not self.whole_encrypted and not self.multichannel:
            if self._key is None:
                raise AwcKeyRequired("data chunk is encrypted")
            b = rsxxtea_decrypt(b, self._key)
        return b

    def decode(self, s: AwcStream) -> np.ndarray:
        """-> int16 mono samples (exactly ``s.samples`` long)."""
        if not s.is_audio:
            raise AwcError(f"stream 0x{s.id:08X} has no audio format")
        codec = s.codec
        if s.channel is not None and self.multichannel:
            return self._decode_channel(s)
        raw = self.stream_bytes(s)
        if codec == CODEC_PCM:
            pcm = np.frombuffer(raw, dtype="<i2", count=min(s.samples, len(raw) // 2)).astype(np.int16)
        elif codec == CODEC_ADPCM:
            pcm = decode_adpcm(raw, s.samples)
        elif codec == CODEC_XMA2:
            pcm = decode_xma2(raw, s.rate, s.samples)
        else:
            raise AwcError(f"unsupported codec {codec}")
        if len(pcm) < s.samples:
            raise AwcError(f"stream 0x{s.id:08X}: data holds {len(pcm)} of {s.samples} samples")
        return pcm

    def _decode_channel(self, s: AwcStream) -> np.ndarray:
        parts: list[np.ndarray] = []
        total = 0
        for blk in self.blocks():
            ch = blk[s.channel_index]
            if ch.sample_count <= 0:
                continue
            if s.codec == CODEC_ADPCM:
                pcm = decode_adpcm(ch.data, ch.sample_count)
            elif s.codec == CODEC_PCM:
                pcm = np.frombuffer(ch.data, dtype="<i2", count=min(ch.sample_count, len(ch.data) // 2)).astype(np.int16)
            else:
                raise AwcError(f"unsupported codec {s.codec}")
            parts.append(pcm)
            total += len(pcm)
        out = np.concatenate(parts) if parts else np.zeros(0, np.int16)
        if len(out) < s.samples:
            raise AwcError(f"channel 0x{s.id:08X}: blocks hold {len(out)} of {s.samples} samples")
        return out[: s.samples]


def _read_header(d: bytes) -> tuple[int, int, int, int]:
    magic, ver, flags, count, doff = struct.unpack_from("<IHHiI", d, 0)
    return magic, ver, flags, count


def parse_awc(data: bytes, key: Sequence[int] | bytes | None = None) -> AwcFile:
    """Parses an AWC image. ``key`` (PC_AWC_KEY) is needed for encrypted files."""
    if len(data) < 16:
        raise AwcError("too short")
    karr = _key_array(key) if key is not None else None
    whole = False
    magic = struct.unpack_from("<I", data, 0)[0]
    if magic == AWC_MAGIC_BE:
        raise AwcError("big-endian (console) AWC")
    if magic != AWC_MAGIC:
        if len(data) % 4 != 0:
            raise AwcError(f"bad magic 0x{magic:08X}")
        if karr is None:
            raise AwcKeyRequired("whole file is encrypted")
        data = rsxxtea_decrypt(data, karr)
        whole = True
        magic = struct.unpack_from("<I", data, 0)[0]
        if magic != AWC_MAGIC:
            raise AwcError("decryption did not produce an AWC header (wrong key?)")
    _m, ver, flags, count, doff = struct.unpack_from("<IHHiI", data, 0)
    if count <= 0 or count > 100000:
        raise AwcError(f"bad stream count {count}")
    p = 16
    if flags & FLAG_CHUNK_INDICES:
        p += 2 * count
    infos = []
    for i in range(count):
        v = struct.unpack_from("<I", data, p)[0]
        p += 4
        infos.append((v & 0x1FFFFFFF, v >> 29))
    streams: list[AwcStream] = []
    for sid, cc in infos:
        chunks = []
        for _j in range(cc):
            v = struct.unpack_from("<Q", data, p)[0]
            p += 8
            c = AwcChunk(v >> 56, v & 0x0FFFFFFF, (v >> 28) & 0x0FFFFFFF)
            if c.offset + c.size > len(data):
                raise AwcError(f"chunk {c.name} out of range")
            chunks.append(c)
        streams.append(AwcStream(sid, chunks))
    if p != doff:
        raise AwcError(f"data offset {doff} != end of chunk table {p}")
    awc = AwcFile(ver, flags, streams, data, whole, _key=karr)
    for s in streams:
        _parse_chunks(awc, s)
    if awc.multichannel:
        src = next((s for s in streams if s.chunk("streamformat") is not None), None)
        if src is None:
            raise AwcError("multichannel file without streamformat")
        awc.source = src
        for s in streams:
            if s is src:
                continue
            for i, ch in enumerate(awc.channels):
                if ch.id == s.id:
                    s.channel = ch
                    s.channel_index = i
                    break
    return awc


def _parse_chunks(awc: AwcFile, s: AwcStream) -> None:
    d = awc.data
    for c in s.chunks:
        o, n = c.offset, c.size
        name = c.name
        if name == "format":
            f = struct.unpack_from("<IiHhHHHBB", d, o)
            peak = struct.unpack_from("<I", d, o + 20)[0] if n >= 24 else None
            s.format = AwcFormat(*f, peak=peak)
        elif name == "streamformat":
            bc, bs, cn = struct.unpack_from("<III", d, o)
            awc.block_count, awc.block_size = bc, bs
            awc.channels = []
            for i in range(cn):
                cid, smp, hr, rate, codec, _u1, _u2 = struct.unpack_from("<IIhHBBH", d, o + 12 + 16 * i)
                awc.channels.append(AwcChannelFormat(cid, smp, hr, rate, codec))
        elif name == "seektable":
            awc.seek_table = list(struct.unpack_from(f"<{n // 4}I", d, o))
        elif name == "markers":
            for i in range(n // 16):
                nm, val, smp, _u = struct.unpack_from("<IIII", d, o + 16 * i)
                s.markers.append(AwcMarker(nm, val, smp))
        elif name == "peak":
            s.peak = np.frombuffer(d, dtype="<u2", count=n // 2, offset=o).copy()
        elif name == "granulargrains":
            s.grains_param = struct.unpack_from("<f", d, o)[0] if n >= 4 else 0.0
            # observed layout: 12-byte grains, then one trailing float
            cnt = (n - 4) // 12
            for i in range(cnt):
                smp, pitch, lo, hi = struct.unpack_from("<IfHH", d, o + 12 * i)
                s.grains.append(AwcGrain(smp, pitch, lo, hi))
            s.grains_param = struct.unpack_from("<f", d, o + 12 * cnt)[0] if n >= 12 * cnt + 4 else 0.0
        elif name == "granularloops":
            cnt = struct.unpack_from("<I", d, o)[0]
            q = o + 4
            for _i in range(cnt):
                style, gc, h = struct.unpack_from("<III", d, q)
                q += 12
                grains = list(struct.unpack_from(f"<{gc}I", d, q))
                q += 4 * gc
                s.loops.append(AwcGranularLoop(style, h, grains))
        elif name == "mid":
            s.midi = bytes(d[o : o + n])
        elif name == "animation":
            s.animation = bytes(d[o : o + n])
        elif name == "gesture":
            s.gestures = n // 36


def stream_id(name: str) -> int:
    return joaat(name) & 0x1FFFFFFF


def build_awc(
    streams: Iterable[tuple[str, np.ndarray, int, int]],
    key: Sequence[int] | bytes | None = None,
    encrypt_data: bool = False,
    encrypt_whole: bool = False,
    markers: dict[str, list[tuple[str, int, int]]] | None = None,
) -> bytes:
    """Synthetic single-channel AWC writer for tests: (name, pcm, rate, codec)."""
    items = list(streams)
    markers = markers or {}
    payloads: list[list[tuple[int, bytes]]] = []
    for name, pcm, rate, codec in items:
        pcm = np.asarray(pcm, dtype=np.int16)
        if codec == CODEC_ADPCM:
            raw = encode_adpcm(pcm)
        else:
            raw = pcm.astype("<i2").tobytes()
        if encrypt_data:
            raw = rsxxtea_encrypt(raw, key)  # type: ignore[arg-type]
        fmt = struct.pack("<IiHhHHHBB", len(pcm), -1, rate, 0, 0, 0, 0, 0, codec)
        ch = [(joaat("format") & 0xFF, fmt), (joaat("data") & 0xFF, raw)]
        mk = markers.get(name)
        if mk:
            ch.append((joaat("markers") & 0xFF, b"".join(struct.pack("<IIII", joaat(a), v, s, 0) for a, v, s in mk)))
        payloads.append(ch)
    count = len(items)
    flags = 0xFF00 | (FLAG_SINGLE_ENCRYPT if encrypt_data else 0)
    head = 16 + 4 * count + 8 * sum(len(c) for c in payloads)
    body = bytearray()
    table = bytearray()
    infos = bytearray()
    off = head
    for (name, *_r), ch in zip(items, payloads):
        infos += struct.pack("<I", stream_id(name) | (len(ch) << 29))
        for t, b in ch:
            table += struct.pack("<Q", (t << 56) | (len(b) << 28) | off)
            body += b
            off += len(b)
    out = struct.pack("<IHHiI", AWC_MAGIC, 1, flags, count, head) + bytes(infos) + bytes(table) + bytes(body)
    if encrypt_whole:
        out += b"\0" * ((-len(out)) % 4)
        out = rsxxtea_encrypt(out, key)  # type: ignore[arg-type]
    return out
