"""Finding the script programs in the user's install (read-only).

Story-mode scripts live in ``update/update2.rpf`` ->
``x64/levels/gta5/script/script_rel.rpf`` on this build (1.0.3889.0); older
builds kept them in ``update/update.rpf`` and DLC packs carry their own
``script_release.rpf``. Loose ``*.ysc.full`` files are accepted too. The
newest archive wins when a script name appears twice.
"""

from __future__ import annotations

from dataclasses import dataclass
from pathlib import Path
from typing import Iterator

from .keys import load_keys
from .paths import cache_dir, gta5_dir
from .rpf import ResourceEntry, RpfArchive, inflate_raw, walk
from .ysc import ScriptProgram, parse_ysc

# Archives searched, in priority order (first hit for a name wins).
SCRIPT_ARCHIVES = [
    ("update/update2.rpf", "x64/levels/gta5/script/script_rel.rpf"),
    ("update/update.rpf", "x64/levels/gta5/script/script_rel.rpf"),
]
DLC_ARCHIVE = "x64w.rpf"  # dlcpacks/*/dlc.rpf/x64/levels/gta5/script/script_release.rpf


@dataclass
class ScriptSource:
    name: str  # lower-case file name without extension
    where: str  # display path
    archive: RpfArchive
    entry: ResourceEntry

    def load(self) -> ScriptProgram:
        return parse_ysc(self.raw(), self.name)

    def raw(self) -> bytes:
        """Decompressed system pages, cached (gitignored) by archive offset."""
        tag = f"{self.name}_{self.entry.offset:x}_{self.entry.size:x}.ysc"
        p = raw_cache_dir() / tag
        if p.is_file():
            return p.read_bytes()
        b = bytes(self.archive.read_resource(self.entry).system)
        p.parent.mkdir(parents=True, exist_ok=True)
        tmp = p.with_suffix(".tmp")
        tmp.write_bytes(b)
        tmp.replace(p)
        return b


def raw_cache_dir() -> Path:
    return cache_dir() / "ysc" / "raw"


def _open_nested(root: RpfArchive, path: str) -> RpfArchive | None:
    cur = root
    parts = path.split("/")
    # walk ".rpf" components: find the longest prefix that is a nested archive
    i = 0
    while i < len(parts):
        for j in range(len(parts), i, -1):
            sub = "/".join(parts[i:j])
            if sub.lower().endswith(".rpf"):
                e = cur.find(sub)
                if e is not None:
                    cur = cur.open_nested(e)  # type: ignore[arg-type]
                    i = j
                    break
        else:
            return None
    return cur


def story_scripts(root: Path | None = None) -> dict[str, ScriptSource]:
    """name -> source for the main script archive (story + online share it)."""
    root = root or gta5_dir()
    keys = load_keys()
    out: dict[str, ScriptSource] = {}
    for top, inner in SCRIPT_ARCHIVES:
        p = root / top
        if not p.is_file():
            continue
        a = RpfArchive.open(p, keys, top)
        s = _open_nested(a, inner)
        if s is None:
            continue
        for e in s.files():
            if isinstance(e, ResourceEntry) and e.name.lower().endswith(".ysc"):
                n = e.name.lower()[:-4]
                out.setdefault(n, ScriptSource(n, f"{s.path}/{e.name}", s, e))
    return out


def dlc_scripts(root: Path | None = None) -> Iterator[ScriptSource]:
    """Scripts carried by DLC packs (``script_release.rpf`` / ``script_debug.rpf``)."""
    root = root or gta5_dir()
    keys = load_keys()
    p = root / DLC_ARCHIVE
    if not p.is_file():
        return
    a = RpfArchive.open(p, keys, DLC_ARCHIVE)
    for ar in walk(a, on_error=lambda *_x: None):
        if "/script/" not in ar.path.replace("\\", "/") + "/" or not ar.name.lower().startswith("script_"):
            continue
        for e in ar.files():
            if isinstance(e, ResourceEntry) and e.name.lower().endswith(".ysc"):
                yield ScriptSource(e.name.lower()[:-4], f"{ar.path}/{e.name}", ar, e)


def loose_full(path: Path) -> ScriptProgram:
    """A loose ``.ysc.full`` file: RSC7 header + raw deflate (unencrypted)."""
    b = path.read_bytes()
    data = inflate_raw(b[16:])
    return parse_ysc(data, path.name.split(".")[0])
