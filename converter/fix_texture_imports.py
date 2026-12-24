"""Memory round 4 (11-01): textures the exporters left to Godot's import defaults.

Godot imports a PNG with no .import settings as "Lossless" without mipmaps (detect_3d would turn it into VRAM
compression the first time the editor UI sees it used in 3D; the game binds these at run time, so it never does).
On the headset a lossless texture is RGBA8 in GPU memory with no mip chain: a 1024 x 1024 dashboard is 4 MB
instead of 0.7 MB (ETC2 with mips). The ped exporter writes VRAM-compressed imports (charexport.write_texture_import:
"left alone they import lossless without mipmaps"); the vehicle exporter (gta5/vehexport.write_png) and the weapon
models' textures (extracted by the glTF importer) did not, nor some ped variant folders. Packs built from the main
checkout (questcity_population / _population_delta / _weapons, 10-14 .. 10-22): 23 car models entirely lossless
(~55-65 MB each as RGBA8: bus, airbus, coach, banshee, picador, tornado, voodoo2, sabregt ...), 247 ped textures
(163 MB), 376 weapon model textures (372 MB).

This rewrites every lossless .png.import under the given folders with the settings the other vehicle and ped
textures already have (VRAM compressed: S3TC / BPTC on the desktop, ETC2 / ASTC on the Quest; mipmaps; normal maps
keep three channels). Then re-import (Godot --headless --import) and rebuild the packs that carry them.

    _tools\\py\\Scripts\\python.exe converter\\fix_texture_imports.py [--dry-run] [dirs...]

Default folders: gamedata/vehicles, gamedata/population/peds, gamedata/weapons/models, gamedata/weapons/decals,
gamedata/props (309 lossless, 120 MB). Not the loading screens or the UI (2D, drawn at their own size).
"""
from __future__ import annotations

import argparse
import struct
import sys
from dataclasses import dataclass
from pathlib import Path

REPO = Path(__file__).resolve().parent.parent

# The [params] of the VRAM-compressed vehicle imports already in gamedata (e.g. vehicles/asterope/tex), which
# charexport.write_texture_import also writes; Godot rewrites [remap] / [deps] when it imports.
PARAMS = (
    "compress/mode=2\ncompress/high_quality=false\ncompress/lossy_quality=0.7\ncompress/uastc_level=0\n"
    "compress/rdo_quality_loss=0.0\ncompress/hdr_compression=1\ncompress/normal_map=2\ncompress/channel_pack=0\n"
    "mipmaps/generate=true\nmipmaps/limit=-1\nroughness/mode=0\nroughness/src_normal=\"\"\n"
    "process/channel_remap/red=0\nprocess/channel_remap/green=1\nprocess/channel_remap/blue=2\n"
    "process/channel_remap/alpha=3\nprocess/fix_alpha_border=true\nprocess/premult_alpha=false\n"
    "process/normal_map_invert_y=false\nprocess/hdr_as_srgb=false\nprocess/hdr_clamp_exposure=false\n"
    "process/size_limit=0\ndetect_3d/compress_to=0\n"
)
DEFAULT_DIRS = ["gamedata/vehicles", "gamedata/population/peds", "gamedata/weapons/models", "gamedata/weapons/decals",
                "gamedata/props"]


@dataclass
class Result:
    files: int = 0
    lossless: int = 0
    rewritten: int = 0
    rgba8_bytes: int = 0       # the lossless textures as the GPU holds them now (RGBA8, no mips)
    vram_bytes: float = 0.0    # the same at ETC2 with mips (RGB 0.5 / RGBA 1 byte a pixel; ~1 on average, x 4/3)


def png_size(p: Path) -> tuple[int, int]:
    try:
        with p.open("rb") as f:
            hd = f.read(26)
    except OSError:
        return 0, 0
    if hd[:8] != b"\x89PNG\r\n\x1a\n":
        return 0, 0
    w, h = struct.unpack(">II", hd[16:24])
    return w, h


def png_has_alpha(p: Path) -> bool:
    try:
        with p.open("rb") as f:
            hd = f.read(26)
    except OSError:
        return True
    return len(hd) >= 26 and hd[25] in (4, 6)   # colour type: grey + alpha, RGBA


def is_lossless(text: str) -> bool:
    return "compress/mode=0" in text or "compress/mode=1" in text


def rewrite(text: str) -> str:
    """The import file with VRAM-compressed parameters; [remap] / [deps] kept (Godot refreshes them)."""
    head = text.split("[params]")[0].rstrip() + "\n\n" if "[params]" in text else \
        '[remap]\n\nimporter="texture"\ntype="CompressedTexture2D"\n\n'
    return head + "[params]\n\n" + PARAMS


def fix(dirs: list[Path], dry_run: bool) -> Result:
    return fix_files([imp for d in dirs for imp in sorted(d.rglob("*.png.import"))], dry_run)


def fix_files(imports: list[Path], dry_run: bool) -> Result:
    """The given .png.import files (memory round 5: `--list`, the imports the headset's packs ship)."""
    r = Result()
    for imp in imports:
        if not imp.is_file():
            continue
        r.files += 1
        text = imp.read_text(encoding="utf-8", errors="replace")
        if not is_lossless(text):
            continue
        r.lossless += 1
        png = imp.with_name(imp.name[: -len(".import")])
        w, h = png_size(png)
        r.rgba8_bytes += w * h * 4
        r.vram_bytes += w * h * (1.0 if png_has_alpha(png) else 0.5) * 4.0 / 3.0
        if not dry_run:
            imp.write_text(rewrite(text), encoding="utf-8", newline="\n")
            r.rewritten += 1
    return r


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("dirs", nargs="*", help="folders under the repo (default: %s)" % ", ".join(DEFAULT_DIRS))
    ap.add_argument("--dry-run", action="store_true", help="count only")
    ap.add_argument("--root", default=str(REPO), help="the checkout whose gamedata to fix")
    ap.add_argument("--list", default="", help="a file of .png.import paths under the root, one a line (memory round 5: "
                    "the lossless imports the headset's packs ship, from pack_lossless.py); replaces the folders")
    a = ap.parse_args(argv)
    root = Path(a.root)
    if a.list:
        names = [ln.strip() for ln in Path(a.list).read_text(encoding="utf-8").splitlines() if ln.strip()]
        r = fix_files([root / n.removeprefix("res://") for n in names], a.dry_run)
    else:
        dirs = [root / d for d in (a.dirs or DEFAULT_DIRS)]
        r = fix([d for d in dirs if d.is_dir()], a.dry_run)
    print(f"[fix_texture_imports] {r.files} imports, {r.lossless} lossless "
          f"({r.rgba8_bytes / 1048576:.0f} MB as RGBA8 -> ~{r.vram_bytes / 1048576:.0f} MB VRAM-compressed with mips), "
          f"{r.rewritten} rewritten{' (dry run)' if a.dry_run else ''}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
