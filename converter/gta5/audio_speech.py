"""Scripted speech: the ss_* AWCs (``x64/audio/sfx/SS_AC.rpf`` .. ``SS_UZ.rpf``) -> speech banks.

A conversation line names its audio file (e.g. ``ARM1_DEAA``, the text the
script got from GET_FILENAME_FOR_AUDIO_CONVERSATION) and its text block
(``ARM1AUD``). The waves live in the AWC named after the block without
``AUD`` (``ss_ac/arm1``), one stream per take: ``<filename>_01``, ``_02``,
... (stream id = ``joaat(name) & 0x1FFFFFFF``; checked on arm1: 196 of 242
streams named from ARM1AUD's filename entries, 163 ``_01``, 18 ``_02``,
15 ``_03``). So the runtime needs no name table: it hashes
``<filename>_NN`` for NN = 01.. and stops at the first miss.

speech2.dat4 (ambient speech) keys its items by voice and by voice/context
combinations whose hash scheme is not public; it holds no entries for the
scripted filenames, so the takes are counted from the AWC itself.

Output (gitignored): ``gamedata/audio/speech/<awc stem>.qspb`` per AWC +
``gamedata/audio/speech.json`` (awc stem -> bank file, stream count) +
``speech_ids.json`` (stream id -> awc stem, for lines whose takes sit in a
different AWC than their text block names: 3858 of the 17881 voiced filename
entries of the AUD text blocks; 129 of 214 AUD blocks have a same-named AWC).
Filename entries with no take anywhere in the install (checked against every
stream of every AWC) are cutscene lines (audio in the mastered cutscene
track), unused text, or Online blocks.
QSPB v1: ``'QSPB'``, u16 version 1, u16 0, u32 count, then count x 24 bytes
(u32 stream id, u32 byte offset of its frames, u32 frames, u32 samples, u32 rate,
i32 headroom mB) sorted by id, then the streams' AWC ADPCM frames unchanged.
"""

from __future__ import annotations

import json
import struct
import sys
from pathlib import Path

if __package__ in (None, ""):
    sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
    __package__ = "gta5"

from . import audio_awc as A  # noqa: E402
from .audio_export import Exporter  # noqa: E402

QSPB_MAGIC = b"QSPB"


def build_bank(f: A.AwcFile) -> tuple[bytes, dict]:
    rows = []
    body = bytearray()
    stats = {"streams": 0, "adpcm": 0, "other": 0}
    for s in sorted(f.audio_streams(), key=lambda s: s.id):
        stats["streams"] += 1
        if s.codec != A.CODEC_ADPCM:
            # PCM takes: re-encoding would change them; store PCM frames as is is not
            # supported by the ADPCM voice, so they are counted and left out (none seen)
            stats["other"] += 1
            continue
        raw = f.stream_bytes(s)
        frames = (s.samples + A.ADPCM_FRAME_SAMPLES - 1) // A.ADPCM_FRAME_SAMPLES
        raw = raw[: frames * A.ADPCM_FRAME].ljust(frames * A.ADPCM_FRAME, b"\0")
        rows.append((s.id, len(body), frames, s.samples, s.rate, s.headroom))
        body += raw
        stats["adpcm"] += 1
    head = struct.pack("<4sHHI", QSPB_MAGIC, 1, 0, len(rows))
    table_len = 24 * len(rows)
    table = b"".join(struct.pack("<IIIIIi", i, len(head) + table_len + o, fr, sm, rt, hr) for i, o, fr, sm, rt, hr in rows)
    return head + table + bytes(body), stats


def export_speech() -> dict:
    ex = Exporter()
    out = ex.out / "speech"
    out.mkdir(parents=True, exist_ok=True)
    index: dict = {}
    ids: dict[str, str] = {}  # stream id -> awc stem: lines whose take sits in another AWC than the block's
    tot = {"awcs": 0, "streams": 0, "adpcm": 0, "other": 0, "failed": 0}
    for ref in sorted(ex.idx.awcs.values(), key=lambda r: (r.bank, r.stem)):
        if not ref.bank.startswith("ss_"):
            continue
        tot["awcs"] += 1
        f = ex.awc(ref.container)
        if f is None:
            tot["failed"] += 1
            continue
        data, st = build_bank(f)
        n = struct.unpack_from("<I", data, 8)[0]
        for i in range(n):
            ids.setdefault(f"{struct.unpack_from('<I', data, 12 + 24 * i)[0]:08x}", ref.stem)
        (out / f"{ref.stem}.qspb").write_bytes(data)
        ex._cache.pop(ref.container, None)
        for k in ("streams", "adpcm", "other"):
            tot[k] += st[k]
        index[ref.stem] = {"file": f"speech/{ref.stem}.qspb", "bank": ref.bank, "streams": st["adpcm"]}
    (ex.out / "speech.json").write_text(json.dumps(index, indent=0, sort_keys=True))
    (ex.out / "speech_ids.json").write_text(json.dumps(ids))
    ex.close()
    return tot


if __name__ == "__main__":
    print(export_speech())
