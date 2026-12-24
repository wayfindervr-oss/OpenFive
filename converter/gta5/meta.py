"""Readers for GTA V's two binary metadata containers.

* **RSC7 "meta"** (``Meta``): a resource (version 2) whose system segment
  holds a self-describing header: structure infos (type name hash, size and
  per-field name hash/offset/type), enum infos, and a list of data blocks
  (type name hash + bytes). Pointers inside the data are ``block_id`` (1-based,
  low 12 bits) and ``offset`` (next 20 bits). Little-endian. Large arrays may
  continue across consecutive blocks of the same type.

* **PSO** (``Pso``): a chunked big-endian file (``PSIN`` data, ``PMAP`` block
  map, ``PSCH`` schema, ``STRF``/``STRS``/``STRE`` strings, ``PSIG``,
  ``CHKS``) with the same pointer encoding into PMAP blocks.

Both readers decode structures generically from the schema embedded in the
file, so the YTYP/YMAP layers just ask for named fields. Field and type
names are hashed case-sensitively with joaat (``meta_hash``).

Format knowledge: CodeWalker's public Meta.cs / MetaTypes.cs / MetaXml.cs /
Pso.cs / PsoTypes.cs (see FORMATS.md). This is a reimplementation from that
documented behaviour; no code was copied.
"""

from __future__ import annotations

import struct
from dataclasses import dataclass, field
from typing import Any

from .hashes import meta_hash

# --- known names -----------------------------------------------------------

KNOWN_NAMES = [
    # types
    "CMapData", "CEntityDef", "CMloInstanceDef", "CMapTypes", "CBaseArchetypeDef",
    "CTimeArchetypeDef", "CMloArchetypeDef", "CBlockDesc", "CContainerLodDef",
    "CMloRoomDef", "CMloPortalDef", "CMloEntitySet", "CMloTimeCycleModifier",
    "CCarGen", "CTimeCycleModifier", "CLODLight", "CDistantLODLight", "BoxOccluder",
    "OccludeModel", "rage__fwInstancedMapData", "CCompositeEntityType",
    # CMapData
    "name", "parent", "flags", "contentFlags", "streamingExtentsMin", "streamingExtentsMax",
    "entitiesExtentsMin", "entitiesExtentsMax", "entities", "containerLods", "boxOccluders",
    "occludeModels", "physicsDictionaries", "instancedData", "timeCycleModifiers",
    "carGenerators", "LODLightsSOA", "DistantLODLightsSOA", "block",
    # CEntityDef / CMloInstanceDef
    "archetypeName", "guid", "position", "rotation", "scaleXY", "scaleZ", "parentIndex",
    "lodDist", "childLodDist", "lodLevel", "numChildren", "priorityLevel", "extensions",
    "ambientOcclusionMultiplier", "artificialAmbientOcclusion", "tintValue",
    "groupId", "floorId", "defaultEntitySets", "numExitPortals", "MLOInstflags",
    # CMapTypes / archetypes
    "archetypes", "dependencies", "compositeEntityTypes", "specialAttribute", "bbMin",
    "bbMax", "bsCentre", "bsRadius", "hdTextureDist", "textureDictionary", "clipDictionary",
    "drawableDictionary", "physicsDictionary", "assetType", "assetName", "timeFlags",
    "mloFlags", "rooms", "portals", "entitySets",
    # CBlockDesc
    "version", "exportedBy", "owner", "time",
    # instanced (grass / prop) map data
    "rage__fwGrassInstanceListDef", "rage__fwGrassInstanceListDef__InstanceData",
    "rage__fwPropInstanceListDef", "rage__spdAABB", "ImapLink", "PropInstanceList",
    "GrassInstanceList", "BatchAABB", "ScaleRange", "LodFadeStartDist", "LodInstFadeRange",
    "OrientToTerrain", "InstanceList", "Position", "NormalX", "NormalY", "Color", "Scale",
    "Ao", "Pad", "min", "max",
    # parent texture dictionaries (gtxd) and pack manifests
    "CMapParentTxds", "CTxdRelationship", "txdRelationships", "child",
]

NAMES: dict[int, str] = {meta_hash(n): n for n in KNOWN_NAMES}


def label(h: int) -> str:
    return NAMES.get(h) or f"0x{h:08X}"


# --- RSC7 meta ---------------------------------------------------------------

M_BOOL = 0x01
M_I8, M_U8, M_I16, M_U16, M_I32, M_U32 = 0x10, 0x11, 0x12, 0x13, 0x14, 0x15
M_F32 = 0x21
M_VEC3, M_VEC4 = 0x33, 0x34
M_HASH = 0x4A
M_BYTE_ENUM, M_INT_ENUM, M_INT_FLAGS1, M_SHORT_FLAGS, M_INT_FLAGS2 = 0x60, 0x62, 0x63, 0x64, 0x65
M_ARRAY = 0x52
M_CHARS = 0x40
M_BYTES = 0x50
M_DATA_PTR = 0x59
M_CHAR_PTR = 0x44
M_STRUCT_PTR = 0x07
M_STRUCT = 0x05

ARRAYINFO = 0x100
POINTER_BLOCK = 0x07
STRING_BLOCK = 0x10

_SCALAR = {
    M_BOOL: ("<?", 1),
    M_I8: ("<b", 1),
    M_U8: ("<B", 1),
    M_I16: ("<h", 2),
    M_U16: ("<H", 2),
    M_I32: ("<i", 4),
    M_U32: ("<I", 4),
    M_F32: ("<f", 4),
    M_HASH: ("<I", 4),
    M_BYTE_ENUM: ("<B", 1),
    M_INT_ENUM: ("<i", 4),
    M_INT_FLAGS1: ("<I", 4),
    M_INT_FLAGS2: ("<I", 4),
    M_SHORT_FLAGS: ("<H", 2),
}
# element size (bytes) and block type when stored as an array element
_ARRAY_ELEM = {
    M_U8: 1, M_I8: 1, M_U16: 2, M_I16: 2, M_U32: 4, M_I32: 4, M_F32: 4, M_HASH: 4,
    M_VEC3: 16, M_VEC4: 16, M_BOOL: 1,
}
_ARRAY_BLOCK = {M_VEC3: 0x33}


class MetaError(Exception):
    pass


def split_pointer(p: int) -> tuple[int, int]:
    """(1-based block id, byte offset)."""
    return p & 0xFFF, (p >> 12) & 0xFFFFF


@dataclass
class FieldInfo:
    name_hash: int
    offset: int
    dtype: int
    unk: int = 0
    ref_index: int = -1
    ref_key: int = 0

    @property
    def name(self) -> str:
        return label(self.name_hash)


@dataclass
class StructInfo:
    name_hash: int
    key: int
    size: int
    fields: list[FieldInfo]

    def field(self, name: str) -> FieldInfo | None:
        h = meta_hash(name)
        for f in self.fields:
            if f.name_hash == h:
                return f
        return None


@dataclass
class ArrayRef:
    """A not-yet-resolved array: element type, pointer and count."""

    elem_type: int
    elem_ref: int  # struct name hash for structure elements
    pointer: int
    count: int
    elem_unk: int = 0


@dataclass
class Block:
    name_hash: int
    data: bytes
    in_graphics: bool = False


@dataclass
class StructValue:
    type_hash: int
    values: dict[str, Any] = field(default_factory=dict)
    data: bytes = b""  # the block holding this structure
    offset: int = 0

    @property
    def type_name(self) -> str:
        return label(self.type_hash)

    def __getitem__(self, k: str) -> Any:
        return self.values[k]

    def get(self, k: str, default: Any = None) -> Any:
        return self.values.get(k, default)


class _Container:
    """Shared array/pointer resolution for Meta and Pso."""

    blocks: list[Block]
    structs: dict[int, StructInfo]
    endian: str = "<"
    POINTER_TYPE = POINTER_BLOCK

    def block(self, block_id: int) -> Block | None:
        i = block_id - 1
        if 0 <= i < len(self.blocks):
            return self.blocks[i]
        return None

    def decode(self, type_hash: int, data: bytes, off: int) -> StructValue:
        raise NotImplementedError

    def _span(self, block_id: int, offset: int, item_size: int, count: int, block_type: int | None):
        """Yields (block, offset) for count items, continuing into following
        blocks of the same type when one block runs out."""
        bi = block_id - 1
        out = []
        while len(out) < count:
            if not (0 <= bi < len(self.blocks)):
                raise MetaError(f"array runs past last block ({len(out)}/{count})")
            b = self.blocks[bi]
            if block_type is not None and b.name_hash != block_type and out:
                raise MetaError("array continues into a block of another type")
            n_here = (len(b.data) - offset) // item_size
            take = min(n_here, count - len(out))
            for k in range(take):
                out.append((b, offset + k * item_size))
            offset = 0
            bi += 1
            if take <= 0 and n_here <= 0 and len(out) < count:
                continue
        return out

    def _ptr_targets(self, a: ArrayRef) -> list[tuple[Block, int]]:
        bid, off = split_pointer(a.pointer)
        cells = self._span(bid, off, 8, a.count, None)
        # 8-byte cells; the first u32 (file endianness) is the pointer.
        fmt = self.endian + "I"
        res = []
        for b, o in cells:
            (p,) = struct.unpack_from(fmt, b.data, o)
            tb, to = split_pointer(p)
            blk = self.block(tb)
            if blk is None or to >= len(blk.data):
                raise MetaError(f"bad structure pointer {p:#x}")
            res.append((blk, to))
        return res

    def array(self, a: ArrayRef) -> list[Any]:
        if a.count == 0 or a.pointer == 0:
            return []
        if self._is_ptr_elem(a):
            return [self.decode(b.name_hash, b.data, o) for b, o in self._ptr_targets(a)]
        if self._is_struct_elem(a):
            si = self.structs.get(a.elem_ref)
            if si is None:
                raise MetaError(f"no structure info for {label(a.elem_ref)}")
            bid, off = split_pointer(a.pointer)
            return [self.decode(a.elem_ref, b.data, o) for b, o in self._span(bid, off, si.size, a.count, a.elem_ref)]
        return self._prim_array(a)

    def array_bytes(self, a: ArrayRef, item_size: int) -> bytes:
        """Raw bytes of an inline array (count * item_size), following the
        array across consecutive blocks. Used for bulk numpy decoding."""
        if a.count == 0 or a.pointer == 0:
            return b""
        bid, off = split_pointer(a.pointer)
        bi = bid - 1
        parts: list[bytes] = []
        left = a.count
        while left > 0:
            if not (0 <= bi < len(self.blocks)):
                raise MetaError(f"array runs past last block ({a.count - left}/{a.count})")
            b = self.blocks[bi]
            if parts and b.name_hash != self.blocks[bid - 1].name_hash:
                raise MetaError("array continues into a block of another type")
            n = min(left, max(0, (len(b.data) - off) // item_size))
            parts.append(b.data[off : off + n * item_size])
            left -= n
            off = 0
            bi += 1
        return b"".join(parts)

    def _is_ptr_elem(self, a: ArrayRef) -> bool:
        return a.elem_type == M_STRUCT_PTR

    def _is_struct_elem(self, a: ArrayRef) -> bool:
        return a.elem_type == M_STRUCT

    def _prim_array(self, a: ArrayRef) -> list[Any]:
        size = _ARRAY_ELEM.get(a.elem_type)
        if size is None:
            raise MetaError(f"unsupported array element type 0x{a.elem_type:02X}")
        bid, off = split_pointer(a.pointer)
        res = []
        for b, o in self._span(bid, off, size, a.count, None):
            res.append(self._scalar(a.elem_type, b.data, o))
        return res

    def _scalar(self, dtype: int, data: bytes, off: int) -> Any:
        if dtype in (M_VEC3,):
            return struct.unpack_from(self.endian + "3f", data, off)
        if dtype == M_VEC4:
            return struct.unpack_from(self.endian + "4f", data, off)
        fmt, _ = _SCALAR[dtype]
        return struct.unpack_from(self.endian + fmt[1:], data, off)[0]

    def find_blocks(self, type_name: str) -> list[Block]:
        h = meta_hash(type_name)
        return [b for b in self.blocks if b.name_hash == h]


class Meta(_Container):
    """RSC7 meta resource reader.

    ``system`` is the resource's system segment and ``graphics`` its graphics
    segment. Resource pointers are virtual addresses: ``0x5xxxxxxx`` is an
    offset into the system pages, ``0x6xxxxxxx`` an offset into the graphics
    pages. Most meta files live entirely in system memory, but some data
    blocks (e.g. the grass instance arrays of ``*_grass_*.ymap``) are placed in
    graphics memory because the game hands them to the GPU directly.
    """

    def __init__(self, system: bytes | memoryview, graphics: bytes | memoryview = b"") -> None:
        sysb = bytes(system)
        gfxb = bytes(graphics)
        mem = sysb + gfxb
        self.raw = sysb
        ns = len(sysb)

        def ptr(p: int, length: int = 0) -> int:
            if p == 0:
                return -1
            seg = p >> 28
            o = p & 0x0FFFFFFF
            if seg == 5:
                base, size, what = 0, ns, "system"
            elif seg == 6:
                base, size, what = ns, len(gfxb), "graphics"
            else:
                raise MetaError(f"pointer 0x{p:X} is not a resource pointer")
            if o + max(length, 1) > size:
                raise MetaError(f"pointer 0x{p:X} (+{length}) beyond {what} segment ({size} bytes)")
            return base + o

        if len(sysb) < 0x70:
            raise MetaError("meta header truncated")
        (self.root_block_index,) = struct.unpack_from("<i", sysb, 0x1C)
        si_p, ei_p, db_p, name_p, _enc_p = struct.unpack_from("<5Q", sysb, 0x20)
        si_n, ei_n, db_n = struct.unpack_from("<3h", sysb, 0x48)
        self.structs = {}
        o = ptr(si_p, 32 * si_n)
        for i in range(si_n):
            nh, key, _u8, _uc, ep, size, _u1c, ecount = struct.unpack_from("<4IQiHh", mem, o + i * 32)
            fields = []
            eo = ptr(ep, 16 * ecount) if ecount else -1
            for j in range(ecount):
                fnh, foff, ftype, funk, fref, fkey = struct.unpack_from("<IiBBhI", mem, eo + j * 16)
                fields.append(FieldInfo(fnh, foff, ftype, funk, fref, fkey))
            self.structs[nh] = StructInfo(nh, key, size, fields)
        self.blocks = []
        o = ptr(db_p, 16 * db_n)
        for i in range(db_n):
            nh, ln, dp = struct.unpack_from("<IiQ", mem, o + i * 16)
            do = ptr(dp, ln)
            self.blocks.append(Block(nh, mem[do : do + ln], in_graphics=(dp >> 28) == 6))
        self.name = ""
        if name_p:
            no = ptr(name_p)
            end = mem.find(b"\0", no)
            self.name = mem[no:end].decode("latin-1")

    def root(self) -> StructValue:
        b = self.block(self.root_block_index)
        if b is None:
            raise MetaError("root block missing")
        return self.decode(b.name_hash, b.data, 0)

    def decode(self, type_hash: int, data: bytes, off: int) -> StructValue:
        si = self.structs.get(type_hash)
        if si is None:
            raise MetaError(f"no structure info for {label(type_hash)}")
        sv = StructValue(type_hash, {}, data, off)
        fl = si.fields
        for f in fl:
            if f.name_hash == ARRAYINFO:
                continue
            o = off + f.offset
            t = f.dtype
            if t in _SCALAR or t in (M_VEC3, M_VEC4):
                v: Any = self._scalar(t, data, o)
            elif t == M_ARRAY:
                p, c1, _c2 = struct.unpack_from("<QHH", data, o)
                ai = fl[f.ref_index] if 0 <= f.ref_index < len(fl) else None
                if ai is None:
                    raise MetaError(f"array {f.name} without element info")
                v = ArrayRef(ai.dtype, ai.ref_key, p, c1, ai.unk)
            elif t == M_STRUCT:
                v = self.decode(f.ref_key, data, o)
            elif t == M_CHAR_PTR:
                p, c1, _c2 = struct.unpack_from("<QHH", data, o)
                v = self._string(p, c1)
            elif t == M_CHARS:
                raw = data[o : o + f.ref_key]
                v = raw.split(b"\0", 1)[0].decode("latin-1")
            elif t == M_BYTES:
                # fixed inline array of ref_key elements; element type is the
                # ARRAYINFO field at ref_index (e.g. ushort[3] grass positions)
                ai = fl[f.ref_index] if 0 <= f.ref_index < len(fl) else None
                if ai is not None and ai.name_hash == ARRAYINFO and ai.dtype in _ARRAY_ELEM:
                    esz = _ARRAY_ELEM[ai.dtype]
                    v = [self._scalar(ai.dtype, data, o + k * esz) for k in range(f.ref_key)]
                else:
                    v = bytes(data[o : o + f.ref_key])
            elif t in (M_DATA_PTR, M_STRUCT_PTR):
                (v,) = struct.unpack_from("<Q", data, o)
            else:
                raise MetaError(f"unknown meta field type 0x{t:02X} in {label(type_hash)}.{f.name}")
            sv.values[f.name] = v
        return sv

    def _string(self, p: int, n: int) -> str | None:
        if p == 0 or n == 0:
            return None
        bid, off = split_pointer(p)
        b = self.block(bid)
        if b is None:
            raise MetaError("bad string pointer")
        return b.data[off : off + n].split(b"\0", 1)[0].decode("latin-1")


# --- PSO ---------------------------------------------------------------------

P_BOOL, P_I8, P_U8, P_I16, P_U16, P_I32, P_U32, P_F32 = range(8)
P_VEC2, P_VEC3, P_VEC4, P_STRING, P_STRUCT, P_ARRAY, P_ENUM, P_FLAGS, P_MAP = range(8, 17)
P_VEC3A, P_VEC4A = 0x14, 0x15
P_HFLOAT, P_LONG = 0x1E, 0x20
_H_KEY, _H_ITEM = meta_hash("Key"), meta_hash("Item")

PSO_MAGIC = 0x5053494E  # "PSIN"


@dataclass
class PsoField(FieldInfo):
    pass


class Pso(_Container):
    """Big-endian PSO reader (``PSIN`` files)."""

    endian = ">"

    def __init__(self, data: bytes) -> None:
        self.raw = data
        self.psin = b""
        self.map_root = 0
        self.blocks = []
        self.structs = {}
        self.enums: dict[int, dict[int, int]] = {}
        self.strings: list[str] = []
        pos = 0
        while pos + 8 <= len(data):
            ident, ln = struct.unpack_from(">Ii", data, pos)
            if ln < 8 or pos + ln > len(data):
                raise MetaError(f"bad PSO section at {pos}")
            sec = data[pos : pos + ln]
            if ident == PSO_MAGIC:
                self.psin = sec
            elif ident == 0x504D4150:  # PMAP
                self._read_pmap(sec)
            elif ident == 0x50534348:  # PSCH
                self._read_psch(sec)
            elif ident in (0x53545246, 0x53545253):  # STRF / STRS
                self.strings += [s.decode("latin-1") for s in sec[8:].split(b"\0") if s]
            pos += ln
        if not self.psin:
            raise MetaError("PSO without PSIN section")
        # materialise block bytes
        self.blocks = [Block(h, self.psin[o : o + n]) for (h, o, n) in self._map]

    def _read_pmap(self, sec: bytes) -> None:
        root, count, _u = struct.unpack_from(">ihh", sec, 8)
        p = 16
        if count <= 0:
            count, = struct.unpack_from(">h", sec, 16)
            p = 24
        self.map_root = root
        self._map = []
        for i in range(count):
            nh, off, _u8, ln = struct.unpack_from(">IiiI", sec, p + i * 16)
            self._map.append((nh, off, ln))

    def _read_psch(self, sec: bytes) -> None:
        (count,) = struct.unpack_from(">I", sec, 8)
        idx = [struct.unpack_from(">Ii", sec, 12 + i * 8) for i in range(count)]
        for nh, off in idx:
            (x,) = struct.unpack_from(">I", sec, off)
            kind = x >> 24
            if kind == 0:
                ecount = x & 0xFFFF
                (size, _unk) = struct.unpack_from(">iI", sec, off + 4)
                fields = []
                for j in range(ecount):
                    fnh, ft, fu, foff, fref = struct.unpack_from(">IBBHI", sec, off + 12 + j * 12)
                    fields.append(FieldInfo(fnh, foff, ft, fu, -1, fref))
                self.structs[nh] = StructInfo(nh, 0, size, fields)
            elif kind == 1:
                ecount = x & 0xFFFFFF
                vals = {}
                for j in range(ecount):
                    enh, ek = struct.unpack_from(">Ii", sec, off + 4 + j * 8)
                    vals[ek] = enh
                self.enums[nh] = vals
            else:
                raise MetaError(f"unknown PSO schema entry kind {kind}")

    def root(self) -> StructValue:
        b = self.block(self.map_root)
        if b is None:
            raise MetaError("PSO root block missing")
        return self.decode(b.name_hash, b.data, 0)

    def decode(self, type_hash: int, data: bytes, off: int) -> StructValue:
        si = self.structs.get(type_hash)
        if si is None:
            raise MetaError(f"no PSO schema for {label(type_hash)}")
        sv = StructValue(type_hash, {}, data, off)
        fl = si.fields
        for f in fl:
            if f.name_hash == ARRAYINFO:
                continue
            o = off + f.offset
            sv.values[f.name] = self._field(f, fl, data, o)
        return sv

    def _field(self, f: FieldInfo, fl: list[FieldInfo], data: bytes, o: int) -> Any:
        t, u = f.dtype, f.unk
        e = ">"
        if t == P_BOOL:
            return data[o] != 0
        if t == P_I8:
            return struct.unpack_from(">b", data, o)[0]
        if t == P_U8:
            return data[o]
        if t == P_I16:
            return struct.unpack_from(">h", data, o)[0]
        if t == P_U16:
            return struct.unpack_from(">H", data, o)[0]
        if t == P_I32:
            return struct.unpack_from(">i", data, o)[0]
        if t == P_U32:
            return struct.unpack_from(">I", data, o)[0]
        if t == P_F32:
            return struct.unpack_from(">f", data, o)[0]
        if t == P_VEC2:
            return struct.unpack_from(">2f", data, o)
        if t in (P_VEC3, P_VEC3A):
            return struct.unpack_from(">3f", data, o)
        if t in (P_VEC4, P_VEC4A):
            return struct.unpack_from(">4f", data, o)
        if t == P_HFLOAT:
            return struct.unpack_from(">e", data, o)[0]
        if t == P_LONG:
            return struct.unpack_from(">q", data, o)[0]
        if t == P_ENUM:
            if u == 2:
                return struct.unpack_from(">h", data, o)[0]
            if u == 1:
                return data[o]
            return struct.unpack_from(">i", data, o)[0]
        if t == P_FLAGS:
            if u in (1, 2):
                return struct.unpack_from(">H", data, o)[0]
            return struct.unpack_from(">I", data, o)[0]
        if t == P_STRING:
            # 0: inline char[ref >> 16]; 1/2/3: u32 pointer, u32 unused,
            # u16 length, u16 capacity; 7/8: u32 hash
            if u in (7, 8):
                return struct.unpack_from(">I", data, o)[0]
            if u == 0:
                n = (f.ref_key >> 16) & 0xFFFF
                return data[o : o + n].split(b"\0", 1)[0].decode("latin-1")
            (p,) = struct.unpack_from(">I", data, o)
            if p == 0:
                return None
            bid, bo = split_pointer(p)
            b = self.block(bid)
            if b is None:
                return None
            end = b.data.find(b"\0", bo)
            return b.data[bo : end if end >= 0 else len(b.data)].decode("latin-1")
        if t == P_STRUCT:
            if u == 3:  # pointer to structure
                (p,) = struct.unpack_from(">I", data, o)
                if p == 0:
                    return None
                bid, bo = split_pointer(p)
                b = self.block(bid)
                return self.decode(b.name_hash, b.data, bo) if b else None
            return self.decode(f.ref_key, data, o)
        if t == P_ARRAY:
            ai = fl[(f.ref_key & 0xFFFF)] if (f.ref_key & 0xFFFF) < len(fl) else None
            if ai is None:
                raise MetaError("PSO array without element info")
            if u == 4:  # fixed inline array, count in ref_key >> 16
                n = (f.ref_key >> 16) & 0xFFFF
                esz = self._elem_size(ai)
                return [self._field(ai, fl, data, o + k * esz) for k in range(n)]
            if u == 1:
                # atFixedArray: capacity (ref_key >> 16) elements inline, then a u32 count of the used ones
                # (carcols.ymt sirenSettings.sirens: 20 x 112 bytes + count at +2240 in a 2248-byte field span,
                # the struct's size 2376 = offset 128 + 2248)
                n = (f.ref_key >> 16) & 0xFFFF
                esz = self._elem_size(ai)
                (used,) = struct.unpack_from(">I", data, o + n * esz)
                return [self._field(ai, fl, data, o + k * esz) for k in range(min(used, n))]
            # u32 pointer, u32 unused, u16 count, u16 capacity
            (p,) = struct.unpack_from(">I", data, o)
            (c,) = struct.unpack_from(">H", data, o + 8)
            return ArrayRef(ai.dtype, ai.ref_key, p, c, ai.unk)
        if t == P_MAP:
            return self._map_field(data, o)
        raise MetaError(f"unknown PSO field type 0x{t:02X} ({f.name})")

    def _map_field(self, data: bytes, o: int) -> dict:
        """PSO map (``atBinaryMap``, subtype 1): at +8 an array header (u32
        pointer, u32, u16 count, u16 capacity) to ``count`` entry structures
        of the entry block's type, each with a ``Key`` (string / hash) and an
        ``Item`` (structure pointer, embedded structure or string) field.
        Returns {key: item}. Layout from CodeWalker's public MetaXml.cs
        (``WriteMapNode``), checked on clip_sets.ymt."""
        (p,) = struct.unpack_from(">I", data, o + 8)
        (c,) = struct.unpack_from(">H", data, o + 16)
        if p == 0 or c == 0:
            return {}
        bid, bo = split_pointer(p)
        b = self.block(bid)
        if b is None:
            raise MetaError(f"map entries in missing block {bid}")
        si = self.structs.get(b.name_hash)
        if si is None:
            raise MetaError(f"no schema for map entry {label(b.name_hash)}")
        kf = next((x for x in si.fields if x.name_hash == _H_KEY), None)
        itf = next((x for x in si.fields if x.name_hash == _H_ITEM), None)
        if kf is None or itf is None:
            raise MetaError("map entry without Key / Item")
        if bo >= len(b.data):
            bo >>= 8
        out = {}
        for n in range(c):
            so = bo + n * si.size
            if so + si.size > len(b.data):
                raise MetaError(f"map runs past its block ({n}/{c})")
            out[self._field(kf, si.fields, b.data, so + kf.offset)] = self._field(itf, si.fields, b.data, so + itf.offset)
        return out

    def _elem_size(self, ai: FieldInfo) -> int:
        t, u = ai.dtype, ai.unk
        if t in (P_BOOL, P_I8, P_U8):
            return 1
        if t in (P_I16, P_U16, P_HFLOAT):
            return 2
        if t in (P_I32, P_U32, P_F32):
            return 4
        if t in (P_VEC2, P_LONG):
            return 8
        if t in (P_VEC3, P_VEC4, P_VEC3A, P_VEC4A):
            return 16
        if t == P_STRING and u in (7, 8):
            return 4
        if t == P_STRING and u == 2:
            # char pointer: u32 pointer + u32 (carcols.ymt: CVehicleWheel field at
            # 16 followed by one at 24; liveryNames / slotNames arrays)
            return 8
        if t == P_STRING and u in (1, 3):
            return 16  # pointer, u32, u16 length, u16 capacity, padding
        if t == P_ENUM:
            return {1: 1, 2: 2}.get(u, 4)
        if t == P_FLAGS:
            return 2 if u in (1, 2) else 4
        if t == P_STRUCT:
            if u == 3:
                return 8
            si = self.structs.get(ai.ref_key)
            if si is None:
                raise MetaError("PSO struct elem without schema")
            return si.size
        if t == P_ARRAY and u == 0:
            # an array of arrays (carcols.ymt Wheels: one list per wheel type):
            # each element is a 16-byte array header (u32 pointer, u32, u16 count,
            # u16 capacity, padding); checked against the schema field offsets
            return 16
        raise MetaError(f"unsupported PSO array element type 0x{t:02X}")

    def _is_ptr_elem(self, a: ArrayRef) -> bool:
        return a.elem_type == P_STRUCT and a.elem_unk == 3

    def _is_struct_elem(self, a: ArrayRef) -> bool:
        return a.elem_type == P_STRUCT and a.elem_unk != 3

    def _prim_array(self, a: ArrayRef) -> list[Any]:
        ai = FieldInfo(0, 0, a.elem_type, a.elem_unk, -1, a.elem_ref)
        size = self._elem_size(ai)
        bid, off = split_pointer(a.pointer)
        return [self._field(ai, [], b.data, o) for b, o in self._span(bid, off, size, a.count, None)]


def is_pso(data: bytes) -> bool:
    return len(data) >= 4 and struct.unpack_from(">I", data, 0)[0] == PSO_MAGIC


def is_rbf(data: bytes) -> bool:
    return len(data) >= 4 and (struct.unpack_from(">I", data, 0)[0] & 0xFFFFFF00) == 0x52424600
