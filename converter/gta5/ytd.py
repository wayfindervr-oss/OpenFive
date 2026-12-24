"""YTD texture dictionaries and grcTexture (RSC7 resource version 13).

Layout (64-bit PC, little-endian; offsets in bytes):

``pgDictionary<grcTexture>`` (0x40, at the resource root)::

    0x00 pgBase (u32 vtable, u32 1, u64 pages_info)
    0x10 u32 x4                      (0, 0, 1, 0)
    0x20 atArray<u32> name hashes    (u64 ptr, u16 count, u16 capacity, u32)
    0x30 atArray<grcTexture*>        (u64 ptr, u16 count, u16 capacity, u32)

``grcTexture`` (0x90; the first 0x50 bytes are the base shared with external
references inside shader groups)::

    0x00 u32 vtable, u32 1
    0x28 u64 name pointer (char*)
    0x30 u16 1, u16 ...
    0x50 u16 width, u16 height, u16 depth, u16 stride (bytes per pixel row
         for uncompressed formats, bytes per 4-pixel block row / 4 for BC)
    0x58 u32 format (D3DFORMAT: FourCC or D3DFMT_* number)
    0x5C u8, u8 mip levels, u16
    0x70 u64 texel data pointer (graphics pages): every mip level back to
         back, largest first

Mip sizes are the standard D3D pitches (BC: ``max(1, ceil(w/4)) *
max(1, ceil(h/4))`` blocks). We keep the raw block data of every level so a
later stage can transcode BC -> ASTC directly, and decode to RGBA on demand.

Format knowledge: CodeWalker's public ``Texture.cs`` / ``DDSIO.cs`` and the
GTAMods wiki; D3DFORMAT values are Microsoft's public ``d3d9types.h``.
Reimplemented, no code copied. Decoding of BC1/3/4/5/7 uses the MIT
``texture2ddecoder`` wheel; BC2 (DXT3) and the uncompressed formats are
decoded here in numpy.
"""

from __future__ import annotations

import struct
from dataclasses import dataclass, field
from pathlib import Path

import numpy as np

from .hashes import joaat
from .rpf import Resource
from .rsc7 import ROOT, ResourceError, ResourceReader


def _fourcc(s: str) -> int:
    return struct.unpack("<I", s.encode("ascii"))[0]


# D3DFORMAT -> (name, kind, bytes per block-or-pixel)
# kind "bc": 4x4 blocks; "px": per pixel
FORMATS: dict[int, tuple[str, str, int]] = {
    _fourcc("DXT1"): ("BC1", "bc", 8),
    _fourcc("DXT2"): ("BC2", "bc", 16),
    _fourcc("DXT3"): ("BC2", "bc", 16),
    _fourcc("DXT4"): ("BC3", "bc", 16),
    _fourcc("DXT5"): ("BC3", "bc", 16),
    _fourcc("ATI1"): ("BC4", "bc", 8),
    _fourcc("BC4U"): ("BC4", "bc", 8),
    _fourcc("ATI2"): ("BC5", "bc", 16),
    _fourcc("BC5U"): ("BC5", "bc", 16),
    _fourcc("BC6H"): ("BC6H", "bc", 16),
    _fourcc("BC7 "): ("BC7", "bc", 16),
    _fourcc("BC7\0"): ("BC7", "bc", 16),
    20: ("R8G8B8", "px", 3),
    21: ("A8R8G8B8", "px", 4),
    22: ("X8R8G8B8", "px", 4),
    23: ("R5G6B5", "px", 2),
    24: ("X1R5G5B5", "px", 2),
    25: ("A1R5G5B5", "px", 2),
    26: ("A4R4G4B4", "px", 2),
    28: ("A8", "px", 1),
    31: ("A2B10G10R10", "px", 4),
    32: ("A8B8G8R8", "px", 4),
    33: ("X8B8G8R8", "px", 4),
    34: ("G16R16", "px", 4),
    35: ("A2R10G10B10", "px", 4),
    36: ("A16B16G16R16", "px", 8),
    50: ("L8", "px", 1),
    51: ("A8L8", "px", 2),
    81: ("L16", "px", 2),
    111: ("R16F", "px", 2),
    112: ("G16R16F", "px", 4),
    113: ("A16B16G16R16F", "px", 8),
    114: ("R32F", "px", 4),
    115: ("G32R32F", "px", 8),
    116: ("A32B32G32R32F", "px", 16),
}


def format_name(fmt: int) -> str:
    f = FORMATS.get(fmt)
    if f:
        return f[0]
    b = struct.pack("<I", fmt)
    if all(32 <= c < 127 for c in b):
        return f"'{b.decode()}'"
    return f"D3DFMT_{fmt}"


def level_size(fmt: int, w: int, h: int) -> int:
    f = FORMATS.get(fmt)
    if f is None:
        raise ResourceError(f"unknown texture format {format_name(fmt)}")
    _n, kind, bpe = f
    w, h = max(1, w), max(1, h)
    if kind == "bc":
        return max(1, (w + 3) // 4) * max(1, (h + 3) // 4) * bpe
    return w * h * bpe


@dataclass
class Texture:
    name: str
    width: int
    height: int
    depth: int
    levels: int
    stride: int
    format: int
    data_ptr: int = 0
    mips: list[bytes] = field(default_factory=list)  # raw level data, largest first
    usage: int = 0

    @property
    def format_name(self) -> str:
        return format_name(self.format)

    @property
    def is_block_compressed(self) -> bool:
        f = FORMATS.get(self.format)
        return bool(f and f[1] == "bc")

    @property
    def name_hash(self) -> int:
        return joaat(self.name)

    def level_dims(self, i: int) -> tuple[int, int]:
        return max(1, self.width >> i), max(1, self.height >> i)

    def decode(self, level: int = 0) -> np.ndarray:
        """RGBA uint8 array (h, w, 4) of one mip level."""
        w, h = self.level_dims(level)
        return decode_level(self.format, self.mips[level], w, h)

    def save_png(self, path: str | Path, level: int = 0) -> None:
        from PIL import Image

        Image.fromarray(self.decode(level), "RGBA").save(path)


@dataclass
class TextureDictionary:
    textures: list[Texture]
    hashes: list[int] = field(default_factory=list)
    null_slots: int = 0

    def by_name(self) -> dict[str, Texture]:
        return {t.name.lower(): t for t in self.textures}

    def get(self, name: str) -> Texture | None:
        n = name.lower()
        for t in self.textures:
            if t.name.lower() == n:
                return t
        return None


# ---------------------------------------------------------------------------
# parsing

TEXTURE_SIZE = 0x90


def read_texture_name(rr: ResourceReader, p: int) -> str:
    (np_,) = rr.unpack("<Q", p + 0x28)
    return rr.string(np_) if np_ else ""


def read_texture(rr: ResourceReader, p: int, with_data: bool = True) -> Texture:
    name = read_texture_name(rr, p)
    (usage,) = rr.unpack("<I", p + 0x40)
    w, h, d, stride, fmt, _u5c, levels, _u5e = rr.unpack("<4HIBBH", p + 0x50)
    (dp,) = rr.unpack("<Q", p + 0x70)
    t = Texture(name, w, h, d, levels, stride, fmt, dp, usage=usage)
    if fmt not in FORMATS:
        raise ResourceError(f"texture {name!r}: unknown format {format_name(fmt)}")
    if w == 0 or h == 0 or levels == 0 or levels > 16 or d == 0:
        raise ResourceError(f"texture {name!r}: bad dimensions {w}x{h}x{d} levels={levels}")
    if with_data:
        if not rr.is_graphics(dp):
            raise ResourceError(f"texture {name!r}: data pointer 0x{dp:X} is not in graphics pages")
        off = 0
        mips = []
        for i in range(levels):
            n = level_size(fmt, w >> i, h >> i) * d
            mips.append(rr.bytes_at(dp + off, n))
            off += n
        t.mips = mips
    return t


def read_texture_dictionary(rr: ResourceReader, p: int = ROOT, with_data: bool = True) -> TextureDictionary:
    hp, hc, _hcap = rr.unpack("<QHH", p + 0x20)
    tp, tc, _tcap = rr.unpack("<QHH", p + 0x30)
    hashes = [int(x) for x in rr.array(hp, "<u4", hc)] if hc else []
    if hashes and len(hashes) != tc:
        raise ResourceError(f"texture dictionary: {len(hashes)} hashes for {tc} texture slots")
    texs, kept, nulls = [], [], 0
    for i, q in enumerate(rr.array(tp, "<u8", tc) if tc else []):
        q = int(q)
        if q == 0:  # empty slot (seen in some vehicle-mod fragments' embedded dictionaries)
            nulls += 1
            continue
        texs.append(read_texture(rr, q, with_data))
        if hashes:
            kept.append(hashes[i])
    return TextureDictionary(texs, kept, nulls)


def parse_ytd(res: Resource, with_data: bool = True) -> TextureDictionary:
    if res.version != 13:
        raise ResourceError(f"YTD resource version {res.version}, expected 13")
    return read_texture_dictionary(ResourceReader.of(res), ROOT, with_data)


# ---------------------------------------------------------------------------
# decoding


def _bgra_to_rgba(buf: bytes, w: int, h: int) -> np.ndarray:
    a = np.frombuffer(buf, dtype=np.uint8).reshape(h, w, 4)
    return a[:, :, [2, 1, 0, 3]].copy()


def _rgb565(c: np.ndarray) -> np.ndarray:
    r = ((c >> 11) & 31).astype(np.uint32)
    g = ((c >> 5) & 63).astype(np.uint32)
    b = (c & 31).astype(np.uint32)
    return np.stack([(r * 255 + 15) // 31, (g * 255 + 31) // 63, (b * 255 + 15) // 31], -1)


def _blocks_to_image(px: np.ndarray, bw: int, bh: int) -> np.ndarray:
    """(nblocks, 16, C) -> (bh*4, bw*4, C)."""
    c = px.shape[-1]
    return px.reshape(bh, bw, 4, 4, c).transpose(0, 2, 1, 3, 4).reshape(bh * 4, bw * 4, c)


def _bc_color4(blk: np.ndarray) -> np.ndarray:
    """BC2/BC3-style colour block (always 4-colour mode): (n, 8) -> (n, 16, 3)."""
    c0 = blk[:, 0].astype(np.uint16) | (blk[:, 1].astype(np.uint16) << 8)
    c1 = blk[:, 2].astype(np.uint16) | (blk[:, 3].astype(np.uint16) << 8)
    p0, p1 = _rgb565(c0), _rgb565(c1)
    pal = np.stack([p0, p1, (2 * p0 + p1) // 3, (p0 + 2 * p1) // 3], 1)  # n,4,3
    bits = blk[:, 4:8].astype(np.uint32)
    word = bits[:, 0] | (bits[:, 1] << 8) | (bits[:, 2] << 16) | (bits[:, 3] << 24)
    idx = (word[:, None] >> (2 * np.arange(16, dtype=np.uint32))) & 3
    return np.take_along_axis(pal, idx[:, :, None].astype(np.int64).repeat(3, 2), 1)


def decode_bc2(data: bytes, w: int, h: int) -> np.ndarray:
    bw, bh = max(1, (w + 3) // 4), max(1, (h + 3) // 4)
    blk = np.frombuffer(data, dtype=np.uint8, count=bw * bh * 16).reshape(-1, 16)
    a = blk[:, :8]
    alpha = np.empty((blk.shape[0], 16), dtype=np.uint8)
    alpha[:, 0::2] = (a & 0x0F) * 17
    alpha[:, 1::2] = (a >> 4) * 17
    rgb = _bc_color4(blk[:, 8:16]).astype(np.uint8)
    px = np.concatenate([rgb, alpha[:, :, None]], -1)
    return _blocks_to_image(px, bw, bh)[:h, :w]


def _px(data: bytes, w: int, h: int, dtype, ch: int = 1) -> np.ndarray:
    n = w * h * ch
    return np.frombuffer(data, dtype=dtype, count=n).reshape(h, w, ch) if ch > 1 else np.frombuffer(
        data, dtype=dtype, count=n).reshape(h, w)


def _to_u8(x: np.ndarray) -> np.ndarray:
    return (np.clip(np.nan_to_num(x.astype(np.float32), posinf=1.0, neginf=0.0), 0, 1) * 255.0 + 0.5).astype(np.uint8)


def decode_level(fmt: int, data: bytes, w: int, h: int) -> np.ndarray:
    """Decodes one level to RGBA uint8 (h, w, 4)."""
    f = FORMATS.get(fmt)
    if f is None:
        raise ResourceError(f"cannot decode format {format_name(fmt)}")
    name, kind, _bpe = f
    if kind == "bc":
        if name == "BC2":
            return decode_bc2(data, w, h)
        import texture2ddecoder as t2d

        pw, ph = max(4, (w + 3) & ~3), max(4, (h + 3) & ~3)
        fn = {"BC1": t2d.decode_bc1, "BC3": t2d.decode_bc3, "BC4": t2d.decode_bc4, "BC5": t2d.decode_bc5,
              "BC6H": t2d.decode_bc6, "BC7": t2d.decode_bc7}[name]
        out = _bgra_to_rgba(fn(bytes(data), pw, ph), pw, ph)
        if name == "BC4":  # single channel: grey
            out[:, :, 1] = out[:, :, 0]
            out[:, :, 2] = out[:, :, 0]
            out[:, :, 3] = 255
        elif name == "BC5":
            out[:, :, 3] = 255
        return out[:h, :w]
    out = np.empty((h, w, 4), dtype=np.uint8)
    if name in ("A8R8G8B8", "X8R8G8B8"):
        p = _px(data, w, h, np.uint8, 4)
        out[...] = p[:, :, [2, 1, 0, 3]]
        if name[0] == "X":
            out[:, :, 3] = 255
    elif name in ("A8B8G8R8", "X8B8G8R8"):
        out[...] = _px(data, w, h, np.uint8, 4)
        if name[0] == "X":
            out[:, :, 3] = 255
    elif name == "R8G8B8":
        p = _px(data, w, h, np.uint8, 3)
        out[:, :, :3] = p[:, :, ::-1]
        out[:, :, 3] = 255
    elif name == "R5G6B5":
        p = _px(data, w, h, "<u2")
        out[:, :, :3] = _rgb565(p).astype(np.uint8)
        out[:, :, 3] = 255
    elif name in ("A1R5G5B5", "X1R5G5B5"):
        p = _px(data, w, h, "<u2").astype(np.uint32)
        out[:, :, 0] = ((p >> 10) & 31) * 255 // 31
        out[:, :, 1] = ((p >> 5) & 31) * 255 // 31
        out[:, :, 2] = (p & 31) * 255 // 31
        out[:, :, 3] = 255 if name[0] == "X" else ((p >> 15) & 1) * 255
    elif name == "A4R4G4B4":
        p = _px(data, w, h, "<u2").astype(np.uint32)
        out[:, :, 0] = ((p >> 8) & 15) * 17
        out[:, :, 1] = ((p >> 4) & 15) * 17
        out[:, :, 2] = (p & 15) * 17
        out[:, :, 3] = ((p >> 12) & 15) * 17
    elif name == "A8":
        out[:, :, :3] = 255
        out[:, :, 3] = _px(data, w, h, np.uint8)
    elif name == "L8":
        p = _px(data, w, h, np.uint8)
        out[:, :, 0] = out[:, :, 1] = out[:, :, 2] = p
        out[:, :, 3] = 255
    elif name == "A8L8":
        p = _px(data, w, h, np.uint8, 2)
        out[:, :, 0] = out[:, :, 1] = out[:, :, 2] = p[:, :, 0]
        out[:, :, 3] = p[:, :, 1]
    elif name == "L16":
        p = (_px(data, w, h, "<u2") >> 8).astype(np.uint8)
        out[:, :, 0] = out[:, :, 1] = out[:, :, 2] = p
        out[:, :, 3] = 255
    elif name in ("A2B10G10R10", "A2R10G10B10"):
        p = _px(data, w, h, "<u4")
        c = [((p >> s) & 1023) * 255 // 1023 for s in (0, 10, 20)]
        if name == "A2R10G10B10":
            c = c[::-1]
        out[:, :, 0], out[:, :, 1], out[:, :, 2] = c
        out[:, :, 3] = ((p >> 30) & 3) * 85
    elif name == "G16R16":
        p = _px(data, w, h, "<u2", 2)
        out[:, :, 0] = p[:, :, 0] >> 8
        out[:, :, 1] = p[:, :, 1] >> 8
        out[:, :, 2] = 0
        out[:, :, 3] = 255
    elif name == "A16B16G16R16":
        out[...] = (_px(data, w, h, "<u2", 4) >> 8).astype(np.uint8)
    elif name in ("R16F", "R32F"):
        p = _to_u8(_px(data, w, h, "<f2" if name == "R16F" else "<f4"))
        out[:, :, 0] = out[:, :, 1] = out[:, :, 2] = p
        out[:, :, 3] = 255
    elif name in ("G16R16F", "G32R32F"):
        p = _to_u8(_px(data, w, h, "<f2" if name == "G16R16F" else "<f4", 2))
        out[:, :, :2] = p
        out[:, :, 2] = 0
        out[:, :, 3] = 255
    elif name in ("A16B16G16R16F", "A32B32G32R32F"):
        out[...] = _to_u8(_px(data, w, h, "<f2" if name == "A16B16G16R16F" else "<f4", 4))
    else:  # pragma: no cover - every FORMATS entry is handled above
        raise ResourceError(f"no decoder for {name}")
    return out
