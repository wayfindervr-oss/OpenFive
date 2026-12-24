"""pck_extract on synthetic packs (format 3, as PCKPacker writes them)."""
from __future__ import annotations

import hashlib
import struct
import sys
from pathlib import Path

import pytest

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

import pck_extract  # noqa: E402


def write_pck(path: Path, files: list[tuple[str, bytes, int]], bad_md5: str = "") -> None:
    """files: (res path, bytes, flags); format 3: header, file data from `base`, the directory at the end."""
    head_len = 4 + 4 * 4 + 4 + 8 + 8 + 16 * 4
    data = b""
    offs: list[int] = []
    for _, b, _ in files:
        offs.append(len(data))
        data += b
    base = head_len
    dir_off = base + len(data)
    d = struct.pack("<I", len(files))
    for (p, b, fl), off in zip(files, offs):
        pb = p.encode()
        pb += b"\0" * ((4 - len(pb) % 4) % 4)
        md5 = hashlib.md5(b).digest() if p != bad_md5 else b"\1" * 16
        d += struct.pack("<I", len(pb)) + pb + struct.pack("<QQ", off, len(b)) + md5 + struct.pack("<I", fl)
    head = struct.pack("<IIIIII", pck_extract.MAGIC, 3, 4, 7, 2, 0) + struct.pack("<QQ", base, dir_off) + b"\0" * 64
    assert len(head) == head_len
    path.write_bytes(head + data + d)


def test_read_dir(tmp_path: Path) -> None:
    p = tmp_path / "a.pck"
    write_pck(p, [("res://gamedata/x.json", b"{}", 0), ("res://.godot/imported/t.ctex", b"T" * 10, 0)])
    ents = pck_extract.read_dir(p)
    assert [e.path for e in ents] == ["gamedata/x.json", ".godot/imported/t.ctex"]
    assert ents[1].size == 10


def test_mount_order_and_removal(tmp_path: Path) -> None:
    base = tmp_path / "base.pck"
    delta = tmp_path / "delta.pck"
    write_pck(base, [("res://gamedata/a.txt", b"old", 0), ("res://gamedata/b.txt", b"b", 0), ("res://gamedata/c.txt", b"c", 0)])
    write_pck(delta, [("res://gamedata/a.txt", b"new", 0), ("res://gamedata/c.txt", b"", pck_extract.FILE_REMOVAL)])
    dest = tmp_path / "out"
    assert pck_extract.main(["extract", "--dest", str(dest), "--include", "gamedata/", str(base), str(delta)]) == 0
    assert (dest / "gamedata/a.txt").read_bytes() == b"new"
    assert (dest / "gamedata/b.txt").read_bytes() == b"b"
    assert not (dest / "gamedata/c.txt").exists()
    assert not list(dest.rglob("*.part"))


def test_keeps_existing_and_filters(tmp_path: Path) -> None:
    p = tmp_path / "a.pck"
    write_pck(p, [("res://gamedata/keep.txt", b"pack", 0), ("res://other/x.txt", b"x", 0), ("res://.godot/imported/i.ctex", b"i", 0)])
    dest = tmp_path / "out"
    (dest / "gamedata").mkdir(parents=True)
    (dest / "gamedata/keep.txt").write_bytes(b"mine")
    lst = tmp_path / "list.tsv"
    assert pck_extract.main(["extract", "--dest", str(dest), "--include", "gamedata/", "--include", ".godot/imported/",
                             "--list", str(lst), str(p)]) == 0
    assert (dest / "gamedata/keep.txt").read_bytes() == b"mine"
    assert (dest / ".godot/imported/i.ctex").read_bytes() == b"i"
    assert not (dest / "other").exists()
    assert lst.read_text().splitlines() == [".godot/imported/i.ctex\t1\ta.pck"]


def test_only_list(tmp_path: Path) -> None:
    p = tmp_path / "a.pck"
    write_pck(p, [("res://gamedata/a.txt", b"a", 0), ("res://gamedata/b.txt", b"b", 0)])
    only = tmp_path / "only.txt"
    only.write_text("res://gamedata/b.txt\n")
    dest = tmp_path / "out"
    assert pck_extract.main(["extract", "--dest", str(dest), "--only", str(only), str(p)]) == 0
    assert not (dest / "gamedata/a.txt").exists() and (dest / "gamedata/b.txt").read_bytes() == b"b"


def test_dry_run_writes_nothing(tmp_path: Path) -> None:
    p = tmp_path / "a.pck"
    write_pck(p, [("res://gamedata/a.txt", b"a", 0)])
    dest = tmp_path / "out"
    assert pck_extract.main(["extract", "--dest", str(dest), "--dry-run", str(p)]) == 0
    assert not dest.exists()


def test_md5_mismatch_fails_without_leaving_a_file(tmp_path: Path) -> None:
    p = tmp_path / "a.pck"
    write_pck(p, [("res://gamedata/a.txt", b"abc", 0)], bad_md5="res://gamedata/a.txt")
    dest = tmp_path / "out"
    assert pck_extract.main(["extract", "--dest", str(dest), str(p)]) == 1
    assert not (dest / "gamedata/a.txt").exists()
    assert not list(dest.rglob("*.part"))


def test_not_a_pack(tmp_path: Path) -> None:
    p = tmp_path / "x.pck"
    p.write_bytes(b"NOPE" * 10)
    with pytest.raises(ValueError):
        pck_extract.read_dir(p)
