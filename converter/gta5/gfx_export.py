"""Scaleform movies -> data the Godot Scaleform player (scripts/ui/) loads.

For each movie ``<name>.gfx`` (highest-priority copy in the install) we write
``gamedata/ui/movies/<name>.json`` and the textures it can show as PNG under
``gamedata/ui/tex/<txd>/<texture>.png`` (gitignored; derived from the player's
files at convert time, never committed).

JSON layout (pixels = twips / 20)::

    {"name", "version", "w", "h", "fps", "frames", "bg": [r,g,b,a],
     "chars": {id: character},  "root": sprite,
     "exports": {name: id}, "imports": [[url, id, name]],
     "init": [[sprite id, block]], "blocks": [block, ...], "txd": "<name>",
     "grids": {id: [x0,y0,x1,y1]}}

characters (``"t"``):
  ``shape``  ``{"b": bounds, "d": [draw]}``, draw = ``{"k": "s", "c": rgba,
             "v": tris}`` (solid), ``{"k": "b", "img": id, "v", "uv", "sm",
             "rp"}`` (bitmap), ``{"k": "g", "tex": png, "v", "uv", "rad"}``
             (gradient baked to a ramp/radial texture);
  ``sprite`` ``{"n": frame count, "f": [frame]}``, frame = ``{"l": label,
             "c": [cmd], "a": [block index]}``, cmd = ``{"d": depth, ...}``
             (PlaceObject: ``mv, id, m, cx, r, nm, cd, ca, bm, fl``;
             RemoveObject: ``rm: 1``);
  ``edit``   DefineEditText fields; ``text`` static text records;
  ``img``    external image -> ``{"txd", "tex", "w", "h"}``;
  ``font``   reference to a font in the font library (by name);
  ``morph``  start shape only (``"d"``) plus the end shape (``"d2"``).

AVM1 blocks: ``{"ops": [[code, arg], ...]}``; branch targets, function body
ends, With/Try ranges are converted from byte offsets to op indices. Push
values: strings, numbers, booleans and null as JSON; ``{"u": 0}`` undefined,
``{"r": n}`` register, ``{"c": n}`` constant-pool index.

Fonts: ``gamedata/ui/fonts/<lib>.json`` = ``{"fonts": {export name: font}}``,
font = ``{"name", "bold", "italic", "em", "asc", "desc", "lead",
"glyphs": {code: [advance, tris]}, "kern": {"c1,c2": adv}}``.
"""

from __future__ import annotations

import json
import math
import os
from pathlib import Path
from typing import Any

from . import gfx
from .gfx import (Action, ActionBlock, Const, EditText, ExternalImage, FillStyle, Font, MorphShape,
                  Movie, PlaceObject, Register, RemoveObject, Shape, Sprite, StaticText, Undefined)
from .gfx_geom import (apply_matrix, glyph_triangles, invert_matrix, shape_fill_segments,
                       shape_line_polylines, stroke_polyline, triangulate)

TW = 20.0
SHAPE_TOL = 2.0      # twips (0.1 px)


def _r(v: float) -> float:
    return round(v, 3)


def _px_list(tris: list[float]) -> list[float]:
    return [round(v / TW, 3) for v in tris]


def _mat(m: tuple | None) -> list[float] | None:
    if m is None:
        return None
    a, b, c, d, tx, ty = m
    return [_r(a), _r(b), _r(c), _r(d), _r(tx / TW), _r(ty / TW)]


# ---------------------------------------------------------------------------
# gradients


def _ramp(stops: list[tuple[int, tuple]], n: int = 256) -> list[tuple[int, int, int, int]]:
    out = []
    for i in range(n):
        t = i * 255.0 / (n - 1)
        if t <= stops[0][0]:
            out.append(stops[0][1])
            continue
        if t >= stops[-1][0]:
            out.append(stops[-1][1])
            continue
        for k in range(len(stops) - 1):
            r0, c0 = stops[k]
            r1, c1 = stops[k + 1]
            if r0 <= t <= r1:
                f = 0.0 if r1 == r0 else (t - r0) / (r1 - r0)
                out.append(tuple(int(round(c0[j] + (c1[j] - c0[j]) * f)) for j in range(4)))
                break
    return out


def gradient_image(fs: FillStyle):
    """Bakes a gradient fill: linear -> 256x1 ramp; radial/focal -> 128x128."""
    from PIL import Image
    g = fs.gradient
    assert g is not None
    stops = g.stops or [(0, (0, 0, 0, 255)), (255, (0, 0, 0, 255))]
    ramp = _ramp(stops)
    if fs.kind == 0x10:
        img = Image.new("RGBA", (256, 1))
        img.putdata(ramp)
        return img, False
    import numpy as np
    N = 128
    ys, xs = np.mgrid[0:N, 0:N]
    gx = (xs + 0.5) / N * 2 - 1
    gy = (ys + 0.5) / N * 2 - 1
    if fs.kind == 0x13 and g.focal:
        # focal point on the x axis: t = |p - f| / (distance from f to the circle along p - f)
        fx = max(-0.99, min(0.99, g.focal))
        dx = gx - fx
        dy = gy
        a = dx * dx + dy * dy
        b = 2 * fx * dx
        c = fx * fx - 1
        disc = np.maximum(b * b - 4 * a * c, 0)
        s = (-b + np.sqrt(disc)) / np.maximum(2 * a, 1e-9)
        t = np.where(a > 1e-12, 1 / np.maximum(s, 1e-9), 0)
    else:
        t = np.sqrt(gx * gx + gy * gy)
    idx = np.clip((t * 255).astype(int), 0, 255)
    arr = np.array(ramp, dtype=np.uint8)[idx]
    return Image.fromarray(arr, "RGBA"), True


# ---------------------------------------------------------------------------
# shapes


class ExportContext:
    def __init__(self, movie: Movie, out_root: Path, txd: str) -> None:
        self.movie = movie
        self.out_root = out_root
        self.txd = txd
        self.grad_n = 0
        self.stats = {"tris": 0, "draws": 0}

    def gradient_png(self, fs: FillStyle) -> tuple[str, bool]:
        img, radial = gradient_image(fs)
        rel = f"grad/{self.movie.name.rsplit('.', 1)[0]}_{self.grad_n}.png"
        self.grad_n += 1
        p = self.out_root / "tex" / rel
        p.parent.mkdir(parents=True, exist_ok=True)
        img.save(p)
        return rel, radial


def _fill_draw(ctx: ExportContext, shape: Shape, fi: int, fs: FillStyle) -> dict | None:
    segs = shape_fill_segments(shape, fi, SHAPE_TOL)
    tris = triangulate(segs)
    if not tris:
        return None
    return _style_draw(ctx, fs, tris)


def _style_draw(ctx: ExportContext, fs: FillStyle, tris: list[float]) -> dict | None:
    ctx.stats["tris"] += len(tris) // 6
    ctx.stats["draws"] += 1
    v = _px_list(tris)
    if fs.kind == 0x00:
        return {"k": "s", "c": list(fs.color), "v": v}
    if fs.is_bitmap:
        ch = ctx.movie.characters.get(fs.bitmap_id)
        w = h = 1.0
        if isinstance(ch, ExternalImage):
            w, h = float(ch.width or 1), float(ch.height or 1)
        inv = invert_matrix(fs.matrix or (1, 0, 0, 1, 0, 0))
        uv = []
        for i in range(0, len(tris), 2):
            bx, by = apply_matrix(inv, tris[i], tris[i + 1])
            uv.extend((round(bx / w, 5), round(by / h, 5)))
        if fs.bitmap_id == 0xFFFF or ch is None:
            return {"k": "s", "c": [0, 0, 0, 0], "v": v}
        return {"k": "b", "img": fs.bitmap_id, "v": v, "uv": uv,
                "sm": fs.bitmap_smooth, "rp": fs.bitmap_repeat}
    # gradient
    rel, radial = ctx.gradient_png(fs)
    inv = invert_matrix(fs.matrix or (1, 0, 0, 1, 0, 0))
    uv = []
    for i in range(0, len(tris), 2):
        gx, gy = apply_matrix(inv, tris[i], tris[i + 1])
        uv.extend((round(gx / 32768.0 + 0.5, 5), round(gy / 32768.0 + 0.5, 5)))
    g = fs.gradient
    return {"k": "g", "tex": rel, "v": v, "uv": uv, "rad": radial,
            "sp": g.spread if g else 0}


def shape_draws(ctx: ExportContext, shape: Shape) -> list[dict]:
    out: list[dict] = []
    for i, fs in enumerate(shape.fills):
        d = _fill_draw(ctx, shape, i + 1, fs)
        if d:
            out.append(d)
    for i, ls in enumerate(shape.lines):
        tris: list[float] = []
        # a width of 0 is a hairline (1 px); thinner strokes keep their width and scale with
        # the shape (the Badger highlight's 0.2 px outline, scaled 6.4x, is ~1.3 px in the game)
        width = float(ls.width) if ls.width > 0 else TW
        for pts, closed in shape_line_polylines(shape, i + 1, SHAPE_TOL):
            tris.extend(stroke_polyline(pts, width, closed, ls.join == 0, ls.start_cap == 0))
        if not tris:
            continue
        fs = ls.fill if ls.fill is not None else FillStyle(0, color=ls.color)
        d = _style_draw(ctx, fs, tris)
        if d:
            out.append(d)
    return out


def _bounds_px(b: tuple) -> list[float]:
    xmin, xmax, ymin, ymax = b
    return [_r(xmin / TW), _r(ymin / TW), _r(xmax / TW), _r(ymax / TW)]


# ---------------------------------------------------------------------------
# actions


def _value(v: Any) -> Any:
    if isinstance(v, Undefined):
        return {"u": 0}
    if isinstance(v, Register):
        return {"r": v.n}
    if isinstance(v, Const):
        return {"c": v.n}
    if isinstance(v, float) and (math.isnan(v) or math.isinf(v)):
        return {"n": "nan" if math.isnan(v) else ("inf" if v > 0 else "-inf")}
    return v


def block_ops(ab: ActionBlock) -> list[list]:
    """Op list with byte offsets resolved to op indices."""
    acts = ab.actions
    idx_of: dict[int, int] = {a.offset: i for i, a in enumerate(acts)}
    end_off = len(ab.data)

    def at(off: int) -> int:
        if off in idx_of:
            return idx_of[off]
        if off >= end_off:
            return len(acts)
        # mid-instruction targets do not happen in compiled AS2; clamp
        for i, a in enumerate(acts):
            if a.offset >= off:
                return i
        return len(acts)

    ops: list[list] = []
    for i, a in enumerate(acts):
        nxt = a.offset + a.length
        arg: Any = a.args
        if a.code in (0x99, 0x9D):
            arg = at(nxt + a.args)
        elif a.code == 0x96:
            arg = [_value(v) for v in a.args]
        elif a.code == 0x9B:
            arg = {"name": a.args["name"], "params": a.args["params"], "end": at(nxt + a.args["size"])}
        elif a.code == 0x8E:
            arg = {"name": a.args["name"], "params": [[r, n] for r, n in a.args["params"]],
                   "regs": a.args["registers"], "flags": a.args["flags"], "end": at(nxt + a.args["size"])}
        elif a.code == 0x94:
            arg = at(nxt + a.args)
        elif a.code == 0x8F:
            t = a.args
            try_end = nxt + t["try"]
            catch_end = try_end + t["catch"]
            fin_end = catch_end + t["finally"]
            arg = {"flags": t["flags"], "name": t["name"], "catch": at(try_end) if t["flags"] & 1 else -1,
                   "finally": at(catch_end) if t["flags"] & 2 else -1, "end": at(fin_end),
                   "try_end": at(try_end), "catch_end": at(catch_end)}
        elif a.code == 0x83:
            arg = list(a.args)
        elif a.code == 0x8A:
            arg = list(a.args)
        elif isinstance(arg, (bytes, bytearray)):
            arg = None
        ops.append([a.code, arg] if arg is not None else [a.code])
    return ops


# ---------------------------------------------------------------------------
# movie


class _Blocks:
    def __init__(self) -> None:
        self.blocks: list[dict] = []

    def add(self, ab: ActionBlock) -> int:
        self.blocks.append({"ops": block_ops(ab)})
        return len(self.blocks) - 1


def _sprite(sp: Sprite, blocks: _Blocks) -> dict:
    frames = []
    for fr in sp.frames:
        cmds = []
        for c in fr.commands:
            if isinstance(c, RemoveObject):
                cmds.append({"d": c.depth, "rm": 1})
                continue
            assert isinstance(c, PlaceObject)
            d: dict[str, Any] = {"d": c.depth}
            if c.move:
                d["mv"] = 1
            if c.char_id is not None:
                d["id"] = c.char_id
            if c.matrix is not None:
                d["m"] = _mat(c.matrix)
            if c.cxform is not None:
                d["cx"] = [round(v, 4) for v in c.cxform]
            if c.ratio is not None:
                d["r"] = c.ratio
            if c.name is not None:
                d["nm"] = c.name
            if c.clip_depth is not None:
                d["cd"] = c.clip_depth
            if c.clip_actions:
                d["ca"] = [[ca.events, ca.key, blocks.add(ca.actions)] for ca in c.clip_actions]
            if c.blend_mode is not None:
                d["bm"] = c.blend_mode
            if c.filters:
                d["fl"] = c.filters
            if c.visible is not None:
                d["vis"] = c.visible
            if c.class_name:
                d["cls"] = c.class_name
            cmds.append(d)
        f: dict[str, Any] = {"c": cmds}
        if fr.label:
            f["l"] = fr.label
        if fr.actions:
            f["a"] = [blocks.add(ab) for ab in fr.actions]
        frames.append(f)
    return {"t": "sprite", "n": sp.frame_count, "f": frames}


def _edit(t: EditText) -> dict:
    return {"t": "edit", "b": _bounds_px(t.bounds), "fl": t.flags, "font": t.font_id, "fc": t.font_class,
            "h": _r(t.height / TW), "c": list(t.color), "max": t.max_length, "al": t.align,
            "lm": _r(t.left_margin / TW), "rm": _r(t.right_margin / TW), "ind": _r(t.indent / TW),
            "ld": _r(t.leading / TW), "var": t.variable, "txt": t.text,
            "ww": t.flag("word_wrap"), "ml": t.flag("multiline"), "pw": t.flag("password"),
            "ro": t.flag("read_only"), "as": t.flag("auto_size"), "ns": t.flag("no_select"),
            "bd": t.flag("border"), "html": t.flag("html"), "out": t.flag("use_outlines")}


def _static_text(t: StaticText) -> dict:
    recs = []
    for r in t.records:
        recs.append({"f": r.font_id, "c": list(r.color) if r.color else None,
                     "x": None if r.x is None else _r(r.x / TW), "y": None if r.y is None else _r(r.y / TW),
                     "h": None if r.height is None else _r(r.height / TW),
                     "g": [[gi, _r(adv / TW)] for gi, adv in r.glyphs]})
    return {"t": "text", "b": _bounds_px(t.bounds), "m": _mat(t.matrix), "r": recs}


def font_json(f: Font, tol_frac: float = 1 / 1500) -> dict:
    glyphs: dict[str, Any] = {}
    for i, g in enumerate(f.glyphs):
        tris = glyph_triangles(g.contours, f.em * tol_frac)
        glyphs[str(g.code)] = [round(g.advance, 3), [round(v, 2) for v in tris], i]
    return {"name": f.name, "bold": f.bold, "italic": f.italic, "em": f.em, "asc": f.ascent,
            "desc": f.descent, "lead": f.leading, "glyphs": glyphs,
            "kern": {f"{a},{b}": v for (a, b), v in f.kerning.items()}}


def export_movie(m: Movie, out_root: Path, txd: str | None = None) -> dict:
    stem = m.name.rsplit(".", 1)[0]
    ctx = ExportContext(m, out_root, txd or stem)
    blocks = _Blocks()
    chars: dict[str, Any] = {}
    for cid, ch in sorted(m.characters.items()):
        if isinstance(ch, Shape):
            chars[str(cid)] = {"t": "shape", "b": _bounds_px(ch.bounds), "d": shape_draws(ctx, ch)}
        elif isinstance(ch, MorphShape):
            chars[str(cid)] = {"t": "morph", "b": _bounds_px(ch.start.bounds),
                               "d": shape_draws(ctx, ch.start), "d2": shape_draws(ctx, ch.end)}
        elif isinstance(ch, Sprite):
            chars[str(cid)] = _sprite(ch, blocks)
        elif isinstance(ch, EditText):
            chars[str(cid)] = _edit(ch)
        elif isinstance(ch, StaticText):
            chars[str(cid)] = _static_text(ch)
        elif isinstance(ch, ExternalImage):
            chars[str(cid)] = {"t": "img", "txd": ctx.txd, "tex": ch.file_name.rsplit(".", 1)[0].lower(),
                               "name": ch.export_name, "w": ch.width, "h": ch.height}
        elif isinstance(ch, Font):
            fl = m.fonts.get(cid, [ch])
            fd = {"t": "font", "src": fl[0].source}
            fd.update(font_json(fl[0]))
            chars[str(cid)] = fd
        elif isinstance(ch, tuple):
            chars[str(cid)] = {"t": ch[0], **ch[1]}
    root = _sprite(m.root, blocks) if m.root else None
    init = [[sid, blocks.add(ab)] for sid, ab in m.init_actions]
    doc = {"name": stem, "version": m.version, "w": m.width, "h": m.height, "fps": m.frame_rate,
           "frames": m.frame_count, "bg": list(m.background or (0, 0, 0, 0)), "chars": chars,
           "root": root, "exports": m.exports, "imports": [list(i) for i in m.imports],
           "init": init, "blocks": blocks.blocks, "txd": ctx.txd,
           "grids": {str(k): _bounds_px(v) for k, v in m.scaling_grids.items()},
           "stats": ctx.stats}
    return doc


# ---------------------------------------------------------------------------
# install side


def mark_raw(out_root: Path) -> None:
    """The UI reads its data as raw files (FileAccess / JSON / PNG bytes), never through Godot's
    importer: a .gdignore keeps the editor from importing thousands of PNGs, and the Quest pack
    ships the folder as raw files (converter/godot/pack_dir.gd --raw)."""
    out_root.mkdir(parents=True, exist_ok=True)
    gi = out_root / ".gdignore"
    if not gi.exists():
        gi.write_text("")


def ui_out_dir() -> Path:
    from .paths import REPO_ROOT
    return Path(os.environ.get("QUESTCITY_UI_OUT", str(REPO_ROOT / "gamedata" / "ui")))


def movie_locations(list_json: Path | None = None) -> dict[str, tuple[str, str]]:
    """name.gfx -> (archive path, entry path) of the copy the game mounts."""
    from .assets import _priority
    from .keys import load_keys
    from .paths import gta5_dir
    from .rpf import RpfArchive, find_install_rpfs, walk
    keys = load_keys()
    root = gta5_dir()
    best: dict[str, tuple[int, str, str]] = {}
    for p in find_install_rpfs(root):
        rel = str(p.relative_to(root)).replace("\\", "/")
        with RpfArchive.open(str(p), keys, display_path=rel) as a:
            for sub in walk(a, on_error=lambda *_: None):
                for e in sub.files():
                    if e.ext != "gfx":
                        continue
                    n = e.name.lower()
                    pr = _priority(sub.path)
                    if n not in best or pr < best[n][0]:
                        best[n] = (pr, sub.path, sub.entry_path(e))
    return {n: (ap, ep) for n, (_, ap, ep) in best.items()}


def export_textures(txd_name: str, out_root: Path, ac=None, idx=None, log=print) -> dict[str, list[int]]:
    """Every texture of ``<txd_name>.ytd`` -> tex/<txd>/<tex>.png. Returns {tex: [w, h]}."""
    from .assets import ArchiveCache, AssetIndex
    from .hashes import joaat
    from .ytd import parse_ytd
    idx = idx or AssetIndex.load_or_build()
    ac = ac or ArchiveCache()
    loc = idx.locate("ytd", joaat(txd_name.lower()))
    if not loc:
        return {}
    td = parse_ytd(ac.read(loc))
    d = out_root / "tex" / txd_name.lower()
    d.mkdir(parents=True, exist_ok=True)
    out = {}
    for t in td.textures:
        fn = d / f"{t.name.lower()}.png"
        if not fn.is_file():
            try:
                t.save_png(fn)
            except Exception as ex:  # noqa: BLE001
                log(f"  texture {txd_name}/{t.name}: {ex}")
                continue
        out[t.name.lower()] = [t.width, t.height]
    (d / "_index.json").write_text(json.dumps(out))
    return out


DEFAULT_MOVIES = [
    # vehicle cockpit dials (script_rt_dials_*; dials_lazer: VDT_LAZER, the gauges round 11-30)
    "dashboard", "aircraft_dials", "dials_lazer",
    # phone
    "cellphone_ifruit", "cellphone_badger", "cellphone_facade", "cellphone_prologue",
    # the feed (GameStream: "Cheat activated" tickers and the other notifications; the cheats round)
    "game_stream",
    # the phone apps the iFruit / Badger / Facade stream in (REQUEST_GFX_STREAM): the dial pad, the checklist
    "app_numberpad", "app_todo_list", "app_todo_view", "app_mission_stats_view",
    # story script movies (flowIntroTitle's title card and credits)
    "opening_credits",
    # HUD + minimap frame
    "hud", "minimap", "minimap_main_map",
    "hud_area_name", "hud_street_name", "hud_vehicle_name", "hud_district_name", "hud_cash",
    "hud_cash_change", "hud_mp_cash", "hud_saving", "hud_reticle", "hud_mission_passed_message",
    "hud_player_switch_alert",
    # the character wheel (the selector script's PLAYER_SWITCH and its stats panel; the character switch round)
    "player_switch", "player_switch_stats_panel",
    # pause menu + map
    "pause_menu_header", "pause_menu_instructional_buttons", "pause_menu_shared_components",
    "pause_menu_shared_components_02", "pause_menu_shared_components_03", "pause_menu_pages_map",
    "pause_menu_pages_game", "pause_menu_pages_settings", "pause_menu_pages_stats", "pause_menu_pages_info",
    "pause_menu_pages_save", "pause_menu_sp_content", "pause_menu_spchar_overlays", "pause_menu_pages_gallery",
    "pause_menu_pages_weapons", "pause_menu_pages_keymap", "pause_menu_pages_awards", "pause_menu_pages_friends",
    "pause_menu_calibration", "mouse_pointer",
    # instructional buttons + shared
    "instructional_buttons", "mp_big_message_freemode", "midsized_message", "mission_complete",
    "shop_menu", "loading_screen_startup", "loadingscreen_newgame", "gfxfontlib", "font_lib_efigs_pc",
]

FONT_LIBS = ["font_lib_efigs_pc", "font_lib_efigs", "gfxfontlib"]


def export_fonts(locs: dict, ac, out_root: Path, log=print) -> None:
    d = out_root / "fonts"
    d.mkdir(parents=True, exist_ok=True)
    for lib in FONT_LIBS:
        loc = locs.get(lib + ".gfx")
        if not loc:
            continue
        m = gfx.parse_movie(ac.read(loc), lib + ".gfx")
        id_to_export = {}
        for name, cid in m.exports.items():
            id_to_export.setdefault(cid, []).append(name)
        fonts = {}
        for cid, fl in m.fonts.items():
            fj = font_json(fl[0])
            for nm in id_to_export.get(cid, [f"#{cid}"]):
                fonts[nm] = fj
        (d / f"{lib}.json").write_text(json.dumps({"lib": lib, "fonts": fonts}, separators=(",", ":")))
        log(f"fonts: {lib}: {len(fonts)} exports ({', '.join(sorted(fonts))})")


def parse_hudcolor_dat(text: str, section: str = "HD") -> list[tuple[str, tuple[int, int, int, int]]]:
    """``common/data/ui/hudcolor.dat``: per [section] lines ``NAME RGBA r g b a`` or
    ``NAME OTHER_NAME`` (a link to an earlier colour). The line order, links included, is
    the HUD_COLOUR enum the movies pass to GET_HUD_COLOUR."""
    entries: list[tuple[str, object]] = []
    cur = None
    for raw in text.splitlines():
        line = raw.split("#", 1)[0].strip()
        if not line:
            continue
        if line.startswith("[") and line.endswith("]"):
            cur = line[1:-1].strip()
            continue
        if cur != section:
            continue
        p = line.split()
        if len(p) >= 6 and p[1].upper() == "RGBA":
            try:
                entries.append((p[0], (int(p[2]), int(p[3]), int(p[4]), int(p[5]))))
            except ValueError:
                continue
        elif len(p) >= 2 and p[0].startswith("HUD_COLOUR") and p[1].startswith("HUD_COLOUR"):
            entries.append((p[0], p[1]))
    by_name: dict[str, tuple[int, int, int, int]] = {}
    out: list[tuple[str, tuple[int, int, int, int]]] = []
    for name, v in entries:
        if isinstance(v, str):
            v = by_name.get(v, (255, 255, 255, 255))
        by_name[name] = v  # type: ignore[assignment]
        out.append((name, v))  # type: ignore[arg-type]
    return out


def parse_fontmap(text: str) -> dict[str, dict[str, list]]:
    """``common/data/ui/fontmap.xml``: per font-lib language, ``$name`` -> [face, bold]."""
    import re
    out: dict[str, dict[str, list]] = {}
    for m in re.finditer(r'<(\w+)\s+name="([^"]+)"\s+mapping="([^"]+)"\s+bold="(\d)"', text):
        out.setdefault(m.group(1), {})[m.group(2)] = [m.group(3), m.group(4) == "1"]
    return out


def export_ui_data(out_root: Path, ac, log=print) -> None:
    """The UI's data files (patch copy wins): hud colours, pause menu and frontend XML, the
    pause menu's controller-page labels (controls.xml) and story stats page (spstatssetupui.xml)."""
    for name in ("hudcolor.dat", "pausemenu.xml", "frontend.xml", "fontmap.xml", "controls.xml", "spstatssetupui.xml"):
        data = None
        for loc in (("update/update.rpf", f"common/data/ui/{name}"), ("common.rpf", f"data/ui/{name}")):
            try:
                data = ac.read(loc)
                break
            except FileNotFoundError:
                continue
        if data is None:
            log(f"ui data: {name} not found")
            continue
        if name == "hudcolor.dat":
            cols = parse_hudcolor_dat(data.decode("utf-8", "replace"))
            (out_root / "hudcolours.json").write_text(json.dumps(
                {"names": [n for n, _ in cols], "rgba": [list(c) for _, c in cols]}))
            log(f"ui data: {len(cols)} HUD colours")
        elif name == "fontmap.xml":
            fm = parse_fontmap(data.decode("utf-8", "replace"))
            (out_root / "fontmap.json").write_text(json.dumps(fm, indent=1))
            log(f"ui data: font map, {len(fm.get('efigs', {}))} efigs names")
        else:
            (out_root / name).write_bytes(data)


SCRIPT_TXD_PREFIXES = ("char_", "cellphone_", "phone_", "ifruit_", "badger_", "facade_", "hud_", "minimap",
                       "pausemenu", "mpinventory", "commonmenu", "shared", "mphud",
                       # the Gamepad settings page's controller picture (GET_CONTROLLER_IMG)
                       "pause_menu_pages_settings_")


def export_script_textures(out_root: Path, ac, idx, log=print) -> int:
    """Texture dictionaries the movies load at run time by name (``img://txd/tex``,
    REQUEST_TXD_AND_ADD_REF): every scaleform-archive YTD whose name starts with
    one of SCRIPT_TXD_PREFIXES (contact pictures, phone wallpapers, HUD sheets)."""
    n = 0
    for h, locs in idx.files.get("ytd", {}).items():
        nm = idx.name(h)
        if not nm.startswith(SCRIPT_TXD_PREFIXES):
            continue
        if not any("scaleform" in a.lower() or "script_txds" in a.lower() or a.lower().startswith("x64a")
                   for a, _ in locs):
            continue
        if (out_root / "tex" / nm / "_index.json").is_file():
            continue
        export_textures(nm, out_root, ac, idx, log)
        n += 1
    log(f"script textures: {n} dictionaries")
    return n


def export_all(names: list[str] | None = None, log=print) -> dict:
    from .assets import ArchiveCache, AssetIndex
    out_root = ui_out_dir()
    (out_root / "movies").mkdir(parents=True, exist_ok=True)
    mark_raw(out_root)
    locs = movie_locations()
    ac = ArchiveCache()
    idx = AssetIndex.load_or_build()
    report = {}
    export_fonts(locs, ac, out_root, log)
    from .gfx_text import export_ui_text
    export_ui_text(out_root, log=log)
    export_ui_data(out_root, ac, log)
    export_script_textures(out_root, ac, idx, log)
    from .gfx_map import export_map
    export_map(out_root, ac, log)
    for n in names or DEFAULT_MOVIES:
        loc = locs.get(n + ".gfx")
        if not loc:
            log(f"movie {n}: not in the install")
            continue
        m = gfx.parse_movie(ac.read(loc), n + ".gfx")
        doc = export_movie(m, out_root)
        doc["source"] = f"{loc[0]}/{loc[1]}"
        texs = export_textures(n, out_root, ac, idx, log)
        doc["textures"] = texs
        (out_root / "movies" / f"{n}.json").write_text(json.dumps(doc, separators=(",", ":")))
        missing = [c["tex"] for c in doc["chars"].values() if c.get("t") == "img" and c["tex"] not in texs]
        report[n] = {"tris": doc["stats"]["tris"], "draws": doc["stats"]["draws"], "textures": len(texs),
                     "missing_images": missing}
        log(f"movie {n}: {len(doc['chars'])} chars, {len(doc['blocks'])} AS blocks, "
            f"{doc['stats']['tris']} tris, {len(texs)} textures, missing images {missing[:6]}")
    ac.close()
    (out_root / "export_report.json").write_text(json.dumps(report, indent=1))
    return report


def export_movies(names: list[str], log=print) -> dict:
    """Only the named movies (their JSON and their own TXD's textures; existing PNGs are kept): no fonts, UI data, map
    or report rewrite (missions round 28: heist_jewellery, camera_gallery beside the shared gamedata)."""
    from .assets import ArchiveCache, AssetIndex
    out_root = ui_out_dir()
    (out_root / "movies").mkdir(parents=True, exist_ok=True)
    mark_raw(out_root)
    locs = movie_locations()
    ac = ArchiveCache()
    idx = AssetIndex.load_or_build()
    report = {}
    for n in names:
        loc = locs.get(n + ".gfx")
        if not loc:
            log(f"movie {n}: not in the install")
            continue
        m = gfx.parse_movie(ac.read(loc), n + ".gfx")
        doc = export_movie(m, out_root)
        doc["source"] = f"{loc[0]}/{loc[1]}"
        doc["textures"] = export_textures(n, out_root, ac, idx, log)
        (out_root / "movies" / f"{n}.json").write_text(json.dumps(doc, separators=(",", ":")))
        report[n] = {"chars": len(doc["chars"]), "blocks": len(doc["blocks"]), "textures": len(doc["textures"])}
        log(f"movie {n}: {report[n]} <- {doc['source']}")
    ac.close()
    return report


if __name__ == "__main__":
    import sys
    if sys.argv[1:2] == ["--only"]:
        export_movies(sys.argv[2:])
    else:
        export_all(sys.argv[1:] or None)
