"""Where every wave container (AWC) and audio metadata file lives in the install.

Sounds name their wave container by ``joaat("<bank>/<awc stem>")`` (e.g.
``radio_02_pop/alright``) and the wave inside it by ``joaat(<wave name>)``,
of which the AWC stores the low 29 bits as the stream id. Banks are the
``x64/audio/sfx/<BANK>.rpf`` archives of the base game and the
``x64/audio/sfx/<bank>/`` folders of update.rpf and the DLC packs.

Metadata load order (later wins, as with any game object table): base
``update.rpf`` configs, then each DLC's ``*.rel``. Story mode only loads a
subset of DLC audio; this module keeps everything and tags the source so the
caller can decide.
"""

from __future__ import annotations

import json
import os
from dataclasses import dataclass, field
from pathlib import Path

from .hashes import joaat
from .keys import load_keys
from .paths import cache_dir, gta5_dir
from .rpf import RpfArchive, find_install_rpfs, walk
from . import audio_rel as R


@dataclass
class AwcRef:
    rpf: str  # top-level archive path relative to the install
    inner: str  # "nested.rpf/path/in/archive.awc" path below the top-level archive
    bank: str  # "radio_02_pop"
    stem: str  # "alright"
    size: int

    @property
    def container(self) -> str:
        return f"{self.bank}/{self.stem}"


@dataclass
class AudioIndex:
    awcs: dict[int, AwcRef] = field(default_factory=dict)  # joaat(container) -> ref
    rels: list[tuple[str, str]] = field(default_factory=list)  # (top rpf, inner path) of *.rel

    def save(self, path: Path) -> None:
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(json.dumps({"awcs": {f"{k:08x}": v.__dict__ for k, v in self.awcs.items()},
                                    "rels": self.rels}))

    @classmethod
    def load(cls, path: Path) -> "AudioIndex":
        d = json.loads(path.read_text())
        return cls({int(k, 16): AwcRef(**v) for k, v in d["awcs"].items()}, [tuple(x) for x in d["rels"]])

    def container_name(self, h: int) -> str | None:
        r = self.awcs.get(h)
        return r.container if r else None


def _bank_of(top: str, inner: str) -> tuple[str, str] | None:
    """(bank, stem) for an .awc entry, else None."""
    parts = inner.replace("\\", "/").lower().split("/")
    stem = parts[-1][:-4]
    top_l = top.replace("\\", "/").lower()
    if "/audio/sfx/" in top_l and top_l.endswith(".rpf") and len(parts) == 1:
        return os.path.basename(top_l)[:-4], stem
    if len(parts) >= 2 and "sfx" in parts:
        i = len(parts) - 2
        return parts[i], stem
    return None


def build_index() -> AudioIndex:
    keys = load_keys()
    root = gta5_dir()
    idx = AudioIndex()
    for p in find_install_rpfs(root):
        rel = str(p.relative_to(root))
        try:
            top = RpfArchive.open(p, keys, rel)
        except Exception:  # noqa: BLE001
            continue
        with top:
            for ar in walk(top, on_error=lambda *_: None):
                prefix = ar.path[len(rel) :].lstrip("/")
                for e in ar.files():
                    inner = (prefix + "/" if prefix else "") + ar.entry_path(e)
                    if e.ext == "awc":
                        bs = _bank_of(rel, inner)
                        if bs is None:
                            continue
                        size = getattr(e, "usize", 0) or e.stored_size
                        idx.awcs[joaat(f"{bs[0]}/{bs[1]}")] = AwcRef(rel, inner, bs[0], bs[1], size)
                    elif e.name.lower().endswith(".rel") and "audio" in inner.lower():
                        idx.rels.append((rel, inner))
    return idx


def index_path() -> Path:
    return cache_dir() / "audio" / "awc_index.json"


def load_index(rebuild: bool = False) -> AudioIndex:
    p = index_path()
    if p.is_file() and not rebuild:
        return AudioIndex.load(p)
    idx = build_index()
    idx.save(p)
    return idx


class InstallReader:
    """Reads files by (top rpf, inner path), keeping top-level archives open."""

    def __init__(self) -> None:
        self.keys = load_keys()
        self.root = gta5_dir()
        self._open: dict[str, RpfArchive] = {}

    def _archive(self, top: str, inner_dirs: list[str]) -> RpfArchive:
        a = self._open.get(top)
        if a is None:
            a = RpfArchive.open(self.root / top, self.keys, top)
            self._open[top] = a
        for d in inner_dirs:
            e = a.find(d)
            if e is None:
                raise FileNotFoundError(f"{top}/{d}")
            key = f"{top}|{a.path}|{d}"
            sub = self._open.get(key)
            if sub is None:
                sub = a.open_nested(e)  # type: ignore[arg-type]
                self._open[key] = sub
            a = sub
        return a

    def read(self, top: str, inner: str) -> bytes:
        parts = inner.split("/")
        dirs: list[str] = []
        cur: list[str] = []
        for part in parts[:-1]:
            cur.append(part)
            if part.lower().endswith(".rpf"):
                dirs.append("/".join(cur))
                cur = []
        a = self._archive(top, dirs)
        e = a.find("/".join(cur + [parts[-1]]))
        if e is None:
            raise FileNotFoundError(f"{top}/{inner}")
        return a.read_binary(e)  # type: ignore[arg-type]

    def close(self) -> None:
        for k, a in list(self._open.items()):
            if "|" not in k:
                a.close()
        self._open.clear()


@dataclass
class GameAudioData:
    """Merged sounds (dat54) and game objects (dat151) from base + DLC rel files."""

    sounds: dict[int, R.RelItem] = field(default_factory=dict)
    objects: dict[int, R.RelItem] = field(default_factory=dict)
    curves: dict[int, R.RelItem] = field(default_factory=dict)
    categories: dict[int, R.RelItem] = field(default_factory=dict)
    names: dict[int, str] = field(default_factory=dict)


BASE_RELS = ("sounds.dat54.rel", "sp_sounds.dat54.rel", "game.dat151.rel", "curves.dat16.rel", "categories.dat22.rel")


def load_game_audio(idx: AudioIndex, reader: InstallReader, include_dlc: bool = False) -> GameAudioData:
    g = GameAudioData()
    rels = [r for r in idx.rels if r[0].lower() == "update\\update.rpf" or r[0].lower() == "update/update.rpf"]
    if include_dlc:
        rels += [r for r in idx.rels if r not in rels]
    for top, inner in rels:
        base = inner.lower().rsplit("/", 1)[-1]
        if not include_dlc and base not in BASE_RELS:
            continue
        rf = R.parse_rel(reader.read(top, inner))
        target = {54: g.sounds, 151: g.objects, 16: g.curves, 22: g.categories}.get(rf.rel_type)
        if target is None:
            continue
        for it in rf.items:
            target[it.hash] = it
        for n in rf.names:
            g.names[joaat(n)] = n
    return g
