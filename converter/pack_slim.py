"""Writes a Godot pack (.pck) again without the bytes the headset never needs (user 12-23: 166 GB, 110 expected):

* files with the same content are stored once: their directory entries point at the same place (the vehicle exporter
  gives every model its own copy of the shared textures: one 2.8 MB detail texture 853 times);
* a text clip (.tres) whose compressed binary is in the pack (<clip>.tres.remap) goes: the engine follows the remap;
* a source image (.png) whose import is in the pack (<image>.png.import) goes: the engine follows the import, as in any
  Godot export (glTF images included: GLTFDocument asks ResourceLoader first). --keep-sources leaves both kinds in;
* --drop <json>: models to leave out, {"vehicles": [...], "peds": [...], "props": [...]} (story_assets.py online_cut.json),
  with their imported textures; --replace <res path>=<file>: a file's new content (the props index without them).

    {py} converter/pack_slim.py build/questcity_story.pck                       # in place (through <pack>.slim)
    {py} converter/pack_slim.py in.pck --out out.pck --drop online_cut.json

The new pack is read back before it takes the old one's place: every entry's bytes against its MD5, every kept file there.
Pack formats 2-4, unencrypted (core/io/file_access_pack.cpp).
"""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import re
import struct
import sys
from dataclasses import dataclass
from pathlib import Path

MAGIC = b"GDPC"
ALIGN = 32
CHUNK = 8 << 20
_VARIANT = re.compile(r"(?:\.(?:etc2|astc|s3tc|bptc))?\.(?:ctex|ctexarray|ctex3d|ccube|ccubearray|scn|res|sample|oggvorbisstr|fontdata)$")
MODEL_DIRS = ("vehicles", "peds")


@dataclass
class Entry:
    path: str      # as stored ("gamedata/...", or "res://gamedata/...")
    offset: int    # from the pack's start
    size: int
    md5: bytes
    flags: int

    @property
    def res(self) -> str:
        return self.path.removeprefix("res://")


@dataclass
class Pack:
    version: int
    engine: tuple[int, int, int]
    entries: list[Entry]


def read_pack(path: Path) -> Pack:
    with open(path, "rb") as f:
        head = f.read(32)
        if len(head) < 32 or head[:4] != MAGIC:
            raise ValueError(f"{path}: not a Godot pack")
        version, a, b, c, flags, base = struct.unpack("<5IQ", head[4:32])
        if version not in (2, 3, 4) or flags & 1 or flags & 4:
            raise ValueError(f"{path}: pack format {version}, flags {flags}: not supported")
        if version >= 3:
            f.seek(struct.unpack("<Q", f.read(8))[0])
        else:
            f.seek(64, 1)
        d = f.read()
    n = struct.unpack_from("<I", d, 0)[0]
    o, out = 4, []
    for _ in range(n):
        ln = struct.unpack_from("<I", d, o)[0]
        name = d[o + 4:o + 4 + ln].rstrip(b"\0").decode("utf-8")
        o += 4 + ln
        off, size, md5, fl = struct.unpack_from("<2Q16sI", d, o)
        o += 36
        if fl:
            raise ValueError(f"{path}: {name}: file flags {fl} (encrypted / removed / delta): not supported")
        out.append(Entry(name, base + off, size, md5, fl))
    return Pack(version, (a, b, c), out)


def _model_of(res: str, props: set[str]) -> tuple[str, str]:
    q = res.split("/")
    if len(q) > 3 and q[0] == "gamedata" and q[1] in MODEL_DIRS:
        return q[1], q[2]
    if len(q) == 3 and q[:2] == ["gamedata", "props"]:
        t = q[2].split(".")[0]   # <model>.glb, <model>_<texture>.png[.import]
        while t and t not in props:
            t = t.rpartition("_")[0]
        return "props", t
    return "", ""


def plan(entries: list[Entry], drop: dict[str, list[str]] | None = None, keep_sources: bool = False) -> tuple[list[Entry], dict[str, int]]:
    """The entries to write and the bytes each rule takes out."""
    names = {e.res for e in entries}
    gone = {k: set(v) for k, v in (drop or {}).items()}
    props = {r.split("/")[-1][:-4] for r in names if r.startswith("gamedata/props/") and r.endswith(".glb")}
    source = {}   # imported file's stem -> its source ("<file name>-<md5 of res://path>": EditorFileSystem)
    for r in names:
        if r.endswith(".import"):
            s = r[:-7]
            source[f"{s.rsplit('/', 1)[-1]}-{hashlib.md5(('res://' + s).encode()).hexdigest()}"] = s
    kept, stat = [], {"dropped models": 0, "text clips": 0, "source images": 0}
    for e in entries:
        r = e.res
        owner = source.get(_VARIANT.sub("", r.rsplit("/", 1)[-1]), "") if r.startswith(".godot/imported/") else r
        kind, model = _model_of(owner, props)
        if model and model in gone.get(kind, ()):
            stat["dropped models"] += e.size
        elif not keep_sources and r.endswith(".tres") and r + ".remap" in names:
            stat["text clips"] += e.size
        elif not keep_sources and r.endswith(".png") and r + ".import" in names:
            stat["source images"] += e.size
        else:
            kept.append(e)
    return kept, stat


def write_pack(src: Path, pack: Pack, kept: list[Entry], out: Path, replace: dict[str, bytes] | None = None) -> int:
    """Writes ``kept`` to ``out``; the same content (size + MD5) once. -> the bytes the repeats would have taken."""
    replace = replace or {}
    seen: dict[tuple[int, bytes], int] = {}
    rows, repeats = [], 0
    base = 128
    with open(src, "rb") as f, open(out, "wb") as w:
        w.write(b"\0" * base)
        # in the order of the old pack's data: one sequential read
        for e in sorted(kept, key=lambda e: e.offset):
            new = replace.get(e.res)
            size, md5 = (len(new), hashlib.md5(new).digest()) if new is not None else (e.size, e.md5)
            at = seen.get((size, md5))
            if at is not None:
                repeats += size
            else:
                w.write(b"\0" * (-w.tell() % ALIGN))
                at = seen[(size, md5)] = w.tell()
                if new is not None:
                    w.write(new)
                else:
                    f.seek(e.offset)
                    left, h = size, hashlib.md5()
                    while left:
                        b = f.read(min(CHUNK, left))
                        if not b:
                            raise ValueError(f"{src}: {e.path}: the pack ends early")
                        h.update(b)
                        w.write(b)
                        left -= len(b)
                    if h.digest() != md5:
                        raise ValueError(f"{src}: {e.path}: its bytes do not match its MD5")
            rows.append((e.path, at - base, size, md5))
        w.write(b"\0" * (-w.tell() % ALIGN))
        diro = w.tell()
        w.write(struct.pack("<I", len(rows)))
        for path, off, size, md5 in sorted(rows):
            p = path.encode("utf-8")
            p += b"\0" * (-len(p) % 4)
            w.write(struct.pack("<I", len(p)) + p + struct.pack("<2Q16sI", off, size, md5, 0))
        w.seek(0)
        w.write(MAGIC + struct.pack("<5IQQ", max(pack.version, 3), *pack.engine, 2, base, diro))   # 2: offsets from the base
    return repeats


def verify(out: Path, want: list[Entry], replace: dict[str, bytes] | None = None) -> None:
    replace = replace or {}
    got = read_pack(out).entries
    ref = {e.path: ((len(replace[e.res]), hashlib.md5(replace[e.res]).digest()) if e.res in replace else (e.size, e.md5)) for e in want}
    if len(got) != len(ref) or {e.path: (e.size, e.md5) for e in got} != ref:
        raise ValueError(f"{out}: its directory is not the wanted file list")
    done = set()
    with open(out, "rb") as f:
        for e in sorted(got, key=lambda e: e.offset):
            if (e.offset, e.size) in done:
                continue
            done.add((e.offset, e.size))
            f.seek(e.offset)
            left, h = e.size, hashlib.md5()
            while left:
                b = f.read(min(CHUNK, left))
                if not b:
                    raise ValueError(f"{out}: {e.path}: the pack ends early")
                h.update(b)
                left -= len(b)
            if h.digest() != e.md5:
                raise ValueError(f"{out}: {e.path}: wrong bytes")


def slim(src: Path, out: Path | None = None, drop: dict[str, list[str]] | None = None, keep_sources: bool = False,
         replace: dict[str, bytes] | None = None) -> dict[str, int]:
    pack = read_pack(src)
    kept, stat = plan(pack.entries, drop, keep_sources)
    tmp = Path(str(out or src) + ".slim")
    try:
        stat["repeats"] = write_pack(src, pack, kept, tmp, replace)
        verify(tmp, kept, replace)
        stat["before"], stat["after"], stat["files"] = src.stat().st_size, tmp.stat().st_size, len(kept)
        os.replace(tmp, out or src)
    finally:
        tmp.unlink(missing_ok=True)
    return stat


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("packs", nargs="+", type=Path)
    ap.add_argument("--out", type=Path, help="write here (one pack); default: in place")
    ap.add_argument("--drop", type=Path)
    ap.add_argument("--keep-sources", action="store_true")
    ap.add_argument("--replace", action="append", default=[], metavar="RES=FILE")
    a = ap.parse_args(argv)
    if a.out and len(a.packs) != 1:
        ap.error("--out takes one pack")
    drop = json.loads(a.drop.read_text(encoding="utf-8")) if a.drop else None
    rep = {k.removeprefix("res://"): Path(v).read_bytes() for k, v in (r.split("=", 1) for r in a.replace)}
    for p in a.packs:
        s = slim(p, a.out, drop, a.keep_sources, rep)
        print(f"[pack_slim] {p.name}: {s['before'] / 1e9:.2f} -> {s['after'] / 1e9:.2f} GB, {s['files']} files ("
              + ", ".join(f"{k} {s[k] / 1e9:.2f}" for k in ("dropped models", "text clips", "source images", "repeats")) + ")", flush=True)
    return 0


if __name__ == "__main__":
    sys.exit(main())
