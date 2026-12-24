"""Procedural plants: ``procedural.meta`` (``CProceduralInfo``) and the
deterministic scatter of its plant infos on tagged collision triangles.

Data (read from the game's files, nothing assumed beyond what is noted):

* ``procTagTable``: the procedural tag of a collision material (bits 8-15 of
  its Data1, ``gta5.ybn``) indexes this list; each row names a plant tag
  (``plantTag``) and a procedural-object tag (``procObjTag``: litter, stones,
  props; not drawn here).
* ``plantInfos``: per plant tag, several layers, each with its model
  (``ModelId`` n -> ``plantsmgr.ydd`` drawable ``grass<nn>``, ``_lod1``,
  ``_lod2``), texture (``TextureId`` n -> ``plantsmgr.ytd`` ``txgrass<nn>``),
  ``Color`` and ``GroundColor`` (ARGB), ``ScaleXY`` / ``ScaleZ`` with
  ``ScaleVariationXY`` / ``Z``, ``ScaleRangeXYZ`` / ``Z``, ``Density`` /
  ``DensityRange``, ``Intensity`` / ``IntensityVar`` (0-255) and flags
  (``PROCPLANT_LOD0/1/2`` ...).
* The ground colour of a triangle corner (``gta5.ybn.Surfaces.ground``): RGB
  and an alpha packed as density weight (bits 0-3, 0-15), scale Z (bits 4-5,
  0-3) and scale XYZ (bits 6-7, 0-3). The split is our reading of the values
  found, not from documentation: vertices 63, 56, 49, 15, 8, 7, 1, material
  colours 207, 200, 199, 193 give density 15, 8, 7 and 1 in both (7 and 8:
  a painted 50 % rounded either way), the scale bits 4-5 set on vertices
  (3) and 6-7 on material colours (3). A 3 / 2 / 3 split made alpha 8
  "no plants" and drew Forum Drive's blades 1.33x tall (round 8 test).

Interpretations (documented in FORMATS.md "Procedural plants"):
* plants per m2 = (Density + DensityRange * u) * density weight / 15;
* scale XY = ScaleXY (1 + ScaleVariationXY (2u - 1)) (1 + ScaleRangeXYZ * xyz / 3),
  scale Z = ScaleZ (1 + ScaleVariationZ (2u - 1)) (1 + ScaleRangeZ * z / 3)
  times the XY scale's ground factor (a variation about the base: additive
  0..+var drew Forum Drive's blades about twice the reference's height);
* brightness = (Intensity + IntensityVar * u) / 255 (Intensity + IntensityVar
  is 255 on most rows: the range tops out at full brightness);
* yaw uniform; u are hashes of the triangle and the plant index, so the
  scatter is the same on every build and every run.
"""

from __future__ import annotations

import math
import xml.etree.ElementTree as ET
from dataclasses import dataclass, field

import numpy as np

FLAG_BITS = {"PROCPLANT_LOD0": 1, "PROCPLANT_LOD1": 2, "PROCPLANT_LOD2": 4, "PROCPLANT_FURGRASS": 8,
             "PROCPLANT_CAMERADONOTCULL": 16, "PROCPLANT_UNDERWATER": 32, "PROCPLANT_NOSHADOW": 64,
             "PROCPLANT_GROUNDSCALE1VERT": 128, "PROCPLANT_NOGROUNDSKEW_LOD0": 256,
             "PROCPLANT_NOGROUNDSKEW_LOD1": 512, "PROCPLANT_NOGROUNDSKEW_LOD2": 1024}


@dataclass
class PlantInfo:
    tag: str
    color: int              # ARGB
    ground_color: int       # ARGB
    scale_xy: float
    scale_z: float
    var_xy: float
    var_z: float
    range_xyz: float
    range_z: float
    density: float
    density_range: float
    model_id: int
    texture_id: int
    flags: int
    intensity: int
    intensity_var: int
    wind_bend: float = 0.0
    wind_var: float = 0.0
    micro_h: float = 0.0
    micro_v: float = 0.0
    micro_freq_h: float = 0.0
    micro_freq_v: float = 0.0

    @property
    def rgb(self) -> tuple[int, int, int]:
        return (self.color >> 16) & 0xFF, (self.color >> 8) & 0xFF, self.color & 0xFF


OBJ_FLAG_BITS = {"PROCOBJ_ALIGN_OBJ": 1, "PROCOBJ_USE_GRID": 2, "PROCOBJ_USE_SEED": 4, "PROCOBJ_IS_FLOATING": 8,
                 "PROCOBJ_CAST_SHADOW": 16, "PROCOBJ_NETWORK_GAME": 32}


@dataclass
class ProcObjInfo:
    """One ``procObjInfos`` row (step 1 round 9): an object model scattered on
    the triangles whose procedural tag names this ``Tag`` as its procObjTag."""
    tag: str
    model: str
    spacing: float          # m between objects (density 1 / spacing^2 per m2: our reading)
    rot_min: tuple[float, float, float]
    rot_max: tuple[float, float, float]
    scale_min: float
    scale_max: float
    scale_z_min: float      # < 0: the XY scale (our reading of the -1 sentinel)
    scale_z_max: float
    z_min: float
    z_max: float
    dist_min: float
    dist_max: float
    tint_min: int
    tint_max: int
    flags: int
    plant_tag: str = ""


@dataclass
class ProcInfo:
    tags: list[tuple[str, str, str]] = field(default_factory=list)   # (name, plantTag, procObjTag)
    plants: list[PlantInfo] = field(default_factory=list)
    by_tag: dict[str, list[int]] = field(default_factory=dict)       # plant tag -> plant indices
    objs: list[ProcObjInfo] = field(default_factory=list)
    obj_by_tag: dict[str, list[int]] = field(default_factory=dict)   # procObjTag -> object indices

    def plants_for(self, proc: int) -> list[int]:
        """Plant indices drawn on a triangle with procedural tag ``proc``."""
        if proc <= 0 or proc >= len(self.tags):
            return []
        return self.by_tag.get(self.tags[proc][1].lower(), [])

    def objs_for(self, proc: int) -> list[int]:
        """Procedural object indices placed on a triangle with tag ``proc``."""
        if proc <= 0 or proc >= len(self.tags):
            return []
        return self.obj_by_tag.get(self.tags[proc][2].lower(), [])


def _v(it: ET.Element, tag: str, default: float = 0.0) -> float:
    e = it.find(tag)
    if e is None:
        return default
    v = e.get("value")
    if v is None:
        return default
    return float(int(v, 16)) if v.lower().startswith("0x") else float(v)


def parse_procedural_meta(text: str | bytes) -> ProcInfo:
    if isinstance(text, bytes):
        text = text.decode("utf-8-sig")
    root = ET.fromstring(text.lstrip("ï»¿"))
    out = ProcInfo()
    for it in root.findall("procTagTable/Item"):
        out.tags.append(((it.findtext("name") or "").strip(), (it.findtext("plantTag") or "").strip(),
                         (it.findtext("procObjTag") or "").strip()))
    for it in root.findall("plantInfos/Item"):
        fl = 0
        for f in (it.findtext("Flags") or "").split():
            fl |= FLAG_BITS.get(f, 0)
        p = PlantInfo(
            tag=(it.findtext("Tag") or "").strip(), color=int(_v(it, "Color")), ground_color=int(_v(it, "GroundColor")),
            scale_xy=_v(it, "ScaleXY", 1), scale_z=_v(it, "ScaleZ", 1), var_xy=_v(it, "ScaleVariationXY"),
            var_z=_v(it, "ScaleVariationZ"), range_xyz=_v(it, "ScaleRangeXYZ"), range_z=_v(it, "ScaleRangeZ"),
            density=_v(it, "Density"), density_range=_v(it, "DensityRange"), model_id=int(_v(it, "ModelId")),
            texture_id=int(_v(it, "TextureId")), flags=fl, intensity=int(_v(it, "Intensity", 255)),
            intensity_var=int(_v(it, "IntensityVar")), wind_bend=_v(it, "WindBendScale"),
            wind_var=_v(it, "WindBendVariation"), micro_h=_v(it, "MicroMovementsScaleH"),
            micro_v=_v(it, "MicroMovementsScaleV"), micro_freq_h=_v(it, "MicroMovementsFreqH"),
            micro_freq_v=_v(it, "MicroMovementsFreqV"))
        out.by_tag.setdefault(p.tag.lower(), []).append(len(out.plants))
        out.plants.append(p)
    for it in root.findall("procObjInfos/Item"):
        fl = 0
        for f in (it.findtext("Flags") or "").split():
            fl |= OBJ_FLAG_BITS.get(f, 0)
        o = ProcObjInfo(
            tag=(it.findtext("Tag") or "").strip(), model=(it.findtext("ModelName") or "").strip(),
            spacing=_v(it, "Spacing", 1.0),
            rot_min=(_v(it, "MinXRotation"), _v(it, "MinYRotation"), _v(it, "MinZRotation")),
            rot_max=(_v(it, "MaxXRotation"), _v(it, "MaxYRotation"), _v(it, "MaxZRotation")),
            scale_min=_v(it, "MinScale", 1.0), scale_max=_v(it, "MaxScale", 1.0),
            scale_z_min=_v(it, "MinScaleZ", -1.0), scale_z_max=_v(it, "MaxScaleZ", -1.0),
            z_min=_v(it, "MinZOffset"), z_max=_v(it, "MaxZOffset"),
            dist_min=_v(it, "MinDistance"), dist_max=_v(it, "MaxDistance", 40.0),
            tint_min=int(_v(it, "MinTintPalette")), tint_max=int(_v(it, "MaxTintPalette")),
            flags=fl, plant_tag=(it.findtext("PlantTag") or "").strip())
        if not o.model or o.spacing <= 0.0:
            continue
        out.obj_by_tag.setdefault(o.tag.lower(), []).append(len(out.objs))
        out.objs.append(o)
    return out


def decode_ground_alpha(a) -> tuple[np.ndarray, np.ndarray, np.ndarray]:
    """Ground colour alpha -> (density weight 0-1, scale Z weight 0-1, scale XYZ weight 0-1)."""
    a = np.asarray(a, np.int64)
    return (a & 15) / 15.0, ((a >> 4) & 3) / 3.0, ((a >> 6) & 3) / 3.0


M32 = 0xFFFFFFFF


def _h32(x) -> np.ndarray:
    """32-bit integer finaliser (xor-shift-multiply), on int64 arrays masked to
    32 bits: portable to GDScript's 64-bit ints bit for bit."""
    x = np.asarray(x, np.int64) & M32
    x ^= x >> 16
    x = (x * 0x7FEB352D) & M32
    x ^= x >> 15
    x = (x.astype(np.uint64) * np.uint64(0x846CA68B) & np.uint64(M32)).astype(np.int64)
    x ^= x >> 16
    return x


# placement record (one per plant), little-endian, 20 bytes
PLACEMENT_DTYPE = np.dtype([("pos", "<f4", (3,)), ("plant", "<u2"), ("yaw", "u1"), ("sxy", "u1"), ("sz", "u1"),
                            ("bright", "u1"), ("ground", "u1", (3,)), ("nrm", "i1", (3,))])
SCALE_Q = 64.0      # scales stored x 64 (0 .. 3.98)


@dataclass
class Scatter:
    rec: np.ndarray          # PLACEMENT_DTYPE
    area: float = 0.0        # m2 of tagged triangles with plants


def tri_keys(tris: np.ndarray) -> np.ndarray:
    """A stable 32-bit key per triangle: its centroid on a 1 cm grid, hashed
    (corners summed in order, then / 3, as the runtime does)."""
    t = tris.astype(np.float64)
    c = np.floor((t[:, 0] + t[:, 1] + t[:, 2]) / 3.0 * 100.0 + 0.5).astype(np.int64)
    return _h32(_h32(_h32(c[:, 0] & M32) + (c[:, 1] & M32)) + (c[:, 2] & M32))


def hash01(tk, pi, j, k) -> np.ndarray:
    """[0, 1) from (triangle key, plant index, purpose, plant number);
    scripts/world/quest_procplants.gd computes the same values."""
    return _h32(_h32(_h32(_h32(np.asarray(tk, np.int64)) + pi) + j) + k).astype(np.float64) / 4294967296.0


def scatter(tris: np.ndarray, proc: np.ndarray, ground: np.ndarray, has_ground: np.ndarray, info: ProcInfo,
            lod_mask: int = FLAG_BITS["PROCPLANT_LOD0"], max_slope_cos: float = 0.0) -> Scatter:
    """Deterministic plants on tagged triangles (GTA axes). ``lod_mask``: only
    plant infos with one of these LOD flags. Triangles facing down (or steeper
    than ``max_slope_cos``) get none."""
    out = []
    area_total = 0.0
    tris = np.asarray(tris, np.float64)
    nrm = np.cross(tris[:, 1] - tris[:, 0], tris[:, 2] - tris[:, 0])
    area = 0.5 * np.linalg.norm(nrm, axis=1)
    unit = nrm / np.maximum(2 * area, 1e-12)[:, None]
    keys = tri_keys(tris)
    for pr in np.unique(proc):
        plants = [i for i in info.plants_for(int(pr)) if info.plants[i].flags & lod_mask]
        if not plants:
            continue
        sel = np.nonzero((proc == pr) & (area > 1e-4) & (unit[:, 2] > max_slope_cos))[0]
        if len(sel) == 0:
            continue
        area_total += float(area[sel].sum())
        for pi in plants:
            p = info.plants[pi]
            gc = np.array([(p.ground_color >> 16) & 0xFF, (p.ground_color >> 8) & 0xFF, p.ground_color & 0xFF], np.float64)
            u0 = hash01(keys[sel], pi, 1, 0)
            dens = p.density + p.density_range * u0
            g = ground[sel].astype(np.float64)
            gw = has_ground[sel]
            dw, _, _ = decode_ground_alpha(g[:, :, 3])
            dw_max = np.where(gw, dw.max(1), 1.0)
            expect = area[sel] * dens * dw_max
            u1 = hash01(keys[sel], pi, 2, 0)
            cnt = np.floor(expect + u1).astype(np.int64)
            tot = int(cnt.sum())
            if tot == 0:
                continue
            ti = np.repeat(np.arange(len(sel)), cnt)
            k = np.arange(tot) - np.repeat(np.cumsum(cnt) - cnt, cnt)
            tk = keys[sel][ti]
            ra = hash01(tk, pi, 3, k)
            rb = hash01(tk, pi, 4, k)
            flip = ra + rb > 1.0
            ra = np.where(flip, 1.0 - ra, ra)
            rb = np.where(flip, 1.0 - rb, rb)
            bc = np.stack([1.0 - ra - rb, ra, rb], 1)
            t = tris[sel][ti]
            pos = (t * bc[:, :, None]).sum(1)
            # per-plant ground values: barycentric mix of the corners (weights,
            # colour); where the bound has no colour: full density, no ground
            # scale, the plant info's own ground colour
            gg = (g[ti] * bc[:, :, None]).sum(1)
            has = gw[ti]
            dwp, zw, xyzw = decode_ground_alpha(np.rint(g[ti][:, :, 3]).astype(np.int64))
            dwp = (dwp * bc).sum(1)
            zw = np.where(has, (zw * bc).sum(1), 0.0)
            xyzw = np.where(has, (xyzw * bc).sum(1), 0.0)
            # thin by the local density weight against the triangle's largest
            keep = hash01(tk, pi, 5, k) * np.maximum(dw_max[ti], 1e-6) < np.where(has, dwp, 1.0)
            u = [hash01(tk, pi, j, k) for j in (6, 7, 8, 9)]
            gfac = 1.0 + p.range_xyz * xyzw
            sxy = p.scale_xy * (1.0 + p.var_xy * (2.0 * u[0] - 1.0)) * gfac
            sz = p.scale_z * (1.0 + p.var_z * (2.0 * u[1] - 1.0)) * (1.0 + p.range_z * zw) * gfac
            yaw = u[2]
            br = np.clip((p.intensity + p.intensity_var * u[3]) / 255.0, 0.0, 1.0)
            r = np.zeros(tot, PLACEMENT_DTYPE)
            r["pos"] = pos
            r["plant"] = pi
            r["yaw"] = np.floor(yaw * 256.0).astype(np.int64) & 0xFF
            r["sxy"] = np.clip(np.rint(sxy * SCALE_Q), 1, 255)
            r["sz"] = np.clip(np.rint(sz * SCALE_Q), 1, 255)
            r["bright"] = np.clip(np.rint(br * 255.0), 0, 255)
            r["ground"] = np.where(has[:, None], np.clip(np.rint(gg[:, :3]), 0, 255), gc[None, :]).astype(np.uint8)
            r["nrm"] = np.clip(np.rint(unit[sel][ti] * 127.0), -127, 127)
            out.append(r[keep])
    rec = np.concatenate(out) if out else np.zeros(0, PLACEMENT_DTYPE)
    return Scatter(rec, area_total)


OBJ_HASH_BASE = 100000   # object o hashes as "plant index" OBJ_HASH_BASE + o (streams apart from the plants')
OBJ_DTYPE = np.dtype([("pos", "<f8", (3,)), ("obj", "<i4"), ("rot", "<f8", (3,)), ("sxy", "<f8"), ("sz", "<f8"),
                      ("nrm", "<f8", (3,))])


def scatter_objects(tris: np.ndarray, proc: np.ndarray, ground: np.ndarray, has_ground: np.ndarray,
                    info: ProcInfo) -> np.ndarray:
    """Deterministic procedural objects (litter, leaves, stones) on tagged
    triangles (GTA axes), the reference for quest_procplants.gd's object
    scatter. Interpretations (not documented):

    * objects per m2 = 1 / Spacing^2, times the ground's density weight as for
      the plants (largest corner, then thinned by the local weight);
    * rotation uniform in [Min, Max] X / Y / Z rotation (radians); scale
      uniform in [MinScale, MaxScale]; scale Z uniform in [MinScaleZ, MaxScaleZ],
      or the XY scale where MinScaleZ < 0; offset along the up axis (the
      triangle normal with PROCOBJ_ALIGN_OBJ) uniform in [MinZOffset, MaxZOffset];
    * PROCOBJ_ALIGN_OBJ: the object's up is the triangle normal (else world up).
    Returns OBJ_DTYPE records (rot = x, y, z radians; nrm = the up axis used)."""
    out = []
    tris = np.asarray(tris, np.float64)
    nrm = np.cross(tris[:, 1] - tris[:, 0], tris[:, 2] - tris[:, 0])
    area = 0.5 * np.linalg.norm(nrm, axis=1)
    unit = nrm / np.maximum(2 * area, 1e-12)[:, None]
    keys = tri_keys(tris)
    for pr in np.unique(proc):
        objs = info.objs_for(int(pr))
        if not objs:
            continue
        sel = np.nonzero((proc == pr) & (area > 1e-4) & (unit[:, 2] > 0.0))[0]
        if len(sel) == 0:
            continue
        for oi in objs:
            o = info.objs[oi]
            hp = OBJ_HASH_BASE + oi
            g = ground[sel].astype(np.float64)
            gw = has_ground[sel]
            dw, _, _ = decode_ground_alpha(g[:, :, 3])
            dw_max = np.where(gw, dw.max(1), 1.0)
            expect = area[sel] / (o.spacing * o.spacing) * dw_max
            cnt = np.floor(expect + hash01(keys[sel], hp, 2, 0)).astype(np.int64)
            tot = int(cnt.sum())
            if tot == 0:
                continue
            ti = np.repeat(np.arange(len(sel)), cnt)
            k = np.arange(tot) - np.repeat(np.cumsum(cnt) - cnt, cnt)
            tk = keys[sel][ti]
            ra = hash01(tk, hp, 3, k)
            rb = hash01(tk, hp, 4, k)
            flip = ra + rb > 1.0
            ra = np.where(flip, 1.0 - ra, ra)
            rb = np.where(flip, 1.0 - rb, rb)
            bc = np.stack([1.0 - ra - rb, ra, rb], 1)
            pos = (tris[sel][ti] * bc[:, :, None]).sum(1)
            has = gw[ti]
            dwp, _, _ = decode_ground_alpha(np.rint(g[ti][:, :, 3]).astype(np.int64))
            dwp = (dwp * bc).sum(1)
            keep = hash01(tk, hp, 5, k) * np.maximum(dw_max[ti], 1e-6) < np.where(has, dwp, 1.0)
            sxy = o.scale_min + (o.scale_max - o.scale_min) * hash01(tk, hp, 6, k)
            if o.scale_z_min < 0.0:
                sz = sxy
            else:
                sz = o.scale_z_min + (o.scale_z_max - o.scale_z_min) * hash01(tk, hp, 7, k)
            rot = np.stack([o.rot_min[j] + (o.rot_max[j] - o.rot_min[j]) * hash01(tk, hp, 10 + j, k) for j in range(3)], 1)
            up = unit[sel][ti] if o.flags & OBJ_FLAG_BITS["PROCOBJ_ALIGN_OBJ"] else np.tile([0.0, 0.0, 1.0], (tot, 1))
            zo = o.z_min + (o.z_max - o.z_min) * hash01(tk, hp, 9, k)
            r = np.zeros(tot, OBJ_DTYPE)
            r["pos"] = pos + up * zo[:, None]
            r["obj"] = oi
            r["rot"] = rot
            r["sxy"] = sxy
            r["sz"] = sz
            r["nrm"] = up
            out.append(r[keep])
    return np.concatenate(out) if out else np.zeros(0, OBJ_DTYPE)


def model_name(model_id: int, lod: int = 0) -> str:
    return f"grass{model_id:02d}" + ("" if lod == 0 else f"_lod{lod}")


def texture_name(texture_id: int, lod: int = 0) -> str:
    return f"txgrass{texture_id:02d}" + ("" if lod == 0 else "_lod1")


def expected_count(area: float, p: PlantInfo, weight: float = 1.0) -> float:
    """Mean plants of one info on ``area`` m2 (density weight 0-1)."""
    return area * (p.density + 0.5 * p.density_range) * weight


def yaw_radians(b: int) -> float:
    return b / 256.0 * 2.0 * math.pi
