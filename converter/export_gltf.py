"""Export one archetype (or drawable) from the player's install to a .glb.

    _tools\\py\\Scripts\\python.exe converter\\export_gltf.py <archetype> [<archetype> ...]
        [--lod high|med|low|vlow] [--out DIR] [--godot] [--vertex-colors]

Lookup: the archetype (from every YTYP, via the asset index) names its
drawable dictionary (YDD, keyed by the archetype hash) or, without one, a
YDR or YFT with the archetype's own name. Textures are searched in the
drawable's embedded dictionary, then the archetype's texture dictionary and
its parent chain (gtxd), then a YTD with the drawable's own name.

Output: ``_tools/cache/export/<name>.glb`` plus ``<name>.json`` (what was
used and missing). ``--godot`` also copies the .glb to ``gamedata/models/``
(gitignored) so Godot can import it as ``res://gamedata/models/<name>.glb``.
Everything written is derived from the player's files and stays out of git.
"""

from __future__ import annotations

import argparse
import json
import shutil
import sys
from dataclasses import asdict
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

from gta5.assets import ArchiveCache, AssetIndex  # noqa: E402
from gta5.drawable import Drawable, parse_ydd, parse_ydr, parse_yft  # noqa: E402
from gta5.export import drawable_to_gltf  # noqa: E402
from gta5.hashes import joaat  # noqa: E402
from gta5.paths import REPO_ROOT, cache_dir  # noqa: E402
from gta5.ytd import Texture, TextureDictionary, parse_ytd  # noqa: E402


class Resolver:
    def __init__(self, idx: AssetIndex | None = None) -> None:
        self.idx = idx or AssetIndex.load_or_build()
        self.ac = ArchiveCache()
        self._txd: dict[int, TextureDictionary | None] = {}

    def txd(self, h: int) -> TextureDictionary | None:
        if h not in self._txd:
            loc = self.idx.locate("ytd", h)
            self._txd[h] = parse_ytd(self.ac.read(loc)) if loc else None
        return self._txd[h]

    def drawable(self, name: str) -> tuple[Drawable, dict, list[str]]:
        """-> (drawable, archetype info or {}, provenance notes)."""
        h = joaat(name)
        arch = self.idx.archetype(h) or {}
        notes = []
        if arch.get("drawable_dictionary"):
            dd_h = arch["drawable_dictionary"]
            loc = self.idx.locate("ydd", dd_h)
            if loc is None:
                raise FileNotFoundError(f"drawable dictionary {self.idx.name(dd_h)} not found")
            dd = parse_ydd(self.ac.read(loc))
            d = dd.get(h)
            if d is None:
                raise KeyError(f"{name} not in {self.idx.name(dd_h)}")
            notes.append(f"ydd {loc[0]}/{loc[1]}")
            return d, arch, notes
        for key in ([arch["asset_name"]] if arch.get("asset_name") else []) + [h]:
            loc = self.idx.locate("ydr", key)
            if loc:
                notes.append(f"ydr {loc[0]}/{loc[1]}")
                return parse_ydr(self.ac.read(loc)), arch, notes
            loc = self.idx.locate("yft", key)
            if loc:
                notes.append(f"yft {loc[0]}/{loc[1]}")
                fr = parse_yft(self.ac.read(loc))
                if fr.drawable is None:
                    raise ValueError(f"{name}: fragment without drawable")
                return fr.drawable, arch, notes
        raise FileNotFoundError(f"no archetype, ydr or yft named {name}")

    def texture_lookup(self, d: Drawable, arch: dict, notes: list[str]):
        sources: list[tuple[str, TextureDictionary]] = []
        if d.embedded_textures is not None:
            sources.append(("embedded", d.embedded_textures))
        chain = self.idx.txd_chain(arch.get("texture_dictionary", 0)) if arch else []
        own = joaat(d.name) if d.name else 0
        for th in chain + ([own] if own and own not in chain else []):
            t = self.txd(th)
            if t is not None:
                sources.append((self.idx.name(th), t))
        notes.append("texture sources: " + " -> ".join(n for n, _ in sources))

        def lookup(tex_name: str) -> Texture | None:
            for _n, td in sources:
                t = td.get(tex_name)
                if t is not None:
                    return t
            return None

        return lookup


def export(name: str, res: Resolver, out_dir: Path, lod: str, godot: bool, vertex_colors: bool) -> dict:
    d, arch, notes = res.drawable(name)
    lookup = res.texture_lookup(d, arch, notes)
    g, rep = drawable_to_gltf(d, lookup, lod=lod, name=name, vertex_colors=vertex_colors)
    out_dir.mkdir(parents=True, exist_ok=True)
    glb = out_dir / f"{name}.glb"
    glb.write_bytes(g.to_glb())
    info = {
        "archetype": name,
        "drawable": d.name,
        "source": notes,
        "bb_min": d.bb_min,
        "bb_max": d.bb_max,
        "lod_stats": d.lod_stats(),
        "archetype_bb": [arch.get("bb_min"), arch.get("bb_max")] if arch else None,
        "lod_dist": arch.get("lod_dist") if arch else None,
        "export": asdict(rep),
        "glb": str(glb),
        "glb_bytes": glb.stat().st_size,
    }
    if godot:
        gd = REPO_ROOT / "gamedata" / "models"
        gd.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(glb, gd / glb.name)
        info["godot"] = f"res://gamedata/models/{glb.name}"
    (out_dir / f"{name}.json").write_text(json.dumps(info, indent=1))
    return info


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("names", nargs="+")
    ap.add_argument("--lod", default="high", choices=("high", "med", "low", "vlow"))
    ap.add_argument("--out", type=Path, default=cache_dir() / "export")
    ap.add_argument("--godot", action="store_true", help="also copy to gamedata/models for Godot import")
    ap.add_argument("--vertex-colors", action="store_true", help="write vertex colour 0 as COLOR_0")
    a = ap.parse_args()
    res = Resolver()
    rc = 0
    for n in a.names:
        try:
            info = export(n.lower(), res, a.out, a.lod, a.godot, a.vertex_colors)
            e = info["export"]
            print(f"{n}: {e['lod']} {e['primitives']} prims {e['vertices']} verts {e['triangles']} tris, "
                  f"{len(e['textures_used'])} textures, missing {e['textures_missing']}, "
                  f"winding agreement {e['winding_agreement']:.3f}{' (flipped)' if e['flipped'] else ''} -> {info['glb']}")
        except Exception as ex:  # noqa: BLE001
            print(f"{n}: FAILED {type(ex).__name__}: {ex}", file=sys.stderr)
            rc = 1
    return rc


if __name__ == "__main__":
    raise SystemExit(main())
