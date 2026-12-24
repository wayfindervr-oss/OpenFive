"""Offline settle of GTA V environment cloth (bunting, flags, awnings).

The game simulates environment cloth every frame (verlet integration over the
cloth's edges, pinned vertices fixed, gravity and wind). The drawable's
vertices are only the rest pose (flat pennants in the rope's plane), which
is not what the game shows. Here the same verlet system (``drawable.VerletCloth``:
rest positions, pinned count, edges with rest length and weight) is run
under gravity and a steady wind until it settles, and the drawable's
vertices are replaced by the settled positions.

Wind: weather.xml gives CLEAR WindMin 0.3 / WindMax 0.8 (fraction of the
game's maximum wind); the direction is runtime weather state. Both are
inputs here, recorded in the scene stats.
"""

from __future__ import annotations

import os

import numpy as np
from .hashes import joaat

from .drawable import ShaderParam, Drawable, VerletCloth

GRAVITY = np.array([0.0, 0.0, -9.81])
AIR_DENSITY = 1.2  # kg/m^3
CLOTH_AREAL_DENSITY = 0.3  # kg/m^2 (light polyester bunting)


# Air drag per vertex (1/s): each free vertex's velocity relaxes towards the
# local wind, whatever the cloth's orientation (step 1 round 7). Face pressure
# alone (0.5 rho (n.v)|n.v|) fades as a pennant turns edge-on, so it settled
# hanging steeply, and with no force at all where the wind runs in its plane:
# rigid broadside rows (the round-6 Paleto Bay tell); the reference's pennants
# stream out level with their rope. FITTED on the Paleto Bay reference (6.6 m/s:
# drag 4 lifts the near run's pennants to the rope's height, 0 leaves them below).
AIR_DRAG = float(os.environ.get("QC_CLOTH_AIR_DRAG", "4.0"))
# Turbulence: the wind's speed and heading vary over space and time (deterministic
# per seed), so neighbouring pennants twist differently and the snapshot is one
# moment of a fluttering cloth, not a converged, rigid state. Amplitudes FITTED
# (the reference's near run: pennants from broadside to edge-on side by side).
TURB_SPEED = float(os.environ.get("QC_CLOTH_TURB_SPEED", "0.45"))     # fraction of the wind speed
TURB_HEADING = float(os.environ.get("QC_CLOTH_TURB_HEADING", "0.6"))  # rad
TURB_WAVELENGTH = float(os.environ.get("QC_CLOTH_TURB_WAVELENGTH", "2.5"))  # m
# (QC_CLOTH_* override these for converter/cloth_preview.py fits only)


def _turbulent_wind(rest: np.ndarray, wind: np.ndarray, t: float, ph: np.ndarray, amount: float) -> np.ndarray:
    """(n, 3) wind per vertex at time t: ``wind`` scaled and turned about +Z by
    smooth noise of the vertex's rest position (sums of three sine waves)."""
    k = 2.0 * np.pi / TURB_WAVELENGTH
    a = np.zeros(len(rest))
    b = np.zeros(len(rest))
    for i in range(3):
        d = np.array([np.cos(ph[i]), np.sin(ph[i]), 0.3])
        f = k * (0.7 + 0.45 * i)
        a += np.sin(f * (rest @ d) + (1.3 + 0.7 * i) * t + ph[3 + i]) / 3.0
        b += np.sin(f * (rest @ d[[1, 0, 2]]) + (1.1 + 0.9 * i) * t + ph[6 + i]) / 3.0
    s = 1.0 + amount * TURB_SPEED * a
    ang = amount * TURB_HEADING * b
    ca, sa = np.cos(ang), np.sin(ang)
    w = np.stack([wind[0] * ca - wind[1] * sa, wind[0] * sa + wind[1] * ca, np.full(len(rest), wind[2])], 1)
    return w * s[:, None]


HANG_DEPTH = 0.3  # m
HANG_REACH = 0.5  # m (step 1 round 14, see hangs())

# Rope sag (step 1 round 12, tested, OFF). A bunting's pinned vertices are held
# as a straight line in the drawable (Paleto's cs1_05_festival_banners02a-d:
# 26-35 m chords, the middle 0.05-0.36 m off the chord; no pinned-pinned edges,
# no pin weights). ROPE_SAG > 0 bends the pins into a parabola in the vertical
# plane through the rope's ends (sag = ROPE_SAG x chord at mid-span) before the
# free vertices settle. Against the Paleto reference 0.03 / 0.07 lower the left
# runs (02a, 02b) below the game's while the near run 02d fits 0.03-0.05, and
# 02c sits ~2 m too LOW at its outer end already at 0: no single sag explains
# the runs, so the pins stay as authored (0). The band is ~1.5 m of cloth whose
# upper part is transparent: the pinned line is not the visible rope.
# Only long, straight pinned sets (chord >= ROPE_MIN_CHORD, straight within
# 10 %) would be bent.
ROPE_SAG = float(os.environ.get("QC_ROPE_SAG", "0.0"))
ROPE_MIN_CHORD = 4.0  # m


def rope_pins(p: np.ndarray, sag: float | None = None) -> np.ndarray:
    """The pinned vertices ``p`` (k, 3) hung in a parabola between the two
    farthest-apart pins (unchanged when the set is short or not a straight line)."""
    sag = ROPE_SAG if sag is None else sag
    if len(p) < 3 or sag <= 0.0:
        return p
    cen = p.mean(0)
    ax = np.linalg.svd(p - cen)[2][0]
    t = (p - cen) @ ax
    a, b = p[int(np.argmin(t))], p[int(np.argmax(t))]
    chord = b - a
    ln = float(np.linalg.norm(chord))
    if ln < ROPE_MIN_CHORD:
        return p
    u = ((p - a) @ chord) / (ln * ln)
    off = (p - a) - u[:, None] * chord
    if float(np.linalg.norm(off, axis=1).max()) > 0.1 * ln:
        return p
    out = p.copy()
    out[:, 2] -= 4.0 * sag * ln * np.clip(u, 0.0, 1.0) * (1.0 - np.clip(u, 0.0, 1.0))
    return out


def hangs(c: VerletCloth) -> bool:
    """Bunting, banners and flags: the free vertices hang below the pinned ones
    (mean rest height at least HANG_DEPTH lower). Only these get the air drag:
    on parasols, awnings and canopies (cloth stretched over a frame, held by
    sentinel edges the settle leaves out) it tipped the canopies over (Vespucci's
    Sprunk parasol, the beach-front banners, round 7 preview)."""
    if c.pinned <= 0 or c.pinned >= len(c.positions):
        return False
    if float(c.positions[: c.pinned, 2].mean() - c.positions[c.pinned:, 2].mean()) < HANG_DEPTH:
        return False
    # step 1 round 14: and the free vertices reach away from the pins (median
    # distance to the nearest pinned vertex >= HANG_REACH). Awnings and canopies
    # are pinned along most of their sheet with short free flaps (Vinewood's
    # hw1_07_can_07_: 0.06 m, hw1_03_canopies 0.3 m, parasols 0.1-0.5 m), so the
    # depth test alone took them for bunting and the settle crumpled them under
    # gravity; Paleto's bunting cs1_05_festival_banners02a-d 1.1-1.8 m, flags 0.6-0.9 m.
    pin = c.positions[: c.pinned]
    free = c.positions[c.pinned:]
    near = np.empty(len(free))
    for i in range(0, len(free), 512):
        near[i:i + 512] = np.linalg.norm(free[i:i + 512, None, :] - pin[None, :, :], axis=2).min(1)
    return float(np.median(near)) >= HANG_REACH


def settle(c: VerletCloth, wind: np.ndarray, steps: int = 900, dt: float = 1.0 / 60.0,
           iterations: int = 30, damping: float = 0.02, seed: int = 1, tris: np.ndarray | None = None,
           drag: float = 1.0, air_drag: float | None = None, turbulence: float = 1.0) -> np.ndarray:
    """Returns settled positions (n, 3). ``wind`` in m/s (GTA axes).
    ``tris`` (k, 3) vertex indices give the cloth's faces for wind pressure;
    ``air_drag`` (default AIR_DRAG; 0 = pressure only, the round 3-6 model)
    pulls each vertex towards the local wind; gusts and turbulence are
    deterministic per seed (the game's wind is never steady)."""
    rng = np.random.default_rng(seed)
    hanging = hangs(c)
    kd = (AIR_DRAG if hanging else 0.0) if air_drag is None else air_drag
    ph = rng.uniform(0, 2 * np.pi, 9)
    n = len(c.positions)
    free = np.ones(n, dtype=bool)
    free[: c.pinned] = False
    # pinned positions: the rope's sag on hanging cloth (ROPE_SAG); the free
    # vertices start moved with the nearest pin so the edges begin near rest
    pins = c.positions.copy()
    if hanging:
        pins[: c.pinned] = rope_pins(c.positions[: c.pinned])
    x = pins.copy()
    if hanging and c.pinned > 0:
        dz = pins[: c.pinned, 2] - c.positions[: c.pinned, 2]
        near = np.linalg.norm(c.positions[c.pinned:, None, :2] - c.positions[None, : c.pinned, :2], axis=2).argmin(1)
        x[c.pinned:, 2] += dz[near]
    prev = x.copy()
    # edges with rest length^2 1e8 are sentinels (no length limit) and weight-0
    # edges do nothing: both are left out
    keep = (c.rest2 < 1e6) & (c.weight > 0)
    a_i, b_i = c.edges[keep, 0], c.edges[keep, 1]
    rest = np.sqrt(np.maximum(c.rest2[keep], 0.0))
    w = np.clip(c.weight[keep], 0.0, 1.0)
    # Jacobi projection: each vertex averages the corrections of its edges
    deg = np.zeros(n)
    np.add.at(deg, a_i, 1.0)
    np.add.at(deg, b_i, 1.0)
    inv_deg = (1.0 / np.maximum(deg, 1.0))[:, None]
    for step in range(steps):
        gust = 1.0 + 0.35 * np.sin(step * 0.05 + rng.uniform(0, 6.28))
        f = np.tile(GRAVITY, (n, 1))
        if kd > 0.0:
            wv = _turbulent_wind(c.positions, wind * gust, step * dt, ph, turbulence) if turbulence > 0 else wind * gust
            f = f + kd * (wv - (x - prev) / dt)
        if tris is not None and len(tris) and drag > 0.0:
            # aerodynamic pressure on each face: 0.5 rho_air (n.v)|n.v| Cd,
            # turned into acceleration by the cloth's areal density
            p0, p1, p2 = x[tris[:, 0]], x[tris[:, 1]], x[tris[:, 2]]
            nrm = np.cross(p1 - p0, p2 - p0)
            ln = np.linalg.norm(nrm, axis=1, keepdims=True)
            nrm = nrm / np.maximum(ln, 1e-9)
            vel = (x - prev) / dt
            rel = wind * gust - vel[tris].mean(1)
            vn = np.einsum("ij,ij->i", nrm, rel)
            acc = (0.5 * AIR_DENSITY * vn * np.abs(vn) * drag / CLOTH_AREAL_DENSITY)[:, None] * nrm
            acc = np.clip(acc, -200.0, 200.0)
            cnt = np.zeros(n)
            accv = np.zeros_like(x)
            for k in range(3):
                np.add.at(accv, tris[:, k], acc)
                np.add.at(cnt, tris[:, k], 1.0)
            f = f + accv / np.maximum(cnt, 1.0)[:, None]
        nx = x + (x - prev) * (1.0 - damping) + f * dt * dt
        prev = x
        x = np.where(free[:, None], nx, pins)
        for _ in range(iterations):
            d = x[b_i] - x[a_i]
            ln = np.linalg.norm(d, axis=1)
            corr = ((ln - rest) / np.maximum(ln, 1e-9) * w)[:, None] * d * 0.5
            wa = free[a_i][:, None].astype(float)
            wb = free[b_i][:, None].astype(float)
            s = np.maximum(wa + wb, 1e-9)
            delta = np.zeros_like(x)
            np.add.at(delta, a_i, corr * (2 * wa / s))
            np.add.at(delta, b_i, -corr * (2 * wb / s))
            x = x + delta * inv_deg * 1.5
    return x


def apply_to_drawable(cd: Drawable, wind: np.ndarray, seed: int = 1) -> dict:
    """Moves the cloth drawable's vertices to the settled cloth. Vertices are
    matched to the verlet vertices by rest position."""
    c = cd.cloth
    if c is None:
        return {"settled": False}
    geoms = [g for ms in cd.lods.values() for m in ms for g in m.geometries]
    # faces in verlet indexing, from the highest LOD's geometry
    maps = []
    tris_all = []
    for g in geoms:
        p = g.positions.astype(np.float64)
        d = np.linalg.norm(p[:, None, :] - c.positions[None, :, :], axis=2)
        m = d.argmin(1)
        if d[np.arange(len(p)), m].max() > 0.01:
            return {"settled": False, "reason": "vertex match"}
        maps.append(m)
        tris_all.append(m[g.indices.reshape(-1, 3)])
    tris = np.unique(np.sort(np.concatenate(tris_all), axis=1), axis=0)
    x = settle(c, wind, seed=seed, tris=tris)
    sway = sway_weights(c)
    for g, m in zip(geoms, maps):
        comp = next(cc for cc in g.decl.components if cc.semantic == "position")
        if comp.type != 6:
            return {"settled": False, "reason": "position format"}
        buf = bytearray(g.vertex_data)
        arr = np.frombuffer(buf, dtype=np.uint8).reshape(g.vertex_count, g.decl.stride)
        newp = x[m].astype(np.float32)
        arr[:, comp.offset:comp.offset + 12] = newp.view(np.uint8).reshape(-1, 12)
        # step 1 round 29 (pack row "cloth sway"): the sway weight per vertex in colour0's blue byte: 0 on the pinned
        # vertices (the rope), rising with the rest distance to the nearest pinned one, full at SWAY_REACH m (the
        # pennant tips). The material is marked (SWAY_PARAM) so the pack reads the blue byte as a weight.
        col = next((cc for cc in g.decl.components if cc.semantic == "colour0" and cc.type == 9), None)
        if col is not None and sway is not None:
            arr[:, col.offset + 2] = np.clip(sway[m] * 255.0 + 0.5, 0, 255).astype(np.uint8)
            g.vertex_data = bytes(buf)
        else:
            g.vertex_data = bytes(buf)
        g._cache.clear()
        _recompute_normals(g)
    if sway is not None:
        for s in {g.shader_index for g in geoms}:
            sh = cd.shaders[s] if s < len(cd.shaders) else None
            if sh is not None and sh.param(SWAY_PARAM) is None:
                sh.params.append(ShaderParam(joaat(SWAY_PARAM), 1, values=np.array([[1.0, SWAY_REACH, 0.0, 0.0]], np.float32)))
    return {"settled": True, "max_move": float(np.linalg.norm(x - c.positions, axis=1).max())}


## step 1 round 29: the cloth sway weight (see apply_to_drawable)
SWAY_REACH = 1.0
SWAY_PARAM = "qc_cloth_sway"


def sway_weights(c: VerletCloth) -> np.ndarray | None:
    """0 on the pinned vertices, the rest distance to the nearest pinned one / SWAY_REACH (clipped to 1) elsewhere."""
    if c.pinned <= 0 or c.pinned >= len(c.positions):
        return None
    pin = c.positions[: c.pinned]
    d = np.linalg.norm(c.positions[:, None, :] - pin[None, :, :], axis=2).min(1)
    w = np.clip(d / SWAY_REACH, 0.0, 1.0)
    w[: c.pinned] = 0.0
    return w


def _recompute_normals(g) -> None:
    p = g.positions.astype(np.float64)
    t = g.indices.reshape(-1, 3).astype(np.int64)
    fn = np.cross(p[t[:, 1]] - p[t[:, 0]], p[t[:, 2]] - p[t[:, 0]])
    vn = np.zeros_like(p)
    for k in range(3):
        np.add.at(vn, t[:, k], fn)
    ln = np.linalg.norm(vn, axis=1, keepdims=True)
    vn = vn / np.maximum(ln, 1e-9)
    g._cache["normal"] = np.concatenate([vn, np.zeros((len(vn), 1))], 1).astype(np.float32)
