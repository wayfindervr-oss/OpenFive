"""Synthetic MP3 fixtures for the Self Radio tests (scripts/tests/test_self_radio.gd).

Nothing here comes from the game or from anyone's music: two short tone files made from
sines and encoded with libsndfile's MPEG Layer III writer (LAME), plus an ID3v2.3 tag that
we write ourselves on the first one. Run once; the outputs are committed (small):

    _tools\\py\\Scripts\\python.exe -I scripts\\audio\\tools\\make_self_radio_fixture.py

* ``tone_a_44k_stereo.mp3``: 6.0 s, 44100 Hz stereo, CBR 128 kbit/s; left 440 Hz, right
  660 Hz, with a 50 ms full-scale click every second (an alignment mark: the test finds the
  clicks in what the streamer produced and checks they sit exactly one second apart, which
  fails if a chunk junction drops or repeats samples). ID3v2.3: TPE1 "QuestCity Test Artist",
  TIT2 "Tone A (Déjà vu)" (UTF-16, to exercise the tag decoder).
* ``tone_b_48k_mono.mp3``: 3.0 s, 48000 Hz mono, VBR, a 1 kHz sine; no tag.
"""

from __future__ import annotations

import struct
import sys
from pathlib import Path

import numpy as np
import soundfile as sf

OUT = Path(__file__).resolve().parents[1] / "tests" / "fixtures"


def _id3_text_frame(fid: str, text: str) -> bytes:
    body = b"\x01" + "﻿".encode("utf-16-le") + text.encode("utf-16-le") + b"\x00\x00"
    return fid.encode("ascii") + struct.pack(">I", len(body)) + b"\x00\x00" + body


def _synchsafe(n: int) -> bytes:
    return bytes([(n >> 21) & 0x7F, (n >> 14) & 0x7F, (n >> 7) & 0x7F, n & 0x7F])


def id3v23(artist: str, title: str) -> bytes:
    frames = _id3_text_frame("TPE1", artist) + _id3_text_frame("TIT2", title)
    pad = b"\x00" * 64
    return b"ID3\x03\x00\x00" + _synchsafe(len(frames) + len(pad)) + frames + pad


def _strip_id3v2(data: bytes) -> bytes:
    if data[:3] == b"ID3":
        size = (data[6] << 21) | (data[7] << 14) | (data[8] << 7) | data[9]
        return data[10 + size + (10 if data[5] & 0x10 else 0):]
    return data


def _encode(path: Path, pcm: np.ndarray, rate: int, vbr: bool) -> bytes:
    with sf.SoundFile(str(path), "w", samplerate=rate, channels=pcm.shape[1] if pcm.ndim > 1 else 1,
                      format="MP3", subtype="MPEG_LAYER_III",
                      bitrate_mode="VARIABLE" if vbr else "CONSTANT", compression_level=0.5) as f:
        f.write(pcm)
    return path.read_bytes()


def main() -> int:
    OUT.mkdir(parents=True, exist_ok=True)
    (OUT / ".gdignore").write_text("")
    rate = 44100
    t = np.arange(int(6.0 * rate)) / rate
    left = 0.3 * np.sin(2 * np.pi * 440.0 * t)
    right = 0.3 * np.sin(2 * np.pi * 660.0 * t)
    for s in range(6):
        a = s * rate + rate // 4
        n = int(0.05 * rate)
        left[a:a + n] = 0.95
        right[a:a + n] = 0.95
    a_path = OUT / "tone_a_44k_stereo.mp3"
    raw = _encode(a_path, np.stack([left, right], axis=1).astype(np.float32), rate, vbr=False)
    a_path.write_bytes(id3v23("QuestCity Test Artist", "Tone A (Déjà vu)") + _strip_id3v2(raw))
    rate_b = 48000
    tb = np.arange(int(3.0 * rate_b)) / rate_b
    b = (0.3 * np.sin(2 * np.pi * 1000.0 * tb)).astype(np.float32)
    b_path = OUT / "tone_b_48k_mono.mp3"
    raw_b = _encode(b_path, b.reshape(-1, 1), rate_b, vbr=True)
    b_path.write_bytes(_strip_id3v2(raw_b))
    for p in (a_path, b_path):
        print(p.name, p.stat().st_size, "bytes")
    return 0


if __name__ == "__main__":
    sys.exit(main())
