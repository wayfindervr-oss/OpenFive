"""Cutscene files (``.cut``, PSO ``rage__cutfCutsceneFile2``) and their section clip dictionaries.

Where they are: ``x64c.rpf/anim/cutscene/cuts_<group>.rpf/<name>.cut`` plus the section clip
dictionaries ``<name>-<n>.ycd`` next to it (update / patchday / DLC packs override by name, see
``cutsurvey.py``). The file is a big-endian PSO (``gta5.meta.Pso``) whose schema is embedded; the
field and type *names* are hashes, resolved here from the public names of the cutscene structures
(the ones CodeWalker's public ``MetaNames`` and the community ``.cutxml`` exports spell out; each was
checked to hash to a field of this install's schema). Names nobody documents stay ``0xHHHHHHHH``.

Layout (``rage__cutfCutsceneFile2``)
-----------------------------------
* ``fTotalDuration`` (s), ``iRangeStart`` / ``iRangeEnd`` (frames at 30 fps), ``vOffset`` (GTA world
  position of the scene origin) and ``fRotation`` (heading of the scene frame, degrees), ``vTriggerOffset``,
  ``iCutsceneFlags`` (u32[4]), ``cFaceDir``;
* fades: ``fFadeOutGameDuration`` / ``fFadeInCutsceneDuration`` (entering), ``fFadeOutCutsceneDuration`` /
  ``fFadeInGameDuration`` (leaving), ``fadeInColor`` / ``fadeOutColor`` (ARGB), ``iBlendOutCutsceneDuration`` /
  ``iBlendOutCutsceneOffset`` (frames);
* ``pCutsceneObjects``: polymorphic object list (``rage__cutf<Kind>Object``), each with an ``iObjectId``:
  peds, props, vehicles (``StreamingName`` = model hash, ``cHandle`` = the name scripts use in
  REGISTER_ENTITY_FOR_CUTSCENE, ``AnimStreamingBase`` = the object's clip-name base as a *partial*
  joaat, see ``clip_hash``), the camera, lights, audio, subtitles, hidden / fixup world models,
  blocking bounds, particle effects, decals, the asset and animation managers;
* ``pCutsceneLoadEventList`` and ``pCutsceneEventList``: ``rage__cutfObjectIdEvent`` (``fTime``,
  ``iEventId``, ``iObjectId``, ``iEventArgsIndex`` into ``pCutsceneEventArgsList``: polymorphic
  ``rage__cutf*EventArgs``); event ids are named in ``EVENT_NAMES`` (from their argument and object
  types across the whole install, see FORMATS.md);
* ``cameraCutList`` / ``sectionSplitList`` (s): the section boundaries; ``concatDataList``: the parts of a
  concatenated cutscene (scene name, origin, start time, frame range); ``discardFrameList``.

Sections: the clips are split into ``<name>-<n>.ycd`` (section ``n`` starts at the n-th boundary of the
sorted, merged ``cameraCutList`` + ``sectionSplitList``; checked against the dictionaries' clip lengths by
``cutsurvey.py``). A section dictionary holds one clip per animated object, named
``<object name>[_dual]-<n>`` (``_dual``: face and body in one clip). ``exportcamera-<n>`` is the camera:
track 7 position, 8 rotation (quaternion), 27 field of view (degrees), 28..52 depth-of-field controls.
"""

from __future__ import annotations

import struct
from collections import defaultdict
from dataclasses import dataclass, field
from typing import Any

from . import meta
from .hashes import joaat, meta_hash
from .meta import P_ARRAY, P_STRUCT, ArrayRef, Pso, StructValue, split_pointer

# --- names --------------------------------------------------------------------------------------

CUT_NAMES = """
rage__cutfCutsceneFile2 fTotalDuration cFaceDir iCutsceneFlags vOffset fRotation vTriggerOffset pCutsceneObjects
pCutsceneLoadEventList pCutsceneEventList pCutsceneEventArgsList attributes cutfAttributes iRangeStart iRangeEnd
iAltRangeEnd fSectionByTimeSliceDuration fFadeOutCutsceneDuration fFadeInGameDuration fadeInColor
iBlendOutCutsceneDuration iBlendOutCutsceneOffset fFadeOutGameDuration fFadeInCutsceneDuration fadeOutColor
DayCoCHours cameraCutList sectionSplitList concatDataList discardFrameList
rage__cutfCutsceneFile2__SConcatData cSceneName fStartTime fPitch fRoll bValidForPlayBack
rage__cutfCutsceneFile2__SDiscardedFrameData frames
rage__parAttributeList UserData1 UserData2 rage__cutfAttributeList Items
rage__cutfAssetManagerObject rage__cutfAnimationManagerObject rage__cutfCameraObject
rage__cutfPedModelObject rage__cutfPropModelObject rage__cutfVehicleModelObject rage__cutfWeaponModelObject
rage__cutfHiddenModelObject rage__cutfFixupModelObject rage__cutfBlockingBoundsObject rage__cutfAudioObject
rage__cutfSubtitleObject rage__cutfFadeObject rage__cutfScreenFadeObject rage__cutfLightObject
rage__cutfAnimatedLightObject rage__cutfOverlayObject rage__cutfParticleEffectObject
rage__cutfAnimatedParticleEffectObject rage__cutfRayfireObject rage__cutfDecalObject rage__cutfRemovalBoundsObject
iObjectId attributeList cName StreamingName AnimStreamingBase cAnimExportCtrlSpecFile cFaceExportCtrlSpecFile
cAnimCompressionFile cHandle typeFile overrideFaceAnimationFilename bFoundFaceAnimation bFaceAndBodyAreMerged
bOverrideFaceAnimation faceAnimationNodeName defaultFaceAnimationFilename fNearDrawDistance fFarDrawDistance
fOffset cRemoveBoneNameList bCanApplyRealDamage GenericWeaponType vPosition fRadius vCorners fHeight
vDirection vColour fIntensity fFallOff fConeAngle iLightType iLightProperty TextureDictID TextureKey uLightFlags
uHourFlags bStatic fVolumeIntensity fVolumeSizeScale fCoronaSize fCoronaIntensity fCoronaZBias fInnerConeAngle
fExponentialFallOff fShadowBlur athFxListHash iRayfireType vStartPosition cRenderTargetName iOverlayType
modelHashName
rage__cutfEvent rage__cutfObjectIdEvent rage__cutfObjectIdListEvent fTime iEventId iEventArgsIndex pChildEvents
StickyId IsChild iObjectIdList
rage__cutfEventArgs rage__cutfNameEventArgs rage__cutfObjectIdEventArgs rage__cutfObjectIdNameEventArgs
rage__cutfObjectIdListEventArgs rage__cutfLoadSceneEventArgs rage__cutfCameraCutEventArgs rage__cutfSubtitleEventArgs
rage__cutfScreenFadeEventArgs rage__cutfFloatValueEventArgs rage__cutfTwoFloatValuesEventArgs
rage__cutfBoolValueEventArgs rage__cutfObjectVariationEventArgs rage__cutfVehicleVariationEventArgs
rage__cutfVehicleExtraEventArgs rage__cutfPlayParticleEffectEventArgs rage__cutfTriggerLightEffectEventArgs
rage__cutfDecalEventArgs rage__cutfFinalNameEventArgs rage__cutfCascadeShadowEventArgs rage__cutfAttachmentEventArgs
rage__cutfCameraCutCharacterLightParams rage__cutfCameraCutTimeOfDayDofModifier rage__cutfVehicleDamageEventArgs
rage__cutfObjectIdPartialHashEventArgs rage__cutfIntegerAttribute rage__cutfFloatAttribute rage__cutfBoolAttribute
rage__cutfStringAttribute
vRotationQuaternion fMapLodScale CharacterLight TimeOfDayDofModifers bUseTimeCycleValues FreezeReflectionMap
iLanguageID iTransitionIn fTransitionInDuration iTransitionOut fTransitionOutDuration fSubtitleDuration
fValue fValue1 fValue2 bValue color iComponent iDrawable iTexture iBodyColour iSecondaryColour iSpecularColour
iWheelColour iBodyColour5 iBodyColour6 iLiveryId iLivery2Id fDirtLevel iExtraId bExtraOn iBoneId
vRotation fWidth fLifeTime iAttachParentId iAttachBoneHash vInitialBoneOffset vInitialBoneRotation
position radius interpolateToDisabled cBoneName iPartialHash
Key Item Name Value
"""
NAMES = {meta_hash(n): n for n in CUT_NAMES.split()}
meta.NAMES.update(NAMES)

# Event ids (``iEventId``), named from what each id carries across the install's cutscenes (its
# argument type, its object type, its time pattern: see FORMATS.md "Cutscenes"). Ids the survey
# could not tell apart stay "EVENT_<n>".
EVENT_NAMES: dict[int, str] = {
    0: "LOAD_SCENE", 1: "UNLOAD_SCENE", 2: "LOAD_ANIM_DICT", 3: "UNLOAD_ANIM_DICT", 4: "LOAD_AUDIO",
    5: "UNLOAD_AUDIO", 6: "LOAD_MODELS", 7: "UNLOAD_MODELS", 8: "LOAD_PARTICLE_EFFECTS",
    9: "UNLOAD_PARTICLE_EFFECTS", 10: "LOAD_OVERLAYS", 11: "UNLOAD_OVERLAYS", 12: "LOAD_SUBTITLES",
    13: "UNLOAD_SUBTITLES", 14: "HIDE_OBJECTS", 15: "SHOW_OBJECTS", 16: "FIXUP_OBJECTS",
    17: "REVERT_FIXUP_OBJECTS", 18: "ADD_BLOCKING_BOUNDS", 19: "REMOVE_BLOCKING_BOUNDS", 20: "FADE_OUT",
    21: "FADE_IN", 22: "SET_ANIM", 23: "CLEAR_ANIM", 24: "PLAY_PARTICLE_EFFECT", 25: "STOP_PARTICLE_EFFECT",
    26: "SHOW_OVERLAY", 27: "HIDE_OVERLAY", 28: "PLAY_AUDIO", 29: "STOP_AUDIO", 30: "SHOW_SUBTITLE",
    31: "HIDE_SUBTITLE", 34: "SET_VARIATION", 43: "CAMERA_CUT", 52: "TRIGGER_DECAL", 53: "REMOVE_DECAL",
    54: "CASCADE_SHADOWS", 74: "SET_LIGHT", 75: "CLEAR_LIGHT",
}


FPS = 30.0  # cutscene frame ranges (iRangeStart / iRangeEnd, discarded frames) are 30 fps frames


def event_name(i: int) -> str:
    return EVENT_NAMES.get(i, f"EVENT_{i}")


def kind_of(type_name: str) -> str:
    """``rage__cutfPedModelObject`` -> ``ped``; ``rage__cutfCameraCutEventArgs`` -> ``camera_cut``."""
    n = type_name
    if n.startswith("rage__cutf"):
        n = n[len("rage__cutf"):]
    for suf in ("ModelObject", "Object", "EventArgs"):
        if n.endswith(suf) and n != suf:
            n = n[: -len(suf)]
            break
    out = ""
    for i, c in enumerate(n):
        if c.isupper() and i and not n[i - 1].isupper():
            out += "_"
        out += c.lower()
    return out or n.lower()


# --- clip names ---------------------------------------------------------------------------------

_M = 0xFFFFFFFF


def partial_hash(text: str, h: int = 0) -> int:
    """joaat without its final avalanche (rage's partial hash): ``AnimStreamingBase`` is the partial
    hash of the object's name, so a section's clip name hash continues from it."""
    for c in text.lower().encode("utf-8"):
        h = (h + c) & _M
        h = (h + (h << 10)) & _M
        h ^= h >> 6
    return h


def finalize_hash(h: int) -> int:
    h = (h + (h << 3)) & _M
    h ^= h >> 11
    return (h + (h << 15)) & _M


def clip_hash(anim_base: int, section: int, dual: bool = False) -> int:
    """Hash of the object's clip in section ``section``: joaat(name + ["_dual"] + "-<n>")."""
    return finalize_hash(partial_hash(("_dual" if dual else "") + f"-{section}", anim_base))


# --- PSO decoding -------------------------------------------------------------------------------


class CutPso(Pso):
    """The cutscene schema uses structure subtype 4 (a pointer, like 3) for ``cutfAttributes``, and array
    subtype 1 for ``concatDataList``: an inline fixed array (``ref >> 16`` elements: 40 SConcatData of 64
    bytes) followed by its u32 element count (an atFixedArray). Read as a pointer array it looked empty, which
    hid every concatenated cutscene's per-part scene origins (armenian_1_int: 16 parts)."""

    def _field(self, f, fl, data, o):
        if f.dtype == P_ARRAY and f.unk == 1:
            ai = fl[(f.ref_key & 0xFFFF)] if (f.ref_key & 0xFFFF) < len(fl) else None
            cap = (f.ref_key >> 16) & 0xFFFF
            if ai is not None and cap:
                esz = self._elem_size(ai)
                (count,) = struct.unpack_from(">I", data, o + cap * esz)
                count = min(count, cap)
                return [self._field(ai, fl, data, o + k * esz) for k in range(count)]
        if f.dtype == P_STRUCT and f.unk == 4:
            (p,) = struct.unpack_from(">I", data, o)
            if p == 0:
                return None
            bid, bo = split_pointer(p)
            b = self.block(bid)
            return self.decode(b.name_hash, b.data, bo) if b else None
        return super()._field(f, fl, data, o)


def plain(p: Pso, v: Any) -> Any:
    """Decoded PSO values -> JSON-able Python (structures as dicts with ``_type``)."""
    if isinstance(v, StructValue):
        d: dict[str, Any] = {"_type": v.type_name}
        for k, x in v.values.items():
            d[k] = plain(p, x)
        return d
    if isinstance(v, ArrayRef):
        return [plain(p, x) for x in p.array(v)]
    if isinstance(v, (list, tuple)):
        return [plain(p, x) for x in v]
    if isinstance(v, float):
        return float(f"{v:.6g}")
    return v


# --- model ----------------------------------------------------------------------------------------


@dataclass
class CutObject:
    id: int
    kind: str  # ped, prop, vehicle, camera, light, audio, subtitle, hidden, blocking_bounds, ...
    type_name: str
    fields: dict[str, Any]
    name: str = ""  # the object's own name (clip base), when known

    @property
    def model(self) -> int:
        return int(self.fields.get("StreamingName") or 0)

    @property
    def handle(self) -> int:
        return int(self.fields.get("cHandle") or 0)

    @property
    def anim_base(self) -> int:
        return int(self.fields.get("AnimStreamingBase") or 0)

    @property
    def dual(self) -> bool:
        return bool(self.fields.get("bFaceAndBodyAreMerged"))


@dataclass
class CutEvent:
    time: float
    id: int
    object_id: int
    args_index: int
    args: dict[str, Any] | None
    load: bool = False  # from the load event list (asset streaming) rather than the play list

    @property
    def name(self) -> str:
        return event_name(self.id)


@dataclass
class CutFile:
    name: str
    duration: float
    offset: tuple[float, float, float]
    rotation: float
    trigger_offset: tuple[float, float, float]
    flags: list[int]
    range_start: int
    range_end: int
    objects: dict[int, CutObject]
    load_events: list[CutEvent]
    events: list[CutEvent]
    camera_cuts: list[float]
    section_splits: list[float]
    concat: list[dict[str, Any]]
    discard: list[dict[str, Any]]
    fades: dict[str, Any]
    raw: dict[str, Any] = field(default_factory=dict)

    def by_kind(self, kind: str) -> list[CutObject]:
        return [o for o in self.objects.values() if o.kind == kind]

    def clip_start(self) -> float:
        """Where the cutscene starts in its section clips (s): iRangeStart frames at 30 fps
        (fbi_1_jan_kill plays frames 262..2090 of one 69.7 s section)."""
        return self.range_start / FPS

    def clip_end(self) -> float:
        return (self.range_end + 1) / FPS if self.range_end > 0 else self.clip_start() + self.duration

    def section_bounds(self) -> list[float]:
        """Section start times implied by the file: 0 plus every camera cut / section split."""
        ts = sorted({round(t, 4) for t in self.camera_cuts + self.section_splits if 0.0 < t < self.duration})
        return [0.0] + ts


def parse_cut(data: bytes, name: str = "") -> CutFile:
    p = CutPso(data)
    r = p.root()
    if r.type_name != "rage__cutfCutsceneFile2":
        raise meta.MetaError(f"not a cutscene file ({r.type_name})")
    d = plain(p, r)
    objects: dict[int, CutObject] = {}
    for o in d.get("pCutsceneObjects") or []:
        oid = int(o.get("iObjectId", -1))
        objects[oid] = CutObject(oid, kind_of(o["_type"]), o["_type"], {k: v for k, v in o.items() if k != "_type"})
    args = d.get("pCutsceneEventArgsList") or []

    def events(lst, load: bool) -> list[CutEvent]:
        out = []
        for e in lst or []:
            ai = int(e.get("iEventArgsIndex", -1))
            a = args[ai] if 0 <= ai < len(args) else None
            out.append(CutEvent(float(e.get("fTime", 0.0)), int(e.get("iEventId", -1)), int(e.get("iObjectId", -1)),
                                ai, a, load))
        out.sort(key=lambda ev: ev.time)
        return out

    fades = {k: d.get(k) for k in ("fFadeOutGameDuration", "fFadeInCutsceneDuration", "fFadeOutCutsceneDuration",
                                   "fFadeInGameDuration", "fadeInColor", "fadeOutColor", "iBlendOutCutsceneDuration",
                                   "iBlendOutCutsceneOffset")}
    return CutFile(
        name=name, duration=float(d.get("fTotalDuration", 0.0)), offset=tuple(d.get("vOffset") or (0, 0, 0)),
        rotation=float(d.get("fRotation", 0.0)), trigger_offset=tuple(d.get("vTriggerOffset") or (0, 0, 0)),
        flags=list(d.get("iCutsceneFlags") or []), range_start=int(d.get("iRangeStart", 0)),
        range_end=int(d.get("iRangeEnd", 0)), objects=objects,
        load_events=events(d.get("pCutsceneLoadEventList"), True), events=events(d.get("pCutsceneEventList"), False),
        camera_cuts=[float(t) for t in d.get("cameraCutList") or []],
        section_splits=[float(t) for t in d.get("sectionSplitList") or []],
        concat=d.get("concatDataList") or [], discard=d.get("discardFrameList") or [], fades=fades, raw=d)


def name_objects(cf: CutFile, clip_names: list[str]) -> int:
    """Gives each animated object its name from the section dictionaries' clip names
    (``<name>[_dual]-<n>``): the object whose ``AnimStreamingBase`` is the partial hash of the name.
    Returns how many objects were named."""
    by_base = {o.anim_base: o for o in cf.objects.values() if o.anim_base}
    n = 0
    for cn in clip_names:
        base = cn.rsplit("-", 1)[0]
        for cand in (base, base[:-5] if base.endswith("_dual") else None):
            if cand is None:
                continue
            o = by_base.get(partial_hash(cand))
            if o is not None and not o.name:
                o.name = cand
                n += 1
                break
    return n


# --- model list (used by export_mission.runtime_assets) ------------------------------------------


def cut_models(data: bytes, strings: dict) -> dict[str, list[str]]:
    """kind ("ped" / "vehicle" / "prop") -> model names the cutscene streams, from the decoded
    object list (``StreamingName`` of ped / vehicle / prop / weapon objects) named through the
    strings dictionary (gta5.ysc_strings). Unnamed hashes are kept as ``0xHHHHHHHH``."""
    cf = parse_cut(data)
    out: dict[str, set[str]] = defaultdict(set)
    for o in cf.objects.values():
        if o.kind not in ("ped", "vehicle", "prop", "weapon") or not o.model:
            continue
        e = strings.get(o.model)
        nm = e[0].lower() if e else f"0x{o.model:08X}"
        out["prop" if o.kind == "weapon" else o.kind].add(nm)
    return {k: sorted(v) for k, v in out.items()}


def resolve(h: int, strings: dict | None) -> str:
    if not h:
        return ""
    if strings:
        e = strings.get(h)
        if e:
            return e[0]
    return f"0x{h:08X}"


def model_name(o: CutObject, strings: dict | None) -> str:
    return resolve(o.model, strings).lower()


__all__ = ["CutFile", "CutObject", "CutEvent", "parse_cut", "name_objects", "cut_models", "clip_hash",
           "partial_hash", "finalize_hash", "event_name", "EVENT_NAMES", "joaat"]
