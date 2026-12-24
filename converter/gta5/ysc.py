"""YSC script programs (GTA V PC, RSC7 resource version 10).

A ``.ysc`` entry is an RSC7 resource (encrypted inside RPF archives, see
rpf.py) holding one compiled script program (``scrProgram``). The layout
below comes from public documentation: the GTAMods wiki "Script Container"
page, the public GTA V script decompiler projects and CodeWalker's public
source (read to learn the layout, reimplemented here; see FORMATS.md
"Scripts"). No code copied.

Header (system page offset 0, 64-bit pointers, ``0x5xxxxxxx`` virtual):

    0x00 u64  pgBase vtable placeholder      0x08 u64  page map
    0x10 ptr  code page table (u64[] -> 0x4000-byte code pages)
    0x18 u32  globals signature              0x1C u32  code length
    0x20 u32  argument count                 0x24 u32  static count
    0x28 u32  global count | block << 18     0x2C u32  native count
    0x30 ptr  static values (u64[static count])
    0x38 ptr  global page table (u64[] -> 0x4000-byte pages of u64)
    0x40 ptr  natives (u64[native count], rotated, see below)
    0x48 u64  0                              0x50 u64  0
    0x58 u32  name hash (joaat)              0x5C u32  reference count
    0x60 ptr  script name (C string)
    0x68 ptr  string page table (u64[] -> 0x4000-byte string pages)
    0x70 u32  string heap size               0x74 u32  0
    0x78 u64  0

Natives: entry ``i`` is the 64-bit native hash rotated right by
``(code_length + i) & 63`` bits; rotating left restores it. The hashes are
the ones the game build registers, which change from build to build; see
``ysc_natives.py`` for how they are named.

Code, strings and globals are split into 0x4000-byte pages. Instructions
never straddle a code page (the compiler pads with NOPs).
"""

from __future__ import annotations

import struct
from dataclasses import dataclass, field

from .rsc7 import ResourceError, ResourceReader

PAGE = 0x4000  # code and string pages, in bytes
GLOBAL_PAGE = 0x4000  # global pages, in 8-byte entries (0x20000 bytes)
M64 = (1 << 64) - 1


class YscError(Exception):
    pass


def rotl64(v: int, n: int) -> int:
    n &= 63
    return ((v << n) | (v >> (64 - n))) & M64 if n else v


def rotr64(v: int, n: int) -> int:
    n &= 63
    return ((v >> n) | (v << (64 - n))) & M64 if n else v


@dataclass
class ScriptProgram:
    name: str
    name_hash: int
    globals_signature: int
    code: bytes
    arg_count: int
    statics: list[int]
    natives: list[int]  # un-rotated native hashes, by native-table index
    strings: bytes
    global_block: int = 0
    globals: list[int] = field(default_factory=list)  # values of the block this program defines
    ref_count: int = 0

    @property
    def code_length(self) -> int:
        return len(self.code)

    def string_at(self, index: int) -> bytes:
        """The NUL-terminated string at a string-heap offset."""
        if not 0 <= index < len(self.strings):
            raise YscError(f"{self.name}: string offset {index} outside heap of {len(self.strings)}")
        end = self.strings.find(b"\0", index)
        return self.strings[index : end if end >= 0 else len(self.strings)]


def _pages(rr: ResourceReader, table: int, total: int, page: int = PAGE) -> bytes:
    """Concatenates ``total`` bytes from a table of ``page``-byte page pointers."""
    out = bytearray()
    n = (total + page - 1) // page
    for i in range(n):
        p = rr.u64(table + 8 * i)
        size = min(page, total - i * page)
        out += rr.bytes_at(p, size) if p else bytes(size)  # null page = zero-filled
    return bytes(out)


def parse_ysc(data: bytes | memoryview, name: str = "") -> ScriptProgram:
    """Parses a decompressed YSC resource (system pages)."""
    rr = ResourceReader(bytes(data), b"", name)
    try:
        (code_tab,) = rr.unpack("<Q", 0x50000010)
        sig, code_len, argc, nstatic, nglobal, nnative = rr.unpack("<6I", 0x50000018)
        statics_p, globals_p, natives_p = rr.unpack("<3Q", 0x50000030)
        name_hash, refc = rr.unpack("<2I", 0x50000058)
        name_p, strings_p = rr.unpack("<2Q", 0x50000060)
        (strings_size,) = rr.unpack("<I", 0x50000070)
        code = _pages(rr, code_tab, code_len) if code_len else b""
        statics = [int(v) for v in rr.array(statics_p, "<u8", nstatic)] if nstatic else []
        raw = [int(v) for v in rr.array(natives_p, "<u8", nnative)] if nnative else []
        natives = [rotl64(v, code_len + i) for i, v in enumerate(raw)]
        strings = _pages(rr, strings_p, strings_size) if strings_size else b""
        gblock, gcount = nglobal >> 18, nglobal & 0x3FFFF
        gvals: list[int] = []
        if gcount and globals_p:
            gbytes = _pages(rr, globals_p, gcount * 8, GLOBAL_PAGE * 8)
            gvals = list(struct.unpack(f"<{gcount}Q", gbytes))
        sname = rr.string(name_p) if name_p else name
    except ResourceError as ex:
        raise YscError(f"{name}: {ex}") from ex
    if argc > nstatic:
        raise YscError(f"{name}: {argc} arguments but only {nstatic} statics")
    return ScriptProgram(sname, name_hash, sig, code, argc, statics, natives, strings, gblock, gvals, refc)


def build_ysc(prog: ScriptProgram) -> bytes:
    """Assembles a ScriptProgram back into YSC system pages (test fixtures).

    The inverse of :func:`parse_ysc`; used to make synthetic scripts so the
    tests never need game data.
    """
    blobs: list[tuple[int, bytes]] = []
    pos = 0x80

    def place(b: bytes, align: int = 16) -> int:
        nonlocal pos
        pos = (pos + align - 1) // align * align
        at = pos
        blobs.append((at, b))
        pos += len(b)
        return 0x50000000 + at

    def paged(b: bytes) -> int:
        ptrs = []
        for i in range(0, max(len(b), 1), PAGE):
            chunk = b[i : i + PAGE]
            if not chunk:
                break
            ptrs.append(place(chunk))
        return place(struct.pack(f"<{len(ptrs)}Q", *ptrs)) if ptrs else 0

    code_tab = paged(prog.code)
    statics_p = place(struct.pack(f"<{len(prog.statics)}Q", *[v & M64 for v in prog.statics])) if prog.statics else 0
    gl = b"".join(struct.pack("<Q", v & M64) for v in prog.globals)
    globals_p = 0
    if gl:
        gptrs = [place(gl[i : i + GLOBAL_PAGE * 8]) for i in range(0, len(gl), GLOBAL_PAGE * 8)]
        globals_p = place(struct.pack(f"<{len(gptrs)}Q", *gptrs))
    nat = [rotr64(h, len(prog.code) + i) for i, h in enumerate(prog.natives)]
    natives_p = place(struct.pack(f"<{len(nat)}Q", *nat)) if nat else 0
    name_p = place(prog.name.encode("latin-1") + b"\0")
    strings_p = paged(prog.strings) if prog.strings else 0
    out = bytearray((pos + PAGE - 1) // PAGE * PAGE)
    for at, b in blobs:
        out[at : at + len(b)] = b
    nglobal = (prog.global_block << 18) | len(prog.globals)
    struct.pack_into("<QQQ", out, 0, 0, 0, code_tab)
    struct.pack_into(
        "<6I", out, 0x18, prog.globals_signature, len(prog.code), prog.arg_count, len(prog.statics), nglobal, len(prog.natives)
    )
    struct.pack_into("<3Q", out, 0x30, statics_p, globals_p, natives_p)
    struct.pack_into("<2I", out, 0x58, prog.name_hash, prog.ref_count)
    struct.pack_into("<2Q", out, 0x60, name_p, strings_p)
    struct.pack_into("<I", out, 0x70, len(prog.strings))
    return bytes(out)
