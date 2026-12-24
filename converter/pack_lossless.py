"""Memory round 5 (11-01): which lossless texture imports the headset's packs actually ship.

Reads each Godot .pck's directory (format 2-4, unencrypted: core/io/file_access_pack.cpp), takes the .png.import files
it carries, and checks the checkout's gamedata import of each: Lossless / Lossy (compress/mode 0 / 1) imports are RGBA8
with no mip chain in GPU memory. Prints, per pack, the count and the MB as RGBA8 against ETC2 with mips (the same
estimate as fix_texture_imports), and writes the union, filtered to the 3D texture folders, as a list for
`fix_texture_imports.py --list`.

    _tools\\py\\Scripts\\python.exe converter\\pack_lossless.py build\\questcity_population.pck ... --out build\\mem5_lossless.txt

Kept lossless (2D, drawn at their own size): gamedata/quest/loading (loading screens), gamedata/ui,
gamedata/weapons/tex (the weapon shop's commonmenu icons); the weapons' tint palettes (*_dpal: lookup tables).
"""
from __future__ import annotations

import argparse
import struct
import sys
from collections import Counter
from dataclasses import dataclass, field
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

from fix_texture_imports import REPO, is_lossless, png_has_alpha, png_size  # noqa: E402

MAGIC = 0x43504447   # "GDPC"
# the 3D texture folders whose imports are rewritten (prefixes under the checkout)
INCLUDE = ("gamedata/vehicles/", "gamedata/population/", "gamedata/weapons/models/", "gamedata/weapons/decals/",
           "gamedata/props/")
EXCLUDE = ("gamedata/weapons/tex/",)
# lookup tables kept exact: the weapons' tint palettes (`*_dpal`, read with filter_nearest by WeaponMaterials' shader)
EXCLUDE_SUFFIX = ("_dpal.png.import",)


def pck_paths(pck: Path) -> list[str]:
    """The paths in a pack's directory, without the res:// prefix."""
    out: list[str] = []
    with pck.open("rb") as f:
        magic, ver = struct.unpack("<II", f.read(8))
        if magic != MAGIC or not 2 <= ver <= 4:
            raise ValueError(f"{pck}: not a pack of format 2-4")
        f.read(12)                                    # engine version
        flags, = struct.unpack("<I", f.read(4))
        if flags & 1:
            raise ValueError(f"{pck}: encrypted directory")
        f.read(8)                                     # file base
        if ver >= 3:
            off, = struct.unpack("<Q", f.read(8))
            f.seek(off)
        else:
            f.read(64)
        n, = struct.unpack("<I", f.read(4))
        for _ in range(n):
            sl, = struct.unpack("<I", f.read(4))
            out.append(f.read(sl).split(b"\0")[0].decode("utf-8", "replace").removeprefix("res://"))
            f.read(16 + 16 + 4)                       # offset, size, md5, flags
    return out


@dataclass
class PackLossless:
    name: str
    imports: list[str] = field(default_factory=list)
    rgba8_bytes: int = 0
    vram_bytes: float = 0.0
    groups: Counter = field(default_factory=Counter)


def scan(pck: Path, root: Path) -> PackLossless:
    r = PackLossless(pck.name)
    for p in pck_paths(pck):
        if not p.endswith(".png.import") or not p.startswith(INCLUDE) or p.startswith(EXCLUDE) or p.endswith(EXCLUDE_SUFFIX):
            continue
        imp = root / p
        try:
            text = imp.read_text(encoding="utf-8", errors="replace")
        except OSError:
            continue
        if not is_lossless(text):
            continue
        png = imp.with_name(imp.name[: -len(".import")])
        w, h = png_size(png)
        r.imports.append(p)
        r.rgba8_bytes += w * h * 4
        r.vram_bytes += w * h * (1.0 if png_has_alpha(png) else 0.5) * 4.0 / 3.0
        r.groups[p.split("/")[1]] += 1
    return r


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("packs", nargs="+")
    ap.add_argument("--root", default=str(REPO), help="the checkout whose gamedata imports are checked")
    ap.add_argument("--out", default="", help="the union list for fix_texture_imports.py --list")
    a = ap.parse_args(argv)
    union: set[str] = set()
    for p in a.packs:
        r = scan(Path(p), Path(a.root))
        union.update(r.imports)
        print(f"[pack_lossless] {r.name}: {len(r.imports)} lossless imports {dict(r.groups)}: "
              f"{r.rgba8_bytes / 1048576:.0f} MB as RGBA8 -> ~{r.vram_bytes / 1048576:.0f} MB VRAM-compressed with mips")
    print(f"[pack_lossless] union {len(union)}")
    if a.out:
        Path(a.out).write_text("".join(s + "\n" for s in sorted(union)), encoding="utf-8")
    return 0


if __name__ == "__main__":
    sys.exit(main())
