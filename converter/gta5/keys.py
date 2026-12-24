"""GTA V PC crypto material: locate, validate, cache, and use it.

GTA V PC archives use three header/entry encryption modes:

* none (``0`` or ``"OPEN"``),
* AES-256 in ECB mode, one pass, only whole 16-byte blocks (``0x0FFFFFF9``),
* "NG" (``0x0FEFFFFF``): a table-driven 17-round block cipher with 101
  expanded per-file keys (272 bytes each) and 17x16 lookup tables of 256
  uint32 values. The key for a given archive/entry is
  ``keys[(ng_hash(name) + length + 61) % 101]``.

None of the key material is in this repository. We only ship SHA-1 digests
(``_key_hashes.py``) that let us *recognise* the material inside the user's own
files, the way CodeWalker and RageLib do (see FORMATS.md for sources). Found
material is cached under ``_tools/cache/gta5_keys`` (gitignored).

Sources, tried in order by :func:`load_keys`:

1. the cache;
2. hash-scanning the user's ``GTA5.exe`` (AES key and the name LUT are found
   there; on current Steam builds the NG keys and tables are *not* present in
   plain form in the on-disk exe, so this step yields AES + LUT only);
3. raw dumps the user supplies in ``_tools/cache/gta5_keys/import``
   (``gtav_ng_key.dat`` = 101*272 bytes, ``gtav_ng_decrypt_tables.dat`` =
   17*16*256 little-endian uint32), each piece checked against its SHA-1;
4. CodeWalker's ``magic.dat`` blob at a path the user gives, unlocked with the
   AES key from the user's exe (see :func:`decode_codewalker_magic`), each
   piece checked against its SHA-1.
"""

from __future__ import annotations

import hashlib
import json
import zlib
from dataclasses import dataclass, field
from pathlib import Path

import numpy as np
from Crypto.Cipher import AES

from . import _key_hashes as KH
from .hashes import NG_LUT, joaat_bytes, ng_hash
from .paths import cache_dir, gta5_dir

ENC_NONE = 0
ENC_OPEN = 0x4E45504F
ENC_AES = 0x0FFFFFF9
ENC_NG = 0x0FEFFFFF

NG_KEY_COUNT = 101
NG_KEY_SIZE = 0x110  # 17 round keys x 16 bytes
NG_TABLE_SIZE = 0x400  # 256 x uint32
NG_ROUNDS = 17


class KeyError_(Exception):
    """Raised when required key material cannot be found."""


@dataclass
class GameKeys:
    aes_key: bytes | None = None
    ng_keys: list[bytes] | None = None  # 101 x 272 bytes
    ng_tables: np.ndarray | None = None  # (17, 16, 256) uint32
    lut: bytes = NG_LUT
    sources: dict[str, str] = field(default_factory=dict)
    _ng_key_words: np.ndarray | None = field(default=None, repr=False)

    @property
    def has_aes(self) -> bool:
        return self.aes_key is not None

    @property
    def has_ng(self) -> bool:
        return self.ng_keys is not None and self.ng_tables is not None

    # --- AES ---------------------------------------------------------------
    def decrypt_aes(self, data: bytes) -> bytes:
        if self.aes_key is None:
            raise KeyError_("AES key not available")
        return aes_decrypt(data, self.aes_key)

    # --- NG ----------------------------------------------------------------
    def ng_key_index(self, name: str, length: int) -> int:
        return ((ng_hash(name, self.lut) + length + (101 - 40)) & 0xFFFFFFFF) % NG_KEY_COUNT

    def ng_key_words(self, index: int) -> np.ndarray:
        if self.ng_keys is None:
            raise KeyError_("NG keys not available")
        if self._ng_key_words is None:
            self._ng_key_words = np.frombuffer(b"".join(self.ng_keys), dtype="<u4").reshape(
                NG_KEY_COUNT, NG_ROUNDS, 4
            )
        return self._ng_key_words[index]

    def decrypt_ng(self, data: bytes, name: str, length: int) -> bytes:
        if not self.has_ng:
            raise KeyError_(
                "NG keys/tables not available. See gta5/keys.py for how to supply them."
            )
        idx = self.ng_key_index(name, length)
        return ng_decrypt(data, self.ng_key_words(idx), self.ng_tables)  # type: ignore[arg-type]

    def decrypt(self, mode: int, data: bytes, name: str, length: int) -> bytes:
        if mode in (ENC_NONE, ENC_OPEN):
            return data
        if mode == ENC_AES:
            return self.decrypt_aes(data)
        return self.decrypt_ng(data, name, length)

    # --- validation / persistence ------------------------------------------
    def validate(self) -> list[str]:
        """Returns a list of problems (empty when everything present is valid)."""
        bad: list[str] = []
        if self.aes_key is not None and _sha1(self.aes_key) != KH.PC_AES_KEY_SHA1:
            bad.append("aes")
        if _sha1(self.lut) != KH.PC_LUT_SHA1:
            bad.append("lut")
        if self.ng_keys is not None:
            for i, k in enumerate(self.ng_keys):
                if _sha1(k) != KH.PC_NG_KEY_SHA1[i]:
                    bad.append(f"ng_key[{i}]")
        if self.ng_tables is not None:
            flat = self.ng_tables.reshape(NG_ROUNDS * 16, 256).astype("<u4")
            for i in range(flat.shape[0]):
                if _sha1(flat[i].tobytes()) != KH.PC_NG_DECRYPT_TABLE_SHA1[i]:
                    bad.append(f"ng_table[{i}]")
        return bad

    def save(self, directory: Path) -> None:
        directory.mkdir(parents=True, exist_ok=True)
        if self.aes_key is not None:
            (directory / "aes_key.bin").write_bytes(self.aes_key)
        if self.ng_keys is not None:
            (directory / "ng_keys.bin").write_bytes(b"".join(self.ng_keys))
        if self.ng_tables is not None:
            (directory / "ng_decrypt_tables.bin").write_bytes(
                self.ng_tables.astype("<u4").tobytes()
            )
        (directory / "ng_lut.bin").write_bytes(self.lut)
        (directory / "sources.json").write_text(json.dumps(self.sources, indent=2))

    @classmethod
    def load_dir(cls, directory: Path) -> "GameKeys":
        k = cls()
        p = directory / "aes_key.bin"
        if p.is_file():
            k.aes_key = p.read_bytes()
        p = directory / "ng_keys.bin"
        if p.is_file():
            k.ng_keys = split_ng_keys(p.read_bytes())
        p = directory / "ng_decrypt_tables.bin"
        if p.is_file():
            k.ng_tables = tables_from_bytes(p.read_bytes())
        p = directory / "ng_lut.bin"
        if p.is_file():
            k.lut = p.read_bytes()
        p = directory / "sources.json"
        if p.is_file():
            k.sources = json.loads(p.read_text())
        return k


def _sha1(b: bytes) -> str:
    return hashlib.sha1(b).hexdigest()


def split_ng_keys(raw: bytes) -> list[bytes]:
    if len(raw) != NG_KEY_COUNT * NG_KEY_SIZE:
        raise ValueError(f"NG key blob must be {NG_KEY_COUNT * NG_KEY_SIZE} bytes, got {len(raw)}")
    return [raw[i * NG_KEY_SIZE : (i + 1) * NG_KEY_SIZE] for i in range(NG_KEY_COUNT)]


def tables_from_bytes(raw: bytes) -> np.ndarray:
    n = NG_ROUNDS * 16 * NG_TABLE_SIZE
    if len(raw) != n:
        raise ValueError(f"NG table blob must be {n} bytes, got {len(raw)}")
    return np.frombuffer(raw, dtype="<u4").reshape(NG_ROUNDS, 16, 256).astype(np.uint32)


# ---------------------------------------------------------------------------
# ciphers


def aes_decrypt(data: bytes, key: bytes) -> bytes:
    """AES-256-ECB over whole blocks; a trailing partial block stays as is."""
    n = len(data) - len(data) % 16
    if n == 0:
        return bytes(data)
    out = AES.new(key, AES.MODE_ECB).decrypt(bytes(data[:n]))
    return out + bytes(data[n:])


def aes_encrypt(data: bytes, key: bytes) -> bytes:
    n = len(data) - len(data) % 16
    if n == 0:
        return bytes(data)
    return AES.new(key, AES.MODE_ECB).encrypt(bytes(data[:n])) + bytes(data[n:])


# Byte gathering for the two NG round shapes. Output word c is the XOR of
# tables[t][block[t]] over the listed byte positions t, then XOR round key c.
_ROUND_A = ((0, 1, 2, 3), (4, 5, 6, 7), (8, 9, 10, 11), (12, 13, 14, 15))
_ROUND_B = ((0, 7, 10, 13), (1, 4, 11, 14), (2, 5, 8, 15), (3, 6, 9, 12))


def _ng_round(blocks: np.ndarray, key: np.ndarray, tables: np.ndarray, shape) -> np.ndarray:
    out = np.empty((blocks.shape[0], 4), dtype=np.uint32)
    for c, idx in enumerate(shape):
        a, b, d, e = idx
        out[:, c] = (
            tables[a][blocks[:, a]]
            ^ tables[b][blocks[:, b]]
            ^ tables[d][blocks[:, d]]
            ^ tables[e][blocks[:, e]]
            ^ key[c]
        )
    return out.astype("<u4").view(np.uint8).reshape(-1, 16)


def ng_decrypt(data: bytes, key_words: np.ndarray, tables: np.ndarray) -> bytes:
    """Decrypts whole 16-byte blocks; trailing bytes are copied unchanged."""
    n = len(data) - len(data) % 16
    if n == 0:
        return bytes(data)
    blocks = np.frombuffer(bytes(data[:n]), dtype=np.uint8).reshape(-1, 16)
    blocks = _ng_round(blocks, key_words[0], tables[0], _ROUND_A)
    blocks = _ng_round(blocks, key_words[1], tables[1], _ROUND_A)
    for r in range(2, 16):
        blocks = _ng_round(blocks, key_words[r], tables[r], _ROUND_B)
    blocks = _ng_round(blocks, key_words[16], tables[16], _ROUND_A)
    return blocks.tobytes() + bytes(data[n:])


# ---------------------------------------------------------------------------
# locating material in the user's exe


def scan_exe(exe_path: Path, want_ng: bool = True, align: int = 8) -> GameKeys:
    """Hash-scans the exe (aligned windows) for every piece of key material.

    Only SHA-1 digests are compared; nothing is disassembled.
    """
    aes, lut, keys, tabs = scan_buffer(exe_path.read_bytes(), want_ng, align)
    return assemble_keys(aes, lut, keys, tabs, f"{exe_path.name} (hash scan)")


def scan_buffer(
    data: bytes, want_ng: bool = True, align: int = 8
) -> tuple[bytes | None, bytes | None, dict[int, bytes], dict[int, bytes]]:
    """Hash-scans one buffer for key material: (aes, lut, ng_keys_by_index, ng_tables_by_index).
    Only SHA-1 digests of candidate windows are compared; nothing is disassembled."""
    mv = memoryview(data)
    sha1 = hashlib.sha1
    aes_t = bytes.fromhex(KH.PC_AES_KEY_SHA1)
    lut_t = bytes.fromhex(KH.PC_LUT_SHA1)
    key_t = {bytes.fromhex(h): i for i, h in enumerate(KH.PC_NG_KEY_SHA1)} if want_ng else {}
    tab_t: dict[bytes, list[int]] = {}
    if want_ng:
        for i, h in enumerate(KH.PC_NG_DECRYPT_TABLE_SHA1):
            tab_t.setdefault(bytes.fromhex(h), []).append(i)
    aes = lut = None
    keys: dict[int, bytes] = {}
    tabs: dict[int, bytes] = {}
    end = len(data)
    for p in range(0, end - 32, align):
        if aes is None and sha1(mv[p : p + 32]).digest() == aes_t:
            aes = bytes(mv[p : p + 32])
        if lut is None and p + 256 <= end and sha1(mv[p : p + 256]).digest() == lut_t:
            lut = bytes(mv[p : p + 256])
        if want_ng:
            if p + NG_KEY_SIZE <= end:
                i = key_t.get(sha1(mv[p : p + NG_KEY_SIZE]).digest())
                if i is not None:
                    keys[i] = bytes(mv[p : p + NG_KEY_SIZE])
            if p + NG_TABLE_SIZE <= end:
                ids = tab_t.get(sha1(mv[p : p + NG_TABLE_SIZE]).digest())
                if ids:
                    for i in ids:
                        tabs[i] = bytes(mv[p : p + NG_TABLE_SIZE])
    return aes, lut, keys, tabs


def assemble_keys(
    aes: bytes | None, lut: bytes | None, keys: dict[int, bytes], tabs: dict[int, bytes], source: str
) -> GameKeys:
    k = GameKeys()
    k.aes_key = aes
    if aes is not None:
        k.sources["aes"] = source
    if lut is not None:
        k.lut = lut
        k.sources["lut"] = source
    else:
        k.sources["lut"] = "computed (tolower + '\\\\'->'/'), verified by SHA-1"
    if len(keys) == NG_KEY_COUNT:
        k.ng_keys = [keys[i] for i in range(NG_KEY_COUNT)]
        k.sources["ng_keys"] = source
    if len(tabs) == NG_ROUNDS * 16:
        k.ng_tables = tables_from_bytes(b"".join(tabs[i] for i in range(NG_ROUNDS * 16)))
        k.sources["ng_tables"] = source
    return k


# ---------------------------------------------------------------------------
# CodeWalker magic.dat (user-supplied file; never downloaded or committed)


class DotNetRandom:
    """System.Random(int seed) as specified by .NET's compat (Knuth subtractive)
    generator, reimplemented from its MIT-licensed reference source."""

    _MAX = 0x7FFFFFFF

    def __init__(self, seed: int) -> None:
        def i32(v: int) -> int:
            v &= 0xFFFFFFFF
            return v - (1 << 32) if v & 0x80000000 else v

        sa = [0] * 56
        sub = self._MAX if seed == -(1 << 31) else abs(seed)
        mj = i32(161803398 - sub)
        sa[55] = mj
        mk = 1
        ii = 0
        for _ in range(1, 55):
            ii += 21
            if ii >= 55:
                ii -= 55
            sa[ii] = mk
            mk = i32(mj - mk)
            if mk < 0:
                mk = i32(mk + self._MAX)
            mj = sa[ii]
        for _ in range(1, 5):
            for i in range(1, 56):
                n = i + 30
                if n >= 55:
                    n -= 55
                sa[i] = i32(sa[i] - sa[1 + n])
                if sa[i] < 0:
                    sa[i] = i32(sa[i] + self._MAX)
        self._sa = sa
        self._inext = 0
        self._inextp = 21

    def sample(self) -> int:
        a = self._inext + 1
        if a >= 56:
            a = 1
        b = self._inextp + 1
        if b >= 56:
            b = 1
        v = self._sa[a] - self._sa[b]
        if v == self._MAX:
            v -= 1
        if v < 0:
            v += self._MAX
        self._sa[a] = v
        self._inext = a
        self._inextp = b
        return v

    def next_bytes(self, n: int) -> bytes:
        s = self.sample
        return bytes(s() & 0xFF for _ in range(n))


def decode_codewalker_magic(blob: bytes, aes_key: bytes) -> GameKeys:
    """Unlocks CodeWalker's magic.dat with the AES key from the user's exe.

    Layout after unlocking (deflate stream): NG keys (27472 bytes), NG decrypt
    tables (278528), hash LUT (256), AWC key (16; unused here).
    """
    h = joaat_bytes(aes_key)
    seed = h - (1 << 32) if h & 0x80000000 else h
    rnd = DotNetRandom(seed)
    n = len(blob)
    streams = [np.frombuffer(rnd.next_bytes(n), dtype=np.uint8) for _ in range(4)]
    m = np.frombuffer(blob, dtype=np.uint8).astype(np.int32)
    for s in streams:
        m = m - s
    db = (m & 0xFF).astype(np.uint8).tobytes()
    db = aes_decrypt(db, aes_key)
    raw = zlib.decompressobj(-15).decompress(db)
    nk, nt = NG_KEY_COUNT * NG_KEY_SIZE, NG_ROUNDS * 16 * NG_TABLE_SIZE
    if len(raw) < nk + nt + 256:
        raise KeyError_("magic.dat decoded to an unexpected size")
    k = GameKeys(aes_key=aes_key)
    k.ng_keys = split_ng_keys(raw[:nk])
    k.ng_tables = tables_from_bytes(raw[nk : nk + nt])
    k.lut = raw[nk + nt : nk + nt + 256]
    return k


# ---------------------------------------------------------------------------


def keys_cache_dir() -> Path:
    return cache_dir() / "gta5_keys"


_LOADED: GameKeys | None = None


def load_keys(
    exe_path: Path | None = None,
    magic_path: Path | None = None,
    use_cache: bool = True,
    require_ng: bool = True,
) -> GameKeys:
    """Finds, validates and caches all key material (see module docstring)."""
    global _LOADED
    if _LOADED is not None and use_cache and (_LOADED.has_ng or not require_ng):
        return _LOADED
    cdir = keys_cache_dir()
    keys = GameKeys()
    if use_cache and cdir.is_dir():
        keys = GameKeys.load_dir(cdir)
        if keys.validate():
            keys = GameKeys()
    exe_path = exe_path or (gta5_dir() / "GTA5.exe")
    changed = False
    if keys.aes_key is None or (require_ng and not keys.has_ng and exe_path.is_file() and "ng_scan" not in keys.sources):
        if not exe_path.is_file():
            raise KeyError_(f"GTA5.exe not found at {exe_path}")
        found = scan_exe(exe_path, want_ng=not keys.has_ng)
        keys.aes_key = keys.aes_key or found.aes_key
        keys.lut = found.lut
        keys.sources.update(found.sources)
        if found.has_ng:
            keys.ng_keys, keys.ng_tables = found.ng_keys, found.ng_tables
        keys.sources["ng_scan"] = "found" if found.has_ng else "not present in exe"
        changed = True
    if not keys.has_ng:
        imp = cdir / "import"
        kf, tf = imp / "gtav_ng_key.dat", imp / "gtav_ng_decrypt_tables.dat"
        if kf.is_file() and tf.is_file():
            keys.ng_keys = split_ng_keys(kf.read_bytes())
            keys.ng_tables = tables_from_bytes(tf.read_bytes())
            keys.sources["ng_keys"] = keys.sources["ng_tables"] = "user-supplied dump (SHA-1 verified)"
            changed = True
    if not keys.has_ng and magic_path is not None:
        if keys.aes_key is None:
            raise KeyError_("magic.dat needs the AES key from GTA5.exe")
        m = decode_codewalker_magic(Path(magic_path).read_bytes(), keys.aes_key)
        keys.ng_keys, keys.ng_tables, keys.lut = m.ng_keys, m.ng_tables, m.lut
        keys.sources["ng_keys"] = keys.sources["ng_tables"] = (
            "CodeWalker magic.dat unlocked with the exe's AES key (SHA-1 verified)"
        )
        changed = True
    bad = keys.validate()
    if bad:
        raise KeyError_(f"key material failed SHA-1 validation: {bad[:8]}")
    if keys.aes_key is None:
        raise KeyError_("AES key not found in GTA5.exe")
    if changed:
        keys.save(cdir)
    if require_ng and not keys.has_ng:
        raise KeyError_(
            "NG keys/decrypt tables are not present in this GTA5.exe on disk (its code "
            "sections are packed). Supply them via _tools/cache/gta5_keys/import/ or "
            "`python -m gta5.keys --magic <CodeWalker magic.dat>`."
        )
    _LOADED = keys
    return keys


def _main() -> None:
    import argparse

    ap = argparse.ArgumentParser(description="Locate and cache GTA V key material.")
    ap.add_argument("--exe", type=Path, default=None)
    ap.add_argument("--magic", type=Path, default=None, help="path to CodeWalker magic.dat")
    ap.add_argument("--no-cache", action="store_true")
    a = ap.parse_args()
    try:
        k = load_keys(a.exe, a.magic, use_cache=not a.no_cache, require_ng=False)
    except KeyError_ as e:
        raise SystemExit(str(e))
    print("AES:", "ok" if k.has_aes else "missing")
    print("NG :", "ok" if k.has_ng else "missing")
    print("sources:", json.dumps(k.sources, indent=1))
    print("cache:", keys_cache_dir())


if __name__ == "__main__":
    _main()
