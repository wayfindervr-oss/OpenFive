"""Cloud hats (step 2 round 9): the game's sky clouds.

Sources (the player's install, read-only):

* ``common.rpf/data/clouds.xml`` (``CloudHatManager``): the cloud hat
  fragments. Each ``mCloudHatFrags/Item`` has a name ("Cloudy 01", "Cirrus",
  ...), a position / rotation / scale (the dome's size in metres, e.g.
  1800 x 1800 x 1500), ``mLayers`` (drawables of ``levels/gta5/cloudhats/
  v_clouds.rpf``: ``mFilename``, transition times, a height trigger), the
  angular velocity of the dome, three UV velocities and animation modes (the
  shader's three texture layers) and ``mAnimBlendWeights``. Top level:
  ``mDesiredTransitionTimeSec``, ``mCamPositionScaler`` (how much of the camera
  movement the dome follows), ``mAltitudeScrollScaler``.
* ``data/cloudkeyframes.xml`` (``CloudSettingsMap``, the update copy first):
  per cloud setting (the weather.xml ``CloudSettingsName``: LIGHTclouds,
  HEAVYclouds, ...) the fragments it may pick (``CloudList/mBits``, bit i =
  fragment i, and ``mProbability``, one weight per fragment) and the cloud
  shader's colours and terms keyed by hour (``keyData``: rows of hour + 4
  values): CloudColor, CloudLightColor, CloudAmbientColor, CloudSkyColor,
  CloudBounceColor, CloudEastColor, CloudWestColor, CloudScaleFillColors,
  CloudDensityShift_Scale_ScatteringConst_Scale,
  CloudPiercingLightPower_Strength_NormalStrength_Thickness,
  CloudScaleDiffuseFillAmbient_WrapAmount.

The drawables use the ``clouds_*`` shaders (clouds_fast, clouds_soft,
clouds_anim, ...) with two textures: ``*_ap`` (green channel: the sky's
transmittance, white = clear, so cloud density = 1 - G) and ``*_nrm`` (a
tangent-space normal map, RG).
"""

from __future__ import annotations

import re
import xml.etree.ElementTree as ET
from dataclasses import dataclass, field


def _floats(text: str | None) -> list[float]:
    return [float(x) for x in (text or "").split()]


def _vec(el: ET.Element | None, keys: str = "xyz") -> list[float]:
    if el is None:
        return [0.0] * len(keys)
    return [float(el.get(k, "0")) for k in keys]


def _val(el: ET.Element | None, default: float = 0.0) -> float:
    return default if el is None else float(el.get("value", default))


@dataclass
class CloudLayer:
    filename: str
    cost_factor: float = 0.0
    rotation_scale: float = 0.0
    cam_position_scaler_adjust: float = 1.0
    transition_in: float = 0.0
    transition_out: float = 0.0
    transition_in_delay: float = 0.0
    transition_out_delay: float = 0.0
    height_trigger: float = 0.0
    height_fade_range: float = 0.0


@dataclass
class CloudFrag:
    name: str
    position: list[float]
    rotation: list[float]
    scale: list[float]
    layers: list[CloudLayer] = field(default_factory=list)
    enabled: bool = True
    angular_velocity: list[float] = field(default_factory=lambda: [0.0, 0.0, 0.0])
    anim_blend_weights: list[float] = field(default_factory=lambda: [1.0, 0.0, 0.0])
    uv_velocity: list[list[float]] = field(default_factory=list)
    anim_mode: list[int] = field(default_factory=list)
    show_layer: list[bool] = field(default_factory=list)


def parse_clouds_xml(text: str) -> dict:
    """clouds.xml -> {"frags": [CloudFrag as dict], "transition_sec", "cam_position_scaler", "altitude_scroll_scaler"}."""
    root = ET.fromstring(re.sub(r"<\?xml[^>]*\?>", "", text).strip())
    frags = []
    for it in root.findall("./mCloudHatFrags/Item"):
        layers = []
        for li in it.findall("./mLayers/Item"):
            layers.append(CloudLayer(
                filename=(li.findtext("mFilename") or "").strip(),
                cost_factor=_val(li.find("mCostFactor")),
                rotation_scale=_val(li.find("mRotationScale")),
                cam_position_scaler_adjust=_val(li.find("mCamPositionScalerAdjust"), 1.0),
                transition_in=_val(li.find("mTransitionInTimePercent")),
                transition_out=_val(li.find("mTransitionOutTimePercent")),
                transition_in_delay=_val(li.find("mTransitionInDelayPercent")),
                transition_out_delay=_val(li.find("mTransitionOutDelayPercent")),
                height_trigger=_val(li.find("mHeightTigger")),
                height_fade_range=_val(li.find("mHeightFadeRange"))))
        uvv = _floats(it.findtext("mUVVelocity"))
        en = it.find("mEnabled")
        frags.append(CloudFrag(
            name=(it.findtext("mName") or "").strip(),
            position=_vec(it.find("mPosition")), rotation=_vec(it.find("mRotation")), scale=_vec(it.find("mScale")),
            layers=layers,
            enabled=en is None or en.get("value", "true") == "true",
            angular_velocity=_vec(it.find("mAngularVelocity")),
            anim_blend_weights=_vec(it.find("mAnimBlendWeights")),
            uv_velocity=[uvv[i:i + 2] for i in range(0, len(uvv) - 1, 2)],
            anim_mode=[int(x) for x in (it.findtext("mAnimMode") or "").split()],
            show_layer=[s.get("value", "true") == "true" for s in it.findall("./mShowLayer/Item")]))
    return {
        "frags": [f.__dict__ | {"layers": [la.__dict__ for la in f.layers]} for f in frags],
        "transition_sec": _val(root.find("mDesiredTransitionTimeSec"), 30.0),
        "cam_position_scaler": _vec(root.find("mCamPositionScaler")),
        "altitude_scroll_scaler": _val(root.find("mAltitudeScrollScaler")),
    }


def parse_cloud_keyframes(text: str) -> dict:
    """cloudkeyframes.xml -> {"keyframe_times": [...], "settings": {name: {"bits", "probability",
    "keys": {var: [[hour, a, b, c, d], ...]}}}}."""
    root = ET.fromstring(re.sub(r"<\?xml[^>]*\?>", "", text).strip())
    out: dict = {"keyframe_times": _floats(root.findtext("KeyframeTimes")), "settings": {}}
    for it in root.findall("./SettingsMap/Item"):
        name = (it.findtext("Name") or "").strip()
        st = it.find("Settings")
        if st is None or not name:
            continue
        bits_txt = (st.findtext("./CloudList/mBits") or "0").split()
        bits = int(bits_txt[0], 16) if bits_txt else 0
        prob = [int(x) for x in (st.findtext("./CloudList/mProbability") or "").split()]
        keys = {}
        for var in st:
            if var.tag == "CloudList":
                continue
            kd = var.find("./keyData/keyEntryData")
            if kd is None:
                continue
            v = _floats(kd.text)
            keys[var.tag] = [v[i:i + 5] for i in range(0, len(v) - 4, 5)]
        out["settings"][name] = {"bits": bits, "probability": prob, "keys": keys}
    return out


def frags_of(setting: dict) -> list[int]:
    """Fragment indices a cloud setting may pick (its mBits)."""
    b = int(setting.get("bits", 0))
    return [i for i in range(32) if b >> i & 1]


def key_at(rows: list[list[float]], hour: float) -> list[float]:
    """The 4 values of a keyData track at an hour (linear between keys, wrapping at 24)."""
    if not rows:
        return [0.0, 0.0, 0.0, 0.0]
    h = hour % 24.0
    for a, b in zip(rows, rows[1:]):
        if a[0] <= h <= b[0]:
            f = 0.0 if b[0] <= a[0] else (h - a[0]) / (b[0] - a[0])
            return [a[i] + (b[i] - a[i]) * f for i in range(1, 5)]
    return list(rows[-1][1:5])
