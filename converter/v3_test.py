"""Pack v3 check on a small test region: the emissive and artificial-ambient
vertex data (build_quest_pack.merge_unit, MERGE_VERSION 6) of the buildings
around a pose, merged into one unit, for scripts/capture/quest_v3_test.gd.

    _tools\\py\\Scripts\\python.exe converter\\v3_test.py [--scene legion_square] [--radius 250]

Inputs (read only): the desktop scene of the pose (gamedata/scenes/<scene>.json,
its archetype .glb and .dds files, see build_scene.py), in the main checkout
when this is a worktree. Output (gitignored): gamedata/env/v3test/
(unit.qmesh, layers/<n>.png at 256 px, index.json). It does not touch the
Quest pack: the check renders this unit alone.
"""

from __future__ import annotations

import argparse
import json
import sys
from pathlib import Path

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parent))

import build_quest_pack as q  # noqa: E402
from gta5.gltf import read_glb  # noqa: E402
from gta5.paths import REPO_ROOT  # noqa: E402

OUT = REPO_ROOT / "gamedata" / "env" / "v3test"
LAYER = 256


def data_root() -> Path:
    """gamedata of this checkout, or of the main checkout from a worktree."""
    here = REPO_ROOT / "gamedata"
    if (here / "scenes").is_dir():
        return here
    return REPO_ROOT.parents[2] / "gamedata"


class TestPages(q.TexBase):
    """One layer per texture, in order of first use (single test array)."""

    def __init__(self) -> None:
        super().__init__(LAYER)
        self.keys: list[str] = []

    def layer(self, arr: int, key: str | None) -> tuple[str, int]:
        k = self.norm(key)
        if k not in self.keys:
            self.keys.append(k)
        return "test", self.keys.index(k)

    def terrain(self, keys: list) -> tuple[str, list]:
        return "test", [self.layer(0, k)[1] for k in keys]


def emissive_archetypes(scene: dict, models: Path) -> set[str]:
    out = set()
    for name, a in scene["archetypes"].items():
        p = models / Path(a["glb"]).name
        if not p.is_file():
            continue
        doc, _b = read_glb(p.read_bytes())
        if any("emissive" in m.get("extras", {}).get("shader", "") for m in doc.get("materials", [])):
            out.add(name)
    return out


def night_unit(a) -> int:
    """The entities the game draws at 23:00 but not at 14:00 around the scene's
    camera (time-archetype flags), merged with the v3 vertex data: what the
    Quest pack misses at night. Rendered over the streamed pack."""
    import build_scene as bs
    from PIL import Image
    ms = bs.MapState()
    scene = json.loads((data_root() / "scenes" / f"{a.scene}.json").read_text())
    cam = np.array(scene["pose"]["pos"], np.float64)
    day = {(yi, i) for yi, i, _ in bs.resolve(ms, cam, 14, 1.0)["drawn"]}
    night = [(yi, i, d) for yi, i, d in bs.resolve(ms, cam, 23, 1.0)["drawn"] if (yi, i) not in day and d <= a.radius]
    hashes = sorted({int(ms.entities(yi)[i]["archetype"]) for yi, i, _ in night})
    exp = bs.export_all(hashes, 6)
    ok = {h: v for h, v in exp.items() if "error" not in v}
    q.MODEL_DIR = bs.MODEL_DIR
    q.TEX_DIR = bs.TEX_DIR
    items = []
    for yi, i, _d in night:
        e = ms.entities(yi)[i]
        h = int(e["archetype"])
        if h in ok:
            items.append((Path(ok[h]["glb"]).stem, "high", bs.godot_transform(e)))
    gb = TestPages()
    surfs, _g = q.merge_unit(gb, items, 1.5)
    out = OUT.parent / "v3night"
    (out / "layers").mkdir(parents=True, exist_ok=True)
    st = q.write_qmesh(out / "unit.qmesh", list(surfs.values()))
    for i, k in enumerate(gb.keys):
        img = q.dds_rgba(q.TEX_DIR / f"{k}.dds", LAYER) if k != q.WHITE else None
        im = Image.fromarray(img, "RGBA").resize((LAYER, LAYER)) if img is not None else Image.new("RGBA", (LAYER, LAYER), (255, 255, 255, 255))
        im.save(out / "layers" / f"{i}.png")
    n_em = sum(int((p[5][:, 1] < -0.5).sum()) for s in surfs.values() for p in s.prims)
    info = {"scene": a.scene, "night_only_entities": len(night), "archetypes": len(hashes), "failed": len(exp) - len(ok),
            "layers": len(gb.keys), "emissive_vertices": n_em, "tris": int(sum(s.tris() for s in surfs.values())), "qmesh": st}
    (out / "index.json").write_text(json.dumps(info))
    print(json.dumps({k: v for k, v in info.items() if k != "qmesh"}))
    return 0


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--scene", default="legion_square")
    ap.add_argument("--radius", type=float, default=250.0)
    ap.add_argument("--night", action="store_true",
                    help="the night-only time archetypes (CTimeArchetypeDef, drawn 20-06 h: lit-window overlays, "
                         "ground / wall light sources) around the pose instead, exported to this checkout")
    a = ap.parse_args()
    if a.night:
        return night_unit(a)
    root = data_root()
    q.MODEL_DIR = root / "models" / "map"
    q.TEX_DIR = root / "textures"
    scene = json.loads((root / "scenes" / f"{a.scene}.json").read_text())
    em = emissive_archetypes(scene, q.MODEL_DIR)
    items = [(name, "high", xf) for name, _lvl, d, xf, _sh in scene["instances"] if name in em and d <= a.radius]
    gb = TestPages()
    surfs, _g = q.merge_unit(gb, items, 1.5)
    OUT.mkdir(parents=True, exist_ok=True)
    (OUT / "layers").mkdir(exist_ok=True)
    st = q.write_qmesh(OUT / "unit.qmesh", list(surfs.values()))
    from PIL import Image
    for i, k in enumerate(gb.keys):
        img = q.dds_rgba(q.TEX_DIR / f"{k}.dds", LAYER) if k != q.WHITE else None
        im = Image.fromarray(img, "RGBA").resize((LAYER, LAYER)) if img is not None else Image.new("RGBA", (LAYER, LAYER), (255, 255, 255, 255))
        im.save(OUT / "layers" / f"{i}.png")
    n_em = 0
    for s in surfs.values():
        for p in s.prims:
            n_em += int((p[5][:, 1] < -0.5).sum())
    info = {"scene": a.scene, "archetypes_emissive": len(em), "entities": len(items), "layers": len(gb.keys),
            "emissive_vertices": n_em, "tris": int(sum(s.tris() for s in surfs.values())), "qmesh": st}
    (OUT / "index.json").write_text(json.dumps(info))
    print(json.dumps({k: v for k, v in info.items() if k != "qmesh"}))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
