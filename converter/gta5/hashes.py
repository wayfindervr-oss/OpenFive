"""String hashing used by GTA V, plus a hash -> name dictionary.

joaat ("Jenkins one-at-a-time") is the general-purpose RAGE hash, documented at
https://en.wikipedia.org/wiki/Jenkins_hash_function. Asset names (archetypes, files, ymaps, txds)
are hashed lower-case; parser/meta field and type names are hashed with their
exact case (``meta_hash("CEntityDef")``).

ng_hash is the variant used to pick the NG key for an archive or file entry.
It folds the name through a 256-byte lookup table first; that table is
``tolower`` plus ``'\\' -> '/'`` (verified against its published SHA-1).
"""

from __future__ import annotations

import json
import os
from dataclasses import dataclass, field
from typing import Iterable

_M = 0xFFFFFFFF


def joaat_bytes(data: bytes, h: int = 0) -> int:
    for c in data:
        h = (h + c) & _M
        h = (h + (h << 10)) & _M
        h ^= h >> 6
    h = (h + (h << 3)) & _M
    h ^= h >> 11
    h = (h + (h << 15)) & _M
    return h


def joaat(text: str, lower: bool = True) -> int:
    """Jenkins one-at-a-time hash. Lower-cases first unless ``lower=False``."""
    if lower:
        text = text.lower()
    return joaat_bytes(text.encode("utf-8"))


def as_hash(v: "int | str | None") -> int:
    """Meta/PSO name fields are hashes, but PSO files may store the string
    itself; normalise both to the lower-case joaat hash."""
    if v is None:
        return 0
    if isinstance(v, str):
        return joaat(v) if v else 0
    return int(v)


def meta_hash(name: str) -> int:
    """Case-sensitive joaat, used for meta/PSO type and field names."""
    return joaat_bytes(name.encode("utf-8"))


def _make_ng_lut() -> bytes:
    lut = bytearray(range(256))
    for c in range(ord("A"), ord("Z") + 1):
        lut[c] = c + 32
    lut[ord("\\")] = ord("/")
    return bytes(lut)


NG_LUT: bytes = _make_ng_lut()


def ng_hash(name: str, lut: bytes = NG_LUT) -> int:
    """Hash used to select one of the 101 NG keys."""
    result = 0
    for ch in name:
        c = ord(ch)
        temp = (1025 * ((lut[c & 0xFF] if c < 256 else (c & 0xFF)) + result)) & _M
        result = ((temp >> 6) ^ temp) & _M
    nine = (9 * result) & _M
    return (32769 * ((nine >> 11) ^ nine)) & _M


@dataclass
class NameDict:
    """hash -> name for every string we have seen (file names, archetypes...).

    The populated dictionary is derived from game data, so it is only ever
    written under ``_tools/cache`` (never committed).
    """

    names: dict[int, str] = field(default_factory=dict)

    def add(self, name: str) -> int:
        h = joaat(name)
        self.names.setdefault(h, name.lower())
        return h

    def add_many(self, names: Iterable[str]) -> None:
        for n in names:
            self.add(n)

    def add_file_name(self, file_name: str) -> None:
        """Adds a file name both with and without its extension."""
        self.add(file_name)
        stem, dot, _ext = file_name.rpartition(".")
        if dot and stem:
            self.add(stem)

    def get(self, h: int) -> str | None:
        return self.names.get(h)

    def label(self, h: int) -> str:
        n = self.names.get(h)
        return n if n is not None else f"0x{h:08X}"

    def __contains__(self, h: int) -> bool:
        return h in self.names

    def __len__(self) -> int:
        return len(self.names)

    def save(self, path: str) -> None:
        os.makedirs(os.path.dirname(path), exist_ok=True)
        tmp = path + ".tmp"
        with open(tmp, "w", encoding="utf-8") as f:
            json.dump({f"{k:08x}": v for k, v in sorted(self.names.items())}, f)
        os.replace(tmp, path)

    @classmethod
    def load(cls, path: str) -> "NameDict":
        with open(path, encoding="utf-8") as f:
            raw = json.load(f)
        return cls({int(k, 16): v for k, v in raw.items()})
