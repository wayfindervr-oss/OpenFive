"""Decoded AWC waves -> files the Godot side streams (the Quest pack's audio).

Format (proposal, see FORMATS.md "Audio: how audio enters the pack"):

* Anything longer than ``SHORT_S`` (songs, DJ, news, ads, ambience beds,
  engine grain banks) -> Ogg Vorbis at the wave's own sample rate, streamed
  from the pack with ``AudioStreamOggVorbis.load_from_file``. Stereo radio
  tracks (``<awc>_left`` + ``<awc>_right``) become one stereo file.
* Short one-shots -> 16-bit PCM WAV, loaded whole (``AudioStreamWAV.load_from_file``).

Nothing is resampled or normalised: the samples are the game's, so loudness
is applied at playback from the wave's ``headroom`` (mB) like the metadata says.

Files go to ``gamedata/audio/<bank>/<awc>[__<wave>].(ogg|wav)`` (gamedata/ is
gitignored) and every written file is listed in ``gamedata/audio/waves.json``:
``"<bank>/<awc>:<stream id hex>" -> {file, channels, rate, samples, headroom}``.
"""

from __future__ import annotations

import json
import sys
from dataclasses import dataclass
from pathlib import Path

import numpy as np

if __package__ in (None, ""):
    sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
    __package__ = "gta5"

from . import audio_awc as A  # noqa: E402
from .audio_index import AudioIndex, InstallReader, load_index  # noqa: E402
from .audio_keys import load_awc_key  # noqa: E402
from .hashes import joaat  # noqa: E402
from .paths import REPO_ROOT  # noqa: E402

SHORT_S = 4.0
# Source mode (default): ADPCM waves are copied unchanged into .qadp files and decoded
# on the device (scripts/audio/awc_adpcm.gd), so nothing is re-encoded. QC_AUDIO_OGG=1
# restores the round-1 Ogg export.
import os as _os
SOURCE_ADPCM = _os.environ.get("QC_AUDIO_OGG", "") != "1"
QADP_MAGIC = b"QADP"


def write_qadp(path: Path, channels: list[bytes], rate: int, samples: int, headroom: int) -> None:
    """``QADP`` v1: 32-byte header (magic, u16 version 1, u16 channels, u32 rate,
    u32 samples, u32 frames per channel, i32 headroom mB, 8 bytes 0), then each
    channel's 2048-byte AWC ADPCM frames back to back (planar)."""
    import struct

    frames = max((len(c) + A.ADPCM_FRAME - 1) // A.ADPCM_FRAME for c in channels)
    need = (samples + A.ADPCM_FRAME_SAMPLES - 1) // A.ADPCM_FRAME_SAMPLES
    frames = max(min(frames, need), 1)
    path.parent.mkdir(parents=True, exist_ok=True)
    with open(path, "wb") as fh:
        fh.write(struct.pack("<4sHHIIIi8x", QADP_MAGIC, 1, len(channels), rate, samples, frames, headroom))
        for c in channels:
            body = c[: frames * A.ADPCM_FRAME]
            fh.write(body + b"\0" * (frames * A.ADPCM_FRAME - len(body)))
OGG_COMPRESSION = 0.25  # libsndfile 0..1 (lower = higher Vorbis quality); ~q7.5


def gamedata_audio() -> Path:
    return REPO_ROOT / "gamedata" / "audio"


def wave_key(container: str, stream: int) -> str:
    return f"{container}:{stream & 0x1FFFFFFF:08x}"


@dataclass
class Written:
    file: str
    channels: int
    rate: int
    samples: int
    headroom: int


def write_audio(path: Path, pcm: np.ndarray, rate: int) -> None:
    import soundfile as sf

    path.parent.mkdir(parents=True, exist_ok=True)
    data = pcm.astype(np.int16)
    secs = data.shape[0] / max(rate, 1)
    if path.suffix == ".ogg":
        ch = 1 if data.ndim == 1 else data.shape[1]
        # written in small blocks: libsndfile's Vorbis encoder overflows the
        # stack on large single writes (Windows)
        with sf.SoundFile(str(path), "w", rate, ch, format="OGG", subtype="VORBIS",
                          compression_level=OGG_COMPRESSION) as f:
            for i in range(0, data.shape[0], 8192):
                f.write(data[i : i + 8192].astype(np.float32) / 32768.0)
    else:
        sf.write(str(path), data, rate, format="WAV", subtype="PCM_16")
    _ = secs


class Exporter:
    def __init__(self, out: Path | None = None) -> None:
        self.out = out or gamedata_audio()
        self.idx: AudioIndex = load_index()
        self.reader = InstallReader()
        self.key = load_awc_key()
        self.table: dict[str, dict] = {}
        p = self.out / "waves.json"
        if p.is_file():
            self.table = json.loads(p.read_text())
        # Up to audio round 4, waves of a multi-wave container exported without a name all
        # went to "<container>.<ext>" (each overwrote the last: 1259 ambience waves in 143
        # files). Entries sharing a file are dropped so they are exported again, named.
        shared: dict[str, int] = {}
        for v in self.table.values():
            shared[v["file"]] = shared.get(v["file"], 0) + 1
        self.table = {k: v for k, v in self.table.items() if shared[v["file"]] == 1}
        self._cache: dict[str, A.AwcFile | None] = {}
        self.skipped_key = 0

    def awc(self, container: str) -> A.AwcFile | None:
        if container not in self._cache:
            ref = self.idx.awcs.get(joaat(container))
            f = None
            if ref is not None:
                try:
                    f = A.parse_awc(self.reader.read(ref.rpf, ref.inner), self.key)
                except A.AwcError:
                    f = None
            self._cache[container] = f
        return self._cache[container]

    def export(self, container: str, streams: list[int], name: str = "", force_ogg: bool = False) -> Written | None:
        """Writes one file from 1 (mono) or 2 (left, right) streams of a container."""
        k = wave_key(container, streams[0])
        if k in self.table and (self.out / self.table[k]["file"]).is_file():
            return Written(**self.table[k])
        f = self.awc(container)
        if f is None:
            self.skipped_key += 1
            return None
        ss = [f.stream(s & 0x1FFFFFFF) for s in streams]
        if any(s is None or not s.is_audio for s in ss):
            return None
        stem = container.split("/", 1)[1]
        if not name and len(f.audio_streams()) > len(ss):
            name = f"{streams[0] & 0x1FFFFFFF:08x}"  # one wave of many: the file is named by its stream id
        base = f"{container}{'__' + name if name and name != stem else ''}"
        if SOURCE_ADPCM and all(s.codec == A.CODEC_ADPCM for s in ss):  # type: ignore[union-attr]
            try:
                raws = [f.stream_bytes(s) for s in ss]  # type: ignore[arg-type]
            except A.AwcKeyRequired:
                self.skipped_key += 1
                return None
            n = min(s.samples for s in ss)  # type: ignore[union-attr]
            fname = base + ".qadp"
            write_qadp(self.out / fname, raws, ss[0].rate, n, ss[0].headroom)  # type: ignore[union-attr]
            w = Written(fname, len(ss), ss[0].rate, n, ss[0].headroom)  # type: ignore[union-attr]
            self.table[k] = w.__dict__
            return w
        try:
            chans = [f.decode(s) for s in ss]  # type: ignore[arg-type]
        except A.AwcKeyRequired:
            self.skipped_key += 1
            return None
        n = min(len(c) for c in chans)
        pcm = np.stack([c[:n] for c in chans], axis=1) if len(chans) > 1 else chans[0][:n]
        rate = ss[0].rate  # type: ignore[union-attr]
        secs = n / rate
        # PCM sources are written as WAV (lossless); Ogg only in the legacy re-encode mode
        ext = ".ogg" if not SOURCE_ADPCM and (force_ogg or secs > SHORT_S) else ".wav"
        fname = base + ext
        write_audio(self.out / fname, pcm, rate)
        w = Written(fname, len(chans), rate, n, ss[0].headroom)  # type: ignore[union-attr]
        self.table[k] = w.__dict__
        return w

    def save(self) -> None:
        self.out.mkdir(parents=True, exist_ok=True)
        (self.out / "waves.json").write_text(json.dumps(self.table, indent=0, sort_keys=True))

    def close(self) -> None:
        self.save()
        self.reader.close()


def export_radio(stations_filter: list[str] | None = None) -> dict:
    """Exports every decodable radio wave + writes gamedata/audio/radio.json."""
    from . import audio_radio as AR

    stations, globals_ = AR.load_stations()
    if stations_filter:
        stations = [s for s in stations if s.key in stations_filter]
    ex = Exporter()
    ok = miss = 0
    tracks = [t for s in stations for v in s.tracks.values() for t in v] + globals_.get("news", [])
    for t in tracks:
        w = ex.export(t.container, [w.stream for w in t.waves], force_ogg=True)
        ok, miss = (ok + 1, miss) if w else (ok, miss + 1)
    for s in stations:
        for lines in s.dj.values():
            for w in lines:
                r = ex.export(w.container, [w.stream], w.name, force_ogg=True)
                ok, miss = (ok + 1, miss) if r else (ok, miss + 1)
    man = AR.manifest(stations, {"news": globals_.get("news", [])})
    for st in man["stations"]:
        for v in st["tracks"].values():
            for t in v:
                t["file"] = ex.table.get(wave_key(t["container"], t["waves"][0]["stream"]), {}).get("file", "")
        for v in st["dj"].values():
            for w in v:
                w["file"] = ex.table.get(wave_key(w["container"], w["stream"]), {}).get("file", "")
    for t in man["globals"].get("news", []):
        t["file"] = ex.table.get(wave_key(t["container"], t["waves"][0]["stream"]), {}).get("file", "")
    ex.out.mkdir(parents=True, exist_ok=True)
    (ex.out / "radio.json").write_text(json.dumps(man))
    ex.close()
    return {"exported": ok, "missing": miss, "need_key": ex.skipped_key}


def export_categories(g=None) -> dict:
    """categories.dat22 -> categories.json: {hash hex: [volume mB, parent hash hex or ""]}.

    The game mixes every sound through its category tree (each category's volume adds up
    to the root "base", -13 dB); the runtime applies a sound's chain relative to the
    in-car radio's (radio_front_end: -17 dB), so the radio, checked sample-exact against
    the AWC data, stays the 0 dB reference (GtaAudioBank.category_db)."""
    if g is None:
        from .audio_index import load_game_audio
        ex = Exporter()
        g = load_game_audio(ex.idx, ex.reader)
        ex.reader.close()
    parent: dict[int, int] = {}
    for h, c in g.categories.items():
        for k in c.fields.get("subcategories", []):
            parent[k] = h
    out = {f"{h:08x}": [int(c.fields.get("volume", 0)), f"{parent[h]:08x}" if h in parent else ""]
           for h, c in g.categories.items() if c.type_name == "Category"}
    p = gamedata_audio() / "categories.json"
    p.parent.mkdir(parents=True, exist_ok=True)
    p.write_text(json.dumps(out))
    return {"categories": len(out)}


def export_adpcm_test(container: str = "radio_18_90s_rock/mono_solo_12", frames: int = 64) -> Path:
    """Raw game ADPCM frames + the converter's decode, for the on-device decoder test
    (scripts/audio/audio_selftest.gd). Derived from game data -> gamedata/ (gitignored)."""
    ex = Exporter()
    f = ex.awc(container)
    if f is None:
        raise SystemExit(f"{container}: not decodable")
    s = f.audio_streams()[0]
    raw = f.stream_bytes(s)[: frames * A.ADPCM_FRAME]
    pcm = A.decode_adpcm(raw, frames * A.ADPCM_FRAME_SAMPLES)
    ex.out.mkdir(parents=True, exist_ok=True)
    (ex.out / "adpcm_test.adpcm").write_bytes(raw)
    (ex.out / "adpcm_test.s16").write_bytes(pcm.astype("<i2").tobytes())
    ex.close()
    return ex.out / "adpcm_test.adpcm"


def _main() -> None:
    import argparse

    ap = argparse.ArgumentParser(description="Export decoded game audio for the Godot side.")
    ap.add_argument("what", choices=["radio", "adpcm-test"])
    ap.add_argument("--stations", default="", help="comma list, e.g. radio_18_90s_rock")
    a = ap.parse_args()
    if a.what == "adpcm-test":
        print(export_adpcm_test())
    if a.what == "radio":
        print(export_radio([s.strip().lower() for s in a.stations.split(",") if s.strip()] or None))


if __name__ == "__main__":
    _main()
