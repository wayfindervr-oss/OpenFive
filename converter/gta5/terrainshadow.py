"""Terrain sun shadows for the low sun (environment round 10-26, `environment.py --stage terrainshadow`).

The game's evening / morning frames have whole valleys in the hills' shadow (its cascades reach kilometres at a low
sun); the Quest presets draw sun shadows to 250 m at most (fast: none), so a valley behind a ridge stays sunlit
(dusk_hills 18:00 / 19:00 references: the near ground +1.0..+1.9 EV over the game's).

GTA's sun runs the same orbit every day (time.xml sun_roll, QuestEnvironment.sun_orbit), so the shadow a fixed map
casts is a function of the hour alone. Per slice hour this module stores, on a CELL m grid over the map rect, the
"shadow height" S(x, z): the height under which a point at (x, z) cannot see the sun past the map,

    S(p) = max over s in [S_MIN, S_MAX] of  H(p + s d) - s tan(e)

(d = the sun's horizontal direction, e = its elevation, H = the highest map surface in a cell, from the pack's
level-2 LOD cells: terrain, buildings and trees). A map vertex at height y is shadowed by smoothstep over
(S - y) (the map shaders, gta_tshadow.gdshaderinc). S_MIN keeps a cell's own content (and anything closer, which
the shadow map or nothing draws today) out.

File (`gamedata/env/terrain_shadow.bin`): b"QTSH", u32 header length, JSON header {x0, z0, cell, w, h, hours,
roll, s_min, s_max}, then len(hours) float16 slices of h x w (row = z index, Godot axes: x east, z = -GTA y).
"""

from __future__ import annotations

import json
import math
import struct
from pathlib import Path

import numpy as np

from . import bakedlights as bl

CELL = 32.0
S_MIN = 32.0           # m: a cell's own content is not its shadow caster (64: the dusk_hills 19:00 near slope lit)
S_MAX = 6000.0         # m: beyond this the haze takes the frame anyway
LEVELS = (2, 3)        # manifest cell levels read (2: ~400 m LOD cells; 3 fills where a level has no mesh)
HOURS = [6.0 + i * 0.25 for i in range(7)] + [16.5 + i * 0.25 for i in range(15)]   # 06:00-07:30, 16:30-20:00
NONE = -1000.0         # no caster: no shadow at any height


def sun_orbit(h: float, roll_deg: float = 122.0) -> np.ndarray:
    """QuestEnvironment.sun_orbit: towards the sun, Godot axes."""
    day = math.pi * (0.5 + ((h % 24.0) - 6.0) / 14.0)
    a = math.radians(roll_deg)
    gx, gy, gz = math.sin(day), -math.cos(day), 0.0
    gy, gz = gy * math.cos(a) - gz * math.sin(a), gy * math.sin(a) + gz * math.cos(a)
    v = np.array([gx, gz, -gy], np.float64)
    return v / np.linalg.norm(v)


def _raster(grid: np.ndarray, x0: float, z0: float, pos: np.ndarray, tris: np.ndarray) -> None:
    """Max height of the triangles into grid (h x w), sampled on a barycentric lattice of ~CELL / 2 spacing."""
    if not len(tris):
        return
    a = pos[tris[:, 0]].astype(np.float64)
    b = pos[tris[:, 1]].astype(np.float64)
    c = pos[tris[:, 2]].astype(np.float64)
    ln = np.maximum(np.maximum(np.linalg.norm(a - b, axis=1), np.linalg.norm(b - c, axis=1)), np.linalg.norm(c - a, axis=1))
    n = np.clip(np.ceil(ln / (CELL * 0.5)), 1, 64).astype(np.int64)
    hh, ww = grid.shape
    for k in np.unique(n):
        sel = np.nonzero(n == k)[0]
        i, j = np.meshgrid(np.arange(k + 1), np.arange(k + 1), indexing="ij")
        keep = (i + j) <= k
        u = (i[keep] / k)[None, :, None]
        v = (j[keep] / k)[None, :, None]
        p = a[sel, None, :] * (1.0 - u - v) + b[sel, None, :] * u + c[sel, None, :] * v
        p = p.reshape(-1, 3)
        gx = np.floor((p[:, 0] - x0) / CELL).astype(np.int64)
        gz = np.floor((p[:, 2] - z0) / CELL).astype(np.int64)
        ok = (gx >= 0) & (gx < ww) & (gz >= 0) & (gz < hh)
        np.maximum.at(grid, (gz[ok], gx[ok]), p[ok, 1].astype(np.float32))


def height_grid(manifest: dict, mesh_dir: Path, log=print) -> tuple[np.ndarray, float, float]:
    """H (h x w, float32, sea level 0 where nothing is drawn) over the manifest rect (GTA x0 y0 x1 y1)."""
    r = manifest["rect"]
    x0, x1 = float(r[0]), float(r[2])
    z0, z1 = -float(r[3]), -float(r[1])
    w = int(math.ceil((x1 - x0) / CELL))
    h = int(math.ceil((z1 - z0) / CELL))
    grid = np.full((h, w), -np.inf, np.float32)
    n = 0
    for lv in LEVELS:
        cov = np.isfinite(grid)
        g2 = np.full((h, w), -np.inf, np.float32)
        for cell in manifest["cells"]:
            if cell["level"] != lv or not cell.get("self"):
                continue
            p = mesh_dir / (cell["self"] + ".qmesh")
            if not p.is_file():
                continue
            head, buf = bl.read_qmesh(p)
            for s in head.get("surfaces", []):
                if s.get("kind") == "water":
                    continue
                arrays, tris = bl._read_surface(buf, s)
                if "vertex" in arrays:
                    _raster(g2, x0, z0, arrays["vertex"][1], tris)
            n += 1
        # a coarser level only where the finer one drew nothing
        grid = np.where(cov, grid, g2)
        log(f"[terrainshadow] level {lv}: {n} meshes, {np.isfinite(grid).mean() * 100:.1f} % of the grid covered")
    grid = np.where(np.isfinite(grid), np.maximum(grid, 0.0), 0.0).astype(np.float32)
    return grid, x0, z0


def _bilinear(g: np.ndarray, fx: np.ndarray, fz: np.ndarray) -> np.ndarray:
    hh, ww = g.shape
    fx = np.clip(fx, 0.0, ww - 1.001)
    fz = np.clip(fz, 0.0, hh - 1.001)
    ix = fx.astype(np.int64)
    iz = fz.astype(np.int64)
    tx = (fx - ix).astype(np.float32)
    tz = (fz - iz).astype(np.float32)
    a = g[iz, ix] * (1 - tx) + g[iz, ix + 1] * tx
    b = g[iz + 1, ix] * (1 - tx) + g[iz + 1, ix + 1] * tx
    return a * (1 - tz) + b * tz


def shadow_slice(H: np.ndarray, sun: np.ndarray) -> np.ndarray:
    """S for one sun direction (Godot axes, towards the sun)."""
    hh, ww = H.shape
    e = math.asin(max(min(sun[1], 1.0), -1.0))
    out = np.full(H.shape, NONE, np.float32)
    if e <= 0.0:
        return out
    dh = np.array([sun[0], sun[2]], np.float64)
    dh /= max(np.linalg.norm(dh), 1e-9)
    t = math.tan(e)
    zz, xx = np.meshgrid(np.arange(hh, dtype=np.float32) + 0.5, np.arange(ww, dtype=np.float32) + 0.5, indexing="ij")
    hmax = float(H.max())
    s = S_MIN
    while s <= S_MAX and s * t < hmax + 50.0:
        fx = xx + float(dh[0] * s / CELL) - 0.5
        fz = zz + float(dh[1] * s / CELL) - 0.5
        inside = (fx >= 0) & (fx <= ww - 1) & (fz >= 0) & (fz <= hh - 1)
        v = _bilinear(H, fx, fz) - np.float32(s * t)
        np.maximum(out, np.where(inside, v, NONE), out=out)
        s += CELL
    return out


def build(manifest_path: Path, mesh_dir: Path, out_path: Path, roll: float = 122.0, log=print,
          heights_out: Path | None = None) -> dict:
    manifest = json.loads(Path(manifest_path).read_text())
    H, x0, z0 = height_grid(manifest, Path(mesh_dir), log)
    slices = []
    for hr in HOURS:
        sd = sun_orbit(hr, roll)
        S = shadow_slice(H, sd)
        slices.append(S.astype(np.float16))
        shaded = float((S > H + 1.0).mean())
        log(f"[terrainshadow] {int(hr):02d}:{int(round(hr % 1 * 60)):02d} sun {math.degrees(math.asin(sd[1])):5.1f} deg: "
            f"{shaded * 100:.1f} % of the cells' tops in shadow")
    head = {"x0": x0, "z0": z0, "cell": CELL, "w": int(H.shape[1]), "h": int(H.shape[0]), "hours": HOURS,
            "roll": roll, "s_min": S_MIN, "s_max": S_MAX, "none": NONE}
    hb = json.dumps(head).encode()
    out_path = Path(out_path)
    out_path.parent.mkdir(parents=True, exist_ok=True)
    with open(out_path, "wb") as f:
        f.write(b"QTSH" + struct.pack("<I", len(hb)) + hb)
        for s in slices:
            f.write(s.tobytes())
    if heights_out is not None:
        np.save(heights_out, H)
    return {"w": head["w"], "h": head["h"], "slices": len(HOURS), "bytes": out_path.stat().st_size}


def read(path: Path) -> tuple[dict, np.ndarray]:
    raw = Path(path).read_bytes()
    if raw[:4] != b"QTSH":
        raise ValueError("not a terrain shadow file")
    n = struct.unpack_from("<I", raw, 4)[0]
    head = json.loads(raw[8:8 + n])
    a = np.frombuffer(raw[8 + n:], np.float16).reshape(len(head["hours"]), head["h"], head["w"])
    return head, a
