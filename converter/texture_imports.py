r"""Godot import settings for exported runtime textures (vehicles, props, population): VRAM
compressed with mipmaps, as charexport.write_texture_import does for peds.

    _tools\py\Scripts\python.exe converter	exture_imports.py gamedataehicles gamedata\props

Textures bound at runtime never trigger the editor's 3D detection, so without an .import of our
own they import lossless and without mipmaps: raw RGBA8 in VRAM (16 MB per 2048^2). On the
2026-10-08 headset build the traffic's vehicle textures alone took ~950 MB of VRAM that way."""
from __future__ import annotations

import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

from gta5.charexport import write_texture_import  # noqa: E402


def main() -> int:
    n = changed = 0
    for root in sys.argv[1:]:
        for png in Path(root).rglob("*.png"):
            imp = png.with_name(png.name + ".import")
            before = imp.read_text() if imp.is_file() else ""
            write_texture_import(png)
            n += 1
            if imp.read_text() != before:
                changed += 1
    print(f"{n} textures, {changed} import settings rewritten")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
