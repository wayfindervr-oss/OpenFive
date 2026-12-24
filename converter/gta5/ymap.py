"""YMAP: map data / entity placements (CMapData).

A YMAP is normally an RSC7 meta resource (version 2) whose root block is a
``CMapData``: name, parent ymap, flags, streaming and entity extents, and an
``entities`` array of pointers to ``CEntityDef`` (or ``CMloInstanceDef`` for
interior instances, which start with a full CEntityDef). Each entity gives
the archetype hash, position, rotation quaternion (x, y, z, w), scaleXY and
scaleZ, parent index (into the parent ymap's entities, for LOD links), LOD
distances, lodLevel (0 HD, 1 LOD, 2 SLOD1, 3 SLOD2, 4 SLOD3, 5 ORPHANHD,
6 SLOD4) and child count.
"""

from __future__ import annotations

import struct
from dataclasses import dataclass, field

import numpy as np

from .hashes import as_hash, meta_hash
from .meta import ArrayRef, Meta, MetaError, Pso, StructValue, is_pso, is_rbf
from .rpf import Resource

Vec3 = tuple[float, float, float]

T_MAPDATA = meta_hash("CMapData")
T_ENTITY = meta_hash("CEntityDef")
T_MLOINST = meta_hash("CMloInstanceDef")

LOD_LEVELS = {0: "HD", 1: "LOD", 2: "SLOD1", 3: "SLOD2", 4: "SLOD3", 5: "ORPHANHD", 6: "SLOD4"}

_ENTITY_FALLBACK = {
    "archetypeName": (8, "<I"),
    "flags": (12, "<I"),
    "guid": (16, "<I"),
    "position": (32, "<3f"),
    "rotation": (48, "<4f"),
    "scaleXY": (64, "<f"),
    "scaleZ": (68, "<f"),
    "parentIndex": (72, "<i"),
    "lodDist": (76, "<f"),
    "childLodDist": (80, "<f"),
    "lodLevel": (84, "<i"),
    "numChildren": (88, "<I"),
    "priorityLevel": (92, "<i"),
    # CodeWalker CEntityDef: ambientOcclusionMultiplier 112, artificialAmbientOcclusion 116, tintValue 120
    "tintValue": (120, "<I"),
}


@dataclass
class Entity:
    archetype: int
    position: Vec3
    rotation: tuple[float, float, float, float]  # quaternion x, y, z, w
    scale_xy: float = 1.0
    scale_z: float = 1.0
    flags: int = 0
    guid: int = 0
    parent_index: int = -1
    lod_dist: float = 0.0
    child_lod_dist: float = 0.0
    lod_level: int = 0
    num_children: int = 0
    priority_level: int = 0
    is_mlo_instance: bool = False
    tint_value: int = 0   # CEntityDef.tintValue: the row of the archetype's tint palettes (CodeWalker)

    @property
    def lod_name(self) -> str:
        return LOD_LEVELS.get(self.lod_level, f"L{self.lod_level}")


@dataclass
class GrassBatch:
    """One rage__fwGrassInstanceListDef: many instances of one archetype.

    Instance positions are stored quantised (u16 x3) inside the batch AABB:
    ``world = aabb_min + (aabb_max - aabb_min) * q / 65536``. Normals are two
    bytes (``n = b / 255 * 2 - 1``, z reconstructed). ``scale_raw`` (0..255)
    maps into ``scale_range`` (x = min, y = max, z = random variation) and is
    resolved here as ``x + (y - x) * scale_raw / 255``. Colours are RGB tints
    and ``ao`` an ambient-occlusion byte.
    """

    archetype: int
    aabb_min: Vec3
    aabb_max: Vec3
    scale_range: Vec3
    lod_dist: int
    lod_fade_start_dist: float
    lod_inst_fade_range: float
    orient_to_terrain: float
    positions: np.ndarray  # (N, 3) float32, world space
    normals: np.ndarray  # (N, 3) float32
    colors: np.ndarray  # (N, 3) uint8 RGB
    scales: np.ndarray  # (N,) float32
    scale_raw: np.ndarray  # (N,) uint8
    ao: np.ndarray  # (N,) uint8

    @property
    def count(self) -> int:
        return int(self.positions.shape[0])


def _grass_dtype(endian: str) -> np.dtype:
    return np.dtype([
        ("pos", endian + "u2", (3,)), ("nx", "u1"), ("ny", "u1"), ("col", "u1", (3,)),
        ("scale", "u1"), ("ao", "u1"), ("pad", "u1", (3,)),
    ])


def grass_batch_from(c, sv: StructValue) -> GrassBatch:
    v = sv.values
    aabb = v.get("BatchAABB")
    if not isinstance(aabb, StructValue):
        raise MetaError("grass batch without BatchAABB")
    mn = np.array(aabb.values["min"][:3], dtype=np.float32)
    mx = np.array(aabb.values["max"][:3], dtype=np.float32)
    sr = tuple(v.get("ScaleRange", (1.0, 1.0, 0.0))[:3])
    il = v.get("InstanceList")
    dt = _grass_dtype(c.endian)
    if isinstance(il, ArrayRef) and il.count:
        si = c.structs.get(il.elem_ref)
        size = si.size if si is not None else 16
        if size != dt.itemsize:
            raise MetaError(f"unexpected grass instance size {size}")
        raw = np.frombuffer(c.array_bytes(il, size), dtype=dt)
    else:
        raw = np.zeros(0, dtype=dt)
    pos = mn + (mx - mn) * (raw["pos"].astype(np.float32) / 65536.0)
    nx = raw["nx"].astype(np.float32) / 255.0 * 2.0 - 1.0
    ny = raw["ny"].astype(np.float32) / 255.0 * 2.0 - 1.0
    nz = np.sqrt(np.clip(1.0 - nx * nx - ny * ny, 0.0, 1.0))
    sraw = raw["scale"].copy()
    return GrassBatch(
        archetype=as_hash(v.get("archetypeName")),
        aabb_min=tuple(float(x) for x in mn),
        aabb_max=tuple(float(x) for x in mx),
        scale_range=sr,
        lod_dist=int(v.get("lodDist", 0) or 0),
        lod_fade_start_dist=float(v.get("LodFadeStartDist", 0.0) or 0.0),
        lod_inst_fade_range=float(v.get("LodInstFadeRange", 0.0) or 0.0),
        orient_to_terrain=float(v.get("OrientToTerrain", 0.0) or 0.0),
        positions=pos.astype(np.float32),
        normals=np.stack([nx, ny, nz], axis=1).astype(np.float32),
        colors=raw["col"].copy(),
        scales=(sr[0] + (sr[1] - sr[0]) * sraw.astype(np.float32) / 255.0).astype(np.float32),
        scale_raw=sraw,
        ao=raw["ao"].copy(),
    )


@dataclass
class Ymap:
    name: int
    parent: int
    flags: int
    content_flags: int
    streaming_extents_min: Vec3
    streaming_extents_max: Vec3
    entities_extents_min: Vec3
    entities_extents_max: Vec3
    entities: list[Entity] = field(default_factory=list)
    physics_dictionaries: list[int] = field(default_factory=list)
    car_generator_count: int = 0
    timecycle_modifier_count: int = 0
    box_occluder_count: int = 0
    occlude_model_count: int = 0
    grass_batches: list[GrassBatch] = field(default_factory=list)
    prop_instance_list_count: int = 0
    imap_link: int = 0
    has_lod_lights: bool = False
    form: str = "rsc7"

    @property
    def grass_batch_count(self) -> int:
        return len(self.grass_batches)

    @property
    def grass_instance_count(self) -> int:
        return sum(b.count for b in self.grass_batches)


def _arr(c, v) -> list:
    return c.array(v) if isinstance(v, ArrayRef) else (v or [])


def _count(v) -> int:
    if isinstance(v, ArrayRef):
        return v.count
    return len(v) if isinstance(v, list) else 0


def entity_from(c, sv: StructValue) -> Entity:
    if sv.type_hash not in (T_ENTITY, T_MLOINST):
        raise MetaError(f"unexpected entity type {sv.type_name}")
    v = sv.values
    if sv.type_hash == T_MLOINST and "archetypeName" not in v:
        inner = v.get("CEntityDef")
        if isinstance(inner, StructValue):
            v = {**inner.values, **v}
    le = isinstance(c, Meta)

    def g(k, d=0):
        x = v.get(k)
        if x is None and le and k in _ENTITY_FALLBACK and sv.data:
            off, fmt = _ENTITY_FALLBACK[k]
            r = struct.unpack_from(fmt, sv.data, sv.offset + off)
            x = r if len(r) > 1 else r[0]
        return d if x is None else x

    return Entity(
        archetype=as_hash(g("archetypeName")),
        position=tuple(g("position", (0.0, 0.0, 0.0))[:3]),
        rotation=tuple(g("rotation", (0.0, 0.0, 0.0, 1.0))[:4]),
        scale_xy=float(g("scaleXY", 1.0)),
        scale_z=float(g("scaleZ", 1.0)),
        flags=g("flags"),
        guid=g("guid"),
        parent_index=int(g("parentIndex", -1)),
        lod_dist=float(g("lodDist", 0.0)),
        child_lod_dist=float(g("childLodDist", 0.0)),
        lod_level=int(g("lodLevel", 0)),
        num_children=int(g("numChildren", 0)),
        priority_level=int(g("priorityLevel", 0)),
        is_mlo_instance=sv.type_hash == T_MLOINST,
        tint_value=int(g("tintValue", 0) or 0),
    )


def parse_container(c) -> Ymap:
    root = c.root()
    if root.type_hash != T_MAPDATA:
        raise MetaError(f"YMAP root is {root.type_name}, expected CMapData")
    v = root.values
    z3 = (0.0, 0.0, 0.0)
    y = Ymap(
        name=as_hash(v.get("name")),
        parent=as_hash(v.get("parent")),
        flags=v.get("flags", 0) or 0,
        content_flags=v.get("contentFlags", 0) or 0,
        streaming_extents_min=tuple(v.get("streamingExtentsMin", z3)[:3]),
        streaming_extents_max=tuple(v.get("streamingExtentsMax", z3)[:3]),
        entities_extents_min=tuple(v.get("entitiesExtentsMin", z3)[:3]),
        entities_extents_max=tuple(v.get("entitiesExtentsMax", z3)[:3]),
    )
    y.entities = [entity_from(c, e) for e in _arr(c, v.get("entities"))]
    y.physics_dictionaries = [as_hash(h) for h in _arr(c, v.get("physicsDictionaries"))]
    y.car_generator_count = _count(v.get("carGenerators"))
    y.timecycle_modifier_count = _count(v.get("timeCycleModifiers"))
    y.box_occluder_count = _count(v.get("boxOccluders"))
    y.occlude_model_count = _count(v.get("occludeModels"))
    inst = v.get("instancedData")
    if isinstance(inst, StructValue):
        iv = inst.values
        y.imap_link = as_hash(iv.get("ImapLink"))
        y.grass_batches = [grass_batch_from(c, b) for b in _arr(c, iv.get("GrassInstanceList"))]
        y.prop_instance_list_count = _count(iv.get("PropInstanceList"))
    lod = v.get("LODLightsSOA")
    if isinstance(lod, StructValue):
        y.has_lod_lights = any(isinstance(x, ArrayRef) and x.count for x in lod.values.values())
    return y


def parse_ymap(src: Resource | bytes) -> Ymap:
    """Parses a YMAP from a decompressed resource (RSC7) or raw PSO bytes."""
    if isinstance(src, Resource):
        return parse_container(Meta(src.system, src.graphics))
    if is_pso(src):
        y = parse_container(Pso(src))
        y.form = "pso"
        return y
    if is_rbf(src):
        raise MetaError("RBF-form YMAP is not supported")
    raise MetaError("unrecognised YMAP data")
