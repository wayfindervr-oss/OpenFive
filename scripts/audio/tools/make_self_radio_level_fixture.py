"""Synthetic MP3 fixtures for the Self Radio Volume Match test (scripts/tests/test_self_radio_level.gd).

Nothing here comes from the game or from anyone's music: two 24 s 44.1 kHz stereo files of filtered noise with a
slow beat (seeded), one loud and one 15 dB quieter, encoded with libsndfile's MPEG Layer III writer. Prints the BS.1770
integrated loudness of the encoder's input as GtaLoudness measures it (a 24 s track: whole) (computed here with numpy / scipy-free biquads,
the same filters and gates), which the test compares with what the runtime measures from the MP3s. Run once; the
outputs are committed (small):

    _tools\\py\\Scripts\\python.exe -I scripts\\audio\\tools\\make_self_radio_level_fixture.py
"""

from __future__ import annotations

import math
from pathlib import Path

import numpy as np
import soundfile as sf

OUT = Path(__file__).resolve().parents[1] / "tests" / "fixtures"
RATE = 44100
DUR = 24.0
WINDOWS = 6
WINDOW_S = 3.0


def k_filters(rate: float):
    g, q, fc = 3.999843853973347, 0.7071752369554196, 1681.974450955533
    a = 10 ** (g / 40)
    w0 = 2 * math.pi * fc / rate
    al = math.sin(w0) / (2 * q)
    cw = math.cos(w0)
    sa = 2 * math.sqrt(a) * al
    b = [a * ((a + 1) + (a - 1) * cw + sa), -2 * a * ((a - 1) + (a + 1) * cw), a * ((a + 1) + (a - 1) * cw - sa)]
    aa = [(a + 1) - (a - 1) * cw + sa, 2 * ((a - 1) - (a + 1) * cw), (a + 1) - (a - 1) * cw - sa]
    shelf = [x / aa[0] for x in b] + [aa[1] / aa[0], aa[2] / aa[0]]
    q, fc = 0.5003270373238773, 38.13547087602444
    w0 = 2 * math.pi * fc / rate
    al = math.sin(w0) / (2 * q)
    cw = math.cos(w0)
    a0 = 1 + al
    hp = [(1 + cw) / 2 / a0, -(1 + cw) / a0, (1 + cw) / 2 / a0, -2 * cw / a0, (1 - al) / a0]
    return shelf, hp


def biquad(x: np.ndarray, c) -> np.ndarray:
    b0, b1, b2, a1, a2 = c
    y = np.zeros_like(x)
    x1 = x2 = y1 = y2 = 0.0
    for i, v in enumerate(x):
        o = b0 * v + b1 * x1 + b2 * x2 - a1 * y1 - a2 * y2
        x2, x1, y2, y1 = x1, v, y1, o
        y[i] = o
    return y


def lufs(pcm: np.ndarray, rate: int) -> float:
    shelf, hp = k_filters(rate)
    n = int(0.4 * rate)
    ms = []
    # (GtaLoudness.window_starts: a track up to WINDOWS x WINDOW_S x 1.5 s long is measured whole)
    if DUR <= WINDOWS * WINDOW_S * 1.5:
        wins = [(0, len(pcm))]
    else:
        wins = [(int((DUR * 0.1 + (DUR * 0.8 - WINDOW_S) * i / (WINDOWS - 1)) * rate), int(WINDOW_S * rate)) for i in range(WINDOWS)]
    for s0, ln in wins:
        seg = pcm[s0:s0 + ln]
        z = [biquad(biquad(seg[:, c].astype(np.float64), shelf), hp) for c in range(2)]
        e = z[0] ** 2 + z[1] ** 2
        for k in range(len(e) // n):
            ms.append(float(e[k * n:(k + 1) * n].mean()))
    lk = lambda m: -0.691 + 10 * math.log10(max(m, 1e-12))
    g = [m for m in ms if lk(m) > -70]
    rel = lk(sum(g) / len(g)) - 10
    g2 = [m for m in g if lk(m) > rel]
    return lk(sum(g2) / len(g2))


def make(name: str, gain_db: float, seed: int) -> None:
    rng = np.random.default_rng(seed)
    n = int(DUR * RATE)
    t = np.arange(n) / RATE
    noise = rng.standard_normal((n, 2))
    # a soft low pass (one pole) and a 2 Hz beat: music-like level swings, no tones
    y = np.zeros_like(noise)
    acc = np.zeros(2)
    for i in range(n):
        acc = acc + 0.15 * (noise[i] - acc)
        y[i] = acc
    beat = 0.6 + 0.4 * (0.5 + 0.5 * np.sin(2 * math.pi * 2.0 * t)) ** 2
    y *= beat[:, None]
    y *= 10 ** (gain_db / 20) / np.sqrt((y ** 2).mean())
    y = np.clip(y, -0.99, 0.99).astype(np.float32)
    path = OUT / name
    sf.write(path, y, RATE, format="MP3", subtype="MPEG_LAYER_III")
    print(f"{name}: {path.stat().st_size} bytes, input loudness {lufs(y, RATE):.2f} LUFS")


if __name__ == "__main__":
    OUT.mkdir(parents=True, exist_ok=True)
    make("level_loud.mp3", -12.0, 1031)
    make("level_quiet.mp3", -27.0, 1032)
