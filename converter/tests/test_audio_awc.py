"""AWC container, RSXXTEA and ADPCM tests (synthetic data only)."""

from __future__ import annotations

import struct

import numpy as np
import pytest

from gta5 import audio_awc as A
from gta5 import audio_keys as K

KEY = (0x01234567, 0x89ABCDEF, 0x0F1E2D3C, 0x4B5A6978)  # made-up test key


def tone(n: int, f: float = 440.0, rate: int = 32000, amp: float = 8000.0) -> np.ndarray:
    t = np.arange(n) / rate
    return (amp * np.sin(2 * np.pi * f * t)).astype(np.int16)


def test_rsxxtea_roundtrip_and_known_vector() -> None:
    data = bytes(range(64))
    enc = A.rsxxtea_encrypt(data, KEY)
    assert enc != data
    assert A.rsxxtea_decrypt(enc, KEY) == data
    # trailing partial word untouched
    enc2 = A.rsxxtea_encrypt(data + b"xy", KEY)
    assert enc2[-2:] == b"xy" and A.rsxxtea_decrypt(enc2, KEY) == data + b"xy"
    # key as bytes == key as words
    kb = struct.pack("<4I", *KEY)
    assert A.rsxxtea_decrypt(enc, kb) == data


def test_adpcm_roundtrip_quality() -> None:
    pcm = tone(10000)
    enc = A.encode_adpcm(pcm)
    assert len(enc) == 3 * A.ADPCM_FRAME  # 10000 samples -> 3 frames of 4088
    dec = A.decode_adpcm(enc, len(pcm))
    err = np.abs(dec.astype(int) - pcm.astype(int))
    assert len(dec) == len(pcm)
    assert err[100:].mean() < 300  # IMA tracks a sine closely once adapted


@pytest.mark.parametrize("codec", [A.CODEC_PCM, A.CODEC_ADPCM])
def test_single_channel_plain(codec: int) -> None:
    a, b = tone(5000, 300), tone(7000, 900)
    raw = A.build_awc([("wave_a", a, 32000, codec), ("wave_b", b, 22050, codec)],
                      markers={"wave_a": [("beat", 0, 1234)]})
    f = A.parse_awc(raw)
    assert not f.encrypted and len(f.streams) == 2
    sa = f.stream("wave_a")
    assert sa is not None and sa.rate == 32000 and sa.samples == 5000
    assert sa.markers[0].name == A.joaat("beat") and sa.markers[0].sample == 1234
    out = f.decode(sa)
    assert len(out) == 5000
    if codec == A.CODEC_PCM:
        assert np.array_equal(out, a)
    sb = f.stream("wave_b")
    assert sb is not None and sb.rate == 22050 and len(f.decode(sb)) == 7000


def test_single_channel_encrypted_data() -> None:
    a = tone(4096)
    raw = A.build_awc([("w", a, 32000, A.CODEC_PCM)], key=KEY, encrypt_data=True)
    f = A.parse_awc(raw)  # header is readable without the key
    assert f.flags & A.FLAG_SINGLE_ENCRYPT
    with pytest.raises(A.AwcKeyRequired):
        f.decode(f.streams[0])
    f2 = A.parse_awc(raw, KEY)
    assert np.array_equal(f2.decode(f2.streams[0]), a)


def test_whole_file_encrypted_and_key_search() -> None:
    a = tone(3000)
    raw = A.build_awc([("w", a, 32000, A.CODEC_PCM)], key=KEY, encrypt_whole=True)
    with pytest.raises(A.AwcKeyRequired):
        A.parse_awc(raw)
    f = A.parse_awc(raw, KEY)
    assert f.whole_encrypted and np.array_equal(f.decode(f.streams[0]), a)
    # known-plaintext search finds the key hidden in a noise buffer
    probe = A.build_awc([("p", tone(40), 32000, A.CODEC_PCM)], key=KEY, encrypt_whole=True)
    rng = np.random.default_rng(1)
    buf = bytearray(rng.integers(0, 256, 4096, dtype=np.uint8).tobytes())
    buf[1000:1016] = struct.pack("<4I", *KEY)
    assert K.find_awc_key(bytes(buf), [probe]) == struct.pack("<4I", *KEY)
    assert K.verify_awc_key(struct.pack("<4I", *KEY), [probe, raw])
    assert not K.verify_awc_key(b"\1" * 16, [probe])


def _build_multichannel(chans: list[np.ndarray], frames_per_block: int, encrypt: bool) -> bytes:
    """Synthetic multichannel AWC in the documented block layout (ADPCM)."""
    nch = len(chans)
    enc = [A.encode_adpcm(c) for c in chans]
    nframes = max(len(e) // A.ADPCM_FRAME for e in enc)
    nblocks = (nframes + frames_per_block - 1) // frames_per_block
    head = 24 * nch + 4 * frames_per_block * nch
    head += (0x800 - head % 0x800) % 0x800
    bsize = head + nch * frames_per_block * A.ADPCM_FRAME
    blocks = bytearray()
    seek = []
    for b in range(nblocks):
        f0 = b * frames_per_block
        blk = bytearray()
        parts = []
        for c, e in enumerate(enc):
            fr = e[f0 * A.ADPCM_FRAME : (f0 + frames_per_block) * A.ADPCM_FRAME]
            fc = len(fr) // A.ADPCM_FRAME
            sc = max(0, min(fc * A.ADPCM_FRAME_SAMPLES, len(chans[c]) - f0 * A.ADPCM_FRAME_SAMPLES))
            blk += struct.pack("<6i", c * frames_per_block, fc, 0, sc, 0, 0)
            parts.append((fc, fr))
        for fc, _fr in parts:
            blk += struct.pack(f"<{fc}i", *[(f0 + i) * A.ADPCM_FRAME_SAMPLES for i in range(fc)])
        blk += b"\0" * ((0x800 - len(blk) % 0x800) % 0x800)
        for _fc, fr in parts:
            blk += fr
        blk += b"\0" * (bsize - len(blk))
        if encrypt:
            blk = bytearray(A.rsxxtea_encrypt(bytes(blk), KEY))
        blocks += blk
        seek.append(f0 * A.ADPCM_FRAME_SAMPLES)
    sf = struct.pack("<III", nblocks, bsize, nch) + b"".join(
        struct.pack("<IIhHBBH", A.stream_id(f"ch{c}"), len(chans[c]), 0, 48000, A.CODEC_ADPCM, 0, 0) for c in range(nch))
    st = struct.pack(f"<{len(seek)}I", *seek)
    T = lambda n: A.joaat(n) & 0xFF  # noqa: E731
    src_chunks = [(T("streamformat"), sf), (T("data"), bytes(blocks)), (T("seektable"), st)]
    streams = [(0, src_chunks)] + [(A.stream_id(f"ch{c}"), []) for c in range(nch)]
    count = len(streams)
    hdr_len = 16 + 4 * count + 8 * sum(len(c) for _i, c in streams)
    body = bytearray()
    infos = bytearray()
    table = bytearray()
    off = hdr_len
    for sid, ch in streams:
        infos += struct.pack("<I", sid | (len(ch) << 29))
        for t, b in ch:
            table += struct.pack("<Q", (t << 56) | (len(b) << 28) | off)
            body += b
            off += len(b)
    flags = 0xFF00 | A.FLAG_MULTICHANNEL | (A.FLAG_MULTI_ENCRYPT if encrypt else 0)
    return struct.pack("<IHHiI", A.AWC_MAGIC, 1, flags, count, hdr_len) + bytes(infos) + bytes(table) + bytes(body)


@pytest.mark.parametrize("encrypt", [False, True])
def test_multichannel(encrypt: bool) -> None:
    left, right = tone(20000, 200, 48000), tone(20000, 500, 48000)
    raw = _build_multichannel([left, right], frames_per_block=2, encrypt=encrypt)
    f = A.parse_awc(raw, KEY if encrypt else None)
    assert f.multichannel and len(f.channels) == 2 and f.block_count == 3
    l = f.stream("ch0")
    r = f.stream("ch1")
    assert l is not None and r is not None and l.channel_index == 0 and r.channel_index == 1
    dl, dr = f.decode(l), f.decode(r)
    assert len(dl) == 20000 and len(dr) == 20000
    ref = A.decode_adpcm(A.encode_adpcm(left), 20000)
    assert np.array_equal(dl, ref)
    if encrypt:
        g = A.parse_awc(raw)
        with pytest.raises(A.AwcKeyRequired):
            g.decode(g.stream("ch0"))  # type: ignore[arg-type]


def test_bad_inputs() -> None:
    with pytest.raises(A.AwcError):
        A.parse_awc(b"\0" * 8)
    with pytest.raises(A.AwcError):
        A.parse_awc(b"XXXX" + b"\0" * 13)  # not a multiple of 4 -> cannot be whole-file encrypted
