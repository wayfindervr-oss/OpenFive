"""YTYP: archetype definitions (CMapTypes).

A YTYP is normally an RSC7 meta resource (version 2) whose root block is a
``CMapTypes``; its ``archetypes`` array holds pointers to
``CBaseArchetypeDef``, ``CTimeArchetypeDef`` (adds ``timeFlags``) or
``CMloArchetypeDef`` (interiors: adds ``mloFlags``, ``entities``, ``rooms``,
``portals``, ``entitySets``...). A few files are stored as PSO instead; both
are decoded through the schema embedded in the file (see meta.py).
"""

from __future__ import annotations

import struct
from dataclasses import dataclass, field

from .hashes import as_hash, meta_hash
from .meta import ArrayRef, Meta, MetaError, Pso, StructValue, is_pso, is_rbf
from .rpf import Resource

Vec3 = tuple[float, float, float]

T_BASE = meta_hash("CBaseArchetypeDef")
T_TIME = meta_hash("CTimeArchetypeDef")
T_MLO = meta_hash("CMloArchetypeDef")
T_MAPTYPES = meta_hash("CMapTypes")

# Fixed little-endian offsets of CBaseArchetypeDef (public layout), used only
# if a file's embedded schema lacks a field.
_BASE_FALLBACK = {
    "lodDist": (8, "<f"),
    "flags": (12, "<I"),
    "specialAttribute": (16, "<I"),
    "bbMin": (32, "<3f"),
    "bbMax": (48, "<3f"),
    "bsCentre": (64, "<3f"),
    "bsRadius": (80, "<f"),
    "hdTextureDist": (84, "<f"),
    "name": (88, "<I"),
    "textureDictionary": (92, "<I"),
    "clipDictionary": (96, "<I"),
    "drawableDictionary": (100, "<I"),
    "physicsDictionary": (104, "<I"),
    "assetType": (108, "<i"),
    "assetName": (112, "<I"),
}


@dataclass
class Archetype:
    name: int
    kind: str  # "base" | "time" | "mlo"
    texture_dictionary: int = 0
    drawable_dictionary: int = 0
    physics_dictionary: int = 0
    clip_dictionary: int = 0
    asset_name: int = 0
    asset_type: int = 0
    lod_dist: float = 0.0
    hd_texture_dist: float = 0.0
    flags: int = 0
    special_attribute: int = 0
    bb_min: Vec3 = (0.0, 0.0, 0.0)
    bb_max: Vec3 = (0.0, 0.0, 0.0)
    bs_centre: Vec3 = (0.0, 0.0, 0.0)
    bs_radius: float = 0.0
    time_flags: int = 0
    mlo_flags: int = 0
    mlo_entities: list = field(default_factory=list)  # list[ymap.Entity]
    # CMloEntitySet: [(name (str or joaat int), [ymap.Entity])] (story-state sets, toggled by scripts)
    mlo_entity_sets: list = field(default_factory=list)
    mlo_room_count: int = 0
    mlo_portal_count: int = 0


@dataclass
class Ytyp:
    name: int
    archetypes: list[Archetype]
    dependencies: list[int] = field(default_factory=list)
    form: str = "rsc7"  # "rsc7" | "pso"


def _get(sv: StructValue, key: str, little_endian: bool):
    v = sv.values.get(key)
    if v is None and little_endian and key in _BASE_FALLBACK and sv.data:
        off, fmt = _BASE_FALLBACK[key]
        r = struct.unpack_from(fmt, sv.data, sv.offset + off)
        v = r if len(r) > 1 else r[0]
    return v


def _arr(c, v) -> list:
    return c.array(v) if isinstance(v, ArrayRef) else (v or [])


def archetype_from(c, sv: StructValue) -> Archetype:
    le = isinstance(c, Meta)
    kind = {T_BASE: "base", T_TIME: "time", T_MLO: "mlo"}.get(sv.type_hash)
    if kind is None:
        raise MetaError(f"unexpected archetype type {sv.type_name}")
    g = lambda k, d=0: (lambda v: d if v is None else v)(_get(sv, k, le))  # noqa: E731
    a = Archetype(
        name=as_hash(g("name")),
        kind=kind,
        texture_dictionary=as_hash(g("textureDictionary")),
        drawable_dictionary=as_hash(g("drawableDictionary")),
        physics_dictionary=as_hash(g("physicsDictionary")),
        clip_dictionary=as_hash(g("clipDictionary")),
        asset_name=as_hash(g("assetName")),
        asset_type=g("assetType"),
        lod_dist=float(g("lodDist", 0.0)),
        hd_texture_dist=float(g("hdTextureDist", 0.0)),
        flags=g("flags"),
        special_attribute=g("specialAttribute"),
        bb_min=tuple(g("bbMin", (0.0, 0.0, 0.0))[:3]),
        bb_max=tuple(g("bbMax", (0.0, 0.0, 0.0))[:3]),
        bs_centre=tuple(g("bsCentre", (0.0, 0.0, 0.0))[:3]),
        bs_radius=float(g("bsRadius", 0.0)),
    )
    if kind == "time":
        a.time_flags = sv.values.get("timeFlags", 0) or 0
    elif kind == "mlo":
        from .ymap import entity_from  # local import to avoid a cycle

        a.mlo_flags = sv.values.get("mloFlags", 0) or 0
        a.mlo_entities = [entity_from(c, e) for e in _arr(c, sv.values.get("entities"))]
        for es in _arr(c, sv.values.get("entitySets")):
            a.mlo_entity_sets.append((es.values.get("name"), [entity_from(c, e) for e in _arr(c, es.values.get("entities"))]))
        rooms = sv.values.get("rooms")
        portals = sv.values.get("portals")
        a.mlo_room_count = rooms.count if isinstance(rooms, ArrayRef) else 0
        a.mlo_portal_count = portals.count if isinstance(portals, ArrayRef) else 0
    return a


def parse_container(c) -> Ytyp:
    root = c.root()
    if root.type_hash != T_MAPTYPES:
        raise MetaError(f"YTYP root is {root.type_name}, expected CMapTypes")
    archs = [archetype_from(c, sv) for sv in _arr(c, root.values.get("archetypes"))]
    deps = [as_hash(d) for d in _arr(c, root.values.get("dependencies"))]
    return Ytyp(name=as_hash(root.values.get("name")), archetypes=archs, dependencies=list(deps))


def parse_ytyp(src: Resource | bytes) -> Ytyp:
    """Parses a YTYP from a decompressed resource (RSC7) or raw PSO bytes."""
    if isinstance(src, Resource):
        y = parse_container(Meta(src.system, src.graphics))
        return y
    if is_pso(src):
        y = parse_container(Pso(src))
        y.form = "pso"
        return y
    if is_rbf(src):
        raise MetaError("RBF-form YTYP is not supported")
    raise MetaError("unrecognised YTYP data")
