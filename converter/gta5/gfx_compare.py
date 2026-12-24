"""Side-by-side numeric check of our UI renders against the game's reference rows.

Flat rows (``+ui:<scenario>``): the reference frame ``bar/reference/<row>.png`` and
``<row>.rect.txt`` (pixel rectangle the movie covered, written by the capture
script); our render ``captures/ui/<scenario>.png``. The reference crop is resampled
to our render's size, then we report:

* ``mae``: mean absolute error per channel (0..255),
* ``ssim``: structural similarity of the luminance (8x8 windows, no third-party code),
* ``shift``: the integer offset (dx, dy) that best aligns the two edge maps (+-8 px),
* ``colour``: mean RGB of each image and their difference,
* a contact sheet ``<out>/<row>_cmp.png``: reference | ours | |difference| x4.

Context rows (``+ui:hud`` / ``+ui:pause``) are compared on regions given in
1280 x 720 units (frontend.xml / pausemenu.xml placements scaled to the frame).
"""

from __future__ import annotations

import json
from pathlib import Path

import numpy as np

# screen-fraction regions of the in-context rows (frontend.xml minimap, pausemenu.xml movies)
CONTEXT_REGIONS = {
    # the 191 x 136 minimap stage as measured on ui_ctx_hud_legion (1760 x 990): mask 27..275 x
    # 800..958 px = stage 6..185 x 8..123 -> stage origin (18.7, 788.9), 1.385 px per unit
    "hud": {"radar": (18.7 / 1760, 788.9 / 990, 264.6 / 1760, 188.4 / 990)},
    "pause": {"header": (0.162, 0.078, 0.6782, 0.145), "map": (0.1615, 0.222, 0.679, 0.598),
              # instructional buttons strip, bottom right (measured bar 985..1732 x 942..975 at 1760)
              "buttons": (970 / 1760, 932 / 990, 775 / 1760, 54 / 990)},
    # the phone screen as projected in ui_ctx_phone_legion (best-SSIM box; the 3D phone tilts
    # the screen slightly, so this axis-aligned box is approximate)
    "phone": {"screen": (1480 / 1760, 640 / 990, 218 / 1760, 320 / 990)},
}
# our render per context row, and whether it is a full-screen assembly (then cropped by the
# same region) or just the movie stage
CONTEXT_OURS = {"hud": ("radar_legion", False), "pause": ("pause_map", True), "phone": ("phone_ctx_trevor", False)}


def _lum(a: np.ndarray) -> np.ndarray:
    a = a.astype(np.float64)
    return 0.299 * a[..., 0] + 0.587 * a[..., 1] + 0.114 * a[..., 2]


def ssim(a: np.ndarray, b: np.ndarray, win: int = 8) -> float:
    """Mean SSIM over non-overlapping windows of the luminance (Wang et al. 2004 constants)."""
    x, y = _lum(a), _lum(b)
    h, w = (x.shape[0] // win) * win, (x.shape[1] // win) * win
    if h == 0 or w == 0:
        return 1.0
    x = x[:h, :w].reshape(h // win, win, w // win, win).swapaxes(1, 2).reshape(-1, win * win)
    y = y[:h, :w].reshape(h // win, win, w // win, win).swapaxes(1, 2).reshape(-1, win * win)
    mx, my = x.mean(1), y.mean(1)
    vx, vy = x.var(1), y.var(1)
    cxy = ((x - mx[:, None]) * (y - my[:, None])).mean(1)
    c1, c2 = (0.01 * 255) ** 2, (0.03 * 255) ** 2
    s = ((2 * mx * my + c1) * (2 * cxy + c2)) / ((mx * mx + my * my + c1) * (vx + vy + c2))
    return float(s.mean())


def _edges(a: np.ndarray) -> np.ndarray:
    l = _lum(a)
    gx = np.zeros_like(l)
    gy = np.zeros_like(l)
    gx[:, 1:-1] = l[:, 2:] - l[:, :-2]
    gy[1:-1, :] = l[2:, :] - l[:-2, :]
    return np.hypot(gx, gy)


def best_shift(a: np.ndarray, b: np.ndarray, r: int = 8) -> tuple[int, int]:
    ea, eb = _edges(a), _edges(b)
    best, arg = -1.0, (0, 0)
    h, w = ea.shape
    for dy in range(-r, r + 1):
        for dx in range(-r, r + 1):
            sa = ea[max(0, dy):h + min(0, dy), max(0, dx):w + min(0, dx)]
            sb = eb[max(0, -dy):h + min(0, -dy), max(0, -dx):w + min(0, -dx)]
            v = float((sa * sb).sum()) / max(1.0, float(np.sqrt((sa * sa).sum() * (sb * sb).sum())))
            if v > best:
                best, arg = v, (dx, dy)
    return arg


# parts of reference rows to leave out: (x0, y0, x1, y1) fractions of the row's rectangle
IGNORE = {
    # a stray window covered the left of the capture (title, MAP and BRIEF tabs)
    "ui_pause_header": [(0.0, 0.0, 0.36, 1.0)],
    "ui_minimap_bars": [(0.0, 0.0, 0.33, 0.36)],
}


def compare_images(ref: np.ndarray, ours: np.ndarray, ignore: list | None = None) -> dict:
    """Both RGB uint8 of the same size; `ignore` boxes are copied from ours into ref."""
    if ignore:
        ref = ref.copy()
        h, w = ref.shape[:2]
        for x0, y0, x1, y1 in ignore:
            ref[int(y0 * h):int(y1 * h), int(x0 * w):int(x1 * w)] = ours[int(y0 * h):int(y1 * h), int(x0 * w):int(x1 * w)]
    d = np.abs(ref.astype(np.int32) - ours.astype(np.int32))
    return {"mae": float(d.mean()), "mae_rgb": [float(v) for v in d.reshape(-1, 3).mean(0)],
            "ssim": ssim(ref, ours), "shift": best_shift(ref, ours),
            "colour_ref": [float(v) for v in ref.reshape(-1, 3).mean(0)],
            "colour_ours": [float(v) for v in ours.reshape(-1, 3).mean(0)]}


def _load_rgb(p: Path):
    from PIL import Image
    return Image.open(p).convert("RGB")


def crop_reference(ref_png: Path, rect_txt: Path | None, region: tuple | None = None):
    img = _load_rgb(ref_png)
    if rect_txt is not None and rect_txt.is_file():
        x, y, w, h = [float(v) for v in rect_txt.read_text().split()[:4]]
        return img.crop((round(x), round(y), round(x + w), round(y + h)))
    if region is not None:
        W, H = img.size
        fx, fy, fw, fh = region
        return img.crop((round(fx * W), round(fy * H), round((fx + fw) * W), round((fy + fh) * H)))
    return img


def sheet(ref, ours, out: Path) -> None:
    from PIL import Image
    a = np.asarray(ref, np.int32)
    b = np.asarray(ours, np.int32)
    d = np.clip(np.abs(a - b) * 4, 0, 255).astype(np.uint8)
    w, h = ours.size
    s = Image.new("RGB", (w * 3 + 20, h), (255, 0, 255))
    s.paste(ref, (0, 0))
    s.paste(ours, (w + 10, 0))
    s.paste(Image.fromarray(d), (2 * w + 20, 0))
    out.parent.mkdir(parents=True, exist_ok=True)
    s.save(out)


def composite_over(ref_region, black_png: Path, white_png: Path, region: tuple):
    """Our full-screen assembly rendered on black and on white mattes, laid over the reference's
    own background: out = B + (W - B) / 255 * ref. Only the UI layer then differs; translucent
    UI (tab and button backgrounds) is applied over the reference's, so those read darker."""
    from PIL import Image
    crops = []
    for p in (black_png, white_png):
        im = _load_rgb(p)
        W, H = im.size
        fx, fy, fw, fh = region
        crops.append(im.crop((round(fx * W), round(fy * H), round((fx + fw) * W), round((fy + fh) * H))))
    b = np.asarray(crops[0], np.float64)
    w = np.asarray(crops[1], np.float64)
    r = np.asarray(ref_region.resize(crops[0].size, Image.LANCZOS), np.float64)
    out = np.clip(b + (w - b) / 255.0 * r, 0, 255).astype(np.uint8)
    return Image.fromarray(out)


def compare_row(ref_png: Path, ours_png: Path, rect_txt: Path | None = None, region: tuple | None = None,
                out_sheet: Path | None = None, ignore: list | None = None, crop_ours: bool = False) -> dict:
    from PIL import Image
    ours = _load_rgb(ours_png)
    if crop_ours and region is not None:
        W, H = ours.size
        fx, fy, fw, fh = region
        ours = ours.crop((round(fx * W), round(fy * H), round((fx + fw) * W), round((fy + fh) * H)))
    ref = crop_reference(ref_png, rect_txt, region).resize(ours.size, Image.LANCZOS)
    res = compare_images(np.asarray(ref), np.asarray(ours), ignore)
    if out_sheet is not None:
        sheet(ref, ours, out_sheet)
    return res


def compare_all(repo: Path, out_dir: Path, log=print, ref_dir: Path | None = None) -> dict:
    """Every row of scripts/ui/proposals/shots_ui.csv (or bar/shots_ui.csv) whose reference exists."""
    import csv
    rows_csv = repo / "bar" / "shots_ui.csv"
    if not rows_csv.is_file():
        rows_csv = repo / "scripts" / "ui" / "proposals" / "shots_ui.csv"
    import os
    ref_dir = ref_dir or Path(os.environ.get("QC_UI_REF", str(repo / "bar" / "reference")))
    ours_dir = repo / "captures" / "ui"
    report: dict = {}
    with open(rows_csv, newline="") as f:
        for row in csv.DictReader(f):
            name = row["name"]
            spec = row["weather"].split("+ui:", 1)[-1] if "+ui:" in row["weather"] else ""
            ref = ref_dir / f"{name}.png"
            if not ref.is_file():
                report[name] = {"status": "no reference yet"}
                continue
            if spec in CONTEXT_REGIONS:
                # preferred: our engine's whole scene (scripts/capture/ui_ctx_<spec>.gd)
                scene = repo / "captures" / "ui_ctx" / f"{spec}.png"
                if scene.is_file():
                    for reg, box in list(CONTEXT_REGIONS[spec].items()) + [("frame", (0.0, 0.0, 1.0, 1.0))]:
                        res = compare_row(ref, scene, None, box, out_dir / f"{name}_{reg}_cmp.png", crop_ours=True)
                        res["mode"] = "whole scene"
                        report[f"{name}:{reg}"] = res
                    continue
                ours_name, full = CONTEXT_OURS[spec]
                for reg, box in CONTEXT_REGIONS[spec].items():
                    ours = ours_dir / f"{ours_name}.png"
                    white = ours_dir / f"{ours_name}_white.png"
                    black = ours if full else ours_dir / f"{ours_name}_black.png"
                    if full and black.is_file() and white.is_file():
                        from PIL import Image
                        ref_c = crop_reference(ref, None, box)
                        comp = composite_over(ref_c, black, white, box if full else (0.0, 0.0, 1.0, 1.0))
                        refa = np.asarray(ref_c.resize(comp.size, Image.LANCZOS))
                        res = compare_images(refa, np.asarray(comp))
                        res["mode"] = "ui over reference background"
                        sheet(Image.fromarray(refa), comp, out_dir / f"{name}_{reg}_cmp.png")
                        report[f"{name}:{reg}"] = res
                        continue
                    if ours.is_file():
                        report[f"{name}:{reg}"] = compare_row(ref, ours, None, box, out_dir / f"{name}_{reg}_cmp.png",
                                                              crop_ours=full)
                continue
            ours = ours_dir / f"{spec}.png"
            if not ours.is_file():
                report[name] = {"status": f"no render {ours.name}"}
                continue
            report[name] = compare_row(ref, ours, ref_dir / f"{name}.rect.txt", None, out_dir / f"{name}_cmp.png",
                                       IGNORE.get(name))
    out_dir.mkdir(parents=True, exist_ok=True)
    (out_dir / "ui_compare.json").write_text(json.dumps(report, indent=1))
    for k, v in report.items():
        log(f"{k}: {v if 'status' in v else 'mae %.1f ssim %.3f shift %s' % (v['mae'], v['ssim'], v['shift'])}")
    return report


if __name__ == "__main__":
    from .paths import REPO_ROOT
    compare_all(REPO_ROOT, REPO_ROOT / "captures" / "ui" / "compare")
