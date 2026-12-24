"""Cloth page check, alpha-weighted (pack v10 fix round, item 3).

cloth_twin_preview.py + preview_cloth_twins.gd write `twins_blocks.tsv`: per
unit and re-exported cloth primitive, the copies found in the pack's units with
the page / layer each is drawn with and a "thumbnail distance" (4 x 4 RGB block
means of the page layer against the glb diffuse). That distance counts the
colour under alpha 0: the pack's page layers carry bled colour there
(write_page / _keep_coverage), the DDS whatever the artist left (often black),
and a non-square texture is stretched to the square layer. Bunting, tape and
banner textures (cloth_spec_alpha, alpha mean 50-180 / 255) then score 0.1-0.8
while drawn with the right layer.

This script re-scores every block over a threshold: page layer (gamedata/quest/t
<page>.png, layers stacked vertically) against each diffuse of the archetype's
glb resized to the layer, 8 x 8 block means of RGB weighted by the texture's
alpha, plus the mean alpha difference; and, as a control, the same against the
page's next layer. A block is wrong when the best diffuse still differs
(> --max, 0.05).

    _tools\\py\\Scripts\\python.exe converter\\cloth_page_check.py <twins_blocks.tsv> [--over 0.10] [--max 0.05]
"""
from __future__ import annotations

import argparse
import json
import sys
from pathlib import Path

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parent))

import build_quest_pack as bq  # noqa: E402
from gta5.gltf import read_glb  # noqa: E402

PAGES = bq.QUEST_DIR / "t"
MODELS = bq.MODEL_DIR


def block_means(rgb: np.ndarray, w: np.ndarray, n: int = 8) -> tuple[np.ndarray, np.ndarray]:
    """n x n block means of rgb (H, W, 3) weighted by w (H, W) and each block's mean weight."""
    h, wd = rgb.shape[:2]
    t = np.zeros((n, n, 3))
    cov = np.zeros((n, n))
    for r, rr in enumerate(np.array_split(np.arange(h), n)):
        for c, cc in enumerate(np.array_split(np.arange(wd), n)):
            cell = rgb[rr][:, cc].reshape(-1, 3)
            ww = w[rr][:, cc].reshape(-1)
            s = float(ww.sum())
            t[r, c] = (cell * ww[:, None]).sum(0) / s if s > 1e-6 else 0.0
            cov[r, c] = s / max(len(ww), 1)
    return t, cov


def layer_distance(tex: np.ndarray, layer: np.ndarray, min_cover: float = 0.05) -> tuple[float, float]:
    """(alpha-weighted RGB distance, mean alpha difference) of a texture (RGBA
    0..1, already at the layer's size) and a page layer (RGBA 0..1)."""
    a = tex[..., 3]
    ta, cov = block_means(tex[..., :3], a)
    la, _ = block_means(layer[..., :3], a)
    m = cov > min_cover
    rgb = float(np.abs(ta - la)[m].mean()) if m.any() else 0.0
    return rgb, float(np.abs(a - layer[..., 3]).mean())


def main() -> int:
    from PIL import Image
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("blocks")
    ap.add_argument("--over", type=float, default=0.10, help="re-score copies whose thumbnail distance is over this")
    ap.add_argument("--max", type=float, default=0.05, help="alpha-weighted distance over which a copy is on a wrong page")
    a = ap.parse_args()
    rows = [ln.split("\t") for ln in Path(a.blocks).read_text().splitlines()[1:] if ln.strip()]
    pages: dict[str, np.ndarray] = {}
    diffuse: dict[str, list] = {}

    def page_layer(page: str, k: int) -> np.ndarray:
        if page not in pages:
            pages[page] = np.asarray(Image.open(PAGES / f"{page}.png").convert("RGBA")).astype(np.float32) / 255.0
        im = pages[page]
        w = im.shape[1]
        return im[(k % (im.shape[0] // w)) * w:((k % (im.shape[0] // w)) + 1) * w]

    def diffuses(arch: str) -> list:
        if arch not in diffuse:
            doc, _ = read_glb((MODELS / f"{arch}.glb").read_bytes())
            out = []
            for m in doc.get("materials", []):
                c = bq.classify(m.get("extras", {}))
                if c and c[1].get("diffuse"):
                    out.append(c[1]["diffuse"])
            diffuse[arch] = out
        return diffuse[arch]

    seen: dict = {}
    copies = flagged = wrong = 0
    for r in rows:
        arch = r[1].split(":")[0]
        for run in json.loads(r[3]):
            copies += 1
            if float(run[4]) <= a.over:
                continue
            flagged += 1
            key = (arch, run[3])
            if key not in seen:
                page, k = run[3].split("/")
                lay = page_layer(page, int(k))
                ctrl = page_layer(page, int(k) + 1)
                best = None
                for d in diffuses(arch):
                    img = bq.dds_rgba(bq.TEX_DIR / f"{d}.dds", lay.shape[0])
                    if img is None:
                        continue
                    tex = np.asarray(Image.fromarray(img, "RGBA").resize((lay.shape[1], lay.shape[0]), Image.BILINEAR)).astype(np.float32) / 255.0
                    rgb, alpha = layer_distance(tex, lay)
                    c_rgb, _ = layer_distance(tex, ctrl)
                    if best is None or rgb < best[0]:
                        best = (rgb, alpha, c_rgb if ctrl is not lay else float("nan"), d)
                seen[key] = best
                bad = best is None or best[0] > a.max
                print(("WRONG " if bad else "ok    ") + f"{arch:36s} {run[3]:22s} thumb {float(run[4]):.3f} -> "
                      + (f"alpha-weighted {best[0]:.3f}, alpha {best[1]:.3f} (next layer {best[2]:.3f}) {best[3]}" if best else "no diffuse"))
            best = seen[key]
            wrong += best is None or best[0] > a.max
    print(f"{copies} cloth copies, {flagged} over thumbnail {a.over}, {len(seen)} (archetype, page layer) pairs re-scored, "
          f"{wrong} copies on a wrong page (alpha-weighted > {a.max})")
    return 1 if wrong else 0


if __name__ == "__main__":
    raise SystemExit(main())
