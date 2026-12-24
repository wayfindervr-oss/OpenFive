"""The AWC key (``PC_AWC_KEY``, 4 x u32) used by RSXXTEA in encrypted AWCs.

Unlike the archive keys, no public SHA-1 digest of this key exists (gta-toolkit
does not list it; CodeWalker ships it inside ``magic.dat``). So it can be
supplied two ways, and both are checked by *known plaintext*, never trusted:

1. ``--magic <CodeWalker magic.dat>``: the user's own copy of CodeWalker's
   blob, unlocked with the AES key from the user's exe (the same path
   ``keys.py`` already accepts). The AWC key is the 16 bytes after the LUT.
2. A memory scan of the running game (proposal for the lead:
   ``scripts/audio/proposals/dump_awc_key.patch``): every 16-byte window of
   the game image is tried as the key against a small whole-file-encrypted
   AWC from the install; the right key is the one that turns it into a valid
   ``ADAT`` header. This is identification by known plaintext, not by a
   published hash, so it needs the lead's sign-off under CLAUDE.md's key rule.

The verified key is cached as ``_tools/cache/gta5_keys/awc_key.bin`` (gitignored).

    _tools\\py\\Scripts\\python.exe -m gta5.audio_keys --magic path\\to\\magic.dat
    _tools\\py\\Scripts\\python.exe -m gta5.audio_keys --check
"""

from __future__ import annotations

import argparse
import struct
import sys
import zlib
from pathlib import Path

import numpy as np

if __package__ in (None, ""):
    sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
    __package__ = "gta5"

from . import audio_awc as A  # noqa: E402
from .keys import keys_cache_dir  # noqa: E402

try:
    from numba import njit
except Exception:  # pragma: no cover
    def njit(*a, **k):  # type: ignore[no-redef]
        return a[0] if a and callable(a[0]) else (lambda f: f)


def awc_key_path() -> Path:
    return keys_cache_dir() / "awc_key.bin"


def load_awc_key() -> bytes | None:
    p = awc_key_path()
    if p.is_file():
        k = p.read_bytes()
        if len(k) == 16:
            return k
    return None


def header_is_valid(plain: bytes) -> bool:
    """True when ``plain`` starts with a self-consistent AWC header + chunk table."""
    if len(plain) < 24 or struct.unpack_from("<I", plain, 0)[0] != A.AWC_MAGIC:
        return False
    try:
        A.parse_awc(plain)
    except A.AwcKeyRequired:
        return True  # header and table are fine; the payload is separately encrypted
    except Exception:
        return False
    return True


def verify_awc_key(key: bytes, probes: list[bytes]) -> bool:
    """Decrypts each whole-file-encrypted probe AWC and checks its header."""
    if not probes:
        return False
    for p in probes:
        if not header_is_valid(A.rsxxtea_decrypt(p, key)):
            return False
    return True


@njit(cache=True)
def _scan(buf: np.ndarray, probe: np.ndarray, step: int, delta: np.uint32, xor: np.uint32) -> int:
    """Index of the first 16-byte window of ``buf`` (as 4 u32 at ``step``-byte
    alignment) that decrypts ``probe``'s first word to 'ADAT', else -1."""
    n = probe.shape[0]
    rounds0 = 6 + 52 // n
    v = np.empty(n, dtype=np.uint32)
    key = np.empty(4, dtype=np.uint32)
    last = buf.shape[0] - 16
    off = 0
    while off <= last:
        for k in range(4):
            b = off + 4 * k
            key[k] = np.uint32(buf[b]) | (np.uint32(buf[b + 1]) << 8) | (np.uint32(buf[b + 2]) << 16) | (np.uint32(buf[b + 3]) << 24)
        if key[0] != 0 or key[1] != 0:
            for i in range(n):
                v[i] = probe[i]
            rounds = rounds0
            s = np.uint32((rounds * 0x9E3779B9) & 0xFFFFFFFF)
            y = v[0]
            while rounds > 0:
                e = (s >> np.uint32(2)) & np.uint32(3)
                for p in range(n - 1, -1, -1):
                    z = v[p - 1] if p > 0 else v[n - 1]
                    mx = (((z >> np.uint32(5)) ^ (y << np.uint32(2))) + ((y >> np.uint32(3)) ^ (z << np.uint32(4)))) ^ (
                        (s ^ y) + (key[(np.uint32(p) & np.uint32(3)) ^ e] ^ z ^ xor))
                    v[p] = v[p] - mx
                    y = v[p]
                s = s - delta
                rounds -= 1
            if v[0] == np.uint32(0x54414441):
                return off
        off += step
    return -1


def find_awc_key(buf: bytes, probes: list[bytes], step: int = 4) -> bytes | None:
    """Known-plaintext search of a memory image for the AWC key (see module doc)."""
    if not probes:
        return None
    probe = min(probes, key=len)
    pw = np.frombuffer(probe[: len(probe) // 4 * 4], dtype="<u4").astype(np.uint32)
    arr = np.frombuffer(buf, dtype=np.uint8)
    start = 0
    while True:
        i = _scan(arr[start:], pw, step, np.uint32(A.XXTEA_DELTA), np.uint32(A.RS_XOR))
        if i < 0:
            return None
        k = bytes(buf[start + i : start + i + 16])
        if verify_awc_key(k, probes):
            return k
        start += i + step


def awc_key_from_magic(blob: bytes, aes_key: bytes) -> bytes:
    """CodeWalker magic.dat -> the 16-byte AWC key (after keys, tables and LUT)."""
    from .hashes import joaat_bytes
    from .keys import NG_KEY_COUNT, NG_KEY_SIZE, NG_ROUNDS, NG_TABLE_SIZE, DotNetRandom, aes_decrypt

    h = joaat_bytes(aes_key)
    seed = h - (1 << 32) if h & 0x80000000 else h
    rnd = DotNetRandom(seed)
    n = len(blob)
    streams = [np.frombuffer(rnd.next_bytes(n), dtype=np.uint8) for _ in range(4)]
    m = np.frombuffer(blob, dtype=np.uint8).astype(np.int32)
    for s in streams:
        m = m - s
    db = aes_decrypt((m & 0xFF).astype(np.uint8).tobytes(), aes_key)
    raw = zlib.decompressobj(-15).decompress(db)
    off = NG_KEY_COUNT * NG_KEY_SIZE + NG_ROUNDS * 16 * NG_TABLE_SIZE + 256
    if len(raw) < off + 16:
        raise ValueError("magic.dat has no AWC key")
    return raw[off : off + 16]


def probe_awcs(limit: int = 8) -> list[bytes]:
    """Small whole-file-encrypted AWCs from the install (known-plaintext probes)."""
    from .keys import load_keys
    from .paths import gta5_dir
    from .rpf import RpfArchive, walk

    keys = load_keys()
    out: list[tuple[int, bytes]] = []
    for rel in (r"x64\audio\sfx\STREAMED_AMBIENCE.rpf", r"x64\audio\sfx\ONESHOT_AMBIENCE.rpf"):
        p = gta5_dir() / rel
        if not p.is_file():
            continue
        with RpfArchive.open(p, keys, rel) as a:
            for ar in walk(a):
                for e in ar.files():
                    if e.ext != "awc":
                        continue
                    d = ar.read_binary(e)
                    if struct.unpack_from("<I", d, 0)[0] != A.AWC_MAGIC and len(d) % 4 == 0 and len(d) <= 64 * 1024:
                        out.append((len(d), d))
    out.sort(key=lambda t: t[0])
    return [d for _n, d in out[:limit]]


def _main() -> None:
    ap = argparse.ArgumentParser(description="Supply / check the AWC key.")
    ap.add_argument("--magic", type=Path, help="CodeWalker magic.dat (user's own copy)")
    ap.add_argument("--check", action="store_true", help="verify the cached key against the install")
    a = ap.parse_args()
    probes = probe_awcs()
    print(f"{len(probes)} whole-file-encrypted probe AWCs (smallest {len(probes[0]) if probes else 0} bytes)")
    if a.magic:
        from .keys import load_keys

        k = awc_key_from_magic(a.magic.read_bytes(), load_keys(require_ng=False).aes_key)  # type: ignore[arg-type]
        if not verify_awc_key(k, probes):
            raise SystemExit("magic.dat AWC key does not decrypt the install's AWCs")
        awc_key_path().parent.mkdir(parents=True, exist_ok=True)
        awc_key_path().write_bytes(k)
        print(f"AWC key verified by known plaintext and cached in {awc_key_path()}")
    if a.check:
        k = load_awc_key()
        print("cached key:", "missing" if k is None else ("valid" if verify_awc_key(k, probes) else "INVALID"))


if __name__ == "__main__":
    _main()
