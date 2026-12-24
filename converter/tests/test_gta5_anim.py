"""YCD reader: every channel type against a synthetic encoder (no game data)."""

from __future__ import annotations

import math

import numpy as np
import pytest

from gta5.ycd import (CH_CACHED_QUAT1, CH_CACHED_QUAT2, CH_INDIRECT_QUANT, CH_LINEAR_FLOAT, CH_QUANT_FLOAT,
                      CH_RAW_FLOAT, CH_STATIC_FLOAT, CH_STATIC_QUAT, CH_STATIC_VEC3, FMT_FLOAT, FMT_QUAT, FMT_VEC3,
                      Sequence, YcdError, _bits_vec, _getbits, parse_sequence_data, parse_ycd)

from synth_anim import BitWriter, SynthChannel, build_sequence_data, make_ycd, write_animation, write_sequence

N = 37


def _seq(channels, n=N, chunk=64) -> Sequence:
    data, foff, flen = build_sequence_data(channels, n, chunk)
    chans, _ = parse_sequence_data(data, n, foff, flen, chunk)
    return Sequence(0, n, flen, chunk, 0, chans)


def test_bit_reader_lsb_first():
    bw = BitWriter()
    vals = [(5, 3), (0, 1), (1023, 10), (0x12345, 17), (0xFFFFFFFF, 32), (1, 1)]
    for v, n in vals:
        bw.write(v, n)
    data = bw.tobytes()
    pos = 0
    arr = np.frombuffer(data + b"\0" * 8, dtype=np.uint8)
    for v, n in vals:
        assert _getbits(data, pos, n) == v
        assert int(_bits_vec(arr, np.array([pos]), n)[0]) == v
        pos += n
    assert _getbits(data, 10_000, 8) == 0  # past the end reads zero


def test_static_channels():
    s = _seq([SynthChannel(CH_STATIC_VEC3, 0, 0, static=(1.5, -2.0, 0.25)),
              SynthChannel(CH_STATIC_FLOAT, 1, 0, static=(3.0,)),
              SynthChannel(CH_STATIC_FLOAT, 1, 1, static=(4.0,)),
              SynthChannel(CH_STATIC_FLOAT, 1, 2, static=(5.0,))])
    v = s.track_values(0, FMT_VEC3)
    assert v.shape == (N, 3) and np.allclose(v, [1.5, -2.0, 0.25])
    assert np.allclose(s.track_values(1, FMT_VEC3), [3.0, 4.0, 5.0])


def test_static_quaternion_rebuilds_w():
    q = np.array([0.1, -0.2, 0.3])
    w = math.sqrt(1 - (q * q).sum())
    s = _seq([SynthChannel(CH_STATIC_QUAT, 0, 0, static=tuple(q))])
    assert np.allclose(s.track_values(0, FMT_QUAT), [*q, w], atol=1e-6)


def test_raw_float_exact():
    vals = np.linspace(-3.25, 7.5, N).astype(np.float32)
    s = _seq([SynthChannel(CH_RAW_FLOAT, 0, 0, values=vals)])
    assert np.array_equal(s.track_values(0, FMT_FLOAT)[:, 0].astype(np.float32), vals)


@pytest.mark.parametrize("quantum,offset", [(0.001, -1.0), (0.0005, 0.25), (0.1, -50.0)])
def test_quantize_float(quantum, offset):
    vals = offset + quantum * np.round(np.abs(np.sin(np.arange(N) * 0.3)) * 900)
    s = _seq([SynthChannel(CH_QUANT_FLOAT, 0, 0, values=vals, quantum=quantum, offset=offset)])
    assert np.allclose(s.track_values(0, FMT_FLOAT)[:, 0], vals, atol=quantum * 0.51)


def test_indirect_quantize_float():
    levels = np.array([-0.5, 0.0, 0.125, 0.75, 0.5])
    vals = levels[(np.arange(N) * 7) % len(levels)]
    s = _seq([SynthChannel(CH_INDIRECT_QUANT, 0, 0, values=vals, quantum=0.125, offset=-0.5)])
    assert np.allclose(s.track_values(0, FMT_FLOAT)[:, 0], vals, atol=1e-6)


@pytest.mark.parametrize("n,chunk", [(37, 64), (200, 64), (130, 255), (64, 64), (65, 64)])
def test_linear_float(n, chunk):
    t = np.arange(n)
    vals = 0.3 * np.sin(t * 0.21) + 0.05 * np.cos(t * 1.7) - 0.2 * (t > n // 2)  # with a step
    s = _seq([SynthChannel(CH_LINEAR_FLOAT, 0, 0, values=vals, quantum=0.0004, offset=-1.0)], n, chunk)
    assert np.allclose(s.track_values(0, FMT_FLOAT)[:, 0], vals, atol=0.0004 * 0.51)


def _rot(axis, ang):
    axis = np.asarray(axis, float) / np.linalg.norm(axis)
    return np.concatenate([axis * np.sin(ang / 2), [np.cos(ang / 2)]])


@pytest.mark.parametrize("qi", [0, 1, 2, 3])
def test_cached_quaternion_rebuilds_component(qi):
    """Cached quaternion 1: three stored components (channels 0..2 in order),
    the one at ``quat_index`` rebuilt (taken positive)."""
    qs = np.array([_rot([1, 2, 0.5], a) for a in np.linspace(0.1, 1.2, N)])
    qs *= np.sign(qs[:, qi])[:, None]
    others = [i for i in range(4) if i != qi]
    chans = [SynthChannel(CH_QUANT_FLOAT, 0, k, values=qs[:, i], quantum=1e-5, offset=-1.0)
             for k, i in enumerate(others)]
    chans.append(SynthChannel(CH_CACHED_QUAT1, 0, qi))
    s = _seq(chans)
    assert np.allclose(s.track_values(0, FMT_QUAT), qs, atol=2e-4)


def test_cached_quaternion2_uses_four_stored_components():
    qs = np.array([_rot([0, 0, 1], a) for a in np.linspace(-1, 1, N)])
    chans = [SynthChannel(CH_QUANT_FLOAT, 0, k, values=qs[:, k], quantum=1e-5, offset=-1.0) for k in range(4)]
    chans.append(SynthChannel(CH_CACHED_QUAT2, 0, 0))
    s = _seq(chans)
    assert np.allclose(s.track_values(0, FMT_QUAT), qs, atol=2e-5)


def test_mixed_channels_share_frame_records():
    """Several per-frame channels interleave in each frame record in type
    order; channel ids pad to four per type."""
    t = np.arange(N)
    a = 0.01 * t
    b = np.where(t % 3 == 0, 0.5, -0.5)
    c = np.cos(t * 0.1).astype(np.float32)
    chans = [SynthChannel(CH_QUANT_FLOAT, 0, 0, values=a, quantum=0.01, offset=0.0),
             SynthChannel(CH_INDIRECT_QUANT, 0, 1, values=b, quantum=1.0, offset=-0.5),
             SynthChannel(CH_RAW_FLOAT, 0, 2, values=c),
             SynthChannel(CH_STATIC_FLOAT, 1, 0, static=(9.0,))]
    s = _seq(chans)
    v = s.track_values(0, FMT_VEC3)
    assert np.allclose(v[:, 0], a, atol=0.006) and np.allclose(v[:, 1], b) and np.allclose(v[:, 2], c)


def test_inconsistent_sequences_rejected():
    data, foff, flen = build_sequence_data([SynthChannel(CH_RAW_FLOAT, 0, 0, values=np.zeros(4)),
                                            SynthChannel(CH_RAW_FLOAT, 0, 1, values=np.zeros(4))], 4)
    with pytest.raises(YcdError):  # channel list cut off
        parse_sequence_data(data[: foff + flen * 4 + 4], 4, foff, flen, 64)
    # two 32-bit channels do not fit a 4-byte frame record: move the list so
    # it still parses, but claim a shorter record
    short = data[:foff] + data[foff : foff + 4 * 4] + data[foff + flen * 4 :]
    with pytest.raises(YcdError):
        parse_sequence_data(short, 4, foff, 4, 64)


def _two_sequence_ycd(frames=80, limit=47):
    """Translation + cached-quaternion rotation split over two sequences."""
    t = np.arange(frames)
    trans = np.stack([0.01 * t, np.zeros(frames), 1.0 + 0.001 * t], 1)
    rots = np.array([_rot([0, 0, 1], a) for a in 0.02 * t])

    def build(rb):
        seqs = []
        for s0 in range(0, frames, limit):
            sl = slice(s0, min(frames, s0 + limit + 1))
            n = sl.stop - sl.start
            ch = [SynthChannel(CH_QUANT_FLOAT, 0, k, values=trans[sl, k], quantum=1e-4, offset=-1.0) for k in range(3)]
            ch += [SynthChannel(CH_QUANT_FLOAT, 1, k, values=rots[sl, i], quantum=1e-5, offset=-1.0)
                   for k, i in enumerate((0, 1, 2))]
            ch.append(SynthChannel(CH_CACHED_QUAT1, 1, 3))
            seqs.append(write_sequence(rb, ch, n))
        a = write_animation(rb, [(11816, FMT_VEC3, 0), (11816, FMT_QUAT, 1)], seqs, frames, limit,
                            (frames - 1) / 30.0)
        return {"walk_anim": a}

    res = make_ycd(build, [("walk", "walk_anim", 0.0, (frames - 1) / 30.0, 1.0),
                           ("walk_copy", "walk_anim", 0.5, 1.0, 2.0)])
    return res, trans, rots


def test_parse_ycd_dictionary_and_sequences():
    res, trans, rots = _two_sequence_ycd()
    cd = parse_ycd(res)
    assert cd.clip_names() == ["walk", "walk_copy"]
    c = cd.clip("walk")
    assert c.name == "pack:/walk.clip" and c.short_name == "walk"
    a = c.animation
    assert a is cd.clip("walk_copy").animation  # shared animation is read once
    assert len(a.sequences) == 2 and a.frames == 80 and abs(a.fps - 30.0) < 1e-4
    ti = a.track_index(11816, 0)
    assert np.allclose(a.evaluate(ti), trans, atol=6e-5)
    qi = a.track_index(11816, 1)
    assert np.allclose(a.evaluate(qi), rots, atol=3e-5)
    assert cd.clip("walk_copy").anims[0].rate == 2.0


def test_version_43_sequence_header():
    from gta5.ycd import read_sequence
    from gta5.rsc7 import ResourceReader
    from synth_resources import ResBuilder

    vals = np.linspace(0, 1, 20)
    rb = ResBuilder()
    rb.alloc(0x40)
    p = write_sequence(rb, [SynthChannel(CH_QUANT_FLOAT, 0, 0, values=vals, quantum=0.01)], 20, version=43)
    res = rb.resource("v43.ycd", 43)
    s = read_sequence(ResourceReader.of(res), p, 43)
    assert s.num_frames == 20 and np.allclose(s.track_values(0, FMT_FLOAT)[:, 0], vals, atol=0.006)


def test_parse_ycd_rejects_wrong_version():
    res, *_ = _two_sequence_ycd()
    res.version = 45
    with pytest.raises(YcdError):
        parse_ycd(res)
