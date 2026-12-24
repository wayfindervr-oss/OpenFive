"""Builders for synthetic test fixtures (no game data involved).

* ``synthetic_keys``: a random AES key and NG keys/tables built from random
  byte permutations, so the NG round function is invertible and we can
  encrypt fixtures. (The real tables are not permutation-shaped; the decrypt
  code path is the same.)
* ``build_rpf``: writes an RPF7 image with directories, binary files,
  resources and nested archives, under any of the three encryption modes.
* ``MetaBuilder``: writes an RSC7 meta system segment with embedded schema.
* ``PsoBuilder``: writes a minimal big-endian PSO file.
"""

from __future__ import annotations

import random
import struct
import zlib
from dataclasses import dataclass, field

import numpy as np

from gta5.hashes import meta_hash
from gta5.keys import (
    ENC_AES,
    ENC_NG,
    ENC_NONE,
    ENC_OPEN,
    GameKeys,
    _ROUND_A,
    _ROUND_B,
    aes_encrypt,
)

# ---------------------------------------------------------------------------
# keys


@dataclass
class SynthNG:
    keys: GameKeys
    perms: list  # [round][table] -> np.ndarray(256) permutation
    outpos: list  # [round][table] -> output byte index


def synthetic_keys(seed: int = 1234) -> SynthNG:
    rng = np.random.default_rng(seed)
    tables = np.zeros((17, 16, 256), dtype=np.uint32)
    perms, outpos = [], []
    for r in range(17):
        shape = _ROUND_A if r in (0, 1, 16) else _ROUND_B
        pr, po = [None] * 16, [0] * 16
        for c, idx in enumerate(shape):
            for i, t in enumerate(idx):
                p = rng.permutation(256).astype(np.uint32)
                pr[t] = p
                po[t] = 4 * c + i
                tables[r, t] = p << np.uint32(8 * i)
        perms.append(pr)
        outpos.append(po)
    ng_keys = [rng.integers(0, 256, 272, dtype=np.uint8).tobytes() for _ in range(101)]
    k = GameKeys(aes_key=rng.integers(0, 256, 32, dtype=np.uint8).tobytes(), ng_keys=ng_keys, ng_tables=tables)
    return SynthNG(k, perms, outpos)


def ng_encrypt(s: SynthNG, data: bytes, name: str, length: int) -> bytes:
    idx = s.keys.ng_key_index(name, length)
    kw = s.keys.ng_key_words(idx)
    n = len(data) - len(data) % 16
    out = bytearray(data)
    inv = [[np.argsort(p) for p in pr] for pr in s.perms]
    for bi in range(0, n, 16):
        y = np.frombuffer(bytes(out[bi : bi + 16]), dtype=np.uint8).copy()
        for r in range(16, -1, -1):
            kb = np.frombuffer(kw[r].astype("<u4").tobytes(), dtype=np.uint8)
            x = np.zeros(16, dtype=np.uint8)
            for t in range(16):
                o = s.outpos[r][t]
                x[t] = inv[r][t][y[o] ^ kb[o]]
            y = x
        out[bi : bi + 16] = y.tobytes()
    return bytes(out)


def encrypt(s: SynthNG, mode: int, data: bytes, name: str, length: int) -> bytes:
    if mode in (ENC_NONE, ENC_OPEN):
        return data
    if mode == ENC_AES:
        return aes_encrypt(data, s.keys.aes_key)
    return ng_encrypt(s, data, name, length)


# ---------------------------------------------------------------------------
# RPF7


def flags_for_size(size: int, version_nibble: int) -> int:
    """Encodes a page-size bitfield for a size that is a multiple of 0x2000."""
    assert size % 0x2000 == 0 and size // 0x2000 < 128
    return (version_nibble << 28) | ((size // 0x2000) << 17)


@dataclass
class Bin:
    data: bytes
    compress: bool = True
    encrypt: bool = False


@dataclass
class Res:
    version: int
    system: bytes
    graphics: bytes = b""


@dataclass
class Nested:
    data: bytes  # a complete RPF7 image


def _pad(b: bytes, n: int) -> bytes:
    return b + b"\0" * ((-len(b)) % n)


def build_rpf(tree: dict, s: SynthNG | None, mode: int = ENC_NONE, name: str = "test.rpf") -> bytes:
    """tree: {name: dict | Bin | Res | Nested | bytes}."""
    entries: list[dict] = []
    names = bytearray(b"\0")  # root name "" at 0
    name_off: dict[str, int] = {"": 0}

    def add_name(n: str) -> int:
        if n not in name_off:
            name_off[n] = len(names)
            names.extend(n.encode("latin-1") + b"\0")
        return name_off[n]

    # breadth-first so each directory's children are contiguous
    entries.append({"kind": "dir", "name": "", "node": tree})
    i = 0
    while i < len(entries):
        e = entries[i]
        if e["kind"] == "dir":
            items = sorted(e["node"].items(), key=lambda kv: kv[0].lower())
            e["first"] = len(entries)
            e["count"] = len(items)
            for n, v in items:
                if isinstance(v, dict):
                    entries.append({"kind": "dir", "name": n, "node": v})
                else:
                    entries.append({"kind": "file", "name": n, "node": v})
        i += 1
    for e in entries:
        e["name_off"] = add_name(e["name"])
    names_b = _pad(bytes(names), 16)
    hdr_len = 16 + 16 * len(entries) + len(names_b)
    pos = (hdr_len + 511) // 512 * 512
    blobs = []
    for e in entries:
        if e["kind"] != "file":
            continue
        v = e["node"]
        if isinstance(v, bytes):
            v = Bin(v)
        if isinstance(v, Nested):
            stored = v.data
            e.update(size=0, usize=len(stored), enc=0, res=False)
        elif isinstance(v, Bin):
            stored = zlib.compress(v.data, 9)[2:-4] if v.compress else v.data
            e.update(size=len(stored) if v.compress else 0, usize=len(v.data), enc=int(v.encrypt), res=False)
            if v.encrypt:
                stored = encrypt(s, mode, stored, e["name"], len(v.data)) if mode != ENC_AES else aes_encrypt(stored, s.keys.aes_key)
        else:
            assert isinstance(v, Res)
            sysf = flags_for_size(len(v.system), v.version >> 4)
            gfxf = flags_for_size(len(v.graphics), v.version & 0xF) if v.graphics else (v.version & 0xF) << 28
            body = zlib.compress(v.system + v.graphics, 9)[2:-4]
            stored_len = 16 + len(body)
            if e["name"].lower().endswith(".ysc") and mode in (ENC_AES, ENC_NG):
                body = encrypt(s, mode, body, e["name"], stored_len)
            stored = struct.pack("<4I", 0x37435352, v.version, sysf, gfxf) + body
            e.update(size=len(stored), sysf=sysf, gfxf=gfxf, res=True)
        e["offset"] = pos // 512
        blobs.append((pos, stored))
        pos = (pos + len(stored) + 511) // 512 * 512
    total = pos
    ent = bytearray()
    for e in entries:
        if e["kind"] == "dir":
            ent += struct.pack("<4I", e["name_off"], 0x7FFFFF00, e["first"], e["count"])
        elif e["res"]:
            q = e["name_off"] | (min(e["size"], 0xFFFFFF) << 16) | ((e["offset"] | 0x800000) << 40)
            ent += struct.pack("<QII", q, e["sysf"], e["gfxf"])
        else:
            q = e["name_off"] | (e["size"] << 16) | (e["offset"] << 40)
            ent += struct.pack("<QII", q, e["usize"], e["enc"])
    ent_b = bytes(ent)
    if mode not in (ENC_NONE, ENC_OPEN):
        ent_b = encrypt(s, mode, ent_b, name, total)
        names_b = encrypt(s, mode, names_b, name, total)
    out = bytearray(total)
    out[0:16] = struct.pack("<4I", 0x52504637, len(entries), len(names_b), mode)
    out[16 : 16 + len(ent_b)] = ent_b
    out[16 + len(ent_b) : 16 + len(ent_b) + len(names_b)] = names_b
    for p, b in blobs:
        out[p : p + len(b)] = b
    return bytes(out)


# ---------------------------------------------------------------------------
# meta


@dataclass
class F:
    name: str
    offset: int
    dtype: int
    ref_index: int = -1
    ref_key: int = 0
    unk: int = 0


@dataclass
class S:
    name: str
    size: int
    fields: list[F]


# Meta schemas (public layouts) used by the fixtures.
ENTITY_FIELDS = [
    F("archetypeName", 8, 0x4A), F("flags", 12, 0x15), F("guid", 16, 0x15),
    F("position", 32, 0x33), F("rotation", 48, 0x34), F("scaleXY", 64, 0x21),
    F("scaleZ", 68, 0x21), F("parentIndex", 72, 0x14), F("lodDist", 76, 0x21),
    F("childLodDist", 80, 0x21), F("lodLevel", 84, 0x62), F("numChildren", 88, 0x15),
]
BASE_ARCH_FIELDS = [
    F("lodDist", 8, 0x21), F("flags", 12, 0x15), F("specialAttribute", 16, 0x15),
    F("bbMin", 32, 0x33), F("bbMax", 48, 0x33), F("bsCentre", 64, 0x33),
    F("bsRadius", 80, 0x21), F("hdTextureDist", 84, 0x21), F("name", 88, 0x4A),
    F("textureDictionary", 92, 0x4A), F("clipDictionary", 96, 0x4A),
    F("drawableDictionary", 100, 0x4A), F("physicsDictionary", 104, 0x4A),
    F("assetType", 108, 0x62), F("assetName", 112, 0x4A),
]


def schemas() -> list[S]:
    ai_ptr = lambda: F("ARRAYINFO", 0, 0x07)  # noqa: E731
    return [
        S("CEntityDef", 128, ENTITY_FIELDS),
        S("CMapData", 512, [
            F("name", 8, 0x4A), F("parent", 12, 0x4A), F("flags", 16, 0x15),
            F("contentFlags", 20, 0x15), F("streamingExtentsMin", 32, 0x33),
            F("streamingExtentsMax", 48, 0x33), F("entitiesExtentsMin", 64, 0x33),
            F("entitiesExtentsMax", 80, 0x33), ai_ptr(), F("entities", 96, 0x52, ref_index=8),
            F("ARRAYINFO", 0, 0x4A), F("physicsDictionaries", 160, 0x52, ref_index=10),
            F("instancedData", 176, 0x05, ref_key=meta_hash("rage__fwInstancedMapData")),
        ]),
        S("rage__fwInstancedMapData", 48, [
            F("ImapLink", 8, 0x4A),
            F("ARRAYINFO", 0, 0x05, ref_key=meta_hash("rage__fwGrassInstanceListDef")),
            F("GrassInstanceList", 32, 0x52, ref_index=1),
        ]),
        S("rage__spdAABB", 32, [F("min", 0, 0x34), F("max", 16, 0x34)]),
        S("rage__fwGrassInstanceListDef", 96, [
            F("BatchAABB", 0, 0x05, ref_key=meta_hash("rage__spdAABB")),
            F("ScaleRange", 32, 0x33), F("archetypeName", 48, 0x4A), F("lodDist", 52, 0x15),
            F("LodFadeStartDist", 56, 0x21), F("LodInstFadeRange", 60, 0x21),
            F("OrientToTerrain", 64, 0x21),
            F("ARRAYINFO", 0, 0x05, ref_key=meta_hash("rage__fwGrassInstanceListDef__InstanceData")),
            F("InstanceList", 72, 0x52, ref_index=7),
        ]),
        S("rage__fwGrassInstanceListDef__InstanceData", 16, [
            F("ARRAYINFO", 0, 0x13), F("Position", 0, 0x50, ref_index=0, ref_key=3),
            F("NormalX", 6, 0x11), F("NormalY", 7, 0x11),
            F("ARRAYINFO", 0, 0x11), F("Color", 8, 0x50, ref_index=4, ref_key=3),
            F("Scale", 11, 0x11), F("Ao", 12, 0x11),
        ]),
        S("CMapTypes", 80, [
            ai_ptr(), F("archetypes", 24, 0x52, ref_index=0), F("name", 40, 0x4A),
            F("ARRAYINFO", 0, 0x4A), F("dependencies", 48, 0x52, ref_index=3),
        ]),
        S("CBaseArchetypeDef", 144, BASE_ARCH_FIELDS),
        S("CTimeArchetypeDef", 160, BASE_ARCH_FIELDS + [F("timeFlags", 144, 0x15)]),
        S("CMloArchetypeDef", 240, BASE_ARCH_FIELDS + [
            F("mloFlags", 144, 0x15), F("ARRAYINFO", 0, 0x07),
            F("entities", 152, 0x52, ref_index=len(BASE_ARCH_FIELDS) + 1),
        ]),
    ]


def _h(name: str) -> int:
    return 0x100 if name == "ARRAYINFO" else meta_hash(name)


class MetaBuilder:
    def __init__(self) -> None:
        self.blocks: list[tuple[int, bytearray]] = []
        self.in_graphics: list[bool] = []
        self.schemas = {s.name: s for s in schemas()}
        self.graphics = b""

    def add_block(self, type_hash: int, data: bytes = b"", graphics: bool = False) -> int:
        """graphics=True places the block in the graphics pages (0x6 pointers)."""
        self.blocks.append((type_hash, bytearray(data)))
        self.in_graphics.append(graphics)
        return len(self.blocks)  # 1-based

    def append(self, block_id: int, data: bytes) -> int:
        b = self.blocks[block_id - 1][1]
        off = len(b)
        b.extend(data)
        return off

    @staticmethod
    def ptr(block_id: int, offset: int) -> int:
        return (block_id & 0xFFF) | ((offset & 0xFFFFF) << 12)

    def pack(self, type_name: str, values: dict) -> bytes:
        s = self.schemas[type_name]
        buf = bytearray(s.size)
        for f in s.fields:
            if f.name == "ARRAYINFO" or f.name not in values:
                continue
            v = values[f.name]
            t = f.dtype
            fmt = {0x4A: "<I", 0x15: "<I", 0x14: "<i", 0x62: "<i", 0x21: "<f"}.get(t)
            if fmt:
                struct.pack_into(fmt, buf, f.offset, v)
            elif t == 0x33:
                struct.pack_into("<3f", buf, f.offset, *v)
            elif t == 0x34:
                struct.pack_into("<4f", buf, f.offset, *v)
            elif t == 0x52:
                p, c = v
                struct.pack_into("<QHHI", buf, f.offset, p, c, c, 0)
            elif t == 0x05:  # embedded structure, given as packed bytes
                buf[f.offset : f.offset + len(v)] = v
            elif t == 0x11:
                buf[f.offset] = v
        return bytes(buf)

    def build(self, root_block: int, used_types: list[str]) -> bytes:
        sysb = bytearray(0x70)
        # structure infos + their field tables
        sis = [self.schemas[n] for n in used_types]
        si_off = len(sysb)
        sysb.extend(b"\0" * (32 * len(sis)))
        field_offs = []
        for s in sis:
            field_offs.append(len(sysb))
            for f in s.fields:
                sysb.extend(struct.pack("<IiBBhI", _h(f.name), f.offset, f.dtype, f.unk, f.ref_index, f.ref_key))
        for i, s in enumerate(sis):
            struct.pack_into("<4IQiHh", sysb, si_off + 32 * i, meta_hash(s.name), 0x1234, 0, 0,
                             0x50000000 | field_offs[i], s.size, 0, len(s.fields))
        while len(sysb) % 16:
            sysb.append(0)
        db_off = len(sysb)
        sysb.extend(b"\0" * (16 * len(self.blocks)))
        gfx = bytearray()
        for i, (h, data) in enumerate(self.blocks):
            if self.in_graphics[i]:
                while len(gfx) % 16:
                    gfx.append(0)
                o = len(gfx)
                gfx.extend(data)
                struct.pack_into("<IiQ", sysb, db_off + 16 * i, h, len(data), 0x60000000 | o)
                continue
            while len(sysb) % 16:
                sysb.append(0)
            o = len(sysb)
            sysb.extend(data)
            struct.pack_into("<IiQ", sysb, db_off + 16 * i, h, len(data), 0x50000000 | o)
        gsize = (len(gfx) + 0x1FFF) // 0x2000 * 0x2000
        self.graphics = bytes(gfx) + b"\0" * (gsize - len(gfx))
        name_off = len(sysb)
        sysb.extend(b"test\0")
        struct.pack_into("<IIQ", sysb, 0, 0x406B7B20, 1, 0)
        struct.pack_into("<ihBBii", sysb, 0x10, 0x50524430, 0x79, 0, 0, 0, root_block)
        struct.pack_into("<5Q3hh", sysb, 0x20, 0x50000000 | si_off, 0, 0x50000000 | db_off,
                         0x50000000 | name_off, 0, len(sis), 0, len(self.blocks), 0)
        size = (len(sysb) + 0x1FFF) // 0x2000 * 0x2000
        return bytes(sysb) + b"\0" * (size - len(sysb))


# ---------------------------------------------------------------------------
# PSO


class PsoBuilder:
    """Minimal PSO writer: one PSIN data section, PMAP, PSCH (big-endian)."""

    def __init__(self) -> None:
        self.data = bytearray(b"PSIN\0\0\0\0" + b"\0" * 8)  # header + pad to 16
        self.map: list[tuple[int, int, int]] = []
        self.structs: list[tuple[int, int, list[tuple[int, int, int, int, int]]]] = []

    def add_block(self, type_hash: int, data: bytes) -> int:
        while len(self.data) % 16:
            self.data.append(0)
        off = len(self.data)
        self.data.extend(data)
        self.map.append((type_hash, off, len(data)))
        return len(self.map)

    def add_struct(self, name: str, size: int, fields: list[tuple[str, int, int, int, int]]) -> None:
        """fields: (name, type, subtype, offset, ref_key)."""
        self.structs.append((meta_hash(name), size, [(_h(n), t, u, o, r) for n, t, u, o, r in fields]))

    def build(self, root: int) -> bytes:
        psin = bytearray(self.data)
        struct.pack_into(">I", psin, 4, len(psin))
        pmap = bytearray(b"PMAP") + struct.pack(">iihh", 0, root, len(self.map), 0x7070)
        for h, o, n in self.map:
            pmap += struct.pack(">IiiI", h, o, 0, n)
        struct.pack_into(">i", pmap, 4, len(pmap))
        idx = bytearray()
        body = bytearray()
        base = 12 + 8 * len(self.structs)
        for h, size, fields in self.structs:
            idx += struct.pack(">Ii", h, base + len(body))
            body += struct.pack(">IiI", len(fields), size, 0)
            for fh, t, u, o, r in fields:
                body += struct.pack(">IBBHI", fh, t, u, o, r)
        psch = bytearray(b"PSCH") + struct.pack(">iI", 12 + len(idx) + len(body), len(self.structs)) + idx + body
        return bytes(psin + pmap + psch)
