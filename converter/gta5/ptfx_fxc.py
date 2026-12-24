"""The parameter table of a compiled RAGE effect (``.fxc``, magic ``rgxe``): per variable its name, UI
name, annotations (UIName: the artists' description, UIMin / UIMax / UIStep ...) and default values.
Used for the particle sprite shader's own defaults and the meaning of its variables (``ptfx_sprite.fxc``:
DirNormalBias "lerp(N.L, 1.0f, t)", NormalArc, CameraShrink ...).

    cd converter
    ..\\_tools\\py\\Scripts\\python.exe -m gta5.ptfx_fxc [ptfx_sprite]   # prints the table

Layout (CodeWalker's public ``FxcFile`` reader; THIRD_PARTY.md): a variable is
``type u8, count u8, slot u8, group u8`` then a length-prefixed name, a length-prefixed UI name, two u32
(buffer offset, a hash), an annotation count u8 and per annotation a length-prefixed name, a type u8
(0 int, 1 float, 2 string) and its value, then a value count u8 and that many float32 defaults. Rather
than walking the shader programs before the tables, the reader finds the table by its variables: it
starts at the earliest offset from which a chain of entries parses through a known variable name.
"""

from __future__ import annotations

import struct
import sys
from dataclasses import dataclass, field
from pathlib import Path

if __package__ in (None, ""):
    sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
    __package__ = "gta5"

SHADER_DIR = ("common.rpf", "shaders/win32_40_final/")


@dataclass
class FxcVar:
    name: str
    ui_name: str
    annotations: dict = field(default_factory=dict)
    defaults: list = field(default_factory=list)


def _pstr(b: bytes, i: int) -> tuple[str, int]:
    n = b[i]
    return b[i + 1:i + 1 + n].rstrip(b"\x00").decode("latin-1"), i + 1 + n


def _entry(b: bytes, i: int) -> tuple[FxcVar, int]:
    name, i = _pstr(b, i)
    ui, i = _pstr(b, i)
    i += 8
    ann: dict = {}
    na = b[i]
    i += 1
    for _ in range(na):
        an, i = _pstr(b, i)
        t = b[i]
        i += 1
        if t == 0:
            v = struct.unpack_from("<i", b, i)[0]
            i += 4
        elif t == 1:
            v = round(struct.unpack_from("<f", b, i)[0], 6)
            i += 4
        elif t == 2:
            v, i = _pstr(b, i)
        else:
            raise ValueError(f"annotation type {t}")
        ann[an] = v
    nv = b[i]
    i += 1
    vals = [round(x, 6) for x in struct.unpack_from(f"<{nv}f", b, i)]
    return FxcVar(name, ui, ann, vals), i + 4 * nv


def variable_table(b: bytes, anchor: str) -> list[FxcVar]:
    """The table holding the variable `anchor` (its last occurrence: the material parameters follow the
    programs' reflection data)."""
    key = bytes([len(anchor) + 1]) + anchor.encode() + b"\x00"
    at = b.rfind(key)
    if at < 0:
        raise ValueError(f"{anchor} not in the effect")
    for s in range(max(0, at - 16000), at + 1):
        if not (2 <= b[s] <= 80 and b[s + 1] == ord("g")):
            continue
        out, i, hit = [], s, False
        try:
            while True:
                v, j = _entry(b, i)
                if not v.name.startswith("g") or not v.ui_name:
                    break
                out.append(v)
                hit = hit or i == at
                i = j + 4
        except (ValueError, struct.error, IndexError, UnicodeDecodeError):
            pass
        if hit:
            return out
    raise ValueError("table not found")


def main(argv: list[str] | None = None) -> int:
    import json
    import os

    from .assets import ArchiveCache
    from .ptfx_export import out_root

    name = (argv or sys.argv[1:] or ["ptfx_sprite"])[0]
    ac = ArchiveCache()
    b = bytes(ac.read((SHADER_DIR[0], SHADER_DIR[1] + name + ".fxc")))
    ac.close()
    table = variable_table(b, "gNormalArc")
    for v in table:
        print(f"{v.name:24s} default {v.defaults}  {str(v.annotations.get('UIName', ''))[:100]}")
    out = out_root() / f"{name}_vars.json"
    if os.environ.get("QC_NO_WRITE") != "1":
        out.write_text(json.dumps({v.ui_name.lower(): {"defaults": v.defaults, "ui": v.annotations.get("UIName", "")}
                                   for v in table}, indent=1))
        print(f"wrote {out}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
