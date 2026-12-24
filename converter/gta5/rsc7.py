"""Shared RSC7 resource layer: virtual pointers and the pgBase/datBase shapes.

A decompressed resource (``rpf.Resource``) is the system pages followed by
the graphics pages. Structures inside it point at each other with 64-bit
virtual addresses:

* ``0x5xxxxxxx`` -> offset into the system pages (CPU structures),
* ``0x6xxxxxxx`` -> offset into the graphics pages (vertex/index/texel data),
* ``0`` -> null.

The pages of each segment are laid out back to back in the decompressed
stream in virtual-address order, so an offset is just ``p & 0x0FFFFFFF``.

Common shapes (little-endian, 64-bit PC layout):

* ``datBase``: ``u32 vtable, u32 1`` (the vtable value is a runtime address
  placeholder in files; we ignore it),
* ``pgBase`` (every resource root): datBase + ``u64 pages_info`` (0x10 bytes),
* ``atArray<T*>`` / ``pgObjectArray``: ``u64 ptr, u16 count, u16 capacity,
  u32 pad`` (0x10 bytes),
* ``atArray<T>`` with inline elements: same header, ``ptr`` to the elements.

Format knowledge: CodeWalker's public ``ResourceData.cs`` / ``ResourceBaseTypes.cs``
(see FORMATS.md). Reimplemented, no code copied.
"""

from __future__ import annotations

import struct
from dataclasses import dataclass

import numpy as np

from .rpf import Resource

SYS_BASE = 0x50000000
GFX_BASE = 0x60000000


class ResourceError(Exception):
    pass


@dataclass
class ListRef:
    """``atArray``-style header: pointer + count + capacity."""

    ptr: int
    count: int
    capacity: int


class ResourceReader:
    """Random access into one decompressed resource by virtual pointer."""

    def __init__(self, system: bytes | memoryview, graphics: bytes | memoryview = b"", name: str = "") -> None:
        self.sys_size = len(system)
        self.gfx_size = len(graphics)
        if isinstance(system, memoryview) and isinstance(graphics, memoryview) and graphics.obj is system.obj:
            # Resource.system/.graphics are views of one buffer: avoid a copy.
            self.mem = bytes(system.obj) if not isinstance(system.obj, bytes) else system.obj
        else:
            self.mem = bytes(system) + bytes(graphics)
        if len(self.mem) < self.sys_size + self.gfx_size:
            raise ResourceError(f"{name}: data shorter than its page flags ({len(self.mem)} < {self.sys_size + self.gfx_size})")
        self.name = name

    @classmethod
    def of(cls, res: Resource) -> "ResourceReader":
        ss, gs = res.system_size, res.graphics_size
        if len(res.data) < ss + gs:
            raise ResourceError(f"{res.name}: inflated {len(res.data)} bytes, page flags say {ss + gs}")
        return cls(res.system, res.graphics, res.name)

    # -- pointers -----------------------------------------------------------
    def offset(self, p: int, length: int = 1) -> int:
        """Virtual pointer -> offset into ``mem``; raises if out of range."""
        seg = p >> 28
        o = p & 0x0FFFFFFF
        if seg == 5:
            base, size, what = 0, self.sys_size, "system"
        elif seg == 6:
            base, size, what = self.sys_size, self.gfx_size, "graphics"
        else:
            raise ResourceError(f"0x{p:X} is not a resource pointer")
        if (p >> 32) != 0 or o + max(length, 0) > size:
            raise ResourceError(f"pointer 0x{p:X} (+{length}) beyond {what} pages ({size} bytes)")
        return base + o

    def valid(self, p: int, length: int = 1) -> bool:
        try:
            self.offset(p, length)
            return True
        except ResourceError:
            return False

    @staticmethod
    def is_system(p: int) -> bool:
        return (p >> 28) == 5

    @staticmethod
    def is_graphics(p: int) -> bool:
        return (p >> 28) == 6

    # -- primitive reads ----------------------------------------------------
    def unpack(self, fmt: str, p: int, extra: int = 0) -> tuple:
        o = self.offset(p, struct.calcsize(fmt)) if p else -1
        if o < 0:
            raise ResourceError("null pointer dereference")
        return struct.unpack_from(fmt, self.mem, o + extra)

    def u8(self, p: int) -> int:
        return self.unpack("<B", p)[0]

    def u16(self, p: int) -> int:
        return self.unpack("<H", p)[0]

    def u32(self, p: int) -> int:
        return self.unpack("<I", p)[0]

    def u64(self, p: int) -> int:
        return self.unpack("<Q", p)[0]

    def f32(self, p: int) -> float:
        return self.unpack("<f", p)[0]

    def vec3(self, p: int) -> tuple[float, float, float]:
        return self.unpack("<3f", p)

    def vec4(self, p: int) -> tuple[float, float, float, float]:
        return self.unpack("<4f", p)

    def bytes_at(self, p: int, n: int) -> bytes:
        if n <= 0:
            return b""
        o = self.offset(p, n)
        return self.mem[o : o + n]

    def view(self, p: int, n: int) -> memoryview:
        o = self.offset(p, n)
        return memoryview(self.mem)[o : o + n]

    def array(self, p: int, dtype, count: int) -> np.ndarray:
        dt = np.dtype(dtype)
        n = dt.itemsize * count
        if count == 0:
            return np.zeros(0, dtype=dt)
        o = self.offset(p, n)
        return np.frombuffer(self.mem, dtype=dt, count=count, offset=o)

    def string(self, p: int, limit: int = 1024) -> str:
        if p == 0:
            return ""
        o = self.offset(p)
        end = self.mem.find(b"\0", o, o + limit)
        if end < 0:
            raise ResourceError(f"unterminated string at 0x{p:X}")
        return self.mem[o:end].decode("latin-1")

    # -- container headers --------------------------------------------------
    def list_ref(self, p: int) -> ListRef:
        """Reads an ``atArray`` header (u64 ptr, u16 count, u16 capacity)."""
        ptr, cnt, cap = self.unpack("<QHH", p)
        return ListRef(ptr, cnt, cap)

    def pointer_list(self, lr: ListRef) -> list[int]:
        """The element pointers of an ``atArray<T*>`` (nulls kept as 0)."""
        if lr.count == 0 or lr.ptr == 0:
            return []
        return [int(x) for x in self.array(lr.ptr, "<u8", lr.count)]


ROOT = SYS_BASE  # the resource root structure always sits at system offset 0
