"""Weapon metadata (``weapons*.meta``: CWeaponInfoBlob, ``weaponcomponents*.meta``).

Read from the player's install by ``converter/weapons.py``. Field meanings: the
field names themselves (RAGE parser XML, the GTAMods wiki ``Weapons.meta`` page);
anything we interpret beyond a name is marked in FORMATS.md (Combat & police).

A ``CWeaponInfo`` keeps every scalar / vector field as written; the fields the
engine uses are lifted into ``Weapon`` (``weapon()``). ``CAmmoInfo`` and the
components' ``ClipSize`` complete them.
"""

from __future__ import annotations

import re
import xml.etree.ElementTree as ET
from dataclasses import dataclass, field
from typing import Any

from .vehmeta import _atof, _clean_xml, _scalar


def _parse_xml(data: bytes | str) -> ET.Element:
    text = data.decode("utf-8", "replace") if isinstance(data, (bytes, bytearray, memoryview)) else data
    body = _clean_xml(text)
    try:
        return ET.fromstring(body)
    except ET.ParseError:
        return ET.fromstring(re.sub(r"&(?!(amp|lt|gt|quot|apos|#\d+|#x[0-9a-fA-F]+);)", "&amp;", body))


def _value(e: ET.Element) -> Any:
    """One field: value="", x/y/z(/w), ref="", text, or a nested element (dict / list of Items)."""
    a = e.attrib
    kids = list(e)
    if "ref" in a and not kids:
        return {"ref": a["ref"]}
    if not kids:
        if "value" in a:
            return _scalar(a["value"])
        if "x" in a and "y" in a:
            return tuple(_atof(a[k]) for k in ("x", "y", "z", "w") if k in a)
        return (e.text or "").strip()
    if all(k.tag == "Item" for k in kids):
        return [_value(k) for k in kids]
    d: dict[str, Any] = {}
    if "type" in a:
        d["_type"] = a["type"]
    for k in kids:
        d[k.tag] = _value(k)
    return d


@dataclass
class MetaFile:
    infos: dict[str, dict] = field(default_factory=dict)       # Name -> fields (CWeaponInfo)
    ammo: dict[str, dict] = field(default_factory=dict)        # Name -> fields (CAmmoInfo*)
    other: dict[str, dict] = field(default_factory=dict)       # other info types (vehicle weapons ...)
    # SlotNavigateOrder: one list per Item (WeaponSlots -> Item: OrderNumber, Entry) as (order, slot), sorted
    navigate_order: list[list[tuple[float, str]]] = field(default_factory=list)


def parse_weapons_meta(data: bytes | str) -> MetaFile:
    """``CWeaponInfoBlob``: Infos -> Item -> Infos -> Item type=CWeaponInfo / CAmmoInfo* / ..."""
    root = _parse_xml(data)
    out = MetaFile()
    nav = root.find("SlotNavigateOrder")
    if nav is not None:
        for grp in nav.findall("Item"):
            ws = grp.find("WeaponSlots")
            rows = []
            for e in (ws.findall("Item") if ws is not None else []):
                o = e.find("OrderNumber")
                rows.append((float(o.attrib.get("value", "0")) if o is not None else 0.0, (e.findtext("Entry") or "").strip()))
            out.navigate_order.append(sorted(rows))
    for it in root.iter("Item"):
        t = it.attrib.get("type", "")
        if not t or it.find("Name") is None:
            continue
        name = (it.findtext("Name") or "").strip()
        rec = {"_type": t}
        for k in it:
            rec[k.tag] = _value(k)
        if t == "CWeaponInfo":
            out.infos[name] = rec
        elif t.startswith("CAmmo"):
            out.ammo[name] = rec
        else:
            out.other[name] = rec
    return out


def parse_components_meta(data: bytes | str) -> dict[str, dict]:
    """``CWeaponComponentInfoBlob``: Infos -> Item type=CWeaponComponent* (Name, Model, ClipSize ...)."""
    root = _parse_xml(data)
    out: dict[str, dict] = {}
    for it in root.iter("Item"):
        t = it.attrib.get("type", "")
        if not t.startswith("CWeaponComponent") or it.find("Name") is None:
            continue
        rec = {"_type": t}
        for k in it:
            rec[k.tag] = _value(k)
        out[(it.findtext("Name") or "").strip()] = rec
    return out


def _f(rec: dict, key: str, default: float = 0.0) -> float:
    v = rec.get(key)
    return float(v) if isinstance(v, (int, float)) else default


def weapon(info: dict, ammo: dict[str, dict], components: dict[str, dict]) -> dict:
    """The fields the engine uses (names as in the data; units as the data's)."""
    fx = info.get("Fx") or {}
    ammo_name = (info.get("AmmoInfo") or {}).get("ref", "") if isinstance(info.get("AmmoInfo"), dict) else ""
    am = ammo.get(ammo_name, {})
    clip = int(_f(info, "ClipSize", 0))
    # the default clip component (AttachPoints -> Components -> Default true) sets ClipSize when present
    comps = []
    for ap in info.get("AttachPoints") or []:
        if not isinstance(ap, dict):
            continue
        for c in ap.get("Components") or []:
            if isinstance(c, dict):
                comps.append({"name": c.get("Name", ""), "default": bool(c.get("Default", False)),
                              "attach_bone": ap.get("AttachBone", "")})
    for c in comps:
        ci = components.get(c["name"], {})
        if c["default"] and "ClipSize" in ci:
            clip = int(_f(ci, "ClipSize", clip))
    return {
        "name": info.get("Name", ""),
        "model": str(info.get("Model", "")).lower(),
        "audio": info.get("Audio", ""),
        "slot": info.get("Slot", ""),
        "group": info.get("Group", ""),
        "wheel_slot": info.get("WheelSlot", ""),     # the weapon wheel's segment (WHEEL_PISTOL ...)
        "human_name": info.get("HumanNameHash", ""),  # text label of the weapon's name (WT_PIST ...)
        "damage_type": info.get("DamageType", ""),
        "fire_type": info.get("FireType", ""),
        "flags": str(info.get("WeaponFlags", "")).split(),
        "ammo": ammo_name,
        "ammo_max": int(_f(am, "AmmoMax", 0)),
        "clip_size": clip,
        "damage": _f(info, "Damage"),
        "time_between_shots": _f(info, "TimeBetweenShots"),
        "bullets_in_batch": int(_f(info, "BulletsInBatch", 1)),
        "batch_spread": _f(info, "BatchSpread"),
        "accuracy_spread": _f(info, "AccuracySpread"),
        "recoil_accuracy_max": _f(info, "RecoilAccuracyMax"),
        "recoil_error_time": _f(info, "RecoilErrorTime"),
        "recoil_recovery_rate": _f(info, "RecoilRecoveryRate"),
        "recoil_shake_amplitude": _f(info, "RecoilShakeAmplitude"),
        "range": _f(info, "WeaponRange"),
        "damage_falloff": [_f(info, "DamageFallOffRangeMin"), _f(info, "DamageFallOffRangeMax"), _f(info, "DamageFallOffModifier", 1.0)],
        "headshot_modifier_player": _f(info, "HeadShotDamageModifierPlayer", 1.0),
        "hit_limbs_modifier": _f(info, "HitLimbsDamageModifier", 1.0),
        "force": _f(info, "Force"),
        "force_hit_ped": _f(info, "ForceHitPed"),
        "force_hit_vehicle": _f(info, "ForceHitVehicle"),
        "penetration": _f(info, "Penetration"),
        "speed": _f(info, "Speed"),
        "reload_time_sp": _f(info, "ReloadTimeSP", -1.0),
        "anim_reload_rate": _f(info, "AnimReloadRate", 1.0),
        "lock_on_range": _f(info, "LockOnRange"),
        "fx": {k: fx.get(k, "") for k in ("EffectGroup", "FlashFx", "FlashFxFP", "MuzzleSmokeFx", "ShellFx", "ShellFxFP", "TracerFx")},
        "flash": {"scale": _f(fx, "FlashFxScale", 1.0), "light": bool(fx.get("FlashFxLightEnabled", False)),
                  "rgb_min": list(fx.get("FlashFxLightRGBAMin") or ()), "rgb_max": list(fx.get("FlashFxLightRGBAMax") or ()),
                  "intensity": list(fx.get("FlashFxLightIntensityMinMax") or ()),
                  "range": list(fx.get("FlashFxLightRangeMinMax") or ()), "tracer_chance_sp": _f(fx, "TracerFxChanceSP")},
        "first_person": {k: list(info.get(k) or ()) for k in ("FirstPersonRNGOffset", "FirstPersonRNGRotationOffset",
                                                              "FirstPersonScopeOffset", "FirstPersonScopeAttachmentOffset")}
        # the first-person aim's fov down the iron sights / through a scope component (weapon_scope.gd: a magnified
        # scope's power is the normal view over FirstPersonScopeAttachmentFov); 0 when the weapon has none
        | {k: _f(info, k, 0.0) for k in ("FirstPersonScopeFov", "FirstPersonScopeAttachmentFov")},
        "components": comps,
        "hud": {k: _f(info, k) for k in ("HudDamage", "HudSpeed", "HudCapacity", "HudAccuracy", "HudRange")},
        "thrown": thrown(info, am),
    }


def thrown(info: dict, am: dict) -> dict:
    """A thrown weapon's projectile (its CAmmoThrownInfo and the weapon's throw fields); {} for other weapons."""
    if am.get("_type") != "CAmmoThrownInfo":
        return {}
    ex = am.get("Explosion") or {}
    light = {k: am.get(k) for k in ("LightBone", "LightIntensity", "LightRange", "LightFalloffExp", "LightFrequency",
                                    "LightPower", "LightFlickers", "LightOnlyActiveWhenStuck")}
    light["LightColour"] = list(am.get("LightColour") or ())
    return {
        "model": str(am.get("Model", "")).lower(),
        "ammo_flags": str(am.get("AmmoFlags", "")).split(),
        "projectile_flags": str(am.get("ProjectileFlags", "")).split(),
        "life_time": _f(am, "LifeTime", -1.0), "life_time_after_impact": _f(am, "LifeTimeAfterImpact"),
        "life_time_after_explosion": _f(am, "LifeTimeAfterExplosion"), "explosion_time": _f(am, "ExplosionTime"),
        "launch_speed": _f(am, "LaunchSpeed"), "damping": _f(am, "Damping"), "gravity_factor": _f(am, "GravityFactor", 1.0),
        "explosion": "EXP_TAG_" + str(ex.get("Default", "")) if ex.get("Default") not in (None, "", "DONTCARE") else "",
        "fuse_fx": am.get("FuseFx", ""), "fuse_fx_fp": am.get("FuseFxFP", ""), "trail_fx": am.get("TrailFx", ""),
        "primed_fx": am.get("PrimedFx", ""), "light": light,
        "vertical_launch_adjustment": _f(info, "VerticalLaunchAdjustment"),
        "drop_forward_velocity": _f(info, "DropForwardVelocity"), "projectile_force": _f(info, "ProjectileForce"),
    }
