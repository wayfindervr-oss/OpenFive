"""Drawables: YDR (rmcDrawable), YDD (drawable dictionary), YFT (fragType).

All offsets are bytes, 64-bit PC layout, little-endian. Pointers are RSC7
virtual addresses (see rsc7.py). Format knowledge: CodeWalker's public
``Drawable.cs``, ``ShaderGroup``/``ShaderFX``, ``VertexBuffer``/
``VertexDeclaration``, ``Fragment.cs`` and the GTAMods wiki (see FORMATS.md),
checked against the player's own files. Reimplemented; no code copied.

``rmcDrawableBase`` (0xA8)::

    0x00 pgBase (vtable, 1, pages_info)
    0x10 u64 shader group      0x18 u64 skeleton
    0x20 vec3 bounding-sphere centre, f32 radius
    0x30 vec3 bbox min, u32    0x40 vec3 bbox max, u32
    0x50 u64 models[high]  0x58 [med]  0x60 [low]  0x68 [vlow]
         (each -> atArray<grmModel*> header)
    0x70 f32 lod distance x4   0x80 u32 render mask x4
    0x90 u64 joints            0xA0 u64 all models (atArray header)

``rmcDrawable`` (YDR/YDD, 0xD0): base + 0xA8 u64 name, 0xB0 atArray lights,
0xC8 u64 bound.

``grmShaderGroup`` (0x40): 0x08 u64 embedded texture dictionary,
0x10 atArray<grmShaderFx*> shaders.

``grmShaderFx`` (0x30): 0x00 u64 parameters, 0x08 u32 shader name hash,
0x10 u8 parameter count, u8 render bucket, 0x18 u32 ``<name>.sps`` hash,
0x27 u8 texture parameter count. Parameters block: ``count`` x 16 bytes
(u8 type, u8 register, u16, u32, u64 data) then the inline vec4 data
(``type`` vec4s each when type > 0) then ``count`` u32 parameter-name
hashes. Type 0 = texture: data points to a grcTexture (a full one when it
lives in the embedded dictionary, else a 0x50-byte reference holding only
the name).

``grmModel`` (0x30): 0x08 atArray<grmGeometry*>, 0x18 u64 AABBs (vec4 min,
vec4 max; one per geometry, plus a leading overall box when there are
several), 0x20 u64 u16 shader index per geometry, 0x28 u32 skeleton binding
(byte1 = skinned flag, byte3 = bone index), 0x2C u8 render mask, u8 flags,
u16 geometry count.

``grmGeometryQB`` (0x98): 0x18 u64 vertex buffer, 0x38 u64 index buffer,
0x58 u32 index count, 0x5C u32 triangle count, 0x60 u16 vertex count,
0x62 u16 primitive type (3 = triangle list), 0x68 u64 bone-id table,
0x70 u16 vertex stride, 0x72 u16 bone-id count, 0x78 u64 vertex data.

``grcVertexBuffer`` (0x80): 0x08 u16 stride, 0x10 u64 data, 0x18 u32 vertex
count, 0x30 u64 declaration. ``grcVertexDeclaration`` (0x10): u32 component
mask, u16 stride, u8, u8 component count, u64 component types (4 bits per
component). Components are packed in mask-bit order:

    0 position  1 blend weights  2 blend indices  3 normal  4 colour0
    5 colour1   6..13 texcoord0..7  14 tangent  15 binormal

``grcIndexBuffer`` (0x60): 0x08 u32 index count, 0x10 u64 data (u16 indices).

``fragType`` (YFT): 0x30 u64 fragDrawable (an rmcDrawableBase), 0x38 u64
extra drawables, 0x40 u64 their names, 0x48 u32 their count, 0x58 u64 name.
"""

from __future__ import annotations

import itertools
import struct
import math
from dataclasses import dataclass, field

import numpy as np

from .hashes import joaat
from .rpf import Resource
from .rsc7 import ROOT, ResourceError, ResourceReader
from .ytd import TextureDictionary, read_texture_dictionary, read_texture_name

LOD_NAMES = ("high", "med", "low", "vlow")

SEMANTICS = (
    "position", "blendweights", "blendindices", "normal", "colour0", "colour1",
    "texcoord0", "texcoord1", "texcoord2", "texcoord3", "texcoord4", "texcoord5", "texcoord6", "texcoord7",
    "tangent", "binormal",
)

# component type code -> (name, byte size)
COMPONENT_TYPES: dict[int, tuple[str, int]] = {
    0: ("half", 2),
    1: ("half2", 4),
    2: ("float", 4),
    3: ("half4", 8),
    4: ("float_unk", 16),
    5: ("float2", 8),
    6: ("float3", 12),
    7: ("float4", 16),
    8: ("ubyte4", 4),
    9: ("colour", 4),
    10: ("dec3n", 4),
}

# Names of common shaders and shader parameters, so reports can show text
# instead of hashes (hash = joaat of the lower-case name).
KNOWN_SHADER_NAMES = """
default default_detail default_noedge default_spec default_terrain_wet default_um default_tnt
normal normal_alpha normal_cubemap_reflect normal_decal normal_decal_pxm normal_decal_tnt
normal_detail normal_detail_dpm normal_diffspec normal_diffspec_detail normal_diffspec_detail_dpm
normal_diffspec_detail_tnt normal_diffspec_tnt normal_pxm normal_pxm_tnt normal_reflect
normal_reflect_alpha normal_reflect_decal normal_screendooralpha normal_spec normal_spec_alpha
normal_spec_batch normal_spec_cubemap_reflect normal_spec_decal normal_spec_decal_detail
normal_spec_decal_nopuddle normal_spec_decal_pxm normal_spec_decal_tnt normal_spec_detail
normal_spec_detail_dpm normal_spec_detail_dpm_tnt normal_spec_detail_dpm_vertdecal_tnt
normal_spec_detail_tnt normal_spec_dpm normal_spec_emissive normal_spec_pxm normal_spec_pxm_tnt
normal_spec_reflect normal_spec_reflect_alpha normal_spec_reflect_decal normal_spec_reflect_emissivenight
normal_spec_screendooralpha normal_spec_tnt normal_spec_twiddle normal_spec_um normal_spec_wrinkle
normal_terrain_wet normal_tnt normal_tnt_alpha normal_um normal_um_tnt normal_wind normal_spec_reflect_emissivenight_alpha
spec spec_alpha spec_const spec_decal spec_reflect spec_reflect_alpha spec_reflect_decal spec_screendooralpha
spec_tnt spec_twiddle_tnt alpha cutout cutout_fence cutout_fence_normal cutout_hard cutout_spec_tnt cutout_tnt cutout_um
decal decal_diff_only_um decal_dirt decal_emissive_only decal_emissivenight_only decal_glue decal_normal_only
decal_shadow_only decal_spec_only decal_tnt decal_amb_only emissive emissive_additive_alpha
emissive_additive_uv_alpha emissive_alpha emissive_alpha_tnt emissive_clip emissive_speclum emissive_tnt
emissivenight emissivenight_alpha emissivenight_geomnightonly emissivestrong emissivestrong_alpha
glass glass_breakable glass_breakable_screendooralpha glass_displacement glass_emissive glass_emissive_alpha
glass_emissivenight glass_emissivenight_alpha glass_env glass_normal_spec_reflect glass_pv glass_pv_env
glass_reflect glass_spec mirror_crack mirror_decal mirror_default
grass grass_batch grass_camera_aligned grass_fur grass_fur_mask grass_fur_tnt
terrain_cb_4lyr terrain_cb_4lyr_2tex terrain_cb_4lyr_2tex_blend terrain_cb_4lyr_2tex_blend_lod
terrain_cb_4lyr_2tex_blend_pxm terrain_cb_4lyr_2tex_blend_pxm_spm terrain_cb_4lyr_2tex_pxm terrain_cb_4lyr_cm
terrain_cb_4lyr_cm_pxm terrain_cb_4lyr_cm_pxm_tnt terrain_cb_4lyr_cm_tnt terrain_cb_4lyr_lod terrain_cb_4lyr_pxm
terrain_cb_4lyr_pxm_spm terrain_cb_4lyr_spec terrain_cb_4lyr_spec_int terrain_cb_4lyr_spec_int_pxm
terrain_cb_4lyr_spec_pxm terrain_cb_w_4lyr terrain_cb_w_4lyr_2tex terrain_cb_w_4lyr_2tex_blend
terrain_cb_w_4lyr_2tex_blend_lod terrain_cb_w_4lyr_2tex_blend_pxm terrain_cb_w_4lyr_2tex_blend_pxm_spm
terrain_cb_w_4lyr_2tex_pxm terrain_cb_w_4lyr_cm terrain_cb_w_4lyr_cm_pxm terrain_cb_w_4lyr_cm_pxm_tnt
terrain_cb_w_4lyr_cm_tnt terrain_cb_w_4lyr_lod terrain_cb_w_4lyr_pxm terrain_cb_w_4lyr_pxm_spm
terrain_cb_w_4lyr_spec terrain_cb_w_4lyr_spec_int terrain_cb_w_4lyr_spec_int_pxm terrain_cb_w_4lyr_spec_pxm
trees trees_lod trees_lod2 trees_lod_tnt trees_normal trees_normal_diffspec trees_normal_diffspec_tnt
trees_normal_spec trees_normal_spec_tnt trees_shadow_proxy trees_tnt
vehicle_badges vehicle_basic vehicle_blurredrotor vehicle_blurredrotor_emissive vehicle_cloth vehicle_cloth2
vehicle_cutout vehicle_dash_emissive vehicle_dash_emissive_opaque vehicle_decal vehicle_decal2 vehicle_detail
vehicle_detail2 vehicle_emissive_alpha vehicle_emissive_opaque vehicle_generic vehicle_interior vehicle_interior2
vehicle_licenseplate vehicle_lights vehicle_lightsemissive vehicle_lightsemissive_siren vehicle_mesh
vehicle_mesh2_enveff vehicle_mesh_enveff vehicle_paint1 vehicle_paint1_enveff vehicle_paint2 vehicle_paint2_enveff
vehicle_paint3 vehicle_paint3_enveff vehicle_paint3_lvr vehicle_paint4 vehicle_paint4_emissive
vehicle_paint4_enveff vehicle_paint5_enveff vehicle_paint6 vehicle_paint6_enveff vehicle_paint7
vehicle_paint7_enveff vehicle_paint8 vehicle_paint9 vehicle_shuts vehicle_tire vehicle_tire_emissive
vehicle_track vehicle_track2 vehicle_track2_emissive vehicle_track_ammo vehicle_track_emissive vehicle_track_siren
vehicle_vehglass vehicle_vehglass_inner
ped ped_alpha ped_cloth ped_cloth_enveff ped_decal ped_decal_decoration ped_decal_expensive ped_decal_nodiff
ped_default ped_default_cloth ped_default_enveff ped_default_mp ped_default_palette ped_emissive ped_enveff
ped_fur ped_hair_cutout_alpha ped_hair_spiked ped_nopeddamagedecals ped_palette ped_wrinkle ped_wrinkle_cloth
ped_wrinkle_cloth_enveff ped_wrinkle_cs ped_wrinkle_enveff
water_decal water_foam water_fountain water_mesh water_poolenv water_river water_riverfoam water_riverlod
water_riverocean water_rivershallow water_shallow water_terrainfoam
parallax parallax_specmap parallax_steep radar distance_map blend_2lyr clouds_altitude clouds_anim
clouds_animsoft clouds_fast clouds_fog clouds_soft sky_system minimap
cable cloth_default cloth_normal_spec cloth_normal_spec_alpha cloth_normal_spec_cutout cloth_normal_spec_tnt
cloth_spec_alpha cloth_spec_cutout weapon_emissive_tnt weapon_emissivestrong_alpha weapon_normal_spec_alpha
weapon_normal_spec_cutout_palette weapon_normal_spec_detail_palette weapon_normal_spec_detail_tnt
weapon_normal_spec_palette weapon_normal_spec_tnt
""".split()

KNOWN_PARAM_NAMES = """
DiffuseSampler DiffuseSampler2 DiffuseSampler3 DiffuseExtraSampler DiffuseHfSampler DiffuseNoBorderTexSampler
BumpSampler BumpSampler2 SpecSampler DetailSampler DirtSampler DirtBumpSampler DamageSampler
EnvironmentSampler PlateBgSampler PlateBgBumpSampler TintPaletteSampler TextureSamplerDiffPal
lookupSampler heightSampler heightMapSamplerLayer0 heightMapSamplerLayer1 heightMapSamplerLayer2
heightMapSamplerLayer3 TextureSampler_layer0 TextureSampler_layer1 TextureSampler_layer2 TextureSampler_layer3
BumpSampler_layer0 BumpSampler_layer1 BumpSampler_layer2 BumpSampler_layer3 DistanceMapSampler
AnisoNoiseSpecSampler FlowSampler FoamSampler FogSampler NoiseSampler StippleSampler WrinkleMaskSampler_0
WrinkleMaskSampler_1 WrinkleMaskSampler_2 WrinkleMaskSampler_3 WrinkleSampler_A WrinkleSampler_B
SnowSampler SnowSampler0 SnowSampler1 ComboHeightSamplerFur ComboHeightSamplerFur2 ComboHeightSamplerFur3
ComboHeightSamplerFur4 ComboHeightSamplerFur01 ComboHeightSamplerFur23 FurMaskSampler DiffuseSamplerPoint
DiffuseSamplerFur NormalSampler NormalSamplerFur ParallaxSampler SpecularSampler MaskSampler
DiffuseTexSampler DiffuseTexSampler1 DiffuseTexSampler2 TextureGrassSampler grassBatch
matMaterialColorScale HardAlphaBlend useTessellation wetnessMultiplier globalAnimUV0 globalAnimUV1
bumpiness specularIntensityMult specularFalloffMult specularFresnel emissiveMultiplier detailSettings
specMapIntMask AlphaTest AlphaScale envEffScale0 envEffThickness envEffTexTileUV tintPaletteSelector
parallaxSelfShadowAmount heightScale heightBias WindGlobalParams umGlobalParams umGlobalOverrideParams
materialWetnessMultiplier fadeAlphaDistUmTimer DirtLevelMod DirtColor ZBiasOffset orderNumber
reflectivePower SpecDesaturateExponent SpecDesaturateIntensity Fresnel FresnelRolloff
""".split()

SHADER_NAMES: dict[int, str] = {joaat(n): n for n in KNOWN_SHADER_NAMES}
SHADER_NAMES.update({joaat(n + ".sps"): n + ".sps" for n in KNOWN_SHADER_NAMES})
PARAM_NAMES: dict[int, str] = {joaat(n): n for n in KNOWN_PARAM_NAMES}


def shader_label(h: int) -> str:
    return SHADER_NAMES.get(h) or f"0x{h:08X}"


def param_label(h: int) -> str:
    return PARAM_NAMES.get(h) or f"0x{h:08X}"


# ---------------------------------------------------------------------------
# data classes


@dataclass
class VertexComponent:
    index: int  # 0..15, see SEMANTICS
    type: int  # COMPONENT_TYPES key
    offset: int
    size: int

    @property
    def semantic(self) -> str:
        return SEMANTICS[self.index]

    @property
    def type_name(self) -> str:
        return COMPONENT_TYPES.get(self.type, (f"type{self.type}", 0))[0]


@dataclass
class VertexDeclaration:
    flags: int
    stride: int
    count: int
    types: int
    components: list[VertexComponent] = field(default_factory=list)

    @property
    def signature(self) -> str:
        """Human-readable layout, e.g. 'position:float3 normal:float3 colour0:colour texcoord0:float2'."""
        return " ".join(f"{c.semantic}:{c.type_name}" for c in self.components)


@dataclass
class ShaderParam:
    name_hash: int
    type: int  # 0 = texture, n > 0 = n vec4s
    register: int = 0
    texture: str | None = None  # texture name (type 0)
    texture_embedded: bool = False
    values: np.ndarray | None = None  # (n, 4) float32

    @property
    def name(self) -> str:
        return param_label(self.name_hash)


@dataclass
class Shader:
    name_hash: int
    file_hash: int
    render_bucket: int
    params: list[ShaderParam] = field(default_factory=list)
    bucket_mask: int = 0  # u32 at 0x20: bit n = drawn in render bucket n

    @property
    def name(self) -> str:
        return shader_label(self.name_hash)

    def textures(self) -> dict[str, str]:
        """parameter name -> texture name."""
        return {p.name: p.texture for p in self.params if p.type == 0 and p.texture}

    def param(self, name: str) -> ShaderParam | None:
        h = joaat(name)
        for p in self.params:
            if p.name_hash == h:
                return p
        return None


@dataclass
class Geometry:
    shader_index: int
    vertex_count: int
    index_count: int
    primitive_type: int
    decl: VertexDeclaration
    vertex_data: bytes  # raw interleaved vertices (stride = decl.stride)
    indices: np.ndarray  # uint16 or uint32
    bone_ids: list[int] = field(default_factory=list)
    _cache: dict = field(default_factory=dict, repr=False)

    @property
    def triangle_count(self) -> int:
        return self.index_count // 3

    def attribute(self, semantic: str) -> np.ndarray | None:
        """Decoded attribute as float32 (n, k), or uint8 (n, 4) for blend indices."""
        if semantic in self._cache:
            return self._cache[semantic]
        comp = next((c for c in self.decl.components if c.semantic == semantic), None)
        v = None if comp is None else decode_component(self.vertex_data, self.decl.stride, self.vertex_count, comp)
        self._cache[semantic] = v
        return v

    @property
    def positions(self) -> np.ndarray:
        p = self.attribute("position")
        if p is None:
            raise ResourceError("geometry has no position component")
        return p[:, :3]

    def attributes(self) -> dict[str, np.ndarray]:
        return {c.semantic: self.attribute(c.semantic) for c in self.decl.components}


@dataclass
class Model:
    """``render_mask`` bit 0 set = drawn in the main (visible) pass; models
    without it are shadow/reflection proxies (e.g. ``trees_shadow_proxy``)."""

    geometries: list[Geometry]
    bounds: list[tuple[tuple[float, float, float], tuple[float, float, float]]]
    render_mask: int = 0
    flags: int = 0
    has_skin: bool = False
    bone_index: int = 0

    @property
    def is_visible(self) -> bool:
        return bool(self.render_mask & 1)


@dataclass
class Bone:
    name: str
    tag: int
    index: int
    parent: int
    flags: int
    rotation: tuple[float, float, float, float]  # quaternion xyzw
    translation: tuple[float, float, float]
    scale: tuple[float, float, float]


@dataclass
class Skeleton:
    bones: list[Bone]
    _abs: list | None = field(default=None, repr=False)
    inverse_bind: np.ndarray | None = None  # (n, 4, 4) column-vector form

    def bind_error(self) -> float | None:
        """max |inverse_bind[i] @ absolute()[i] - I| over all bones."""
        if self.inverse_bind is None or len(self.inverse_bind) != len(self.bones):
            return None
        A = np.array(self.absolute())
        return float(np.abs(self.inverse_bind @ A - np.eye(4)).max())

    def absolute(self) -> list[np.ndarray]:
        """Bind-pose 4x4 transform of every bone in the drawable's frame
        (parent chain of translation * rotation * scale)."""
        if self._abs is None:
            out: list[np.ndarray] = [np.eye(4)] * len(self.bones)
            done = [False] * len(self.bones)

            def get(i: int, depth: int = 0) -> np.ndarray:
                if done[i]:
                    return out[i]
                b = self.bones[i]
                local = trs_matrix(b.translation, b.rotation, b.scale)
                pi = b.parent
                if 0 <= pi < len(self.bones) and pi != i and depth < 256:
                    m = get(pi, depth + 1) @ local
                else:
                    m = local
                out[i] = m
                done[i] = True
                return m

            for i in range(len(self.bones)):
                get(i)
            self._abs = out
        return self._abs


def quat_matrix(q) -> np.ndarray:
    x, y, z, w = (float(v) for v in q)
    n = x * x + y * y + z * z + w * w
    if n < 1e-12:
        return np.eye(3)
    s = 2.0 / n
    return np.array([
        [1 - s * (y * y + z * z), s * (x * y - z * w), s * (x * z + y * w)],
        [s * (x * y + z * w), 1 - s * (x * x + z * z), s * (y * z - x * w)],
        [s * (x * z - y * w), s * (y * z + x * w), 1 - s * (x * x + y * y)],
    ])


def trs_matrix(t, q, sc) -> np.ndarray:
    m = np.eye(4)
    scale = np.array([float(v) if math.isfinite(v) and v != 0 else 1.0 for v in sc])
    m[:3, :3] = quat_matrix(q) * scale[None, :]
    m[:3, 3] = t
    return m


@dataclass
class Drawable:
    name: str
    shaders: list[Shader]
    lods: dict[str, list[Model]]
    lod_dists: tuple[float, float, float, float]
    render_masks: tuple[int, int, int, int]
    bs_centre: tuple[float, float, float]
    bs_radius: float
    bb_min: tuple[float, float, float]
    bb_max: tuple[float, float, float]
    embedded_textures: TextureDictionary | None = None
    skeleton: Skeleton | None = None
    name_hash: int = 0  # key in a YDD, else joaat(name)
    cloth: "VerletCloth | None" = None  # environment cloth simulation data
    lights: list = field(default_factory=list)  # list[LightAttr] (rmcDrawable 0xB0)

    def model_transform(self, m: "Model") -> np.ndarray | None:
        """4x4 transform for an unskinned model bound to a bone (fragment
        pieces, props with skeletons), or None when vertices are already in
        the drawable's frame."""
        if self.skeleton is None or m.has_skin or not self.skeleton.bones:
            return None
        if not (0 <= m.bone_index < len(self.skeleton.bones)):
            return None
        t = self.skeleton.absolute()[m.bone_index]
        return None if np.allclose(t, np.eye(4), atol=1e-6) else t

    def geometries(self, lod: str = "high"):
        for m in self.lods.get(lod, []):
            yield from m.geometries

    def lod_stats(self) -> dict[str, tuple[int, int]]:
        """lod -> (vertices, triangles)."""
        out = {}
        for lod, models in self.lods.items():
            v = t = 0
            for m in models:
                for g in m.geometries:
                    v += g.vertex_count
                    t += g.triangle_count
            out[lod] = (v, t)
        return out


@dataclass
class DrawableDictionary:
    drawables: list[Drawable]
    hashes: list[int]

    def get(self, name_or_hash: str | int) -> Drawable | None:
        h = joaat(name_or_hash) if isinstance(name_or_hash, str) else name_or_hash
        for hh, d in zip(self.hashes, self.drawables):
            if hh == h:
                return d
        return None


@dataclass
class Fragment:
    name: str
    drawable: Drawable | None
    extra_drawables: list[Drawable] = field(default_factory=list)
    extra_names: list[str] = field(default_factory=list)
    bs_centre: tuple[float, float, float] = (0.0, 0.0, 0.0)
    bs_radius: float = 0.0
    cloths: list[Drawable] = field(default_factory=list)  # environment cloth drawables


# ---------------------------------------------------------------------------
# vertex decoding


def decode_component(data: bytes, stride: int, count: int, c: VertexComponent) -> np.ndarray:
    if count == 0:
        return np.zeros((0, 4), dtype=np.float32)
    raw = np.frombuffer(data, dtype=np.uint8, count=stride * count).reshape(count, stride)[:, c.offset : c.offset + c.size]
    raw = np.ascontiguousarray(raw)
    t = c.type
    if t in (2, 5, 6, 7, 4):
        return raw.view("<f4").astype(np.float32)
    if t in (0, 1, 3):
        return raw.view("<f2").astype(np.float32)
    if t in (8, 9):
        if c.semantic == "blendindices" or t == 8:
            return raw.copy()  # uint8 (n, 4)
        return raw.astype(np.float32) / 255.0
    if t == 10:  # dec3n: signed 10:10:10:2
        w = raw.view("<u4")[:, 0]
        out = np.empty((count, 4), dtype=np.float32)
        for i, s in enumerate((0, 10, 20)):
            v = ((w >> s) & 0x3FF).astype(np.int32)
            v = np.where(v >= 512, v - 1024, v)
            out[:, i] = np.maximum(v / 511.0, -1.0)
        out[:, 3] = ((w >> 30) & 3).astype(np.float32)
        return out
    raise ResourceError(f"unsupported vertex component type {t} ({c.semantic})")


def read_vertex_declaration(rr: ResourceReader, p: int) -> VertexDeclaration:
    flags, stride, _u6, count, types = rr.unpack("<IHBBQ", p)
    comps: list[VertexComponent] = []
    off = 0
    for i in range(16):
        if not (flags >> i) & 1:
            continue
        t = (types >> (4 * i)) & 0xF
        ct = COMPONENT_TYPES.get(t)
        if ct is None:
            raise ResourceError(f"unknown vertex component type {t} for {SEMANTICS[i]} (types 0x{types:016X})")
        comps.append(VertexComponent(i, t, off, ct[1]))
        off += ct[1]
    if off != stride:
        raise ResourceError(f"vertex declaration stride {stride} != component sum {off} (flags 0x{flags:X} types 0x{types:016X})")
    if count != len(comps):
        raise ResourceError(f"vertex declaration count {count} != {len(comps)} set flags")
    return VertexDeclaration(flags, stride, count, types, comps)


# ---------------------------------------------------------------------------
# readers


def read_shader(rr: ResourceReader, p: int, embedded: dict[int, str]) -> Shader:
    pp, name_h, _pad, pcount, bucket, _u12, _psize, _pdsize, file_h = rr.unpack("<QIIBBHHHI", p)
    (bmask,) = rr.unpack("<I", p + 0x20)
    sh = Shader(name_h, file_h, bucket, bucket_mask=bmask)
    if pcount == 0:
        return sh
    raw = rr.array(pp, np.dtype([("type", "u1"), ("reg", "u1"), ("u2", "<u2"), ("u4", "<u4"), ("ptr", "<u8")]), pcount)
    data_vec4 = int(sum(int(t) for t in raw["type"]))
    hashes = rr.array(pp + 16 * pcount + 16 * data_vec4, "<u4", pcount)
    for i in range(pcount):
        t, reg, ptr = int(raw["type"][i]), int(raw["reg"][i]), int(raw["ptr"][i])
        sp = ShaderParam(int(hashes[i]), t, reg)
        if t == 0:
            if ptr:
                sp.texture = read_texture_name(rr, ptr)
                sp.texture_embedded = ptr in embedded
        elif ptr:
            sp.values = rr.array(ptr, "<f4", 4 * t).reshape(t, 4).copy()
        sh.params.append(sp)
    return sh


def read_shader_group(rr: ResourceReader, p: int) -> tuple[list[Shader], TextureDictionary | None]:
    txd_p, sp, sc, _scap = rr.unpack("<QQHH", p + 0x08)
    txd = None
    embedded: dict[int, str] = {}
    if txd_p:
        txd = read_texture_dictionary(rr, txd_p)
        tp, tc, _ = rr.unpack("<QHH", txd_p + 0x30)
        for q, t in zip([int(x) for x in rr.array(tp, "<u8", tc) if int(x)], txd.textures):
            embedded[q] = t.name
    shaders = [read_shader(rr, int(q), embedded) for q in (rr.array(sp, "<u8", sc) if sc else [])]
    return shaders, txd


def read_index_buffer(rr: ResourceReader, p: int, expected: int) -> np.ndarray:
    count, _pad, ip = rr.unpack("<IIQ", p + 0x08)
    if count != expected:
        raise ResourceError(f"index buffer has {count} indices, geometry says {expected}")
    return rr.array(ip, "<u2", count).copy() if count else np.zeros(0, dtype=np.uint16)


def read_geometry(rr: ResourceReader, p: int, shader_index: int) -> Geometry:
    (vbp,) = rr.unpack("<Q", p + 0x18)
    (ibp,) = rr.unpack("<Q", p + 0x38)
    icount, tcount, vcount16, prim = rr.unpack("<IIHH", p + 0x58)
    bip, gstride, bcount = rr.unpack("<QHH", p + 0x68)
    if vbp == 0 or ibp == 0:
        raise ResourceError("geometry without vertex or index buffer")
    vstride, _vflags, _pad, vdp, vcount, _pad2, vdp2, _pad3, declp = rr.unpack("<HHIQIIQQQ", vbp + 0x08)
    if vdp == 0:
        vdp = vdp2
    decl = read_vertex_declaration(rr, declp)
    if decl.stride != vstride:
        raise ResourceError(f"vertex buffer stride {vstride} != declaration stride {decl.stride}")
    if gstride and gstride != vstride:
        raise ResourceError(f"geometry stride {gstride} != vertex buffer stride {vstride}")
    if vcount16 != (vcount & 0xFFFF):
        raise ResourceError(f"geometry vertex count {vcount16} != vertex buffer count {vcount}")
    if prim != 3:
        raise ResourceError(f"primitive type {prim} (expected 3 = triangle list)")
    if icount != 3 * tcount:
        raise ResourceError(f"index count {icount} != 3 x {tcount} triangles")
    vdata = rr.bytes_at(vdp, vstride * vcount) if vcount else b""
    idx = read_index_buffer(rr, ibp, icount)
    bones = [int(x) for x in rr.array(bip, "<u2", bcount)] if bip and bcount else []
    return Geometry(shader_index, vcount, icount, prim, decl, vdata, idx, bones)


def read_model(rr: ResourceReader, p: int) -> Model:
    gp, gc, _gcap, _pad, bp, smp, skel, rm, flags, gc3 = rr.unpack("<QHHIQQIBBH", p + 0x08)
    gptrs = [int(x) for x in rr.array(gp, "<u8", gc)] if gc else []
    smap = [int(x) for x in rr.array(smp, "<u2", gc)] if gc and smp else [0] * gc
    nb = gc + 1 if gc > 1 else gc
    bounds = []
    if bp and nb:
        b = rr.array(bp, "<f4", 8 * nb).reshape(nb, 8)
        bounds = [(tuple(map(float, r[0:3])), tuple(map(float, r[4:7]))) for r in b]
    geoms = []
    for q, si in zip(gptrs, smap):
        if q == 0:
            raise ResourceError("null geometry pointer")
        geoms.append(read_geometry(rr, q, si))
    return Model(geoms, bounds, rm, flags, bool((skel >> 8) & 0xFF), (skel >> 24) & 0xFF)


def read_models(rr: ResourceReader, list_p: int) -> list[Model]:
    if list_p == 0:
        return []
    lr = rr.list_ref(list_p)
    out = []
    for q in rr.pointer_list(lr):
        if q == 0:
            raise ResourceError("null model pointer")
        out.append(read_model(rr, q))
    return out


def read_skeleton(rr: ResourceReader, p: int) -> Skeleton:
    (bones_p,) = rr.unpack("<Q", p + 0x20)
    (bcount,) = rr.unpack("<H", p + 0x5E)
    bones = []
    for i in range(bcount):
        q = bones_p + i * 0x50
        rot = rr.unpack("<4f", q)
        tr = rr.unpack("<3f", q + 0x10)
        sc = rr.unpack("<3f", q + 0x20)
        _sib, parent = rr.unpack("<hh", q + 0x30)
        (name_p,) = rr.unpack("<Q", q + 0x38)
        flags, index, tag = rr.unpack("<HhH", q + 0x40)
        bones.append(Bone(rr.string(name_p) if name_p else "", tag, index, parent, flags, rot, tr, sc))
    # 0x28: inverse bind matrices, 4x4 row-vector form (translation in the
    # last row; its w is not 1 in the files)
    (inv_p,) = rr.unpack("<Q", p + 0x28)
    inv = None
    if inv_p and bcount:
        raw = rr.array(inv_p, "<f4", 16 * bcount).reshape(bcount, 4, 4).astype(np.float64)
        inv = np.transpose(raw, (0, 2, 1)).copy()
        inv[:, 3, :] = (0.0, 0.0, 0.0, 1.0)
    return Skeleton(bones, inverse_bind=inv)


def read_drawable_base(rr: ResourceReader, p: int, name: str = "",
                       shared_shaders: list[Shader] | None = None,
                       shared_skeleton: "Skeleton | None" = None) -> Drawable:
    """``shared_shaders``/``shared_skeleton``: used when the drawable has no
    shader group/skeleton of its own (the extra drawables of a fragment share
    the main drawable's)."""
    sgp, skp = rr.unpack("<QQ", p + 0x10)
    c = rr.unpack("<4f", p + 0x20)
    bmin = rr.unpack("<3f", p + 0x30)
    bmax = rr.unpack("<3f", p + 0x40)
    lodp = rr.unpack("<4Q", p + 0x50)
    dists = rr.unpack("<4f", p + 0x70)
    masks = rr.unpack("<4I", p + 0x80)
    shaders, txd = read_shader_group(rr, sgp) if sgp else (list(shared_shaders or []), None)
    lods = {}
    for ln, lp in zip(LOD_NAMES, lodp):
        ms = read_models(rr, lp)
        if ms:
            lods[ln] = ms
    for ms in lods.values():
        for m in ms:
            for g in m.geometries:
                if g.shader_index >= len(shaders):
                    raise ResourceError(f"geometry shader index {g.shader_index} >= {len(shaders)} shaders")
    skel = read_skeleton(rr, skp) if skp else shared_skeleton
    return Drawable(name, shaders, lods, dists, masks, c[:3], c[3], bmin, bmax, txd, skel, joaat(name) if name else 0)


def read_drawable(rr: ResourceReader, p: int = ROOT, version: int = 165) -> Drawable:
    """Version 165 has a name pointer at 0xA8. In version 164 (13 old
    destruction drawables) that field is a small integer, not a pointer."""
    name = ""
    if version >= 165:
        (np_,) = rr.unpack("<Q", p + 0xA8)
        name = rr.string(np_) if np_ else ""
    d = read_drawable_base(rr, p, name.split(".", 1)[0])  # "name.#dr" -> "name"
    if version >= 165:
        d.lights = read_lights(rr, p + 0xB0)
    return d


# ---------------------------------------------------------------------------
# light attributes (CLightAttr): the lights a drawable carries (street lamps,
# window lights, neon). Same fields as the meta CLightAttrDef of YTYP/YMAP
# light extensions. Layout from CodeWalker's public ``LightAttributes``
# (behaviour only), checked on the install (FORMATS.md, "Lights").

LIGHT_ATTR_SIZE = 0xA8
LIGHT_POINT, LIGHT_SPOT, LIGHT_CAPSULE = 1, 2, 4


@dataclass
class LightAttr:
    position: tuple[float, float, float]
    colour: tuple[int, int, int]  # sRGB bytes
    flashiness: int
    intensity: float
    flags: int
    bone_id: int
    light_type: int  # 1 point, 2 spot, 4 capsule
    group_id: int
    time_flags: int  # bit h = on at hour h (24 bits)
    falloff: float  # range (m)
    falloff_exponent: float
    culling_plane: tuple[float, float, float, float]
    shadow_blur: int
    volume_intensity: float
    volume_size_scale: float
    volume_outer_colour: tuple[int, int, int]
    light_hash: int
    volume_outer_intensity: float
    corona_size: float
    volume_outer_exponent: float
    light_fade_distance: int
    shadow_fade_distance: int
    specular_fade_distance: int
    volumetric_fade_distance: int
    shadow_near_clip: float
    corona_intensity: float
    corona_z_bias: float
    direction: tuple[float, float, float]
    tangent: tuple[float, float, float]
    cone_inner: float  # degrees
    cone_outer: float  # degrees
    extent: tuple[float, float, float]
    projected_texture: int


def parse_light_attr(b: bytes | memoryview, off: int = 0) -> LightAttr:
    """One CLightAttr (0xA8 bytes):
    0x08 vec3 position, 0x18 u8 r g b flashiness, 0x1C f32 intensity,
    0x20 u32 flags, 0x24 u16 bone id, 0x26 u8 type, 0x27 u8 group,
    0x28 u32 time flags, 0x2C f32 falloff, 0x30 f32 falloff exponent,
    0x34 vec4 culling plane, 0x44 u8 shadow blur, 0x4C f32 volume intensity,
    0x50 f32 volume size scale, 0x54 u8 x3 volume outer colour, 0x57 u8 light
    hash, 0x58 f32 volume outer intensity, 0x5C f32 corona size, 0x60 f32
    volume outer exponent, 0x64 u8 x4 light/shadow/specular/volumetric fade
    distances, 0x68 f32 shadow near clip, 0x6C f32 corona intensity, 0x70 f32
    corona z bias, 0x74 vec3 direction, 0x80 vec3 tangent, 0x8C f32 cone
    inner, 0x90 f32 cone outer (degrees), 0x94 vec3 extent, 0xA0 u32
    projected texture hash."""
    u = struct.Struct("<3fI4BfIHBBIff4fB3xIff3BBfff4Bfff3f3fff3fI")
    v = u.unpack_from(b, off + 0x08)
    i = iter(v)
    pos = (next(i), next(i), next(i))
    next(i)  # 0x14 unused
    r, g, bb, fl = next(i), next(i), next(i), next(i)
    inten, flags, bone, typ, grp, tf, fo, fe = (next(i) for _ in range(8))
    plane = tuple(next(i) for _ in range(4))
    sblur, _unk48, vint, vss = next(i), next(i), next(i), next(i)
    vr, vg, vb, lh = next(i), next(i), next(i), next(i)
    voi, csz, voe = next(i), next(i), next(i)
    lfd, sfd, spfd, vfd = next(i), next(i), next(i), next(i)
    snc, cint, czb = next(i), next(i), next(i)
    d = (next(i), next(i), next(i))
    t = (next(i), next(i), next(i))
    ci, co = next(i), next(i)
    ext = (next(i), next(i), next(i))
    ptex = next(i)
    return LightAttr(pos, (r, g, bb), fl, inten, flags, bone, typ, grp, tf, fo, fe, plane, sblur, vint, vss,
                     (vr, vg, vb), lh, voi, csz, voe, lfd, sfd, spfd, vfd, snc, cint, czb, d, t, ci, co, ext, ptex)


def light_local_position(d: "Drawable", la: LightAttr) -> np.ndarray:
    """Light position in the drawable's frame: CLightAttr positions are
    relative to the bone whose tag is ``bone_id`` (tag 0 / unknown = root)."""
    p = np.array([*la.position, 1.0])
    if d.skeleton is not None and la.bone_id:
        for b in d.skeleton.bones:
            if b.tag == la.bone_id:
                return (d.skeleton.absolute()[b.index] @ p)[:3]
    return p[:3]


def read_lights(rr: ResourceReader, p_array: int) -> list[LightAttr]:
    """atArray<CLightAttr> (u64 pointer, u16 count, u16 capacity) at ``p_array``."""
    lp, lc, _cap = rr.unpack("<QHH", p_array)
    if not lp or not lc or lc > 4096 or not rr.valid(lp, lc * LIGHT_ATTR_SIZE):
        return []
    raw = rr.bytes_at(lp, lc * LIGHT_ATTR_SIZE)
    return [parse_light_attr(raw, k * LIGHT_ATTR_SIZE) for k in range(lc)]


def _check_version(res: Resource, ok: tuple[int, ...], kind: str) -> None:
    if res.version not in ok:
        raise ResourceError(f"{kind} resource version {res.version}, expected {ok}")


def parse_ydr(res: Resource) -> Drawable:
    _check_version(res, (165, 164), "YDR")
    d = read_drawable(ResourceReader.of(res), ROOT, res.version)
    if not d.name:
        d.name = res.name.rsplit(".", 1)[0]
    d.name_hash = joaat(res.name.rsplit(".", 1)[0])
    return d


def parse_ydd(res: Resource) -> DrawableDictionary:
    _check_version(res, (165, 164), "YDD")
    rr = ResourceReader.of(res)
    hp, hc, _ = rr.unpack("<QHH", ROOT + 0x20)
    dp, dc, _ = rr.unpack("<QHH", ROOT + 0x30)
    if hc != dc:
        raise ResourceError(f"YDD: {hc} hashes for {dc} drawables")
    hashes = [int(x) for x in rr.array(hp, "<u4", hc)] if hc else []
    ds = []
    for h, q in zip(hashes, (rr.array(dp, "<u8", dc) if dc else [])):
        q = int(q)
        if q == 0:
            raise ResourceError("null drawable in dictionary")
        d = read_drawable(rr, q)
        d.name_hash = h
        ds.append(d)
    return DrawableDictionary(ds, hashes)


@dataclass
class VerletCloth:
    """Simulation data of an environment cloth (EnvironmentCloth +0x28 ->
    cloth controller, +0x20 -> verlet cloth): rest positions (+0x80 atArray of
    vec4), the number of pinned vertices (+0xE8 u16; the first ones), and
    edges (+0x110 atArray of 16 bytes: u16 v0, u16 v1, f32 rest length^2,
    f32 weight, f32 compression). Checked on cs1_05_festival_banners02a: the
    rest positions equal the cloth drawable's vertices (max 1.2 mm), the 74
    pinned ones are the rope, and every edge's rest length^2 equals the
    squared distance of its vertices."""

    positions: np.ndarray  # (n, 3)
    pinned: int
    edges: np.ndarray  # (m, 2) int
    rest2: np.ndarray  # (m,)
    weight: np.ndarray  # (m,)


def read_verlet_cloth(rr: ResourceReader, env: int) -> VerletCloth | None:
    (ctrl,) = rr.unpack("<Q", env + 0x28)
    if not ctrl:
        return None
    (vp,) = rr.unpack("<Q", ctrl + 0x20)
    if not vp:
        return None
    pp, pc, _ = rr.unpack("<QHH", vp + 0x80)
    (pinned,) = rr.unpack("<H", vp + 0xE8)
    ep, ec, _ = rr.unpack("<QHH", vp + 0x110)
    if not pp or not pc or not ep or not ec or pinned > pc:
        return None
    pos = np.asarray(rr.array(pp, "<f4", pc * 4), dtype=np.float64).reshape(-1, 4)[:, :3]
    raw = np.frombuffer(rr.bytes_at(ep, ec * 16), dtype=np.dtype([("a", "<u2"), ("b", "<u2"), ("r2", "<f4"), ("w", "<f4"), ("c", "<f4")]))
    if raw["a"].max() >= pc or raw["b"].max() >= pc:
        raise ValueError("verlet edge index out of range")
    return VerletCloth(pos, int(pinned), np.stack([raw["a"], raw["b"]], 1).astype(np.int64),
                       raw["r2"].astype(np.float64), raw["w"].astype(np.float64))


def parse_yft(res: Resource) -> Fragment:
    _check_version(res, (162, 160), "YFT")
    rr = ResourceReader.of(res)
    c = rr.unpack("<4f", ROOT + 0x20)
    dp, dap, danp, dacount = rr.unpack("<QQQI", ROOT + 0x30)
    (np_,) = rr.unpack("<Q", ROOT + 0x58)
    name = rr.string(np_) if np_ else res.name.rsplit(".", 1)[0]
    name = name.rsplit("/", 1)[-1].split(".", 1)[0]  # "pack:/prop_x" -> "prop_x"
    d = read_drawable_base(rr, dp, name) if dp else None
    if d is not None:
        d.name_hash = joaat(res.name.rsplit(".", 1)[0])
    extra, extra_names = [], []
    if dap and dacount:
        for i, q in enumerate(rr.array(dap, "<u8", dacount)):
            q = int(q)
            if q:
                extra.append(read_drawable_base(rr, q, shared_shaders=d.shaders if d else None,
                                                shared_skeleton=d.skeleton if d else None))
        if danp:
            extra_names = [rr.string(int(q)) if q else "" for q in rr.array(danp, "<u8", dacount)]
    # Environment cloth (fragType 0x60: pointer list of EnvironmentCloth; the
    # cloth's drawable at +0x18), e.g. the fabric of parasols and awnings.
    # Its vertices are already in the fragment's frame (bind pose), so it is
    # read without the skeleton.
    cloths = []
    cp, cc, _ccap = rr.unpack("<QHH", ROOT + 0x60)
    if cp and 0 < cc < 64:
        for q in rr.array(cp, "<u8", cc):
            q = int(q)
            if not q:
                continue
            (cdp,) = rr.unpack("<Q", q + 0x18)
            if cdp:
                try:
                    cd = read_drawable_base(rr, cdp, name + "_cloth", shared_shaders=d.shaders if d else None)
                except ResourceError:
                    continue
                try:
                    cd.cloth = read_verlet_cloth(rr, q)
                except (ResourceError, ValueError):
                    cd.cloth = None
                cloths.append(cd)
    # fragType 0x110: atArray<CLightAttr> (the lamp of a breakable street light)
    if d is not None:
        d.lights = read_lights(rr, ROOT + 0x110)
    return Fragment(name, d, extra, extra_names, c[:3], c[3], cloths=cloths)


# ---------------------------------------------------------------------------
# sanity checks


@dataclass
class CheckResult:
    errors: list[str] = field(default_factory=list)
    notes: list[str] = field(default_factory=list)  # tolerated quirks of the game data
    # (rule, lod, overhang in metres) for every LOD accepted by a box rule, so
    # the survey can report the measured distribution of each rule
    measures: list[tuple[str, str, float]] = field(default_factory=list)


# The only LODs in the install that no box rule explains, examined one by one
# (FORMATS.md, "Drawable boxes"). In each, the drawable box and the YTYP
# archetype box agree with each other (or the second does not exist) and the
# per-geometry AABBs hold, so the decoded mesh is what the file stores: the
# mesh sticks out of both declared boxes. (name hash, lod) -> measurement.
KNOWN_BOX_OUTLIERS: dict[tuple[int, str], str] = {
    (0xC2033E67, "high"): "prop_broken_cboard_p1: geometry 0 (shader normal) reaches z -0.163..0.206; "
                          "drawable and archetype boxes are both z -0.032..0.166",
    (0x4C73B157, "low"): "prop_plant_base_03: the 5-vertex trees_lod billboard is up to 0.57 m larger "
                         "than the plant's box (high/med fit)",
    (0x5F3A1783, "high"): "po1_06_build078_ov: decal geometry 2 (156 vertices) spans +-20.6 x +-24.0 m "
                          "around the origin, outside box y -18.0..0.26 and archetype y -11.1..23.0",
    (0x48D82D9E, "high"): "ch1_03_slodbase_nocrunch_1_children[0x48D82D9E]: single geometry 0.84 m (y) and "
                          "0.27 m (x) outside drawable box == archetype box",
}

SKIN_WEIGHT_TOL = 0.02  # |sum of blend weights - 1|
BIND_TOL = 1e-3  # |inverse bind * bind-pose absolute - I|
PED_FRAME_BONE = "SKEL_Spine_Root"


def verify_skin(d: Drawable, sk: "Skeleton") -> tuple[list[str], float]:
    """Checks the skinning data of ``d`` against skeleton ``sk``.

    * every skinned vertex's blend weights sum to 1 (within 0.02); meshes
      with a cloth shader are skipped (their blend channels hold cloth data),
    * every blend index maps (through the geometry's bone-id table) to a bone
      of ``sk``,
    * ``sk``'s inverse bind matrices times its bind-pose absolute transforms
      are the identity, i.e. skinning in the bind pose leaves the stored
      positions unchanged (so the stored positions are the final ones).

    Returns (errors, largest distance from a vertex to the nearest bone it is
    weighted to).
    """
    errs: list[str] = []
    be = sk.bind_error()
    if be is not None and be > BIND_TOL:
        errs.append(f"inverse bind matrices disagree with the bind pose by {be:.4f}")
    A = np.array([a[:3, 3] for a in sk.absolute()])
    far = 0.0
    nb = len(sk.bones)
    for lod, models in d.lods.items():
        for m in models:
            if not m.has_skin:
                continue
            for g in m.geometries:
                w = g.attribute("blendweights")
                bi = g.attribute("blendindices")
                if w is None or bi is None or not g.vertex_count:
                    continue
                sh = d.shaders[g.shader_index].name if g.shader_index < len(d.shaders) else ""
                if "cloth" in sh:
                    # cloth-simulated meshes (ped_cloth, vehicle_cloth...) use the
                    # blend channels for cloth mapping data, not skin weights:
                    # three slots sum to 1, the fourth slot and index 255 differ.
                    continue
                s = w[:, :4].sum(1)
                if np.any(np.abs(s - 1) > SKIN_WEIGHT_TOL):
                    errs.append(f"blend weights do not sum to 1 ({lod}): {float(s.min()):.3f}..{float(s.max()):.3f}")
                ids = np.array(g.bone_ids if g.bone_ids else range(nb), dtype=np.int64)
                bii = bi[:, :4].astype(np.int64)
                used = w[:, :4] > 0.004
                if np.any(bii[used] >= len(ids)):
                    errs.append(f"blend index beyond the geometry's {len(ids)} bone ids ({lod})")
                    continue
                bones = ids[bii]
                if np.any(bones[used] >= nb):
                    errs.append(f"bone id beyond the skeleton's {nb} bones ({lod})")
                    continue
                p = g.positions.astype(np.float64)
                dist = np.linalg.norm(p[:, None, :] - A[np.minimum(bones, nb - 1)], axis=2)
                dist[~used] = np.inf
                far = max(far, float(np.min(dist, 1)[np.isfinite(np.min(dist, 1))].max(initial=0.0)))
    return errs, far


def check_drawable(d: Drawable, eps: float = 0.05, alt_box=None, owner: "Skeleton | None" = None) -> CheckResult:
    """Sanity checks on decoded geometry.

    Errors (decoding problems or broken data):

    * non-finite positions, indices >= vertex count;
    * vertices outside their geometry's own declared AABB (``grmModel``
      bounds); no tolerance beyond ``eps``;
    * skinning data inconsistent with the skeleton (``verify_skin``);
    * a visible LOD outside the drawable's declared box that no rule below
      explains.

    The drawable box is checked per LOD over the models drawn in the main
    pass. Rules that explain a LOD outside it (each recorded as a note and a
    measurement):

    1. ``archetype``: inside ``alt_box`` (the YTYP archetype's box).
    2. ``translated``: the LOD's extent fits inside the box's size (SLOD
       children, vehicle mod parts placed by the vehicle).
    3. ``geometry-subset``: the box has the size (within 2.5 cm on all three
       axes) of a proper subset of the LOD's geometries (vehicle mod wings:
       the box is the painted plate, the struts stick out; bull bars: the box
       is one bar, placed where the vehicle attaches it).
    4. ``z-rotated``: the extent with X and Y swapped fits the box's size
       (a 90-degree turn about Z: ladders, signs, the plant cards in
       ``plantsmgr``, yacht interior pieces).
       ``z-rotated-angle``: the same for any heading: the X/Y extent turned
       by some angle about Z equals the box's X/Y size within 2 cm (two
       equations for one unknown; map pieces of rotated placements such as
       yachts keep their box in the placement's frame).
    5. ``raw-frame``: as 1/2 but without the model's own bone transform
       (single-bone fragments: the box ignores that bone).
    6. ``ped-frame``: rigid parts of a ped (``owner`` = the ped's skeleton):
       rotated by the bind rotation of ``SKEL_Spine_Root`` the extent has the
       box's size (within 1 cm); the box sits at the prop's anchor.
    7. ``skinned``: the LOD is skinned and ``verify_skin`` passed against the
       drawable's or the owner's skeleton: the stored positions are then the
       final bind-pose positions, so the box is not a bound of them (its
       overhang is measured and reported, not hidden).

    8. ``sphere``: every vertex lies inside the drawable's declared bounding
       sphere (centre 0x20, radius 0x2C), the other declared bound.
    9. ``sphere-translated``: the LOD fits a sphere of the declared radius
       around its own centre (the sphere, like the box, is in another frame).

    10. ``documented-outlier``: the four LODs in ``KNOWN_BOX_OUTLIERS``.

    Also tolerated: shadow/proxy models (render mask bit 0 clear) and the
    empty sentinel box (+1e8 .. -1e8). ``eps`` is in metres, plus 1e-4 of
    the box magnitude.
    """
    r = CheckResult()
    bmin = np.array(d.bb_min, dtype=np.float64)
    bmax = np.array(d.bb_max, dtype=np.float64)
    box_ok = bool(np.all(np.isfinite(bmin)) and np.all(np.isfinite(bmax)) and np.all(bmax >= bmin))
    if not box_ok and d.lods and np.all(bmin >= 1e7) and np.all(bmax <= -1e7):
        r.notes.append("drawable bbox is the empty sentinel (+1e8 .. -1e8)")
    elif not box_ok and d.lods:
        r.errors.append(f"bad drawable bounding box\n{tuple(bmin)} {tuple(bmax)}")
    slack = eps + (1e-4 * float(np.max(np.abs(np.concatenate([bmin, bmax])))) if box_ok else 0.0)
    # (lod, drawn in the main pass) -> [union in drawable frame, union of raw positions, skinned?]
    lod_union: dict[tuple[str, bool], list] = {}
    inf = np.full(3, np.inf)
    for lod, models in d.lods.items():
        for mi, m in enumerate(models):
            n = len(m.geometries)
            key = (lod, m.is_visible)
            u = lod_union.setdefault(key, [inf.copy(), -inf, inf.copy(), -inf, False, [], []])
            xf = d.model_transform(m)
            for gi, g in enumerate(m.geometries):
                where = f"{lod}[{mi}].geom[{gi}]"
                if g.vertex_count == 0:
                    continue
                pos = g.positions.astype(np.float64)
                if not np.all(np.isfinite(pos)):
                    r.errors.append(f"non-finite vertex positions\n{where}")
                    continue
                if g.index_count and int(g.indices.max()) >= g.vertex_count:
                    r.errors.append(f"index out of range\n{where}: {int(g.indices.max())} >= {g.vertex_count}")
                lo, hi = pos.min(0), pos.max(0)
                u[2] = np.minimum(u[2], lo)
                u[3] = np.maximum(u[3], hi)
                u[5].append(pos)
                if xf is not None:  # bone-bound piece: drawable frame
                    wp = pos @ xf[:3, :3].T + xf[:3, 3]
                    glo, ghi = wp.min(0), wp.max(0)
                else:
                    glo, ghi = lo, hi
                u[0] = np.minimum(u[0], glo)
                u[1] = np.maximum(u[1], ghi)
                u[6].append((glo, ghi))
                u[4] = u[4] or m.has_skin
                gb = m.bounds[gi + 1] if len(m.bounds) == n + 1 and n > 1 else (m.bounds[gi] if gi < len(m.bounds) else None)
                if gb is not None:
                    gmin, gmax = np.array(gb[0]), np.array(gb[1])
                    gs = eps + 1e-4 * float(np.max(np.abs(np.concatenate([gmin, gmax]))))
                    if np.any(lo < gmin - gs) or np.any(hi > gmax + gs):
                        r.errors.append(f"vertices outside geometry AABB\n{where}: [{_v(lo)}..{_v(hi)}] vs [{_v(gmin)}..{_v(gmax)}]")
    skin_sk = d.skeleton if d.skeleton is not None and len(d.skeleton.bones) > 1 else owner
    skin_ok = None
    if any(m.has_skin for ms in d.lods.values() for m in ms) and skin_sk is not None:
        serrs, far = verify_skin(d, skin_sk)
        r.measures.append(("skin-bone-distance", "all", far))
        r.errors.extend(f"skinning check failed\n{e}" for e in serrs)
        skin_ok = not serrs
    if not box_ok:
        return r

    def inside(lo, hi, a0, a1, sl) -> bool:
        return bool(np.all(lo >= a0 - sl) and np.all(hi <= a1 + sl))

    def fits(lo, hi) -> bool:
        return bool(np.all((hi - lo) <= (bmax - bmin) + slack))

    def subset_box(gboxes) -> bool:
        """The box has the size (within 2.5 cm, three equations) of the
        union of a proper subset of the LOD's geometries: the geometries
        inside it, or any 1..3 of them (translation allowed)."""
        bs = bmax - bmin
        cands = [[i for i, (a, b) in enumerate(gboxes) if inside(a, b, bmin, bmax, slack)]]
        if len(gboxes) <= 16:
            for k in (1, 2, 3):
                cands.extend(list(c) for c in itertools.combinations(range(len(gboxes)), k))
        for c in cands:
            if not c or len(c) == len(gboxes):
                continue
            ulo = np.min([gboxes[i][0] for i in c], 0)
            uhi = np.max([gboxes[i][1] for i in c], 0)
            if np.all(np.abs((uhi - ulo) - bs) <= 0.025):
                return True
        return False

    def z_angle(pts, lo, hi) -> float | None:
        """Heading (degrees) about Z for which the LOD's X/Y extent equals
        the box's X/Y size within 2 cm (two equations, one unknown), with the
        Z extent fitting; None if there is none. Map pieces of rotated
        placements (yachts, angled road pieces) keep their box in the
        placement's frame."""
        if hi[2] - lo[2] > bmax[2] - bmin[2] + slack or not pts:
            return None
        xy = np.concatenate(pts)[:, :2]
        if len(xy) > 4096:
            xy = xy[np.unique(np.concatenate([np.argsort(xy @ np.array([np.cos(a), np.sin(a)]))[[0, -1]]
                                              for a in np.linspace(0, np.pi, 360, endpoint=False)]))]
        ang = np.radians(np.arange(0.0, 180.0, 0.25))
        c, sn = np.cos(ang), np.sin(ang)
        px = xy[:, :1] * c - xy[:, 1:] * sn
        py = xy[:, :1] * sn + xy[:, 1:] * c
        err = np.maximum(np.abs(px.max(0) - px.min(0) - (bmax[0] - bmin[0])),
                         np.abs(py.max(0) - py.min(0) - (bmax[1] - bmin[1])))
        k = int(np.argmin(err))
        return float(np.degrees(ang[k])) if err[k] <= 0.02 else None

    def overhang(lo, hi) -> float:
        return float(np.max(np.maximum(bmin - lo, hi - bmax)))

    amin = amax = None
    aslack = 0.0
    if alt_box is not None:
        amin = np.array(alt_box[0], dtype=np.float64)
        amax = np.array(alt_box[1], dtype=np.float64)
        aslack = eps + 1e-4 * float(np.max(np.abs(np.concatenate([amin, amax]))))
    sc = np.array(d.bs_centre, dtype=np.float64)
    srad = float(d.bs_radius) if np.isfinite(d.bs_radius) else -1.0
    ped_rot = None
    if owner is not None:
        names = [b.name for b in owner.bones]
        if PED_FRAME_BONE in names:
            ped_rot = owner.absolute()[names.index(PED_FRAME_BONE)][:3, :3]
    for (lod, visible), (lo, hi, rlo, rhi, skinned, pts, gboxes) in lod_union.items():
        rboxes = [(q.min(0), q.max(0)) for q in pts]  # raw frame (no bone transforms)
        if not np.all(np.isfinite(lo)) or inside(lo, hi, bmin, bmax, slack):
            continue
        msg = f"{lod}{'' if visible else ' (proxy)'}: [{_v(lo)}..{_v(hi)}] vs [{_v(bmin)}..{_v(bmax)}]"
        if not visible:
            r.notes.append(f"shadow/proxy model (render mask bit 0 clear) outside drawable bbox\n{msg}")
            continue
        rule = None
        if amin is not None and inside(lo, hi, amin, amax, aslack):
            rule = "archetype"
        elif fits(lo, hi):
            rule = "translated"
        elif subset_box(gboxes) or subset_box(rboxes):
            rule = "geometry-subset"
        elif np.all((hi - lo)[[1, 0, 2]] <= (bmax - bmin) + slack):
            rule = "z-rotated"
        elif z_angle(pts, lo, hi) is not None:
            rule = "z-rotated-angle"
        elif not np.allclose(lo, rlo) and (inside(rlo, rhi, bmin, bmax, slack) or fits(rlo, rhi)):
            rule = "raw-frame"
        elif ped_rot is not None and not skinned:
            q = np.concatenate(pts) @ ped_rot.T
            if np.all(np.abs((q.max(0) - q.min(0)) - (bmax - bmin)) <= 0.01) or fits(q.min(0), q.max(0)):
                rule = "ped-frame"
        if rule is None and skinned and skin_ok:
            rule = "skinned"
        if rule is None and pts:
            allp = np.concatenate(pts)
            if float(np.linalg.norm(allp - sc, axis=1).max()) <= srad + slack:
                rule = "sphere"
            elif float(np.linalg.norm(allp - (lo + hi) / 2, axis=1).max()) <= srad + slack:
                rule = "sphere-translated"
        if rule is None and (d.name_hash, lod) in KNOWN_BOX_OUTLIERS:
            rule = "documented-outlier"
        if rule is None:
            r.errors.append(f"vertices outside drawable bounding box\n{msg}")
        else:
            r.notes.append(f"box rule {rule}\n{msg}")
            r.measures.append((rule, lod, overhang(lo, hi)))
    return r


def _v(a) -> str:
    return ",".join(f"{x:.3f}" for x in a)


# ---------------------------------------------------------------------------
# lights only (environment.py hdlights): the CLightAttr arrays of a resource
# without its geometry, for matching the island's LOD lights to their HD
# drawables' own lights


def _lights_with_skeleton(rr: ResourceReader, p_lights: int, p_drawable: int) -> list[tuple[np.ndarray, np.ndarray, LightAttr]]:
    """[(local position, local direction, light)] in the drawable's frame
    (bone-relative lights moved by their bone's bind pose)."""
    ls = read_lights(rr, p_lights)
    if not ls:
        return []
    absm = None
    tags: dict[int, int] = {}
    if any(la.bone_id for la in ls) and p_drawable:
        (skp,) = rr.unpack("<Q", p_drawable + 0x18)
        if skp:
            try:
                sk = read_skeleton(rr, skp)
                absm = sk.absolute()
                tags = {b.tag: b.index for b in sk.bones}
            except (ResourceError, ValueError, IndexError):
                absm = None
    out = []
    for la in ls:
        p = np.array([*la.position, 1.0])
        d = np.array(la.direction, np.float64)
        if absm is not None and la.bone_id and la.bone_id in tags:
            m = absm[tags[la.bone_id]]
            p = m @ p
            d = m[:3, :3] @ d
        out.append((p[:3], d, la))
    return out


def resource_lights(res: Resource, kind: str) -> dict[int, list[tuple[np.ndarray, np.ndarray, LightAttr]]]:
    """The lights of a YDR / YFT (key 0: its one drawable) or of every
    drawable of a YDD (key: the drawable's name hash). YDR v165 / YDD:
    rmcDrawable 0xB0; YFT: fragType 0x110 (the fragment's drawable at 0x30)."""
    rr = ResourceReader.of(res)
    if kind == "ydr":
        if res.version < 165:
            return {}
        return {0: _lights_with_skeleton(rr, ROOT + 0xB0, ROOT)}
    if kind == "yft":
        (dp,) = rr.unpack("<Q", ROOT + 0x30)
        return {0: _lights_with_skeleton(rr, ROOT + 0x110, dp)}
    if kind == "ydd":
        if res.version < 165:
            return {}
        hp, hc, _ = rr.unpack("<QHH", ROOT + 0x20)
        dp, dc, _ = rr.unpack("<QHH", ROOT + 0x30)
        if hc != dc or not hc:
            return {}
        out = {}
        for h, q in zip(rr.array(hp, "<u4", hc), rr.array(dp, "<u8", dc)):
            if int(q):
                out[int(h)] = _lights_with_skeleton(rr, int(q) + 0xB0, int(q))
        return out
    raise ValueError(kind)
