"""Explosions: ``explosion.ymt`` (CExplosionInfoManager, PSO) and ``explosionfx.dat`` (the visual effects).

``x64/data/metadata/explosion.ymt`` (update.rpf) holds the base game's explosion tags as PSO. Its field
names are hashed with a hash we do not have, so the values are read by position, in the field order of the
XML copies the packs ship (``dlc_patch/*/common/data/explosion.meta``: name, damageAtCentre, damageAtEdge,
...). The order is checked on each record: ``vfxTagHashName`` (position 19) must be the joaat of an
``EXP_VFXTAG_*`` name, and records failing it are skipped. Fields past the XML's 30 are ignored.

``common/data/effects/explosionfx.dat`` is a whitespace table, one row per vfx tag: FX_NAME, FX_2_NAME,
FX_3_NAME, FX_LOD_NAME, FX_AIR_NAME, FX_AIR_2_NAME, FX_AIR_3_NAME, FX_AIR_LOD_NAME, SCALE, SCORCH DECALS, then
the fires: NUMBER min / max, RANGE min / max, BURN TIME min / max, BURN STRENGTH min / max, PEAK TIME min / max,
FUEL LEVEL, FUEL BURN RATE. These are the column headers of the file's own comment block. ``-`` means none.
"""

from __future__ import annotations

from typing import Any

from .hashes import joaat

FIELDS = ["name", "damageAtCentre", "damageAtEdge", "networkPlayerModifier", "networkPedModifier", "endRadius",
          "initSpeed", "decayFactor", "forceFactor", "fRagdollForceModifier", "fSelfForceModifier", "directedWidth",
          "directedLifeTime", "camShakeName", "camShake", "camShakeRollOffScaling", "shockingEventVisualRangeOverride",
          "shockingEventAudioRangeOverride", "minorExplosion", "vfxTagHashName", "fragDamage",
          "bAppliesContinuousDamage", "bPostProcessCollisionsWithNoForce", "bDamageVehicles", "bDamageObjects",
          "bOnlyAffectsLivePeds", "bIgnoreExplodingEntity", "bNoOcclusion", "explodeAttachEntityWhenFinished",
          "bCanSetPedOnFire"]
VFX_INDEX = FIELDS.index("vfxTagHashName")


def tags_from_values(records: list[list[Any]], vfx_names: list[str]) -> dict[str, dict]:
    """Explosion records (each the PSO values in order) -> {EXP_TAG_*: {field: value}}, with the vfx tag's name
    resolved from ``vfx_names`` (the explosionfx.dat rows). Records whose vfx hash is not a known tag are
    skipped (field order check)."""
    by_hash = {joaat(n): n for n in vfx_names}
    out: dict[str, dict] = {}
    for vals in records:
        if len(vals) < len(FIELDS):
            continue
        rec = dict(zip(FIELDS, vals[: len(FIELDS)]))
        h = rec["vfxTagHashName"]
        if not isinstance(h, int) or h not in by_hash:
            continue
        rec["vfxTagHashName"] = by_hash[h]
        out[str(rec["name"])] = rec
    return out


def parse_explosion_ymt(data: bytes, vfx_names: list[str]) -> dict[str, dict]:
    from .meta import Pso
    p = Pso(data)
    arr = p.array(list(p.root().values.values())[0])
    return tags_from_values([list(it.values.values()) for it in arr], vfx_names)


def parse_explosionfx(text: str) -> dict[str, dict]:
    def name(s: str) -> str:
        return "" if s == "-" else s

    out: dict[str, dict] = {}
    for line in text.splitlines():
        t = line.split()
        if not t or t[0].startswith("#") or len(t) < 11:
            continue
        nums = [float(x) for x in t[9:]]
        rec: dict[str, Any] = {
            "fx": [name(x) for x in t[1:4] if name(x)], "fx_lod": name(t[4]),
            "air": [name(x) for x in t[5:8] if name(x)], "air_lod": name(t[8]),
            "scale": nums[0], "scorch": int(nums[1]) if len(nums) > 1 else 0,
        }
        if len(nums) >= 14:
            f = nums[2:]
            rec["fires"] = {"number": f[0:2], "range": f[2:4], "burn_time": f[4:6], "burn_strength": f[6:8],
                            "peak_time": f[8:10], "fuel_level": f[10] if len(f) > 10 else 0.0,
                            "fuel_burn_rate": f[11] if len(f) > 11 else 0.0}
        out[t[0]] = rec
    return out
