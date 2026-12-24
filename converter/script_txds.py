"""The texture dictionaries the shop scripts draw their menus with (shops round 10-27), from the player's install:
every ``shopui_*`` dictionary of x64/textures/script_txds.rpf (the shops' banners: ShopUI_Title_CarMod, _LowEndFashion,
_GunClub, _Barber, _Tattoos ...), CommonMenu and Shared (the menus' arrows, ticks, gradients), as
gamedata/ui/tex/<dict>/<texture>.png + _index.json (gfx_export.export_textures: what GfxLibrary.texture reads; the
UI pack carries gamedata/ui).

    _tools\\py\\Scripts\\python.exe converter\\script_txds.py [extra dict ...]
"""

from __future__ import annotations

import argparse
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

from gta5.paths import REPO_ROOT  # noqa: E402

OUT = REPO_ROOT / "gamedata" / "ui"
ALWAYS = ["commonmenu", "commonmenutu", "shared"]
PREFIXES = ("shopui_",)


def wanted(name: str) -> bool:
    n = name.lower()
    return n in ALWAYS or n.startswith(PREFIXES)


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("extra", nargs="*")
    a = ap.parse_args(argv)
    from gta5.assets import ArchiveCache, AssetIndex
    from gta5.gfx_export import export_textures
    idx = AssetIndex.load_or_build()
    ac = ArchiveCache()
    names = set(x.lower() for x in a.extra)
    for h, ls in idx.files.get("ytd", {}).items():
        if any("script_txds" in l[0].lower() for l in ls):
            nm = (idx.names.get(h) or "").lower()
            if nm and wanted(nm):
                names.add(nm)
    n = 0
    for nm in sorted(names):
        got = export_textures(nm, OUT, ac, idx)
        n += len(got)
        print(f"{nm}: {len(got)} textures")
    print(f"{len(names)} dictionaries, {n} textures -> {OUT / 'tex'}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
