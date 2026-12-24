"""Component peds: skeleton (YFT), component drawables (YDD), textures (YTD)
and variation metadata (YMT ``CPedVariationInfo``).

Format knowledge: CodeWalker's public ``MetaTypes.cs`` (CPedVariationInfo,
CPVComponentData, CPVDrawblData, CPVTextureData) and ``World/Ped.cs``
(behaviour only, nothing copied), checked against the protagonists'
files (FORMATS.md, "Characters").

* A ped ``<name>`` has ``<name>.yft`` (skeleton, 354 bones for the
  protagonists), ``<name>.ymt`` (variations) and a folder ``<name>/`` of
  per-component files: ``<comp>_<NNN>_<u|r>[_<alt>].ydd`` drawables and
  ``<comp>_diff_<NNN>_<letter>_<race>.ytd`` diffuse textures.
* Components (``availComp`` order, 255 = absent): head, berd (beard/mask),
  hair, uppr, lowr, hand, feet, teef, accs, task, decl, jbib.
* ``CPVDrawblData.propMask`` bits 4-5: 0 -> ``_u`` (universal), 1 -> ``_r``
  (race), 2/3 -> ``_m``; ``numAlternatives`` = extra ``_<n>`` drawables
  (e.g. hair under a hat). ``aTexData[i].texId``: race of texture i
  (0 uni, 1 whi, 2 bla, 3 chi, 4 lat, 5 ara, 8 kor, 10 pak); the texture
  letter is ``a`` + i.
* A component drawable carries its own *compacted* skeleton (only the bones
  it uses, parents re-linked past the bones it dropped), so its bind
  transforms are not the ped's. Blend indices (RGBA byte order, like the
  weights) index the geometry's bone-id table, which indexes that compact
  skeleton; the ped bone is found by **tag**. Using the indices directly as
  ped-skeleton indices puts feet on SKEL_ROOT (median vertex-to-bone
  distance 0.98 m against 0.09 m by tag).
* Cloth geometries (``*_cloth*`` shaders, e.g. Michael's jacket) store cloth
  mapping data in the blend channels (indices up to the cloth mesh size,
  slot 3 = 255); they are skinned here by copying the weights of the nearest
  skinned vertex of the same component (no cloth simulation).
"""

from __future__ import annotations

import re
from dataclasses import dataclass, field

import numpy as np

from .drawable import Drawable, Skeleton, parse_ydd, parse_yft
from .hashes import meta_hash
from .meta import NAMES, Meta
from .ytd import Texture, parse_ytd

COMPONENTS = ("head", "berd", "hair", "uppr", "lowr", "hand", "feet", "teef", "accs", "task", "decl", "jbib")
RACES = {0: "uni", 1: "whi", 2: "bla", 3: "chi", 4: "lat", 5: "ara", 8: "kor", 10: "pak"}
PROTAGONISTS = {"player_zero": "Michael", "player_one": "Franklin", "player_two": "Trevor"}
PLACEHOLDER_MAX_VERTS = 8  # component slots filled with a 4-vertex stub (no visible part)

for _n in ("CPedVariationInfo bHasTexVariations bHasDrawblVariations bHasLowLODs bIsSuperLOD availComp "
           "aComponentData3 aSelectionSets compInfos propInfo dlcName CPVComponentData numAvailTex aDrawblData3 "
           "CPVDrawblData propMask numAlternatives aTexData clothData CPVTextureData texId distribution "
           "CPedPropInfo CComponentInfo CPedSelectionSet CPVDrawblData__CPVClothComponentData ownsCloth "
           "numAvailProps aPropMetaData aAnchors CPedPropMetaData CAnchorProps inclusions exclusions "
           "pedXml_compIdx pedXml_drawblIdx").split():
    NAMES.setdefault(meta_hash(_n), _n)


@dataclass
class DrawableVariation:
    prop_mask: int
    alternatives: int
    textures: list[tuple[int, int]]  # (texId / race, distribution)
    owns_cloth: bool = False

    @property
    def suffix(self) -> str:
        return {0: "u", 1: "r"}.get((self.prop_mask >> 4) & 3, "m")


@dataclass
class PedVariation:
    components: dict[int, list[DrawableVariation]]  # component index -> drawables
    has_tex_variations: bool = True
    has_drawable_variations: bool = True
    # (component, drawable) -> (inclusions, exclusions) from compInfos (CComponentInfo); absent = (0, 0)
    restrictions: dict[tuple[int, int], tuple[int, int]] = field(default_factory=dict)

    def drawable_name(self, comp: int, drawable: int = 0, alt: int = 0) -> str:
        dv = self.components[comp][drawable]
        n = f"{COMPONENTS[comp]}_{drawable:03d}_{dv.suffix}"
        return n + (f"_{alt}" if alt else "")

    def texture_name(self, comp: int, drawable: int = 0, tex: int = 0) -> str:
        dv = self.components[comp][drawable]
        race = dv.textures[tex][0] if tex < len(dv.textures) else 0
        return f"{COMPONENTS[comp]}_diff_{drawable:03d}_{chr(ord('a') + tex % 26)}_{RACES.get(race, 'whi')}"


def parse_ped_variation(m: Meta) -> PedVariation:
    r = m.root()
    if r.type_name != "CPedVariationInfo":
        raise ValueError(f"not a CPedVariationInfo ({r.type_name})")
    comp_data = m.array(r["aComponentData3"])
    avail = list(r["availComp"])
    comps: dict[int, list[DrawableVariation]] = {}
    for ci, slot in enumerate(avail[:12]):
        if slot == 255 or slot >= len(comp_data):
            continue
        dvs = []
        for d in m.array(comp_data[slot]["aDrawblData3"]):
            texs = [(int(t["texId"]), int(t["distribution"])) for t in m.array(d["aTexData"])]
            cloth = d.get("clothData")
            dvs.append(DrawableVariation(int(d["propMask"]), int(d["numAlternatives"]), texs,
                                         bool(cloth.get("ownsCloth")) if cloth is not None else False))
        comps[ci] = dvs
    restr: dict[tuple[int, int], tuple[int, int]] = {}
    ci_arr = r.get("compInfos")
    for info in (m.array(ci_arr) if ci_arr is not None else []):
        inc, exc = int(info.get("inclusions") or 0), int(info.get("exclusions") or 0)
        if inc or exc:
            restr[(int(info["pedXml_compIdx"]), int(info["pedXml_drawblIdx"]))] = (inc, exc)
    return PedVariation(comps, bool(r.get("bHasTexVariations", True)), bool(r.get("bHasDrawblVariations", True)),
                        restr)


def restriction_fits(inc: int, exc: int, mask_inc: int, mask_exc: int) -> bool:
    """CComponentInfo inclusions / exclusions: may a drawable with masks
    (``inc``, ``exc``) join the drawables already chosen (the union of their
    inclusions ``mask_inc`` and exclusions ``mask_exc``)? Components are
    taken in slot order (head .. jbib): a restricted drawable must share an
    inclusion bit with the restricted ones before it, and nothing may sit in
    a set an earlier drawable excludes (or exclude an earlier one's set).
    FITTED to the shipped data, public field names only: a_m_m_hillbilly_01's
    overalls bib uppr_000 and trousers lowr_000 are set 1, the shirt and work
    trousers 001 set 2 (the bib over the work trousers leaves the midriff
    open: the 10-18 playtest); g_f_y_ballas_01's uppr_000 = {2, 32} takes
    jbib_002 (2) and decl_001 (32) while those two share no bit, so the
    check runs against the union, not pairwise."""
    if inc and mask_inc and not inc & mask_inc:
        return False
    return not (exc & mask_inc or inc & mask_exc)


def outfit_problems(var: PedVariation, outfit: dict[int, tuple[int, int, int]]) -> list[str]:
    """Why an outfit (component -> (drawable, alt, texture)) is not one the
    game would put together: indices out of range, or drawables outside each
    other's inclusion sets (``restriction_fits``). [] = valid."""
    out: list[str] = []
    mask_inc = mask_exc = 0
    for c, (d, _alt, t) in sorted(outfit.items()):
        dvs = var.components.get(c)
        if not dvs or not 0 <= d < len(dvs):
            out.append(f"{COMPONENTS[c]}: drawable {d} out of range")
            continue
        if dvs[d].textures and not 0 <= t < len(dvs[d].textures):
            out.append(f"{COMPONENTS[c]}_{d:03d}: texture {t} out of range")
        inc, exc = var.restrictions.get((c, d), (0, 0))
        if not restriction_fits(inc, exc, mask_inc, mask_exc):
            out.append(f"{COMPONENTS[c]}_{d:03d} (sets {inc}, excl {exc}) outside sets {mask_inc} / excl {mask_exc}")
        mask_inc |= inc
        mask_exc |= exc
    return out


# ---------------------------------------------------------------------------
# skinning


def component_bone_map(d: Drawable, owner: Skeleton) -> list[np.ndarray]:
    """Per geometry of ``d`` (high LOD order, then other LODs as
    ``geometries``): blend index -> owner skeleton index (-1 = unknown)."""
    own = d.skeleton
    by_tag = {b.tag: i for i, b in enumerate(owner.bones)}
    out = []
    for lod, models in d.lods.items():
        for m in models:
            for g in m.geometries:
                ids = g.bone_ids if g.bone_ids else list(range(len(own.bones) if own else len(owner.bones)))
                if own is not None:
                    mp = [by_tag.get(own.bones[i].tag, -1) if i < len(own.bones) else -1 for i in ids]
                else:
                    mp = [i if i < len(owner.bones) else -1 for i in ids]
                out.append(np.array(mp, dtype=np.int64))
    return out


def is_cloth_shader(name: str) -> bool:
    return "cloth" in name


@dataclass
class SkinData:
    joints: np.ndarray  # (n, 4) owner skeleton indices
    weights: np.ndarray  # (n, 4) float32, sum 1
    copied: bool = False  # weights copied from the nearest skinned vertex (cloth)


def skin_geometry(d: Drawable, g, bone_map: np.ndarray, owner: Skeleton) -> SkinData | None:
    """Ped-skeleton joints/weights of one ordinary (non-cloth) geometry."""
    w = g.attribute("blendweights")
    bi = g.attribute("blendindices")
    if w is None or bi is None:
        return None
    w = w[:, :4].astype(np.float64)
    bi = bi[:, :4].astype(np.int64)
    if bi.max(initial=0) >= len(bone_map):
        raise ValueError(f"blend index {int(bi.max())} beyond {len(bone_map)} bone ids")
    j = bone_map[bi]
    w = np.where(j < 0, 0.0, w)
    j = np.where(j < 0, 0, j)
    s = w.sum(1, keepdims=True)
    w = np.where(s > 1e-6, w / np.maximum(s, 1e-6), np.array([1.0, 0, 0, 0]))
    return SkinData(j, w.astype(np.float32))


def cloth_own_skin(g, bone_map: np.ndarray) -> tuple[SkinData, np.ndarray] | None:
    """A cloth geometry's own bone weights where they are ordinary skinning.
    Cloth geometries mix two kinds of vertices (round 7, Michael's jacket
    uppr_000_u: 3,637 vertices): 68.5 % carry ordinary bone weights (sleeves on
    SM_L/R_Cuff_TILTER, the forearms, Spine3; weights sum to 1, every used index
    inside the geometry's bone ids), the rest are the simulated panels (index
    255, weights summing to 1.0-1.54: the cloth's own mapping). Returns the
    skin with a per-vertex mask of the ordinary ones (the others are filled by
    the caller)."""
    w = g.attribute("blendweights")
    bi = g.attribute("blendindices")
    if w is None or bi is None:
        return None
    w = w[:, :4].astype(np.float64)
    bi = bi[:, :4].astype(np.int64)
    used = w > 0.004
    inside = bi < len(bone_map)
    j = np.where(inside, bone_map[np.minimum(bi, len(bone_map) - 1)], -1)
    ok = np.all(~used | (inside & (j >= 0)), 1) & (np.abs(w.sum(1) - 1.0) < 0.02)
    w = np.where(used & (j >= 0), w, 0.0)
    j = np.where(j < 0, 0, j)
    s = w.sum(1, keepdims=True)
    w = np.where(s > 1e-6, w / np.maximum(s, 1e-6), np.array([1.0, 0, 0, 0]))
    return SkinData(j, w.astype(np.float32)), ok


def copy_nearest_skin(pos: np.ndarray, src_pos: np.ndarray, src: SkinData) -> SkinData:
    """Weights of the nearest source vertex (brute force in chunks)."""
    out_j = np.empty((len(pos), 4), dtype=np.int64)
    out_w = np.empty((len(pos), 4), dtype=np.float32)
    for a in range(0, len(pos), 2048):
        p = pos[a : a + 2048]
        d2 = ((p[:, None, :] - src_pos[None, :, :]) ** 2).sum(2)
        k = np.argmin(d2, 1)
        out_j[a : a + 2048] = src.joints[k]
        out_w[a : a + 2048] = src.weights[k]
    return SkinData(out_j, out_w, copied=True)


def verify_component_skin(d: Drawable, owner: Skeleton) -> dict:
    """Skinning checks for a component drawable mapped by tag: every used
    bone resolves, weights sum to 1 (2 %), and the vertex-to-bone distance
    (median over vertices of the nearest weighted bone) is small."""
    A = np.array([a[:3, 3] for a in owner.absolute()])
    maps = component_bone_map(d, owner)
    k = 0
    unresolved = 0
    bad_sum = 0
    dists: list[float] = []
    verts = 0
    for lod, models in d.lods.items():
        for m in models:
            for g in m.geometries:
                mp = maps[k]
                k += 1
                if lod != "high" or not m.has_skin:
                    continue
                sh = d.shaders[g.shader_index].name if g.shader_index < len(d.shaders) else ""
                if is_cloth_shader(sh):
                    continue
                w = g.attribute("blendweights")
                bi = g.attribute("blendindices")
                if w is None or bi is None:
                    continue
                w = w[:, :4]
                bi = bi[:, :4].astype(np.int64)
                used = w > 0.004
                j = mp[np.minimum(bi, len(mp) - 1)]
                unresolved += int(np.sum(used & ((bi >= len(mp)) | (j < 0))))
                bad_sum += int(np.sum(np.abs(w.sum(1) - 1) > 0.02))
                p = g.positions.astype(np.float64)
                dd = np.linalg.norm(p[:, None, :] - A[np.maximum(j, 0)], axis=2)
                dd[~used] = np.inf
                dists.extend(np.min(dd, 1).tolist())
                verts += g.vertex_count
    return {"vertices": verts, "unresolved": unresolved, "bad_weight_sum": bad_sum,
            "median_bone_dist": float(np.median(dists)) if dists else 0.0,
            "p95_bone_dist": float(np.percentile(dists, 95)) if dists else 0.0}


# ---------------------------------------------------------------------------
# locating files (patch packs override the base game in dlclist order)


def dlc_rank(archive_path: str, dlclist: list[str]) -> int:
    p = archive_path.lower()
    m = re.search(r"dlcpacks/([^/]+)/", p)
    if m:
        name = m.group(1)
        return 1000 + (dlclist.index(name) if name in dlclist else -1)
    if p.startswith("update/"):
        return 100000  # update.rpf itself
    return 0


@dataclass
class PedFiles:
    """Every file of one ped: logical name ("player_zero/head_000_r.ydd",
    "player_zero.yft") -> (archive, entry), winner of the override order."""

    name: str
    files: dict[str, tuple[str, str]] = field(default_factory=dict)

    def get(self, logical: str) -> tuple[str, str] | None:
        return self.files.get(logical.lower())


def ped_files(listing_player: list, ped: str, dlclist: list[str]) -> PedFiles:
    best: dict[str, tuple[int, tuple[str, str]]] = {}
    for arch, entry, _v, _s in listing_player:
        e = entry.lower().replace("\\", "/")
        base = e.rsplit("/", 1)[-1]
        folder = e.rsplit("/", 2)[-2] if "/" in e else ""
        if folder == ped:
            logical = f"{ped}/{base}"
        elif base in (f"{ped}.yft", f"{ped}.ymt", f"{ped}.ydd", f"{ped}.ytd"):
            logical = base
        else:
            continue
        r = dlc_rank(arch, dlclist)
        if logical not in best or r > best[logical][0]:
            best[logical] = (r, (arch, entry))
    return PedFiles(ped, {k: v[1] for k, v in best.items()})


# ---------------------------------------------------------------------------
# a dressed ped


@dataclass
class PedComponent:
    index: int  # component slot (COMPONENTS)
    drawable_index: int
    texture_index: int
    name: str  # drawable name, e.g. "head_000_r"
    drawable: Drawable
    diffuse: Texture | None
    diffuse_name: str
    source: tuple[str, str]


@dataclass
class Ped:
    name: str
    skeleton: Skeleton
    variation: PedVariation
    components: list[PedComponent]
    skipped: list[str] = field(default_factory=list)


def default_outfit(var: PedVariation) -> dict[int, tuple[int, int, int]]:
    """component -> (drawable, alternative, texture): drawable 0, texture 0
    of every available component (what SET_PED_DEFAULT_COMPONENT_VARIATION
    selects)."""
    return {c: (0, 0, 0) for c, dvs in var.components.items() if dvs}


def load_ped(read, files: PedFiles, outfit: dict[int, tuple[int, int, int]] | None = None) -> Ped:
    """``read((archive, entry))`` -> bytes / Resource (``ArchiveCache.read``)."""
    ped = files.name
    fr = parse_yft(read(files.get(f"{ped}.yft")))
    if fr.drawable is None or fr.drawable.skeleton is None:
        raise ValueError(f"{ped}.yft has no skeleton")
    ymt = read(files.get(f"{ped}.ymt"))
    var = parse_ped_variation(Meta(ymt.system, ymt.graphics))
    outfit = outfit if outfit is not None else default_outfit(var)
    comps: list[PedComponent] = []
    skipped: list[str] = []
    for ci, (di, alt, ti) in sorted(outfit.items()):
        name = var.drawable_name(ci, di, alt)
        loc = files.get(f"{ped}/{name}.ydd")
        if loc is None:
            skipped.append(f"{name}: no file")
            continue
        dd = parse_ydd(read(loc))
        if not dd.drawables:
            skipped.append(f"{name}: empty dictionary")
            continue
        d = dd.drawables[0]
        nverts = sum(g.vertex_count for g in d.geometries("high"))
        if nverts <= PLACEHOLDER_MAX_VERTS:
            skipped.append(f"{name}: placeholder ({nverts} vertices)")
            continue
        tname = var.texture_name(ci, di, ti)
        tloc = files.get(f"{ped}/{tname}.ytd")
        tex = None
        if tloc is not None:
            txd = parse_ytd(read(tloc))
            tex = txd.textures[0] if txd.textures else None
        comps.append(PedComponent(ci, di, ti, name, d, tex, tname, loc))
    return Ped(ped, fr.drawable.skeleton, var, comps, skipped)
