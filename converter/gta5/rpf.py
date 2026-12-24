"""RPF7 archive reader (GTA V PC).

Layout (all little-endian). Magic and raw-deflate storage are on the GTAMods
wiki "RPF archive" page; the RPF7 table layout and encryption rules were
learned from CodeWalker's public RpfFile.cs/GTACrypto.cs and reimplemented
here (no code copied):

    header   u32 magic 'RPF7' (0x52504637), u32 entry_count,
             u32 names_length, u32 encryption
    entries  entry_count x 16 bytes        (encrypted as one buffer)
    names    names_length bytes, NUL-terminated strings (encrypted separately)

Entry kinds (second u32 decides):

* directory: u32 name_off, u32 0x7FFFFF00, u32 first_entry, u32 entry_count
* binary file (bit 31 of 2nd u32 clear): u64 = name_off:16 | size:24 |
  offset:24 (512-byte blocks); u32 uncompressed_size; u32 is_encrypted.
  ``size`` is the stored (deflated) size, 0 means stored uncompressed.
* resource file (bit 31 set): name_off:16 | size:24 | offset:23 (+ flag bit);
  u32 system_flags; u32 graphics_flags. The stored data begins with a
  16-byte RSC7 header followed by raw-deflated system+graphics pages. A size of
  0xFFFFFF means "large": the real size is packed into bytes 2,5,7,14 of the
  stored header.

Header encryption is none / AES / NG (see keys.py). For NG the key is chosen
from the archive's file name and total size. Binary entries flagged encrypted
use the archive's cipher (NG: entry name + uncompressed size). Resource
entries are only encrypted for ``.ysc`` scripts (NG: name + stored size).

Nested archives are binary entries named ``*.rpf`` whose bytes are another
RPF7 image; they are opened in place (no copying) via the parent file handle.
"""

from __future__ import annotations

import os
import struct
import zlib
from dataclasses import dataclass, field
from pathlib import Path
from typing import BinaryIO, Iterator

from .keys import ENC_AES, ENC_NG, ENC_NONE, ENC_OPEN, GameKeys

RPF7_MAGIC = 0x52504637
RSC7_MAGIC = 0x37435352
DIR_MARKER = 0x7FFFFF00
BLOCK = 512


class RpfError(Exception):
    pass


def resource_size_from_flags(flags: int) -> int:
    """Page-size bitfield -> byte size (system or graphics segment)."""
    s0 = ((flags >> 27) & 0x1) << 0
    s1 = ((flags >> 26) & 0x1) << 1
    s2 = ((flags >> 25) & 0x1) << 2
    s3 = ((flags >> 24) & 0x1) << 3
    s4 = ((flags >> 17) & 0x7F) << 4
    s5 = ((flags >> 11) & 0x3F) << 5
    s6 = ((flags >> 7) & 0xF) << 6
    s7 = ((flags >> 5) & 0x3) << 7
    s8 = ((flags >> 4) & 0x1) << 8
    base = 0x200 << (flags & 0xF)
    return base * (s0 + s1 + s2 + s3 + s4 + s5 + s6 + s7 + s8)


def resource_version(sys_flags: int, gfx_flags: int) -> int:
    return (((sys_flags >> 28) & 0xF) << 4) | ((gfx_flags >> 28) & 0xF)


@dataclass
class Entry:
    index: int
    name: str
    parent: int  # index of the parent directory entry (-1 for root)

    @property
    def name_lower(self) -> str:
        return self.name.lower()

    @property
    def ext(self) -> str:
        n = self.name.lower()
        i = n.rfind(".")
        return n[i + 1 :] if i >= 0 else ""


@dataclass
class DirEntry(Entry):
    first: int = 0
    count: int = 0


@dataclass
class BinaryEntry(Entry):
    offset: int = 0  # in 512-byte blocks
    size: int = 0  # stored size; 0 = uncompressed
    usize: int = 0
    encrypted: bool = False

    @property
    def stored_size(self) -> int:
        return self.size if self.size else self.usize


@dataclass
class ResourceEntry(Entry):
    offset: int = 0
    size: int = 0  # stored size incl. 16-byte RSC7 header
    sys_flags: int = 0
    gfx_flags: int = 0
    encrypted: bool = False

    @property
    def version(self) -> int:
        return resource_version(self.sys_flags, self.gfx_flags)

    @property
    def system_size(self) -> int:
        return resource_size_from_flags(self.sys_flags)

    @property
    def graphics_size(self) -> int:
        return resource_size_from_flags(self.gfx_flags)

    @property
    def stored_size(self) -> int:
        return self.size


@dataclass
class Resource:
    """A decompressed resource: system pages followed by graphics pages."""

    name: str
    version: int
    sys_flags: int
    gfx_flags: int
    data: bytes
    prefix: int = 16  # bytes before the deflate stream in the stored entry

    @property
    def system_size(self) -> int:
        return resource_size_from_flags(self.sys_flags)

    @property
    def graphics_size(self) -> int:
        return resource_size_from_flags(self.gfx_flags)

    @property
    def system(self) -> memoryview:
        return memoryview(self.data)[: self.system_size]

    @property
    def graphics(self) -> memoryview:
        s = self.system_size
        return memoryview(self.data)[s : s + self.graphics_size]


# Bytes stored before a resource's deflate stream: 16 everywhere except
# a handful of archives that use 24 (FORMATS.md).
RESOURCE_PREFIXES = (16, 24)


def inflate_resource(stored: bytes, want: int, decrypt=None) -> tuple[bytes, int]:
    """Inflates a stored resource entry -> (system+graphics bytes, prefix).

    The raw-deflate stream starts after a 16-byte prefix in almost every
    entry. Six archives (FORMATS.md, "24-byte resource prefix") use a
    24-byte prefix; that variant is accepted only when the stream inflates
    to exactly ``want`` bytes (the size from the entry's page flags) and ends
    exactly at the end of the stored data. Raises ``zlib.error`` (from the
    16-byte attempt) when no variant works.
    """
    first_error: zlib.error | None = None
    for skip in RESOURCE_PREFIXES:
        body = stored[skip:]
        if decrypt is not None:
            body = decrypt(body)
        d = zlib.decompressobj(-15)
        try:
            data = d.decompress(body) + d.flush()
        except zlib.error as ex:
            first_error = first_error or ex
            continue
        if skip != RESOURCE_PREFIXES[0] and not (d.eof and not d.unused_data and len(data) == want):
            continue
        return data, skip
    raise first_error or zlib.error("no resource prefix variant inflates")


def inflate_raw(data: bytes) -> bytes:
    d = zlib.decompressobj(-15)
    out = d.decompress(data)
    out += d.flush()
    return out


class _Source:
    """Shared, seekable file handle used by an archive and all its nested ones."""

    def __init__(self, path: Path) -> None:
        self.path = path
        self.f: BinaryIO = open(path, "rb")
        self.refs = 0

    def read(self, offset: int, n: int) -> bytes:
        self.f.seek(offset)
        b = self.f.read(n)
        if len(b) != n:
            raise RpfError(f"short read at {offset}+{n} in {self.path}")
        return b

    def close(self) -> None:
        self.f.close()


class RpfArchive:
    def __init__(
        self,
        source: _Source,
        base: int,
        size: int,
        name: str,
        path: str,
        keys: GameKeys | None,
        parent: "RpfArchive | None" = None,
    ) -> None:
        self.source = source
        self.base = base
        self.size = size
        self.name = name
        self.path = path
        self.keys = keys
        self.parent = parent
        self.entries: list[Entry] = []
        self.encryption = ENC_NONE
        self._paths: dict[int, str] = {}
        self._read_header()

    # -- construction -------------------------------------------------------
    @classmethod
    def open(cls, path: str | os.PathLike, keys: GameKeys | None, display_path: str | None = None) -> "RpfArchive":
        p = Path(path)
        src = _Source(p)
        try:
            return cls(src, 0, p.stat().st_size, p.name, display_path or p.name, keys)
        except Exception:
            src.close()
            raise

    @classmethod
    def from_bytes(cls, data: bytes, name: str, keys: GameKeys | None) -> "RpfArchive":
        """Opens an in-memory archive (used by tests)."""
        import io

        src = _Source.__new__(_Source)
        src.path = Path(name)
        src.f = io.BytesIO(data)  # type: ignore[assignment]
        src.refs = 0
        return cls(src, 0, len(data), name, name, keys)

    def close(self) -> None:
        if self.parent is None:
            self.source.close()

    def __enter__(self) -> "RpfArchive":
        return self

    def __exit__(self, *exc) -> None:
        self.close()

    # -- header -------------------------------------------------------------
    def _decrypt(self, mode: int, data: bytes, name: str, length: int) -> bytes:
        if mode in (ENC_NONE, ENC_OPEN):
            return data
        if self.keys is None:
            raise RpfError(f"{self.path}: encrypted (0x{mode:08X}) but no keys loaded")
        return self.keys.decrypt(mode, data, name, length)

    def _read_header(self) -> None:
        hdr = self.source.read(self.base, 16)
        magic, count, names_len, enc = struct.unpack("<4I", hdr)
        if magic != RPF7_MAGIC:
            raise RpfError(f"{self.path}: not an RPF7 archive (magic 0x{magic:08X})")
        if count == 0 or 16 + count * 16 + names_len > self.size:
            raise RpfError(f"{self.path}: bad header (entries={count}, names={names_len})")
        self.encryption = enc
        raw = self.source.read(self.base + 16, count * 16 + names_len)
        ent = raw[: count * 16]
        names = raw[count * 16 :]
        if enc not in (ENC_NONE, ENC_OPEN, ENC_AES, ENC_NG):
            enc = ENC_NG  # unknown values behave as NG
        ent = self._decrypt(enc, ent, self.name, self.size)
        names = self._decrypt(enc, names, self.name, self.size)

        def name_at(off: int) -> str:
            end = names.find(b"\0", off)
            if end < 0:
                end = len(names)
            return names[off:end].decode("latin-1")

        entries: list[Entry] = []
        for i in range(count):
            a, b, c, d = struct.unpack_from("<4I", ent, i * 16)
            if b == DIR_MARKER:
                e: Entry = DirEntry(i, name_at(a), -1, first=c, count=d)
            else:
                q = a | (b << 32)
                name_off = q & 0xFFFF
                fsize = (q >> 16) & 0xFFFFFF
                foff = (q >> 40) & 0xFFFFFF
                if (b & 0x80000000) == 0:
                    if d not in (0, 1):
                        raise RpfError(f"{self.path}: bad binary entry {i} (enc={d})")
                    e = BinaryEntry(i, name_at(name_off), -1, offset=foff, size=fsize, usize=c, encrypted=bool(d))
                else:
                    e = ResourceEntry(i, name_at(name_off), -1, offset=foff & 0x7FFFFF, size=fsize, sys_flags=c, gfx_flags=d)
                    if fsize == 0xFFFFFF:
                        h = self.source.read(self.base + e.offset * BLOCK, 16)
                        e.size = h[7] | (h[14] << 8) | (h[5] << 16) | (h[2] << 24)
                    e.encrypted = e.name.lower().endswith(".ysc") and enc in (ENC_AES, ENC_NG)
            entries.append(e)
        if not isinstance(entries[0], DirEntry):
            raise RpfError(f"{self.path}: root entry is not a directory (wrong key?)")
        # parent links + bounds checks
        for e in entries:
            if isinstance(e, DirEntry):
                if e.first + e.count > count:
                    raise RpfError(f"{self.path}: directory {e.index} out of range")
                for j in range(e.first, e.first + e.count):
                    entries[j].parent = e.index
            elif isinstance(e, (BinaryEntry, ResourceEntry)):
                if e.offset * BLOCK + e.stored_size > self.size:
                    raise RpfError(f"{self.path}: entry {e.name} beyond archive end")
        self.entries = entries

    # -- navigation ---------------------------------------------------------
    def entry_path(self, e: Entry) -> str:
        p = self._paths.get(e.index)
        if p is None:
            parts = []
            cur: Entry | None = e
            while cur is not None and cur.parent >= 0:
                parts.append(cur.name)
                cur = self.entries[cur.parent]
            p = "/".join(reversed(parts))
            self._paths[e.index] = p
        return p

    def files(self) -> Iterator[BinaryEntry | ResourceEntry]:
        for e in self.entries:
            if isinstance(e, (BinaryEntry, ResourceEntry)):
                yield e

    def find(self, path: str) -> Entry | None:
        want = path.replace("\\", "/").lower().strip("/")
        for e in self.entries:
            if self.entry_path(e).lower() == want:
                return e
        return None

    # -- data ---------------------------------------------------------------
    def read_stored(self, e: BinaryEntry | ResourceEntry) -> bytes:
        return self.source.read(self.base + e.offset * BLOCK, e.stored_size)

    def read_binary(self, e: BinaryEntry) -> bytes:
        data = self.read_stored(e)
        if e.encrypted:
            mode = ENC_AES if self.encryption == ENC_AES else ENC_NG
            data = self._decrypt(mode, data, e.name, e.usize)
        if e.size:
            data = inflate_raw(data)
        return data

    def read_resource(self, e: ResourceEntry) -> Resource:
        stored = self.read_stored(e)
        decrypt = None
        if e.encrypted:
            mode = ENC_AES if self.encryption == ENC_AES else ENC_NG
            decrypt = lambda b: self._decrypt(mode, b, e.name, e.size)  # noqa: E731
        try:
            data, skip = inflate_resource(stored, e.system_size + e.graphics_size, decrypt)
        except zlib.error as ex:
            raise RpfError(f"{self.path}/{self.entry_path(e)}: inflate failed: {ex}") from ex
        # The entry's page flags are authoritative (the stored prefix is not
        # a plain RSC7 header on this build).
        sys_f, gfx_f = e.sys_flags, e.gfx_flags
        return Resource(e.name, resource_version(sys_f, gfx_f), sys_f, gfx_f, data, prefix=skip)

    def read(self, e: BinaryEntry | ResourceEntry) -> bytes | Resource:
        return self.read_resource(e) if isinstance(e, ResourceEntry) else self.read_binary(e)

    def open_nested(self, e: BinaryEntry) -> "RpfArchive":
        size = e.stored_size
        return RpfArchive(
            self.source,
            self.base + e.offset * BLOCK,
            size,
            e.name,
            f"{self.path}/{self.entry_path(e)}",
            self.keys,
            parent=self,
        )

    def nested(self) -> Iterator[BinaryEntry]:
        for e in self.files():
            if isinstance(e, BinaryEntry) and e.name.lower().endswith(".rpf"):
                yield e


def walk(archive: RpfArchive, on_error=None) -> Iterator[RpfArchive]:
    """Yields the archive and, depth-first, every nested archive inside it."""
    yield archive
    for e in list(archive.nested()):
        try:
            sub = archive.open_nested(e)
        except Exception as ex:  # noqa: BLE001
            if on_error is None:
                raise
            on_error(f"{archive.path}/{archive.entry_path(e)}", ex)
            continue
        yield from walk(sub, on_error)


def find_install_rpfs(root: Path) -> list[Path]:
    """Every *.rpf file on disk under the install, sorted."""
    out: list[Path] = []
    for dp, _dn, fn in os.walk(root):
        for f in fn:
            if f.lower().endswith(".rpf"):
                out.append(Path(dp) / f)
    out.sort(key=lambda p: str(p).lower())
    return out
