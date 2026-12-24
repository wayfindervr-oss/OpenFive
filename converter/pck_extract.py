"""Read-only Godot .pck reader and extractor (gamedata recovery, 11-07).

Reads a pack's directory (format 2-4, unencrypted: core/io/file_access_pack.cpp, the layout converter/pack_lossless.py
and scripts/core/pck_dir.gd read) and copies its files out under a destination folder, res://<path> -> <dest>/<path>
(so res://.godot/imported/... lands in <dest>/.godot/imported/...). Several packs are taken in mount order: a file in
a later pack replaces the same path from an earlier one (a delta over its base), and a later pack's removal entry
(format 3+, flag 2) drops it. The packs are only read.

    _tools\\py\\Scripts\\python.exe converter\\pck_extract.py summary build\\questcity_gamedata.pck
    _tools\\py\\Scripts\\python.exe converter\\pck_extract.py extract --dest <repo> --include gamedata/ \\
        --include .godot/imported/ build\\questcity_gamedata.pck build\\questcity_delta.pck

`extract` never overwrites a file that is already in the destination (`--overwrite` does), checks each written file
against the MD5 the directory holds (PCKPacker writes the MD5 of the file's bytes; an all-zero MD5 is not checked) and
writes to <file>.part first, renamed when complete. `--list <file>` writes what it would write (or wrote) and from which
pack; `--dry-run` writes nothing.
"""
from __future__ import annotations

import argparse
import hashlib
import os
import struct
import sys
from collections import Counter
from dataclasses import dataclass
from pathlib import Path

MAGIC = 0x43504447   # "GDPC"
FLAG_DIR_ENCRYPTED = 1
FILE_ENCRYPTED = 1
FILE_REMOVAL = 2
CHUNK = 8 << 20


@dataclass(frozen=True)
class Entry:
    path: str        # without res://
    offset: int      # absolute, in the pack file
    size: int
    md5: bytes
    flags: int
    pack: Path

    @property
    def removed(self) -> bool:
        return bool(self.flags & FILE_REMOVAL)


def read_dir(pck: Path) -> list[Entry]:
    """Every entry of the pack's directory, in directory order."""
    out: list[Entry] = []
    with pck.open("rb") as f:
        head = f.read(8)
        if len(head) < 8:
            raise ValueError(f"{pck}: too short for a pack")
        magic, ver = struct.unpack("<II", head)
        if magic != MAGIC or not 2 <= ver <= 4:
            raise ValueError(f"{pck}: not a pack of format 2-4")
        f.read(12)                                     # engine version
        flags, = struct.unpack("<I", f.read(4))
        if flags & FLAG_DIR_ENCRYPTED:
            raise ValueError(f"{pck}: encrypted directory")
        base, = struct.unpack("<Q", f.read(8))
        if ver >= 3:
            dir_off, = struct.unpack("<Q", f.read(8))
            f.seek(dir_off)
        else:
            f.read(64)
            base = 0                                   # format 2: absolute offsets
        n, = struct.unpack("<I", f.read(4))
        for _ in range(n):
            sl, = struct.unpack("<I", f.read(4))
            raw = f.read(sl)
            off, size = struct.unpack("<QQ", f.read(16))
            md5 = f.read(16)
            ef, = struct.unpack("<I", f.read(4))
            path = raw.split(b"\0")[0].decode("utf-8", "replace").removeprefix("res://")
            out.append(Entry(path, base + off, size, md5, ef, pck))
    return out


def effective(packs: list[Path]) -> dict[str, Entry]:
    """path -> the entry a mount of `packs` in this order serves (later packs win, removals drop)."""
    eff: dict[str, Entry] = {}
    for p in packs:
        for e in read_dir(p):
            if e.removed:
                eff.pop(e.path, None)
            else:
                eff[e.path] = e
    return eff


def wanted(path: str, include: list[str], exclude: list[str]) -> bool:
    if include and not any(path.startswith(i) for i in include):
        return False
    return not any(path.startswith(x) for x in exclude)


def copy_out(e: Entry, dest: Path, verify: bool = True) -> None:
    """Writes one file (via <file>.part) and checks its MD5 against the directory's."""
    if e.flags & FILE_ENCRYPTED:
        raise ValueError(f"{e.pack}: {e.path} is encrypted")
    dest.parent.mkdir(parents=True, exist_ok=True)
    tmp = dest.with_name(dest.name + ".part")
    h = hashlib.md5()
    left = e.size
    with e.pack.open("rb") as src, tmp.open("wb") as out:
        src.seek(e.offset)
        while left > 0:
            b = src.read(min(CHUNK, left))
            if not b:
                break
            out.write(b)
            h.update(b)
            left -= len(b)
    if left != 0:
        tmp.unlink()
        raise ValueError(f"{e.pack}: {e.path} cut short ({left} bytes missing)")
    if verify and e.md5 != b"\0" * 16 and h.digest() != e.md5:
        tmp.unlink()
        raise ValueError(f"{e.pack}: {e.path} MD5 mismatch")
    os.replace(tmp, dest)


def summary(packs: list[Path], depth: int) -> None:
    for p in packs:
        ents = read_dir(p)
        c: Counter[str] = Counter()
        b: Counter[str] = Counter()
        for e in ents:
            k = "/".join(e.path.split("/")[:depth])
            c[k] += 1
            b[k] += e.size
        rem = sum(1 for e in ents if e.removed)
        print(f"== {p.name}: {len(ents)} entries ({rem} removals), {sum(e.size for e in ents) / 1e9:.2f} GB")
        for k in sorted(c):
            print(f"   {k}: {c[k]} files, {b[k] / 1e6:.1f} MB")


def extract(packs: list[Path], dest: Path, include: list[str], exclude: list[str], overwrite: bool,
            dry_run: bool, list_file: str, only: set[str] | None = None) -> int:
    eff = effective(packs)
    todo: list[Entry] = []
    skipped = 0
    for path in sorted(eff):
        if not wanted(path, include, exclude) or (only is not None and path not in only):
            continue
        target = dest / path
        if target.exists() and not overwrite:
            skipped += 1
            continue
        todo.append(eff[path])
    if list_file:
        with open(list_file, "w", encoding="utf-8") as lf:
            for e in todo:
                lf.write(f"{e.path}\t{e.size}\t{e.pack.name}\n")
    total = sum(e.size for e in todo)
    print(f"[pck_extract] {len(todo)} files to write ({total / 1e9:.2f} GB), {skipped} already there (kept)")
    if dry_run:
        return 0
    bad = 0
    done = 0
    for i, e in enumerate(todo):
        try:
            copy_out(e, dest / e.path)
            done += e.size
        except (OSError, ValueError) as err:
            bad += 1
            print(f"[pck_extract] FAILED {e.path}: {err}", file=sys.stderr)
        if (i + 1) % 20000 == 0:
            print(f"[pck_extract] {i + 1} / {len(todo)} files, {done / 1e9:.1f} GB", flush=True)
    print(f"[pck_extract] wrote {len(todo) - bad} files ({done / 1e9:.2f} GB), {bad} failed")
    return 1 if bad else 0


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    sub = ap.add_subparsers(dest="cmd", required=True)
    s = sub.add_parser("summary")
    s.add_argument("packs", nargs="+")
    s.add_argument("--depth", type=int, default=2)
    x = sub.add_parser("extract")
    x.add_argument("packs", nargs="+", help="in mount order: later packs win")
    x.add_argument("--dest", required=True)
    x.add_argument("--include", action="append", default=[])
    x.add_argument("--exclude", action="append", default=[])
    x.add_argument("--overwrite", action="store_true")
    x.add_argument("--dry-run", action="store_true")
    x.add_argument("--list", default="")
    x.add_argument("--only", default="", help="a file of paths (one per line, without res://): only those")
    a = ap.parse_args(argv)
    packs = [Path(p) for p in a.packs]
    if a.cmd == "summary":
        summary(packs, a.depth)
        return 0
    only: set[str] | None = None
    if a.only:
        only = {ln.strip().removeprefix("res://") for ln in Path(a.only).read_text(encoding="utf-8").splitlines() if ln.strip()}
    return extract(packs, Path(a.dest), a.include, a.exclude, a.overwrite, a.dry_run, a.list, only)


if __name__ == "__main__":
    sys.exit(main())
