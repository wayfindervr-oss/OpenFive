"""Round 6: dat10 synth interpreter and the surface grid encoding (synthetic data only)."""

import struct

import numpy as np

from gta5 import audio_surfaces as S
from gta5 import audio_synth as Y


def _ins(ins: int, outs: int, op: int, *params: int) -> bytes:
    return bytes([(ins << 4) | outs, op]) + struct.pack(f"<{len(params)}H", *params)


def test_synth_square_burst_stops():
    # reg0 <- var0 (1000 Hz); buf0 = ramp(reg0); square; env (decay 0.01 s, sustain 1, release 0.01 s) into
    # buf1 + reg1 (finished); buf0 *= buf1; stop when reg1; finish
    code = (_ins(1, 1, 0x5E, 0x0100, 0x0300) + _ins(1, 1, 0x48, 0x0000, 0x0100, 0x0000) + _ins(1, 1, 0x50, 0x0000)
            + _ins(7, 2, 0x59, 0x0001, 0x0101, 0x0200, 0x0200, 0x0202, 0x0201, 0x0200, 0x0202, 0x0201, 0x0001)
            + _ins(2, 1, 0x07, 0x0000, 0x0001) + _ins(1, 0, 0x5F, 0x0101) + bytes([0xFF, 0xFF]))
    prog = Y.disassemble(code)
    assert [i.op for i in prog] == [0x5E, 0x48, 0x50, 0x59, 0x07, 0x5F, 0xFF]
    s = Y.Synth(code, [0.01], {1: 1000.0}, 2, 2, [0])
    pcm = s.render(1.0)
    assert s.stopped and 0.015 < len(pcm) / Y.RATE < 0.03
    assert np.abs(pcm).max() <= 1.0 + 1e-9 and np.abs(pcm[:200]).max() > 0.5
    # a 1 kHz square: 2 sign changes per 48 samples
    zc = np.count_nonzero(np.diff(np.sign(pcm[:480])) != 0)
    assert 18 <= zc <= 22


def test_surface_tile_roundtrip():
    rng = np.random.default_rng(3)
    m = rng.integers(0, 5, (S.TILE, S.TILE)).astype(np.uint8)
    z = rng.integers(-500, 3000, (S.TILE, S.TILE)).astype(np.int32)
    z[m == 0] = S.NOZ
    m2, z2 = S.decode_tile(S.encode_tile(m, z))
    assert (m2 == m).all()
    ok = m > 0
    want = np.floor((z[ok] + 2) / 5) * 0.5
    assert np.allclose(z2[ok], want) and np.isnan(z2[~ok]).all()


def test_raster_topmost():
    # two stacked squares over cell (1, 1): the higher one wins
    lo = np.array([[[0, 0, 1], [4, 0, 1], [0, 4, 1]], [[4, 0, 1], [4, 4, 1], [0, 4, 1]]], np.float64)
    hi = lo.copy()
    hi[:, :, 2] = 5
    tris = np.concatenate([lo, hi])
    mats = np.array([1, 1, 7, 7], np.int32)
    m = np.zeros((8, 8), np.uint8)
    z = np.full((8, 8), S.NOZ, np.int32)
    S._raster(tris, mats, 0.0, 0.0, 8, 8, m, z)
    assert m[1, 1] == 8 and z[1, 1] == 50 and m[6, 6] == 0


def test_synth_frame_ramp_latch_random():
    # reg0 = OSC_RAMP_SCALAR(const0 = 46.875 Hz -> 0.25 per frame); reg1 = TRIGGER_LATCH(reg0 >= 0.5);
    # reg2 = RANDOM(next = reg1, 2..3); buf0 = FILL(reg2)
    code = (_ins(1, 1, 0x49, 0x0100, 0x0202, 0x0000) + _ins(2, 1, 0x54, 0x0101, 0x0100, 0x0203, 0x0001)
            + _ins(3, 1, 0x1A, 0x0102, 0x0101, 0x0204, 0x0205, 0x0002) + _ins(1, 1, 0x77, 0x0000, 0x0102)
            + bytes([0xFF, 0xFF]))
    assert [i.op for i in Y.disassemble(code)] == [0x49, 0x54, 0x1A, 0x77, 0xFF]
    s = Y.Synth(code, [46.875, 0.5, 2.0, 3.0], {}, 1, 3, [0], seed=5)
    vals = [float(s.frame()[0]) for _ in range(12)]
    assert all(2.0 <= v <= 3.0 for v in vals)
    # a new value only on the latch's rising edge (phase 0.5 every 4 frames: frames 2, 6, 10)
    changes = [i for i in range(1, 12) if vals[i] != vals[i - 1]]
    assert changes == [2, 6, 10]
