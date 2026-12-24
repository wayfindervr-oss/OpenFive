"""Glitch scan of loopback recordings (bar/audio_ref): finds the places a capture lost data.

WASAPI loopback reports "data discontinuity" when the capture buffer overran (the PC was busy):
the samples in between are lost and the stream is spliced, or a block of silence is delivered.
Both leave marks a natural recording does not have:

* zero runs: >= 1 ms of exact digital silence on both channels inside sound (the 50 ms around
  it above -60 dBFS) - the game's mix never outputs exact zeros while it plays;
* splices: a jump in the waveform's second difference far above its local level (12x the
  local median over 21 ms and > 0.02 full scale) on both channels at the same sample.
  Percussive music has transients too, so splices are reported with their size; a row with
  zero runs, or with more than a few strong splices, is re-recorded.

    python -m gta5.audio_glitch [files...]      (default: every bar/audio_ref/*.wav)
"""

from __future__ import annotations

import json
import sys
from pathlib import Path

import numpy as np

if __package__ in (None, ""):
    sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
    __package__ = "gta5"

from .paths import REPO_ROOT  # noqa: E402


def scan(path: Path) -> dict:
    import soundfile as sf

    x, sr = sf.read(str(path), dtype="float64", always_2d=True)
    x = x[:, :2] if x.shape[1] >= 2 else np.repeat(x, 2, axis=1)
    n = len(x)
    # zero runs on both channels
    z = (x[:, 0] == 0.0) & (x[:, 1] == 0.0)
    runs = []
    i = 0
    edges = np.flatnonzero(np.diff(np.concatenate([[0], z.astype(np.int8), [0]])))
    for a, b in zip(edges[::2], edges[1::2]):
        if b - a < sr // 1000:
            continue
        lo, hi = max(0, a - sr // 20), min(n, b + sr // 20)
        ctx = np.concatenate([x[lo:a], x[b:hi]])
        if len(ctx) and 20 * np.log10(np.sqrt((ctx ** 2).mean()) + 1e-12) > -60:
            runs.append([round(a / sr, 3), round((b - a) / sr * 1000, 1)])
        i += 1
    # splices: both channels' second difference jump at once
    d2 = np.abs(x[2:] - 2 * x[1:-1] + x[:-2])
    w = int(0.021 * sr)
    # local level: the median of each 21 ms block (blocks overlap by half: the larger of the two)
    m = len(d2)
    nb = (m + w - 1) // w
    pad = np.pad(d2, ((0, nb * w - m), (0, 0)), mode="edge")
    bm = np.median(pad.reshape(nb, w, 2), axis=1)
    sh = np.pad(d2, ((w // 2, nb * w - m + w), (0, 0)), mode="edge")[: nb * w]
    bm2 = np.median(sh.reshape(nb, w, 2), axis=1)
    med = np.maximum(np.repeat(bm, w, axis=0)[:m], np.repeat(bm2, w, axis=0)[:m]) + 1e-9
    hit = ((d2 > 12 * med) & (d2 > 0.02)).all(axis=1)
    idx = np.flatnonzero(hit)
    spl = []
    last = -10 ** 9
    for k in idx:
        if k - last > sr // 100:
            spl.append([round((k + 1) / sr, 3), round(float(d2[k].max() / med[k].max()), 1)])
        last = k
    rms = float(np.sqrt((x ** 2).mean()))
    return {"file": path.name, "seconds": round(n / sr, 2), "rate": sr, "rms_dbfs": round(20 * np.log10(rms + 1e-12), 1),
            "zero_runs": runs, "splices": spl, "strong_splices": sum(1 for s in spl if s[1] > 40)}


def _main() -> None:
    files = [Path(f) for f in sys.argv[1:]] or sorted((REPO_ROOT / "bar" / "audio_ref").glob("*.wav"))
    out = [scan(f) for f in files]
    for r in out:
        print(f"{r['file']:36s} {r['seconds']:6.1f}s rms {r['rms_dbfs']:6.1f}  zero runs {len(r['zero_runs']):3d}  "
              f"splices {len(r['splices']):4d} (strong {r['strong_splices']})  first {r['zero_runs'][:3]} {r['splices'][:3]}")
    p = REPO_ROOT / "build" / "audio_glitch.json"
    p.parent.mkdir(parents=True, exist_ok=True)
    p.write_text(json.dumps(out, indent=1))


if __name__ == "__main__":
    _main()
