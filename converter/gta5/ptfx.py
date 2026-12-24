"""YPT particle asset dictionaries (``ptxFxList``, RSC7 resource version 68).

A ``.ypt`` holds one effect list: a texture dictionary, a drawable dictionary
(model particles), and three rule dictionaries:

* **effect rules** (``ptxEffectRule``, 0x3C0): what scripts / cutscenes start
  by name (``cs_ped_foot_dusty``). Duration, loops, culling, colour tint and
  zoom keyframes, evolutions, and a list of **event emitters**, each pairing
  an emitter rule with a particle rule over a [start, end] ratio of the
  effect's life;
* **emitter rules** (``ptxEmitterRule``, 0x630): where and how fast particles
  are born: a creation / target / attractor domain (box, sphere, cylinder,
  attractor; each with position, rotation, outer and inner size keyframes)
  and ten keyframe props (spawn rate over time and distance, particle life,
  playback rate, speed, size, acceleration, dampening, matrix weight and
  inherited-velocity scalars);
* **particle rules** (``ptxParticleRule``, 0x240): what a particle does and how
  it looks: blend set, lighting, depth flags, the shader template and its
  variables (diffuse texture, softness ...), texture frame range, model
  drawables, and the **behaviours** (``ptxu_*`` update / ``ptxd_*`` draw
  classes: Age, Acceleration, Velocity, Rotation, Size, Dampening, Colour,
  Wind, Noise, Collision, AnimateTexture, Sprite, Model, Trail, Light, Decal,
  ZCull, FogVolume, ...), each carrying its keyframed curves.

Keyframe props (``ptxKeyframeProp``, 0x90) are named by the joaat of
``<class>:<member>`` (``ptxu_Colour:m_rgbaMinKFP``); each entry is a time
vec4 and a value vec4 (0x20). Behaviour types are joaat("ptxu_Age") etc.

Layout: from CodeWalker's public ``Resources/Particle.cs`` (MIT header, (c) 2017
Neodymium; "proudly mangled by dex") and ``Drawable.cs`` (``DrawablePtfx`` =
the drawable base + one pointer, ``DrawablePtfxDictionary`` = the YDD layout),
read for behaviour; every offset below is re-derived and checked on the
install (``ptfx_survey``: each structure must account for its whole size and
every name / type hash must resolve). No code copied. See FORMATS.md
"Particle effects".
"""

from __future__ import annotations

import math
import struct
from dataclasses import dataclass, field

import numpy as np

from .drawable import Drawable, read_drawable_base
from .hashes import joaat
from .rpf import Resource
from .rsc7 import ROOT, ResourceError, ResourceReader
from .ytd import TextureDictionary, read_texture_dictionary

YPT_VERSION = 68

KFP_SIZE = 0x90
KFV_SIZE = 0x20

# --------------------------------------------------------------------------
# names (every one is a public identifier the files hash)

BEHAVIOUR_CLASSES = (
    "ptxu_Age", "ptxu_Acceleration", "ptxu_Velocity", "ptxu_Rotation", "ptxu_Size",
    "ptxu_Dampening", "ptxu_MatrixWeight", "ptxu_Collision", "ptxu_AnimateTexture",
    "ptxu_Colour", "ptxd_Sprite", "ptxu_Wind", "ptxu_Light", "ptxd_Model", "ptxu_Decal",
    "ptxu_ZCull", "ptxu_Noise", "ptxu_Attractor", "ptxd_Trail", "ptxu_FogVolume",
    "ptxu_River", "ptxu_DecalPool", "ptxu_Liquid",
)
BEHAVIOUR_BY_HASH: dict[int, str] = {joaat(n): n for n in BEHAVIOUR_CLASSES}


def _short(cls: str) -> str:
    return cls.split("_", 1)[1]


# Behaviour layouts after the 0x30 base: (keyframe props in order, scalar fields, total size).
# Scalar fields: (offset, name, struct format).
_B = {
    "Age": ((), (), 0x30),
    "Velocity": ((), (), 0x30),
    "Acceleration": (("xyzMin", "xyzMax"), (
        (0x158, "referenceSpace", "i"), (0x15C, "isAffectedByZoom", "B"), (0x15D, "enableGravity", "B")), 0x170),
    "Rotation": (("initialAngleMin", "initialAngleMax", "angleMin", "angleMax"), (
        (0x270, "initRotationMode", "i"), (0x274, "updateRotationMode", "i"), (0x278, "accumulateAngle", "B"),
        (0x279, "rotateAngleAxes", "B"), (0x27A, "rotateInitAngleAxes", "B"), (0x27C, "speedFadeThreshold", "f")),
        0x280),
    "Size": (("whdMin", "whdMax", "tblrScalar", "tblrVelScalar"), (
        (0x270, "keyframeMode", "i"), (0x274, "isProportional", "B")), 0x280),
    "Dampening": (("xyzMin", "xyzMax"), (
        (0x158, "referenceSpace", "i"), (0x15C, "enableAirResistance", "B")), 0x170),
    "MatrixWeight": (("mtxWeight",), ((0xC0, "referenceSpace", "i"),), 0xD0),
    "Collision": (("bounciness", "bounceDirVar"), (
        (0x150, "radiusMult", "f"), (0x154, "restSpeed", "f"), (0x158, "collisionChance", "i"),
        (0x15C, "killChance", "i"), (0x160, "debugDraw", "B"), (0x164, "overrideMinRadius", "f")), 0x170),
    "AnimateTexture": (("animRate",), (
        (0xC0, "keyframeMode", "i"), (0xC4, "lastFrameId", "i"), (0xC8, "loopMode", "i"),
        (0xCC, "isRandomised", "B"), (0xCD, "isScaledOverParticleLife", "B"), (0xCE, "isHeldOnLastFrame", "B"),
        (0xCF, "doFrameBlending", "B")), 0xD0),
    "Colour": (("rgbaMin", "rgbaMax", "emissiveIntensity"), (
        (0x1E0, "keyframeMode", "i"), (0x1E4, "rgbaMaxEnable", "B"), (0x1E5, "rgbaProportional", "B"),
        (0x1E6, "rgbCanTint", "B")), 0x1F0),
    "Sprite": ((), (
        (0x30, "alignAxis", "3f"), (0x40, "alignmentMode", "i"), (0x44, "flipChanceU", "f"),
        (0x48, "flipChanceV", "f"), (0x4C, "nearClipDist", "f"), (0x50, "farClipDist", "f"),
        (0x54, "projectionDepth", "f"), (0x58, "shadowCastIntensity", "f"), (0x5C, "isScreenSpace", "B"),
        (0x5D, "isHighRes", "B"), (0x5E, "nearClip", "B"), (0x5F, "farClip", "B"), (0x60, "uvClip", "B"),
        (0x61, "disableDraw", "B")), 0x70),
    "Wind": (("influence",), (
        (0xD0, "highLodRange", "f"), (0xD4, "lowLodRange", "f"), (0xD8, "highLodDisturbanceMode", "i"),
        (0xDC, "lowLodDisturbanceMode", "i"), (0xE0, "ignoreMtxWeight", "B")), 0xF0),
    "Light": (("rgbMin", "rgbMax", "intensity", "range", "coronaRgbMin", "coronaRgbMax", "coronaIntensity",
               "coronaSize", "coronaFlare"), (
        (0x540, "coronaZBias", "f"), (0x544, "coronaUseLightColour", "B"), (0x545, "colourFromParticle", "B"),
        (0x546, "colourPerFrame", "B"), (0x547, "intensityPerFrame", "B"), (0x548, "rangePerFrame", "B"),
        (0x549, "castsShadows", "B"), (0x54A, "coronaNotInReflection", "B"), (0x54B, "coronaOnlyInReflection", "B"),
        (0x54C, "lightType", "i")), 0x550),
    "Model": ((), (
        (0x30, "colourControlShaderId", "I"), (0x34, "cameraShrink", "f"), (0x38, "shadowCastIntensity", "f"),
        (0x3C, "disableDraw", "B")), 0x40),
    "Decal": (("dimensions", "alpha"), (
        (0x150, "decalId", "i"), (0x154, "velocityThreshold", "f"), (0x158, "totalLife", "f"),
        (0x15C, "fadeInTime", "f"), (0x160, "uvMultStart", "f"), (0x164, "uvMultEnd", "f"),
        (0x168, "uvMultTime", "f"), (0x16C, "duplicateRejectDist", "f"), (0x170, "flipU", "B"),
        (0x171, "flipV", "B"), (0x172, "proportionalSize", "B"), (0x173, "useComplexCollision", "B"),
        (0x174, "projectionDepth", "f"), (0x178, "distanceScale", "f"), (0x17C, "isDirectional", "B")), 0x180),
    "ZCull": (("height", "fadeDist"), ((0x158, "cullMode", "i"), (0x15C, "referenceSpace", "i")), 0x170),
    "Noise": (("posNoiseMin", "posNoiseMax", "velNoiseMin", "velNoiseMax"), (
        (0x270, "referenceSpace", "I"), (0x274, "keepConstantSpeed", "B")), 0x280),
    "Attractor": (("strength",), (), 0xC0),
    "Trail": (("texInfo",), (
        (0xC0, "alignAxis", "3f"), (0xD0, "alignmentMode", "i"), (0xD4, "tessellationU", "i"),
        (0xD8, "tessellationV", "i"), (0xDC, "smoothnessX", "f"), (0xE0, "smoothnessY", "f"),
        (0xE4, "projectionDepth", "f"), (0xE8, "shadowCastIntensity", "f"), (0xEC, "flipU", "B"),
        (0xED, "flipV", "B"), (0xEE, "wrapTextureOverParticleLife", "B"), (0xEF, "disableDraw", "B")), 0xF0),
    "FogVolume": (("rgbTintMin", "rgbTintMax", "densityRange", "scaleMin", "scaleMax", "rotationMin",
                   "rotationMax"), (
        (0x420, "falloff", "f"), (0x424, "hdrMult", "f"), (0x428, "lightingType", "i"),
        (0x42C, "colourTintFromParticle", "B"), (0x42D, "sortWithParticles", "B"),
        (0x42E, "useGroundFogColour", "B"), (0x42F, "useEffectEvoValues", "B")), 0x430),
    "River": ((), ((0x30, "velocityMult", "f"), (0x34, "influence", "f")), 0x40),
    "DecalPool": ((), (
        (0x30, "velocityThreshold", "f"), (0x34, "liquidType", "i"), (0x38, "decalId", "i"),
        (0x3C, "startSize", "f"), (0x40, "endSize", "f"), (0x44, "growthRate", "f")), 0x50),
    "Liquid": ((), (
        (0x30, "velocityThreshold", "f"), (0x34, "liquidType", "i"), (0x38, "poolStartSize", "f"),
        (0x3C, "poolEndSize", "f"), (0x40, "poolGrowthRate", "f"), (0x44, "trailWidthMin", "f"),
        (0x48, "trailWidthMax", "f")), 0x50),
}

EMITTER_KFPS = ("spawnRateOverTime", "spawnRateOverDist", "particleLife", "playbackRateScalar", "speedScalar",
                "sizeScalar", "accnScalar", "dampeningScalar", "matrixWeightScalar", "inheritVelocity")
DOMAIN_KFPS = ("position", "rotation", "sizeOuter", "sizeInner")
EFFECT_KFPS = ("colourTintMin", "colourTintMax", "zoomScalar", "dataSphere", "dataCapsule")
DOMAIN_TYPES = {0: "box", 1: "sphere", 2: "cylinder", 3: "attractor"}
DOMAIN_OWNERS = ("ptxCreationDomain", "ptxTargetDomain", "ptxAttractorDomain")

SHADER_VAR_NAMES = (
    "diffusetex", "diffusetex2", "normalspecmap", "refractionmap", "wraplightingterm", "softness", "superalpha",
    "directionalmult", "ambientmult", "shadowamount", "extralightmult", "camerabias", "camerashrink", "normalarc",
    "dirnormalbias", "softnesscurve", "softnessshadowmult", "softnessshadowoffset", "normalmapmult",
    "alphacutoffminmax", "rg_blendstartdistance", "rg_blendenddistance", "emissiveintensity", "fogmult",
    "refractionmult", "diffusetexframecount", "gdiffusetexframecount", "texframeinfo", "intensity",
    "projectiondepth", "specularmult", "specularexponent", "diffusetexflipbook", "postfxmult", "fadeoutdist",
)


def kfp_full_name(cls: str, member: str) -> str:
    # The attractor's one prop is named in the Acceleration class's namespace in the data itself
    # (0xD1BE590A = joaat("ptxu_Acceleration:m_strengthKFP")).
    if cls == "ptxu_Attractor":
        cls = "ptxu_Acceleration"
    return f"{cls}:m_{member}KFP"


def _kfp_names() -> dict[int, str]:
    out: dict[int, str] = {}
    for cls in BEHAVIOUR_CLASSES:
        for k in _B[_short(cls)][0]:
            n = kfp_full_name(cls, k)
            out[joaat(n)] = n
    for k in EMITTER_KFPS:
        out[joaat(f"ptxEmitterRule:m_{k}KFP")] = f"ptxEmitterRule:m_{k}KFP"
    for k in EFFECT_KFPS:
        out[joaat(f"ptxEffectRule:m_{k}KFP")] = f"ptxEffectRule:m_{k}KFP"
    for d in DOMAIN_OWNERS:
        for k in DOMAIN_KFPS:
            out[joaat(f"{d}:m_{k}KFP")] = f"{d}:m_{k}KFP"
    return out


KFP_NAMES = _kfp_names()
SHADER_VAR_BY_HASH = {joaat(n): n for n in SHADER_VAR_NAMES}


# --------------------------------------------------------------------------
# data classes


@dataclass
class KeyframeProp:
    """``ptxKeyframeProp``: entries (n, 8) = time vec4 then value vec4."""

    name_hash: int
    keys: np.ndarray  # float32 (n, 8)
    invert_bias_link: int = 0
    random_index: int = 0
    evolved: int = 0  # pointer to an evolved prop (0 in every file read so far)

    @property
    def name(self) -> str:
        return KFP_NAMES.get(self.name_hash, f"0x{self.name_hash:08X}")

    @property
    def short(self) -> str:
        n = self.name
        return n.split(":m_", 1)[1][:-3] if ":m_" in n else n

    def to_json(self) -> list:
        return [[round(float(v), 6) for v in row] for row in self.keys]


@dataclass
class Behaviour:
    kind: str  # "Age", "Colour", "Sprite", ...
    cls: str  # "ptxu_Colour"
    kfps: dict[str, KeyframeProp]
    params: dict[str, object]


@dataclass
class ShaderVar:
    name_hash: int
    kind: int  # 2 vec2, 4 vec4, 6 texture, 7 keyframe
    var_id: int
    keyframeable: int
    value: tuple | None = None
    texture: str = ""
    texture_hash: int = 0
    external: int = 0
    keys: np.ndarray | None = None

    @property
    def name(self) -> str:
        return SHADER_VAR_BY_HASH.get(self.name_hash, f"0x{self.name_hash:08X}")


@dataclass
class ParticleDrawableRef:
    name: str
    name_hash: int
    bound: tuple
    radius: float


@dataclass
class EffectSpawner:
    effect: str  # effect rule name ("" = none)
    duration: tuple[float, float]
    playback_rate: tuple[float, float]
    colour_tint: tuple[int, int]
    zoom: tuple[float, float]
    flags: tuple[int, int]
    trigger: float
    inherits_point_life: int
    tracks_point_pos: int
    tracks_point_dir: int
    tracks_point_neg_dir: int


@dataclass
class BiasLink:
    name: str
    kfp_ids: list[int]
    random_index: int


@dataclass
class ParticleRule:
    name: str
    cull_mode: int
    blend_set: int
    lighting_mode: int
    depth_write: int
    depth_test: int
    alpha_blend: int
    file_version: float
    tex_frame_min: int
    tex_frame_max: int
    shader: str
    technique: str
    technique_id: int
    diffuse_mode: int
    projection_mode: int
    is_lit: int
    is_soft: int
    is_screen_space: int
    is_refract: int
    is_normal_spec: int
    shader_hash: int
    sort_type: int
    draw_type: int
    flags: int
    behaviours: list[Behaviour]
    lists: dict[str, list[str]]  # init / update / update_finalize / draw -> behaviour kinds
    shader_vars: list[ShaderVar]
    drawables: list[ParticleDrawableRef]
    spawn_at_ratio: EffectSpawner | None
    spawn_on_collision: EffectSpawner | None
    bias_links: list[BiasLink]
    wind: int  # non-zero: has a wind behaviour pointer

    def behaviour(self, kind: str) -> Behaviour | None:
        for b in self.behaviours:
            if b.kind == kind:
                return b
        return None


@dataclass
class Domain:
    kind: str
    index: int
    is_world_space: int
    is_point_relative: int
    is_creation_relative: int
    is_target_relative: int
    file_version: float
    kfps: dict[str, KeyframeProp]


@dataclass
class EmitterRule:
    name: str
    file_version: float
    creation: Domain | None
    target: Domain | None
    attractor: Domain | None
    kfps: dict[str, KeyframeProp]
    one_shot: int


@dataclass
class EventEmitter:
    index: int
    event_type: int
    start_ratio: float
    end_ratio: float
    emitter: str
    particle: str
    playback_rate: tuple[float, float]
    zoom: tuple[float, float]
    colour_tint: tuple[int, int]
    evolutions: "EvolutionList | None"


@dataclass
class EvolvedProp:
    name_hash: int
    blend_mode: int
    keyframes: list[tuple[int, int, np.ndarray]]  # (evolution id, is lod evolution, keys (n, 8))


@dataclass
class EvolutionList:
    names: list[str]
    props: list[EvolvedProp]


@dataclass
class EffectRule:
    name: str
    file_version: float
    num_loops: int
    sort_events_by_distance: int
    draw_list_id: int
    is_short_lived: int
    has_no_shadows: int
    random_offset_pos: tuple
    pre_update_time: float
    pre_update_interval: float
    duration: tuple[float, float]
    playback_rate: tuple[float, float]
    culling: dict[str, object]
    collision: dict[str, object]
    kfps: dict[str, KeyframeProp]
    colour_tint_max_enable: int
    use_data_volume: int
    data_volume_type: int
    zoom_level: float
    emitters: list[EventEmitter]
    evolutions: EvolutionList | None


@dataclass
class FxList:
    name: str
    textures: TextureDictionary | None
    drawables: dict[int, Drawable]
    particle_rules: dict[str, ParticleRule]
    emitter_rules: dict[str, EmitterRule]
    effect_rules: dict[str, EffectRule]
    warnings: list[str] = field(default_factory=list)


# --------------------------------------------------------------------------
# readers


class _Ctx:
    def __init__(self, rr: ResourceReader) -> None:
        self.rr = rr
        self.warnings: list[str] = []
        self.unknown_kfp: set[int] = set()

    def s(self, p: int) -> str:
        return self.rr.string(p) if p else ""


def _finite(keys: np.ndarray, what: str) -> None:
    if keys.size and not np.all(np.isfinite(keys)):
        raise ResourceError(f"{what}: non-finite keyframe values")


def read_keys(rr: ResourceReader, p_list: int, what: str) -> np.ndarray:
    vp, vc, _vcap = rr.unpack("<QHH", p_list)
    if vc == 0:
        return np.zeros((0, 8), np.float32)
    keys = rr.array(vp, "<f4", vc * 8).reshape(vc, 8).copy()
    # column 1 = 1 / (t_i - t_{i-1}) (precomputed); two keys at the same time give +inf there
    # (core: veh_overheat_duster_vent softness, ent_anim_drill_core superalpha). Stored as 0.
    col = keys[:, 1]
    col[np.isposinf(col)] = 0.0
    _finite(keys, what)
    return keys


def read_kfp(c: _Ctx, p: int) -> KeyframeProp:
    rr = c.rr
    (evolved,) = rr.unpack("<Q", p + 0x08)
    name, inv, rnd = rr.unpack("<IBB", p + 0x68)
    keys = read_keys(rr, p + 0x70, f"kfp 0x{name:08X}")
    if name not in KFP_NAMES:
        c.unknown_kfp.add(name)
    return KeyframeProp(name, keys, inv, rnd, evolved)


def _expect(kp: KeyframeProp, name: str) -> KeyframeProp:
    if kp.name_hash != joaat(name):
        raise ResourceError(f"keyframe prop {kp.name} where {name} belongs")
    return kp


def _fields(rr: ResourceReader, p: int, spec) -> dict[str, object]:
    out: dict[str, object] = {}
    for off, name, fmt in spec:
        v = rr.unpack("<" + fmt, p + off)
        out[name] = tuple(round(float(x), 6) for x in v) if len(v) > 1 else (
            round(float(v[0]), 6) if fmt == "f" else int(v[0]))
    return out


def read_behaviour(c: _Ctx, p: int) -> Behaviour:
    rr = c.rr
    _vft, _one, th, _z = rr.unpack("<IIII", p)
    cls = BEHAVIOUR_BY_HASH.get(th)
    if cls is None:
        raise ResourceError(f"unknown behaviour type 0x{th:08X}")
    kind = _short(cls)
    kfp_names, spec, size = _B[kind]
    rr.offset(p, size)  # the whole structure must lie in the pages
    kfps: dict[str, KeyframeProp] = {}
    for i, k in enumerate(kfp_names):
        kp = read_kfp(c, p + 0x30 + i * KFP_SIZE)
        want = kfp_full_name(cls, k)
        if kp.name_hash != joaat(want):
            raise ResourceError(f"{cls}: prop {i} named {kp.name} (expected {want})")
        kfps[k] = kp
    # the behaviour's pointer list must point at exactly its inline props
    lp, lc, _lcap = rr.unpack("<QHH", p + 0x10)
    if lc != len(kfp_names):
        raise ResourceError(f"{cls}: {lc} prop pointers for {len(kfp_names)} props")
    if lc:
        ptrs = [int(x) for x in rr.array(lp, "<u8", lc)]
        if ptrs != [p + 0x30 + i * KFP_SIZE for i in range(lc)]:
            raise ResourceError(f"{cls}: prop pointers do not point at the inline props")
    return Behaviour(kind, cls, kfps, _fields(rr, p, spec))


def read_shader_var(c: _Ctx, p: int) -> ShaderVar:
    rr = c.rr
    name, kind = rr.unpack("<IB", p + 0x10)
    vid, kf = rr.unpack("<IB", p + 0x18)
    sv = ShaderVar(name, kind, vid, kf)
    if kind in (2, 4):
        sv.value = tuple(round(float(x), 6) for x in rr.unpack("<4f", p + 0x30))
        if not all(math.isfinite(x) for x in sv.value):
            raise ResourceError(f"shader var 0x{name:08X}: non-finite")
    elif kind == 6:
        tp, tnp, th, ext = rr.unpack("<QQIB", p + 0x28)
        sv.texture = c.s(tnp)
        sv.texture_hash = th
        sv.external = ext
        if tp and not tnp:
            from .ytd import read_texture_name
            sv.texture = read_texture_name(rr, tp)
    elif kind == 7:
        sv.keys = read_keys(rr, p + 0x28, f"shader var 0x{name:08X}")
    else:
        raise ResourceError(f"shader var 0x{name:08X}: unknown type {kind}")
    return sv


def read_spawner(c: _Ctx, p: int) -> EffectSpawner | None:
    rr = c.rr
    dmin, pmin, cmin, zmin, fmin = rr.unpack("<ffIfI", p + 0x18)
    dmax, pmax, cmax, zmax, fmax = rr.unpack("<ffIfI", p + 0x38)
    _ep, enp, trig, a, b, d, e = rr.unpack("<QQfBBBB", p + 0x58)
    name = c.s(enp)
    if not name:
        return None
    return EffectSpawner(name, (dmin, dmax), (pmin, pmax), (cmin, cmax), (zmin, zmax), (fmin, fmax),
                         trig, a, b, d, e)


def _ptr_list(rr: ResourceReader, p: int) -> list[int]:
    lp, lc, _cap = rr.unpack("<QHH", p)
    return [int(x) for x in rr.array(lp, "<u8", lc)] if lc else []


def read_particle_rule(c: _Ctx, p: int) -> ParticleRule:
    rr = c.rr
    rr.offset(p, 0x240)
    cull, blend, light, dw, dt, ab = rr.unpack("<iiiBBB", p + 0x100)
    fver, tmin, tmax, namep = rr.unpack("<fIIQ", p + 0x114)
    name = c.s(namep)
    by_ptr: dict[int, Behaviour] = {}
    behaviours = []
    for q in _ptr_list(rr, p + 0x128):
        b = read_behaviour(c, q)
        by_ptr[q] = b
        behaviours.append(b)
    lists = {}
    for key, off in (("init", 0x138), ("update", 0x148), ("update_finalize", 0x158), ("draw", 0x168)):
        ks = []
        for q in _ptr_list(rr, p + off):
            if q not in by_ptr:
                raise ResourceError(f"{name}: {key} behaviour not in the rule's behaviour list")
            ks.append(by_ptr[q].kind)
        lists[key] = ks
    bias = []
    bp, bc, _ = rr.unpack("<QHH", p + 0x188)
    for i in range(bc):
        q = bp + i * 0x58
        raw = rr.bytes_at(q, 32)
        bname = raw.split(b"\0", 1)[0].decode("latin-1")
        hp, hc, _ = rr.unpack("<QHH", q + 0x40)
        ids = [int(x) for x in rr.array(hp, "<u4", hc)] if hc else []
        bias.append(BiasLink(bname, ids, rr.u8(q + 0x50)))
    stn, stt, _st, tid = rr.unpack("<QQQI", p + 0x1B8)
    dmode, pmode, lit, soft, ss, refr, ns = rr.unpack("<IIBBBBB", p + 0x1E0)
    svars = [read_shader_var(c, q) for q in _ptr_list(rr, p + 0x1F0)]
    (shash,) = rr.unpack("<I", p + 0x208)
    dp, dc, _ = rr.unpack("<QHH", p + 0x210)
    draws = []
    for i in range(dc):
        q = dp + i * 0x30
        bw, bh, bd, rad, dnp, _ddp, dnh = rr.unpack("<4fQQI", q)
        draws.append(ParticleDrawableRef(c.s(dnp), dnh, (bw, bh, bd), rad))
    sort, draw, flags, _rt = rr.unpack("<BBBB", p + 0x220)
    (wind,) = rr.unpack("<Q", p + 0x230)
    return ParticleRule(
        name, cull, blend, light, dw, dt, ab, fver, tmin, tmax, c.s(stn), c.s(stt), tid, dmode, pmode, lit, soft,
        ss, refr, ns, shash, sort, draw, flags, behaviours, lists, svars, draws,
        read_spawner(c, p + 0x20), read_spawner(c, p + 0x90), bias, wind)


def read_domain(c: _Ctx, p: int, owner: str) -> Domain | None:
    if not p:
        return None
    rr = c.rr
    rr.offset(p, 0x280)
    idx, kind = rr.unpack("<IB", p + 0x08)
    ws, pr, cr, tr = rr.unpack("<BBBB", p + 0x10)
    if kind not in DOMAIN_TYPES:
        raise ResourceError(f"domain type {kind}")
    kfps = {}
    for i, k in enumerate(DOMAIN_KFPS):
        kfps[k] = _expect(read_kfp(c, p + 0x18 + i * KFP_SIZE), f"{owner}:m_{k}KFP")
    (fver,) = rr.unpack("<f", p + 0x258)
    return Domain(DOMAIN_TYPES[kind], idx, ws, pr, cr, tr, fver, kfps)


def read_emitter_rule(c: _Ctx, p: int) -> EmitterRule:
    rr = c.rr
    rr.offset(p, 0x630)
    fver, _pad, namep = rr.unpack("<fIQ", p + 0x18)
    cp, _a, tp, _b, ap = rr.unpack("<5Q", p + 0x38)
    kfps = {}
    for i, k in enumerate(EMITTER_KFPS):
        kfps[k] = _expect(read_kfp(c, p + 0x78 + i * KFP_SIZE), f"ptxEmitterRule:m_{k}KFP")
    (one_shot,) = rr.unpack("<B", p + 0x628)
    return EmitterRule(c.s(namep), fver, read_domain(c, cp, DOMAIN_OWNERS[0]), read_domain(c, tp, DOMAIN_OWNERS[1]),
                       read_domain(c, ap, DOMAIN_OWNERS[2]), kfps, one_shot)


def read_evolution_list(c: _Ctx, p: int) -> EvolutionList | None:
    if not p:
        return None
    rr = c.rr
    names = []
    ep, ec, _ = rr.unpack("<QHH", p)
    for i in range(ec):
        (np_,) = rr.unpack("<Q", ep + i * 24)
        names.append(c.s(np_))
    props = []
    kp, kc, _ = rr.unpack("<QHH", p + 0x10)
    for i in range(kc):
        q = kp + i * 24
        fp, fc, _ = rr.unpack("<QHH", q)
        nh, blend = rr.unpack("<II", q + 0x10)
        frames = []
        for j in range(fc):
            r = fp + j * 0x30
            keys = read_keys(rr, r, f"evolved 0x{nh:08X}")
            eid, lod = rr.unpack("<iB", r + 0x20)
            frames.append((eid, lod, keys))
        props.append(EvolvedProp(nh, blend, frames))
    return EvolutionList(names, props)


def read_effect_rule(c: _Ctx, p: int, emitters_by_ptr: dict[int, str], particles_by_ptr: dict[int, str]) -> EffectRule:
    rr = c.rr
    rr.offset(p, 0x3C0)
    (fver,) = rr.unpack("<f", p + 0x18)
    namep, _el = rr.unpack("<QQ", p + 0x20)
    name = c.s(namep)
    eep, eec, _eecap = rr.unpack("<QHH", p + 0x38)
    (evp,) = rr.unpack("<Q", p + 0x48)
    loops, sbd, dl, sl, ns = rr.unpack("<iBBBB", p + 0x50)
    rpos = rr.unpack("<3f", p + 0x60)
    put, pui, dmin, dmax, pbmin, pbmax = rr.unpack("<6f", p + 0x70)
    vcm, rvc, uvc, evc, dcm, rdc, udc, edc = rr.unpack("<8B", p + 0x88)
    vso = rr.unpack("<3f", p + 0x90)
    vsr, dfd, dcd, lmin, lmax, crange, cprobe = rr.unpack("<7f", p + 0xA0)
    ctype, share, bvh, gflags = rr.unpack("<4B", p + 0xBC)
    kfps = {}
    for i, k in enumerate(EFFECT_KFPS):
        kfps[k] = _expect(read_kfp(c, p + 0xC0 + i * KFP_SIZE), f"ptxEffectRule:m_{k}KFP")
    ctme, udv, dvt = rr.unpack("<BBB", p + 0x3A0)
    (zoom,) = rr.unpack("<f", p + 0x3A8)
    emitters = []
    for q in ([int(x) for x in rr.array(eep, "<u8", eec)] if eec else []):
        rr.offset(q, 0x70)
        idx, etype, sr, er, eevp = rr.unpack("<IIffQ", q + 0x08)
        enp, pnp, erp, prp = rr.unpack("<4Q", q + 0x30)
        pb0, pb1, z0, z1, ct0, ct1 = rr.unpack("<4fII", q + 0x50)
        ename, pname = c.s(enp), c.s(pnp)
        if erp and emitters_by_ptr.get(erp, ename) != ename:
            raise ResourceError(f"{name}: emitter pointer / name mismatch ({ename})")
        if prp and particles_by_ptr.get(prp, pname) != pname:
            raise ResourceError(f"{name}: particle pointer / name mismatch ({pname})")
        emitters.append(EventEmitter(idx, etype, sr, er, ename, pname, (pb0, pb1), (z0, z1), (ct0, ct1),
                                     read_evolution_list(c, eevp)))
    return EffectRule(
        name, fver, loops, sbd, dl, sl, ns, rpos, put, pui, (dmin, dmax), (pbmin, pbmax),
        {"viewportMode": vcm, "renderWhenViewportCulled": rvc, "updateWhenViewportCulled": uvc,
         "emitWhenViewportCulled": evc, "distanceMode": dcm, "renderWhenDistanceCulled": rdc,
         "updateWhenDistanceCulled": udc, "emitWhenDistanceCulled": edc, "sphereOffset": vso,
         "sphereRadius": vsr, "fadeDist": dfd, "cullDist": dcd, "lodEvoMin": lmin, "lodEvoMax": lmax},
        {"range": crange, "probeDist": cprobe, "type": ctype, "shareEntity": share, "onlyBvh": bvh,
         "gameFlags": gflags},
        kfps, ctme, udv, dvt, zoom, emitters, read_evolution_list(c, evp))


def _dictionary(rr: ResourceReader, p: int) -> list[tuple[int, int]]:
    if not p:
        return []
    hp, hc, _ = rr.unpack("<QHH", p + 0x20)
    ip, ic, _ = rr.unpack("<QHH", p + 0x30)
    if hc != ic:
        raise ResourceError(f"rule dictionary: {hc} hashes for {ic} items")
    hs = [int(x) for x in rr.array(hp, "<u4", hc)] if hc else []
    ps = [int(x) for x in rr.array(ip, "<u8", ic)] if ic else []
    return list(zip(hs, ps))


def read_fxlist(rr: ResourceReader, name: str = "", with_textures: bool = True,
                with_drawables: bool = True) -> FxList:
    c = _Ctx(rr)
    p = ROOT
    namep, _u18, txp, _u28, ddp, prp, _u40, effp, emp, _u58 = rr.unpack("<10Q", p + 0x10)
    fx_name = c.s(namep) or name
    txd = read_texture_dictionary(rr, txp, with_textures) if txp else None
    drawables: dict[int, Drawable] = {}
    if ddp:
        for h, q in _dictionary(rr, ddp):
            if not q:
                raise ResourceError("null drawable in particle drawable dictionary")
            if with_drawables:
                d = read_drawable_base(rr, q, "")
                d.name_hash = h
                drawables[h] = d
            else:
                drawables[h] = None  # type: ignore[assignment]
    prules: dict[str, ParticleRule] = {}
    pby: dict[int, str] = {}
    for h, q in _dictionary(rr, prp):
        r = read_particle_rule(c, q)
        if joaat(r.name) != h:
            raise ResourceError(f"particle rule {r.name}: hash 0x{h:08X} does not match")
        prules[r.name] = r
        pby[q] = r.name
    erules: dict[str, EmitterRule] = {}
    eby: dict[int, str] = {}
    for h, q in _dictionary(rr, emp):
        r = read_emitter_rule(c, q)
        if joaat(r.name) != h:
            raise ResourceError(f"emitter rule {r.name}: hash 0x{h:08X} does not match")
        erules[r.name] = r
        eby[q] = r.name
    frules: dict[str, EffectRule] = {}
    for h, q in _dictionary(rr, effp):
        r = read_effect_rule(c, q, eby, pby)
        if joaat(r.name) != h:
            raise ResourceError(f"effect rule {r.name}: hash 0x{h:08X} does not match")
        frules[r.name] = r
    w = list(c.warnings)
    for h in sorted(c.unknown_kfp):
        w.append(f"unnamed keyframe prop 0x{h:08X}")
    return FxList(fx_name, txd, drawables, prules, erules, frules, w)


def parse_ypt(res: Resource, with_textures: bool = True, with_drawables: bool = True) -> FxList:
    if res.version != YPT_VERSION:
        raise ResourceError(f"YPT resource version {res.version}, expected {YPT_VERSION}")
    return read_fxlist(ResourceReader.of(res), res.name.rsplit(".", 1)[0], with_textures, with_drawables)


# --------------------------------------------------------------------------
# reference checks (survey)


def check_references(fx: FxList, outside: "FxList | None" = None) -> list[str]:
    """Names a list uses that it does not define: emitter / particle rules of its event emitters, the
    effects its particle rules spawn, diffuse textures and model drawables. ``outside`` (core) is
    searched second, as the game resolves shared assets there."""
    problems = []
    tex = set()
    if fx.textures:
        tex = {t.name.lower() for t in fx.textures.textures}
    out_tex = {t.name.lower() for t in outside.textures.textures} if outside and outside.textures else set()
    for e in fx.effect_rules.values():
        for ev in e.emitters:
            if ev.emitter and ev.emitter not in fx.emitter_rules and not (outside and ev.emitter in outside.emitter_rules):
                problems.append(f"{e.name}: emitter rule {ev.emitter} missing")
            if ev.particle and ev.particle not in fx.particle_rules and not (outside and ev.particle in outside.particle_rules):
                problems.append(f"{e.name}: particle rule {ev.particle} missing")
    for r in fx.particle_rules.values():
        for sp in (r.spawn_at_ratio, r.spawn_on_collision):
            if sp and sp.effect not in fx.effect_rules and not (outside and sp.effect in outside.effect_rules):
                problems.append(f"{r.name}: spawned effect {sp.effect} missing")
        for sv in r.shader_vars:
            if sv.kind == 6 and sv.texture and sv.texture != "(null)" and sv.texture.lower() not in tex and sv.texture.lower() not in out_tex:
                problems.append(f"{r.name}: texture {sv.texture} missing")
        for d in r.drawables:
            if d.name_hash and d.name_hash not in fx.drawables and not (outside and d.name_hash in outside.drawables):
                problems.append(f"{r.name}: drawable {d.name} missing")
    return problems


def _round(v):
    if isinstance(v, float):
        return round(v, 6)
    if isinstance(v, (list, tuple)):
        return [_round(x) for x in v]
    return v


def kfp_json(k: KeyframeProp) -> dict:
    return {"keys": k.to_json(), "inv": k.invert_bias_link, "rnd": k.random_index}


def _kfps_json(kfps: dict[str, KeyframeProp]) -> dict:
    return {n: kfp_json(k) for n, k in kfps.items() if len(k.keys)}


def fxlist_json(fx: FxList) -> dict:
    """Everything the runtime needs, as plain JSON (no textures / meshes: those are exported as files)."""
    def evo(ev: EvolutionList | None):
        if ev is None:
            return None
        return {"names": ev.names, "props": [
            {"name": KFP_NAMES.get(p.name_hash, f"0x{p.name_hash:08X}"), "blend": p.blend_mode,
             "frames": [[eid, lod, k.round(6).tolist()] for eid, lod, k in p.keyframes]} for p in ev.props]}

    def spawner(s: EffectSpawner | None):
        if s is None:
            return None
        return {"effect": s.effect, "duration": _round(s.duration), "playback": _round(s.playback_rate),
                "tint": list(s.colour_tint), "zoom": _round(s.zoom), "trigger": _round(s.trigger),
                "inheritLife": s.inherits_point_life, "tracksPos": s.tracks_point_pos,
                "tracksDir": s.tracks_point_dir, "tracksNegDir": s.tracks_point_neg_dir}

    out = {"name": fx.name, "effects": {}, "emitters": {}, "particles": {},
           "textures": sorted(t.name for t in fx.textures.textures) if fx.textures else [],
           "drawables": [f"{h:08x}" for h in fx.drawables]}
    for n, e in fx.effect_rules.items():
        out["effects"][n] = {
            "loops": e.num_loops, "duration": _round(e.duration), "playback": _round(e.playback_rate),
            "preUpdate": _round(e.pre_update_time), "preUpdateInterval": _round(e.pre_update_interval),
            "randomOffset": _round(e.random_offset_pos), "sortByDistance": e.sort_events_by_distance,
            "drawList": e.draw_list_id, "shortLived": e.is_short_lived, "noShadows": e.has_no_shadows,
            "culling": _round(e.culling), "collision": _round(e.collision), "kfps": _kfps_json(e.kfps),
            "tintMaxEnable": e.colour_tint_max_enable, "dataVolume": [e.use_data_volume, e.data_volume_type],
            "zoom": _round(e.zoom_level), "evolutions": evo(e.evolutions),
            "events": [{"index": ev.index, "type": ev.event_type, "start": _round(ev.start_ratio),
                        "end": _round(ev.end_ratio), "emitter": ev.emitter, "particle": ev.particle,
                        "playback": _round(ev.playback_rate), "zoom": _round(ev.zoom),
                        "tint": list(ev.colour_tint), "evolutions": evo(ev.evolutions)} for ev in e.emitters]}
    for n, r in fx.emitter_rules.items():
        doms = {}
        for k, d in (("creation", r.creation), ("target", r.target), ("attractor", r.attractor)):
            if d is not None:
                doms[k] = {"type": d.kind, "worldSpace": d.is_world_space, "pointRelative": d.is_point_relative,
                           "creationRelative": d.is_creation_relative, "targetRelative": d.is_target_relative,
                           "kfps": _kfps_json(d.kfps)}
        out["emitters"][n] = {"oneShot": r.one_shot, "domains": doms, "kfps": _kfps_json(r.kfps)}
    for n, r in fx.particle_rules.items():
        out["particles"][n] = {
            "cull": r.cull_mode, "blend": r.blend_set, "lighting": r.lighting_mode, "depthWrite": r.depth_write,
            "depthTest": r.depth_test, "alphaBlend": r.alpha_blend, "texFrames": [r.tex_frame_min, r.tex_frame_max],
            "shader": r.shader, "technique": r.technique, "diffuseMode": r.diffuse_mode,
            "projectionMode": r.projection_mode, "lit": r.is_lit, "soft": r.is_soft, "screenSpace": r.is_screen_space,
            "refract": r.is_refract, "normalSpec": r.is_normal_spec, "sort": r.sort_type, "drawType": r.draw_type,
            "flags": r.flags, "lists": r.lists,
            "behaviours": [{"kind": b.kind, "params": _round(b.params), "kfps": _kfps_json(b.kfps)} for b in r.behaviours],
            "vars": [{"name": v.name, "type": v.kind, "value": v.value, "texture": v.texture,
                      "keys": v.keys.round(6).tolist() if v.keys is not None else None} for v in r.shader_vars],
            "drawables": [{"name": d.name, "hash": f"{d.name_hash:08x}", "bound": _round(d.bound),
                           "radius": _round(d.radius)} for d in r.drawables],
            "spawnAtRatio": spawner(r.spawn_at_ratio), "spawnOnCollision": spawner(r.spawn_on_collision),
            "biasLinks": [{"name": b.name, "ids": [f"{x:08x}" for x in b.kfp_ids], "rnd": b.random_index}
                          for b in r.bias_links]}
    return out


def _pack_check() -> None:  # struct sizes used above (documentation aid)
    assert struct.calcsize("<QHH") == 12
