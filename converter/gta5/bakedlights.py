"""Pre-baked night lighting (FORMATS "Pre-baked night lighting").

The light GTA V's fixed map lights (the ymaps' LOD lights, ``lights.bin``, with
the HD drawables' CLightAttr hours from ``lights_hd.bin``) throw onto the static
map geometry, summed per vertex of a Quest pack unit. The runtime scales it by
the lights' hours, the pre-exposure and the day fade (quest_lights.gd
``gta_baked_lights``) instead of shading those lights live every frame.

Light model = the light volumes' (quest_light_volume.gdshader, fitted on the
23:00 Legion reference, VOL_CW_FALLOFF 1): per light
``colour x intensity x att(d / range) x cone x max(N.L, 0)`` with CodeWalker's
public LightPS.hlsli attenuation ``saturate((1 - x) / (1 + k x^2))`` (k = the
light's falloffExponent; ``(1 - x^2)^2`` when k is 0), the spot cone a
smoothstep from cos(outer) to cos(inner), capsules (type 4) lit from the nearest
point of their segment (half length extent x CAPSULE_EXTENT_K / 2, at most
CAPSULE_MAX_HALF) at CAPSULE_K. The runtime multiplies by quest_lights
ENERGY_SCALE x VOL_K x pre-exposure, as for a volume.

Per vertex, CUSTOM3 (RGBA8 unorm):
  rgb = sqrt(sum / BAKE_MAX)   (sum in the units above; sqrt keeps the dim end)
  a   = (round(fB x 15) + 16 round(fC x 15)) / 255, fB / fC = the shares of the
        sum from lights of hour class B / C (A = the rest)
Hour classes (the island's masks: 0xF0003F 33,440 lights, 0xE0007F 14,770,
0xFFFFFF 964, 30 others ~1,700): A = 0xF0003F (20:00 -> 05:59), B = 0xE0007F
(21:00 -> 06:59), C = 0xFFFFFF (always); every other mask joins the class
nearest by differing hours (ties: A). INFERRED simplification: those ~1,700
lights switch an hour early or late at most.

Interior lights (FORMATS "Interiors round 2: baked interior lights"): the units
of a sealed interior (every room's timecycle modifier takes all daylight away,
natural_ambient_multiplier 0: the rule quest_interiors._sealed keeps its lamps
on at every hour by) take the light of that interior's own CLightAttr lights
(interiors.json) instead of the map lights (none of which reaches inside the
game's interiors). Same light model; a = INTERIOR_CODE (255, which no map-light
vertex can carry: fB + fC <= 1), read by the shaders as x gta_baked_lights.w
(always on, no day fade). Their long floor / ceiling triangles (the dt1_05 car
park's floor: 4 m edges) are cut first, edges longer than TESS_EDGE within a
light's reach split at their midpoints (a conforming split: an edge's split
depends only on its two end positions, so neighbouring triangles agree and no
T-junction is made), so the lamps' pools can form per vertex.
"""

from __future__ import annotations

import hashlib
import json
import os
import struct
import zlib
from dataclasses import dataclass
from pathlib import Path

import numpy as np

F = 17          # floats per light in lights.bin
HF = 14         # floats per light in lights_hd.bin
CLASS_MASKS = (0xF0003F, 0xE0007F, 0xFFFFFF)
BAKE_MAX = 128.0          # rgb = sqrt(sum / BAKE_MAX); 8 bits: step 0.002 at the dim end, 1.0 at 128
CAPSULE_EXTENT_K = 2.2    # quest_lights.gd
CAPSULE_MAX_HALF = 9.0
CAPSULE_K = 0.3
GRID = 32.0               # light lookup cell (m)
BAKE_VERSION = 1          # bump when the per-vertex values change
KINDS = ("opaque", "cutout", "blend", "terrain")   # surfaces that take baked light (not water / shadow)
MIN_SUM = 1e-3            # a vertex below this is 0
INTERIOR_CODE = 255       # CUSTOM3 alpha of a vertex lit by its sealed interior's own lights (x gta_baked_lights.w)
TESS_EDGE = 2.0           # interior units: edges longer than this (m) within a light's reach are split
TESS_MAX_PASSES = 6       # each pass halves them (a 4 m floor edge needs 1, a 48 m decal strip 5)
INTERIOR_BAKE_VERSION = 1   # bump when the interior bake's values or cut change
# environment round 10-26: the map's steep "pool" lights (Legion's floor washers: range 10 m, falloff exponent 64, 0.6 m
# over the plaza; its column uplights: range 2 m) light a few metres of floor whose quads span 3-8 m: per vertex the
# pools fell between the vertices (Legion 23:00 / 03:00 -0.22 / -0.38 EV, the plaza floor and columns -1..-2.8 EV in
# the game's lit areas). Edges within such a light's pool are cut as the sealed interiors' (tessellate) before baking.
EXT_TESS = os.environ.get("QC_EXT_TESS") == "1"   # off: +46 % primitives at Legion for -0.07..-0.09 EV of the gap (FORMATS env round 10-26); QC_EXT_TESS=1 at build: on
EXT_TESS_EDGE = 1.0          # m: the pools' cut
EXT_TESS_MIN_K = 16.0        # falloff exponent from which a light counts as a pool light
EXT_TESS_MAX_RANGE = 12.0    # m
EXT_TESS_LEVEL = 0.05        # the pool's edge: where the light's attenuation falls to this
EXT_TESS_VERSION = 1         # bump when the exterior cut changes


@dataclass
class LightSet:
    pos: np.ndarray       # (N, 3) Godot axes
    dir: np.ndarray       # (N, 3) unit (DOWN where none)
    col: np.ndarray       # (N, 3) colour, taken as linear (quest_lights LIGHT_COL_LINEAR)
    inten: np.ndarray     # (N,)
    rng: np.ndarray       # (N,) falloff range, >= 0.5
    kexp: np.ndarray      # (N,) falloff exponent
    cos_i: np.ndarray     # (N,) spot: cos(inner); capsule: half length
    cos_o: np.ndarray     # (N,) spot: cos(outer); omni -2; capsule -3
    reach: np.ndarray     # (N,) range + capsule half length
    hclass: np.ndarray    # (N,) 0 / 1 / 2
    mask: np.ndarray      # (N,) the hour mask used
    grid: dict

    def __len__(self) -> int:
        return len(self.pos)


def hour_class(mask: int) -> int:
    """The class whose hours differ from ``mask``'s at the fewest hours (ties: the first)."""
    d = [bin((mask ^ m) & 0xFFFFFF).count("1") for m in CLASS_MASKS]
    return int(np.argmin(d))


def class_on(c: int, hour: float) -> bool:
    """Whether class ``c`` is on at ``hour`` (by its mask's bit for the hour, as quest_lights._lit)."""
    return bool((CLASS_MASKS[c] >> (int(np.floor(hour)) % 24)) & 1)


def load_lights(lights_bin: Path, lights_hd_bin: Path | None = None) -> LightSet:
    d = np.fromfile(lights_bin, np.float32).reshape(-1, F)
    mask = d[:, 15].astype(np.int64)
    if lights_hd_bin is not None and Path(lights_hd_bin).is_file():
        h = np.fromfile(lights_hd_bin, np.float32).reshape(-1, HF)
        if len(h) == len(d):
            sel = (h[:, 0] > 0.5) & (h[:, 4] > 0)
            mask[sel] = h[sel, 4].astype(np.int64)   # the HD light's hours where matched (quest_lights._load_hd)
    typ = (d[:, 16].astype(np.int64) & 0xFF) >> 2 & 7
    dv = d[:, 3:6].astype(np.float64)
    ln = np.linalg.norm(dv, axis=1)
    has_dir = ln > 0.1
    dirn = np.where(has_dir[:, None], dv / np.maximum(ln, 1e-9)[:, None], np.array([0.0, -1.0, 0.0]))
    rng = np.maximum(d[:, 10].astype(np.float64), 0.5)
    cone_i = d[:, 12].astype(np.float64)
    cone_o = d[:, 13].astype(np.float64)
    cos_o = np.full(len(d), -2.0)
    cos_i = np.full(len(d), -2.0)
    spot = (typ == 2) & has_dir
    cos_o[spot] = np.cos(np.radians(np.clip(cone_o[spot], 1.0, 89.0)))
    cos_i[spot] = np.cos(np.radians(np.clip(cone_i[spot], 0.5, 88.0)))
    cap = (typ == 4) & has_dir
    cos_o[cap] = -3.0
    cos_i[cap] = np.minimum(cone_o[cap] * CAPSULE_EXTENT_K * 0.5, CAPSULE_MAX_HALF)
    reach = rng + np.where(cap, cos_i, 0.0)
    inten = d[:, 9].astype(np.float64) * np.where(cap, CAPSULE_K, 1.0)
    hcl = np.array([hour_class(int(m)) for m in mask], np.int8)
    pos = d[:, 0:3].astype(np.float64)
    return LightSet(pos, dirn, d[:, 6:9].astype(np.float64), inten, rng, d[:, 11].astype(np.float64),
                    cos_i, cos_o, reach, hcl, mask, _grid(pos, reach))


def interior_light_set(lights: list) -> LightSet:
    """A LightSet of an interior's own lights (interiors.json "lights": Godot pos / dir, type 1 point / 2 spot /
    4 capsule, colour 0..1, intensity, falloff (range), falloff_exponent, cone_inner / cone_outer degrees, "extent"
    the capsule's length). Lights of no range or intensity are left out (quest_interiors does the same). Every light
    is class C (a sealed interior keeps its lamps on at every hour)."""
    rows = [l for l in lights if float(l.get("falloff", 0.0)) >= 0.05 and float(l.get("intensity", 0.0)) > 0.0]
    n = len(rows)
    pos = np.array([l["pos"] for l in rows], np.float64).reshape(n, 3)
    dv = np.array([l.get("dir", (0.0, -1.0, 0.0)) for l in rows], np.float64).reshape(n, 3)
    ln = np.linalg.norm(dv, axis=1)
    has_dir = ln > 0.1
    dirn = np.where(has_dir[:, None], dv / np.maximum(ln, 1e-9)[:, None], np.array([0.0, -1.0, 0.0]))
    typ = np.array([int(l.get("type", 1)) for l in rows], np.int64)
    rng = np.maximum(np.array([float(l["falloff"]) for l in rows], np.float64), 0.5)
    cone_i = np.array([float(l.get("cone_inner", 0.0)) for l in rows], np.float64)
    cone_o = np.array([float(l.get("cone_outer", 45.0)) for l in rows], np.float64)
    cos_o = np.full(n, -2.0)
    cos_i = np.full(n, -2.0)
    spot = (typ == 2) & has_dir
    cos_o[spot] = np.cos(np.radians(np.clip(cone_o[spot], 1.0, 89.0)))
    cos_i[spot] = np.cos(np.radians(np.clip(cone_i[spot], 0.5, 88.0)))
    cap = (typ == 4) & has_dir
    ext = np.array([float(l.get("extent", 0.0)) for l in rows], np.float64)
    cos_o[cap] = -3.0
    cos_i[cap] = np.minimum(ext[cap] * 0.5, CAPSULE_MAX_HALF)   # CLightAttr extent.x = the capsule's length
    reach = rng + np.where(cap, cos_i, 0.0)
    inten = np.array([float(l["intensity"]) for l in rows], np.float64) * np.where(cap, CAPSULE_K, 1.0)
    col = np.array([l.get("colour", (1.0, 1.0, 1.0))[:3] for l in rows], np.float64).reshape(n, 3)
    kexp = np.array([float(l.get("falloff_exponent", 0.0)) for l in rows], np.float64)
    hcl = np.full(n, 2, np.int8)
    mask = np.full(n, 0xFFFFFF, np.int64)
    return LightSet(pos, dirn, col, inten, rng, kexp, cos_i, cos_o, reach, hcl, mask, _grid(pos, reach))


def _grid(pos: np.ndarray, reach: np.ndarray) -> dict:
    grid: dict = {}
    for i in range(len(pos)):
        r = reach[i]
        x0, x1 = int(np.floor((pos[i, 0] - r) / GRID)), int(np.floor((pos[i, 0] + r) / GRID))
        z0, z1 = int(np.floor((pos[i, 2] - r) / GRID)), int(np.floor((pos[i, 2] + r) / GRID))
        for gx in range(x0, x1 + 1):
            for gz in range(z0, z1 + 1):
                grid.setdefault((gx, gz), []).append(i)
    return grid


def sealed_interiors(interiors: list, tc_modifiers: dict) -> set:
    """Ids of the interiors (interiors.json entries) every one of whose rooms (limbo aside) has a timecycle modifier
    with natural_ambient_multiplier 0 (quest_interiors._sealed, interiors round 1: their lamps are on at every hour;
    the car parks, the road / metro tunnels)."""
    out = set()
    for e in interiors:
        n = dark = 0
        for r in e.get("rooms", []):
            if r.get("limbo", False):
                continue
            m = tc_modifiers.get(str(r.get("timecycle", "")).lower())
            if m is None:
                continue
            n += 1
            v = m.get("natural_ambient_multiplier")
            if isinstance(v, list) and v and float(v[0]) <= 0.0:
                dark += 1
        if n > 0 and dark == n:
            out.add(str(e.get("id", e.get("name", ""))))
    return out


def lights_in_box(ls: LightSet, lo, hi) -> np.ndarray:
    """Indices of the lights whose reach touches the box (Godot axes)."""
    lo = np.asarray(lo, np.float64)
    hi = np.asarray(hi, np.float64)
    cand: set = set()
    for gx in range(int(np.floor(lo[0] / GRID)), int(np.floor(hi[0] / GRID)) + 1):
        for gz in range(int(np.floor(lo[2] / GRID)), int(np.floor(hi[2] / GRID)) + 1):
            cand.update(ls.grid.get((gx, gz), ()))
    if not cand:
        return np.zeros(0, np.int64)
    idx = np.fromiter(cand, np.int64)
    p = ls.pos[idx]
    q = np.clip(p, lo, hi)
    ok = np.linalg.norm(p - q, axis=1) <= ls.reach[idx]
    return np.sort(idx[ok])


## A downward lamp's floor is "sampled" when some upward face vertex lies below it within FLOOR_PROBE_R m of its foot
## (horizontally) and inside its range. Lamps over a coarse floor (a road quad's corners metres away) light almost
## no vertex of it: quest_lights keeps their pool card (baked_lights.bin 2), as today for the lights beyond the real ones
FLOOR_PROBE_R = 3.0


def light_sum(ls: LightSet, idx: np.ndarray, pos: np.ndarray, nrm: np.ndarray,
              floor_hits: set | None = None) -> tuple[np.ndarray, np.ndarray]:
    """Per vertex: the summed light (V, 3) and its share per hour class (V, 3). ``floor_hits``: the downward lights
    whose floor these vertices sample are added to it (FLOOR_PROBE_R)."""
    pos = np.asarray(pos, np.float64)
    nrm = np.asarray(nrm, np.float64)
    nl = np.linalg.norm(nrm, axis=1, keepdims=True)
    nrm = nrm / np.maximum(nl, 1e-9)
    tot = np.zeros((len(pos), 3))
    by_class = np.zeros((len(pos), 3))
    if len(pos) == 0:
        return tot, by_class
    for i in idx:
        r = ls.reach[i]
        lp = ls.pos[i]
        near = np.all(np.abs(pos - lp) <= r, axis=1)
        if not near.any():
            continue
        vi = np.nonzero(near)[0]
        vp = pos[vi]
        rng = ls.rng[i]
        lc = np.broadcast_to(lp, vp.shape)
        if ls.cos_o[i] < -2.5:   # capsule: the nearest point of its segment
            ax = ls.dir[i]
            t = np.clip((vp - lp) @ ax, -ls.cos_i[i], ls.cos_i[i])
            lc = lp + t[:, None] * ax
        L = lc - vp
        dist = np.linalg.norm(L, axis=1)
        x = dist / rng
        ok = x < 1.0
        if not ok.any():
            continue
        l = L / np.maximum(dist, 1e-4)[:, None]
        k = ls.kexp[i]
        if k > 0.01:
            att = np.clip((1.0 - x) / (1.0 + k * x * x), 0.0, 1.0)
        else:
            att = np.maximum(1.0 - x * x, 0.0) ** 2
        cone = np.ones(len(vi))
        if ls.cos_o[i] > -1.5:
            c = -(l @ ls.dir[i])
            e0, e1 = ls.cos_o[i], max(ls.cos_i[i], ls.cos_o[i] + 0.01)
            t = np.clip((c - e0) / (e1 - e0), 0.0, 1.0)
            cone = t * t * (3.0 - 2.0 * t)
        ndl = np.maximum(np.einsum("ij,ij->i", nrm[vi], l), 0.0)
        if floor_hits is not None and ls.dir[i][1] < -0.3 and int(i) not in floor_hits:
            dx = vp[:, 0] - lp[0]
            dz = vp[:, 2] - lp[2]
            fl = ok & (nrm[vi, 1] > 0.7) & (vp[:, 1] < lp[1]) & (dx * dx + dz * dz <= FLOOR_PROBE_R ** 2)
            if fl.any():
                floor_hits.add(int(i))
        w = np.where(ok, att * cone * ndl, 0.0) * ls.inten[i]
        if not (w > 0).any():
            continue
        tot[vi] += w[:, None] * ls.col[i]
        by_class[vi, int(ls.hclass[i])] += w * float(ls.col[i].mean())
    return tot, by_class


def encode(tot: np.ndarray, by_class: np.ndarray) -> np.ndarray:
    """(V, 4) uint8 CUSTOM3 of a light sum (module docstring)."""
    out = np.zeros((len(tot), 4), np.uint8)
    if len(tot) == 0:
        return out
    out[:, :3] = np.round(np.sqrt(np.clip(tot / BAKE_MAX, 0.0, 1.0)) * 255.0).astype(np.uint8)
    s = by_class.sum(1)
    f = np.where(s[:, None] > 1e-9, by_class / np.maximum(s, 1e-9)[:, None], 0.0)
    fb = np.round(f[:, 1] * 15.0).astype(np.int64)
    fc = np.round(f[:, 2] * 15.0).astype(np.int64)
    out[:, 3] = (fb + 16 * fc).astype(np.uint8)
    out[tot.max(1) < MIN_SUM] = 0
    return out


def decode(c3: np.ndarray, on: tuple[float, float, float]) -> np.ndarray:
    """The shader's reading (quest_* gta_baked_vertex): light per vertex for class on-factors ``on``."""
    c = c3.astype(np.float64) / 255.0
    rgb = c[:, :3] ** 2 * BAKE_MAX
    a = np.round(c3[:, 3].astype(np.float64))
    fc = np.floor(a / 16.0) / 15.0
    fb = (a - 16.0 * np.floor(a / 16.0)) / 15.0
    k = (1.0 - fb - fc) * on[0] + fb * on[1] + fc * on[2]
    return rgb * k[:, None]


# ---------------------------------------------------------------- qmesh files

def read_qmesh(path: Path) -> tuple[dict, bytearray]:
    raw = Path(path).read_bytes()
    if raw[:4] != b"QMSZ":
        raise ValueError(f"not a qmesh: {path}")
    hl = struct.unpack_from("<I", raw, 4)[0]
    head = json.loads(raw[8:8 + hl])
    return head, bytearray(zlib.decompress(raw[8 + hl:]))


def write_qmesh_raw(path: Path, head: dict, buf: bytes) -> None:
    head["raw"] = len(buf)
    hj = json.dumps(head).encode()
    data = struct.pack("<4sI", b"QMSZ", len(hj)) + hj + zlib.compress(bytes(buf), 1)
    tmp = Path(path).with_suffix(".tmp")
    tmp.write_bytes(data)
    tmp.replace(path)


def _arr(buf: bytes | bytearray, ent: list, dtype, cols: int) -> np.ndarray:
    off = int(ent[0])
    _tid, count = struct.unpack_from("<II", buf, off)
    if dtype == np.uint8:   # PackedByteArray: count = bytes
        return np.frombuffer(bytes(buf[off + 8: off + 8 + count]), np.uint8).reshape(-1, cols)
    return np.frombuffer(bytes(buf[off + 8: off + 8 + count * cols * 4]), dtype).reshape(-1, cols)


def lights_key(ls: LightSet, idx: np.ndarray) -> str:
    """Hash of the lights a unit takes (their data and the bake version): unchanged -> no re-bake."""
    h = hashlib.sha1(str(BAKE_VERSION).encode())
    for a in (ls.pos, ls.dir, ls.col, ls.inten, ls.rng, ls.kexp, ls.cos_i, ls.cos_o):
        h.update(np.ascontiguousarray(a[idx]).astype(np.float32).tobytes())
    h.update(np.ascontiguousarray(ls.hclass[idx]).tobytes())
    return h.hexdigest()[:16]


def read_head(path: Path) -> dict:
    with open(path, "rb") as f:
        b = f.read(8)
        if b[:4] != b"QMSZ":
            raise ValueError(f"not a qmesh: {path}")
        return json.loads(f.read(struct.unpack_from("<I", b, 4)[0]))


def _stamp(key: str, path: Path) -> str:
    return f"{key}@{Path(path).stat().st_mtime_ns}"


def _compact(surfs: list, buf: bytearray) -> bytearray:
    """The buffer with only the blobs the surfaces reference (offsets remapped in place)."""
    keep = bytearray()
    remap = {}
    for off, ln in sorted({tuple(v) for s in surfs for v in s["arrays"].values()}):
        remap[(off, ln)] = [len(keep), ln]
        keep += buf[off: off + ln]
    for s in surfs:
        for nm, v in s["arrays"].items():
            s["arrays"][nm] = remap[tuple(v)]
    return keep


def _blob(tid: int, count: int, data: bytes) -> bytes:
    b = struct.pack("<II", tid, count) + data
    return b + b"\0" * ((-len(b)) % 4)


## qmesh array layouts (Godot Variant type ids, quest_bake.gd): 29 PackedByteArray (custom0 / custom3 RGBA8 unorm,
## custom1 / custom2 RGBA or RG half floats), 30 PackedInt32Array (index), 35 / 36 / 37 Vector2 / Vector3 / Color arrays
_VEC = {35: 2, 36: 3, 37: 4}
_HALF = ("custom1", "custom2")


def _read_surface(buf: bytes | bytearray, s: dict) -> tuple[dict, np.ndarray]:
    """{name: (type id, (V, k) array)} of a surface's per-vertex arrays (bytes as uint8 / half floats) and its
    (T, 3) triangles."""
    nv = int(s["verts"])
    out = {}
    tris = np.zeros((0, 3), np.int32)
    for nm, ent in s["arrays"].items():
        off = int(ent[0])
        tid, count = struct.unpack_from("<II", buf, off)
        raw = bytes(buf[off + 8: off + 8 + (count if tid == 29 else count * 4 * _VEC.get(tid, 1))])
        if nm == "index":
            tris = np.frombuffer(raw, np.int32).reshape(-1, 3)
            continue
        if tid == 29:
            a = np.frombuffer(raw, np.float16 if nm in _HALF else np.uint8)
            out[nm] = (tid, a.reshape(nv, -1))
        else:
            out[nm] = (tid, np.frombuffer(raw, np.float32).reshape(nv, _VEC[tid]))
    return out, tris


def _write_surface(s: dict, arrays: dict, tris: np.ndarray, buf: bytearray) -> None:
    """Appends the surface's arrays to ``buf`` (its "arrays" entries pointed at them; the order kept)."""
    order = list(s["arrays"].keys())
    s["arrays"] = {}
    for nm in order:
        if nm == "index":
            data = np.ascontiguousarray(tris, np.int32).tobytes()
            blob = _blob(30, int(tris.size), data)
        else:
            tid, a = arrays[nm]
            data = np.ascontiguousarray(a).tobytes()
            blob = _blob(tid, len(data) if tid == 29 else len(a), data)
        s["arrays"][nm] = [len(buf), len(blob)]
        buf += blob
    s["verts"] = int(len(arrays["vertex"][1]))
    s["tris"] = int(len(tris))


def _midpoints(arrays: dict, pa: np.ndarray, pb: np.ndarray) -> dict:
    """Per-vertex attributes of the midpoints of the vertex pairs (pa[i], pb[i]). Positions in float32 as
    (a + b) x 0.5 (the same on both triangles of a shared edge); normals renormalised; bytes rounded."""
    out = {}
    for nm, (tid, a) in arrays.items():
        x, y = a[pa], a[pb]
        if a.dtype == np.uint8:
            m = ((x.astype(np.uint16) + y.astype(np.uint16) + 1) // 2).astype(np.uint8)
        elif a.dtype == np.float16:
            m = ((x.astype(np.float32) + y.astype(np.float32)) * np.float32(0.5)).astype(np.float16)
        else:
            m = (x + y) * np.float32(0.5)
            if nm == "normal":
                ln = np.linalg.norm(m, axis=1, keepdims=True)
                m = np.where(ln > 1e-6, m / np.maximum(ln, 1e-6), x).astype(np.float32)
        out[nm] = (tid, m.astype(a.dtype))
    return out


## sub-triangles per split pattern (bit 0: edge a-b, bit 1: b-c, bit 2: c-a split); corners 0 a, 1 b, 2 c,
## midpoints 3 (a-b), 4 (b-c), 5 (c-a); the winding of (a, b, c) kept
_SPLIT = {0: ((0, 1, 2),), 1: ((0, 3, 2), (3, 1, 2)), 2: ((0, 1, 4), (0, 4, 2)), 4: ((0, 1, 5), (5, 1, 2)),
          3: ((3, 1, 4), (0, 3, 4), (0, 4, 2)), 6: ((5, 4, 2), (0, 1, 4), (0, 4, 5)),
          5: ((0, 3, 5), (3, 1, 2), (3, 2, 5)), 7: ((0, 3, 5), (3, 1, 4), (5, 4, 2), (3, 4, 5))}


def tessellate(arrays: dict, tris: np.ndarray, ls: LightSet, idx: np.ndarray, edge: float = TESS_EDGE,
               passes: int = TESS_MAX_PASSES) -> tuple[dict, np.ndarray]:
    """Splits every edge longer than ``edge`` whose midpoint lies within reach (+ half the edge) of one of the
    lights ``idx`` at its midpoint, ``passes`` times at most. The decision and the midpoint depend only on the
    edge's two end positions, so a neighbour sharing the edge (even through other vertex indices: a UV seam)
    splits it at the same point: no T-junction. Triangle order is kept (blend surfaces draw in it)."""
    if not len(idx) or not len(tris):
        return arrays, tris
    lp = ls.pos[idx]
    lr = ls.reach[idx]
    for _ in range(passes):
        pos = arrays["vertex"][1]
        e0 = tris[:, [0, 1, 2]].reshape(-1)
        e1 = tris[:, [1, 2, 0]].reshape(-1)
        a = pos[e0].astype(np.float64)
        b = pos[e1].astype(np.float64)
        ln = np.linalg.norm(a - b, axis=1)
        cand = np.nonzero(ln > edge)[0]
        if not len(cand):
            break
        mid = (a[cand] + b[cand]) * 0.5
        ok = np.zeros(len(cand), bool)
        for j in range(0, len(lp), 64):   # (edges x lights in blocks)
            d = np.linalg.norm(mid[:, None, :] - lp[None, j:j + 64, :], axis=2)
            ok |= np.any(d < lr[None, j:j + 64] + 0.5 * ln[cand, None], axis=1)
        split = np.zeros(len(e0), bool)
        split[cand[ok]] = True
        if not split.any():
            break
        # one new vertex per split vertex pair of this mesh
        lo_i = np.minimum(e0, e1)[split]
        hi_i = np.maximum(e0, e1)[split]
        pairs, inv = np.unique(np.stack([lo_i, hi_i], 1), axis=0, return_inverse=True)
        nv = len(pos)
        new = _midpoints(arrays, pairs[:, 0], pairs[:, 1])
        arrays = {nm: (tid, np.concatenate([arr, new[nm][1]])) for nm, (tid, arr) in arrays.items()}
        midx = np.full(len(e0), -1, np.int64)
        midx[split] = nv + inv.reshape(-1)
        midx = midx.reshape(-1, 3)
        sp = split.reshape(-1, 3)
        code = sp[:, 0] * 1 + sp[:, 1] * 2 + sp[:, 2] * 4
        cnt = np.array([len(_SPLIT[c]) for c in range(8)])[code]
        start = np.concatenate([[0], np.cumsum(cnt)[:-1]])
        out = np.zeros((int(cnt.sum()), 3), np.int64)
        corners = np.concatenate([tris.astype(np.int64), midx], 1)   # (T, 6): a b c m0 m1 m2
        for c, temp in _SPLIT.items():
            sel = np.nonzero(code == c)[0]
            if not len(sel):
                continue
            for k, tri in enumerate(temp):
                out[start[sel] + k] = corners[sel][:, list(tri)]
        tris = out.astype(np.int32)
    return arrays, tris


_POOL_SETS: dict = {}


def pool_set(ls: LightSet) -> LightSet:
    """``ls`` with reach = the radius of each pool light's pool (attenuation (1 - x) / (1 + k x^2) down to EXT_TESS_LEVEL),
    0 for the other lights (cached per set)."""
    key = id(ls)
    if key in _POOL_SETS:
        return _POOL_SETS[key]
    from dataclasses import replace
    k = np.maximum(ls.kexp, 1e-6)
    a = EXT_TESS_LEVEL * k
    x = (-1.0 + np.sqrt(1.0 + 4.0 * a * (1.0 - EXT_TESS_LEVEL))) / (2.0 * a)
    pool = (ls.kexp >= EXT_TESS_MIN_K) & (ls.rng <= EXT_TESS_MAX_RANGE) & (ls.cos_o > -2.5) & (ls.inten > 0)
    out = replace(ls, reach=np.where(pool, ls.rng * np.clip(x, 0.0, 1.0), 0.0))
    _POOL_SETS[key] = out
    return out


def pool_lights(ls: LightSet, idx: np.ndarray) -> np.ndarray:
    """The pool lights among ``idx`` (EXT_TESS)."""
    if not EXT_TESS or not len(idx):
        return idx[:0]
    return idx[pool_set(ls).reach[idx] > 0.0]


def interior_key(ls: LightSet, idx: np.ndarray) -> str:
    return f"i{INTERIOR_BAKE_VERSION}:{TESS_EDGE}:" + (lights_key(ls, idx) if len(idx) else "")


def bake_qmesh(path: Path, ls: LightSet, prev_key: str | None = None, force: bool = False,
               interior: LightSet | None = None) -> dict:
    """Adds / refreshes / removes the CUSTOM3 baked light of a unit's qmesh in place.
    ``prev_key``: the stamp this file was last left with ("<lights key>@<mtime ns>", the stage's cache; None =
    unknown): a file the merge rewrote since (another mtime) or whose lights changed is baked again.
    ``interior``: the unit belongs to a sealed interior: it takes these lights (its own) instead of ``ls``, its
    long edges within their reach are cut first (tessellate) and its lit vertices carry a = INTERIOR_CODE.
    Returns {"state": "baked" | "unchanged" | "none" | "cleared", "key" (the new stamp), "lit_verts", "verts", "lights"};
    the file (and its mtime, which the Godot bake follows) is rewritten only for "baked" / "cleared"."""
    head = read_head(path)
    surfs = head.get("surfaces", [])
    nv = sum(int(s["verts"]) for s in surfs)
    if not surfs:
        return {"state": "none", "key": _stamp("", path), "verts": 0, "lit_verts": 0, "lights": 0}
    lo = np.min([s["aabb"][0] for s in surfs], 0)
    hi = np.max([s["aabb"][1] for s in surfs], 0)
    src = interior if interior is not None else ls
    idx = lights_in_box(src, lo, hi)
    if interior is not None:
        key = interior_key(interior, idx)
    else:
        key = lights_key(ls, idx) if len(idx) else ""
        if len(pool_lights(ls, idx)):
            key += f":x{EXT_TESS_VERSION}:{EXT_TESS_EDGE}"
    if not force and prev_key is not None and prev_key == _stamp(key, path):
        return {"state": "unchanged", "key": prev_key, "verts": nv, "lit_verts": -1, "lights": int(len(idx))}
    had = any("custom3" in s["arrays"] for s in surfs)
    if not len(idx) and not had:
        return {"state": "none", "key": _stamp(key, path), "verts": nv, "lit_verts": 0, "lights": 0}
    head, buf = read_qmesh(path)
    surfs = head["surfaces"]
    floor: set = set()
    # drop any earlier custom3 blobs (the buffer rebuilt without them)
    for s in surfs:
        s["arrays"].pop("custom3", None)
    buf = _compact(surfs, buf)
    lit = 0
    cut = 0
    for s in surfs:
        if not len(idx) or s["kind"] not in KINDS:
            continue
        sidx = lights_in_box(src, s["aabb"][0], s["aabb"][1])
        if not len(sidx):
            continue
        if interior is not None:
            arrays, tris = _read_surface(buf, s)
            n0 = len(tris)
            arrays, tris = tessellate(arrays, tris, interior, sidx)
            if len(tris) != n0:
                cut += len(tris) - n0
                _write_surface(s, arrays, tris, buf)
            pos = arrays["vertex"][1]
            nrm = arrays["normal"][1]
        elif len(pool_lights(ls, sidx)):
            arrays, tris = _read_surface(buf, s)
            n0 = len(tris)
            arrays, tris = tessellate(arrays, tris, pool_set(ls), pool_lights(ls, sidx), edge=EXT_TESS_EDGE)
            if len(tris) != n0:
                cut += len(tris) - n0
                _write_surface(s, arrays, tris, buf)
            pos = arrays["vertex"][1]
            nrm = arrays["normal"][1]
        else:
            pos = _arr(buf, s["arrays"]["vertex"], np.float32, 3)
            nrm = _arr(buf, s["arrays"]["normal"], np.float32, 3)
        tot, bc = light_sum(src, sidx, pos, nrm, None if interior is not None else floor)
        c3 = encode(tot, bc)
        n_lit = int((c3[:, :3].max(1) > 0).sum())
        if n_lit == 0:
            continue
        if interior is not None:
            c3[c3[:, :3].max(1) > 0, 3] = INTERIOR_CODE
        lit += n_lit
        blob = _blob(29, c3.size, c3.tobytes())   # Godot PackedByteArray (V_BYTES)
        s["arrays"]["custom3"] = [len(buf), len(blob)]
        buf += blob
    if not lit and not had and not cut:
        return {"state": "none", "key": _stamp(key, path), "verts": nv, "lit_verts": 0, "lights": int(len(idx)),
                "floor": sorted(floor)}
    if cut:
        buf = _compact(surfs, buf)
    head["baked_lights"] = key if lit else ""
    write_qmesh_raw(path, head, buf)
    r = {"state": "baked" if lit else "cleared", "key": _stamp(key, path), "verts": nv, "lit_verts": lit,
         "lights": int(len(idx)), "floor": sorted(floor)}
    if interior is not None or cut:
        r["tris_added"] = cut
        r["verts_after"] = sum(int(s["verts"]) for s in surfs)
        r["tris_after"] = sum(int(s.get("tris", 0)) for s in surfs)
    return r
