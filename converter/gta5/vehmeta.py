"""Vehicle metadata: vehicles.meta, handling.meta, carcols, carvariations.

Two container kinds carry them (FORMATS.md, "Vehicles"):

* RAGE parser XML (``vehicles.meta``, ``handling.meta``, the DLC
  ``carcols.meta`` / ``carvariations.meta``): ``<x value="..."/>`` scalars,
  ``<v x= y= z=/>`` vectors, ``content="float_array"`` / ``char_array`` lists,
  ``<Item>`` array elements (``type="CCarHandlingData"`` polymorphic,
  ``type="NULL"`` empty), text for strings, enums and flag lists;
* PSO (the base game's ``carcols.ymt`` / ``carvariations.ymt``), read through
  the file's own schema (``meta.Pso``).

Both are first turned into plain Python trees (``xml_tree`` / ``pso_tree``:
dicts, lists, numbers, strings, tuples), then the typed records are taken
from the trees. Nothing is dropped: every record keeps its whole tree in
``raw``.

Override order (``VehicleDatabase.load``): the base files (``common.rpf``,
``x64a.rpf``) replaced by their ``update.rpf`` copies, then the DLC packs in
``dlclist.xml`` order. A pack file is read when its ``content.xml`` data file
entry is enabled (``disabled`` false, or named in ``filesToEnable`` of a
change set of a startup group: every group except ``GROUP_ON_DEMAND`` /
``GROUP_MAP``), and ``update.rpf/dlc_patch/<pack>/<path>`` replaces the
pack's own copy. Records with the same key (model name, handling name,
colour / kit / light / siren id) are replaced by later files.

Format knowledge: the GTAMods wiki (Handling.meta, Vehicles.meta, Carcols.meta
pages) and CodeWalker's public MetaNames / PsoTypes (field names, read for
behaviour only); no code copied.
"""

from __future__ import annotations

import math
import re
import xml.etree.ElementTree as ET
from dataclasses import dataclass, field
from typing import Any, Callable

from .hashes import joaat, meta_hash
from .meta import NAMES, ArrayRef, Pso, StructValue, is_pso

# field / type names of the PSO files (joaat, case kept) that the schemas use
_PSO_NAMES = """
CVehicleModelInfoVarGlobal CVehicleModelInfoVariation CVehicleModelColor CVehicleMetallicSetting
CVehicleWindowColor CVehicleKit CVehicleWheel CVehicleXenonLightColor CVehicleVariationData
vehicleLightSettings sirenSettings
Colors MetallicSettings WindowColors Lights Sirens Kits Wheels GlobalVariationData XenonLightColors
variationData modelName colors kits windowsWithExposedEdges plateProbabilities lightSettings
sirenSettings indices liveries color metallicID audioColor audioPrefix audioColorHash audioPrefixHash
colorName id name specInt specFalloff specFresnel Probabilities xenonLightColor xenonCoronaColor
xenonLightIntensityModifier xenonCoronaIntensityModifier kitName kitType visibleMods linkMods statMods
slotNames liveryNames livery2Names rotation Name Value
"""
for _n in _PSO_NAMES.split():
    NAMES.setdefault(meta_hash(_n), _n)

DATA_FILE_TYPES = {
    "VEHICLE_METADATA_FILE": "vehicles",
    "HANDLING_FILE": "handling",
    "CARCOLS_FILE": "carcols",
    "VEHICLE_VARIATION_FILE": "carvariations",
    "VEHICLE_LAYOUTS_FILE": "layouts",
}

VEHICLE_CLASSES = (
    "VC_COMPACT", "VC_SEDAN", "VC_SUV", "VC_COUPE", "VC_MUSCLE", "VC_SPORT_CLASSIC", "VC_SPORT",
    "VC_SUPER", "VC_MOTORCYCLE", "VC_OFF_ROAD", "VC_INDUSTRIAL", "VC_UTILITY", "VC_VAN", "VC_CYCLE",
    "VC_BOAT", "VC_HELICOPTER", "VC_PLANE", "VC_SERVICE", "VC_EMERGENCY", "VC_MILITARY", "VC_COMMERCIAL",
    "VC_RAIL", "VC_OPEN_WHEEL",
)

# vehicleClass strings in the data that are not enumerators of the class enum
# (7 DLC vehicles say VC_COMPACTS); counted under the enumerator they mean
CLASS_ALIASES = {"VC_COMPACTS": "VC_COMPACT"}

# CHandlingData fields every handling item must carry (checked by validate())
REQUIRED_HANDLING = (
    "fMass", "fInitialDragCoeff", "fPercentSubmerged", "vecCentreOfMassOffset", "vecInertiaMultiplier",
    "fDriveBiasFront", "nInitialDriveGears", "fInitialDriveForce", "fDriveInertia",
    "fClutchChangeRateScaleUpShift", "fClutchChangeRateScaleDownShift", "fInitialDriveMaxFlatVel",
    "fBrakeForce", "fBrakeBiasFront", "fHandBrakeForce", "fSteeringLock", "fTractionCurveMax",
    "fTractionCurveMin", "fTractionCurveLateral", "fTractionSpringDeltaMax", "fLowSpeedTractionLossMult",
    "fCamberStiffnesss", "fTractionBiasFront", "fTractionLossMult", "fSuspensionForce",
    "fSuspensionCompDamp", "fSuspensionReboundDamp", "fSuspensionUpperLimit", "fSuspensionLowerLimit",
    "fSuspensionRaise", "fSuspensionBiasFront", "fAntiRollBarForce", "fAntiRollBarBiasFront",
    "fRollCentreHeightFront", "fRollCentreHeightRear",
)


class VehMetaError(Exception):
    pass


# ---------------------------------------------------------------------------
# generic trees


_FLOAT_PREFIX = re.compile(r"[-+]?(\d+\.?\d*|\.\d+)([eE][-+]?\d+)?")
QUIRKS: list[str] = []  # numbers the game reads with C atof semantics (malformed text in the data)


def _atof(s: str) -> float:
    """C ``atof``: the longest valid number prefix (0.0 when none). The data
    has a few malformed numbers, e.g. ``0.-020000`` (read as 0.0)."""
    t = s.strip()
    try:
        return float(t)
    except ValueError:
        m = _FLOAT_PREFIX.match(t)
        QUIRKS.append(t)
        return float(m.group(0)) if m else 0.0


def _scalar(s: str) -> Any:
    t = s.strip()
    low = t.lower()
    if low in ("true", "false"):
        return low == "true"
    if re.fullmatch(r"[-+]?0x[0-9a-fA-F]+", t):
        return int(t, 16)
    if re.fullmatch(r"[-+]?\d+", t):
        return int(t)
    try:
        return float(t)
    except ValueError:
        if re.match(r"[-+]?(\d|\.\d)", t):
            return _atof(t)
        return t


_ARRAY_CONTENT = {
    "char_array": int, "short_array": int, "int_array": int, "float_array": lambda x: _atof(x),
}


def _elem(e: ET.Element) -> Any:
    a = e.attrib
    kids = list(e)
    content = a.get("content")
    if content in _ARRAY_CONTENT:
        conv = _ARRAY_CONTENT[content]
        return [conv(x) for x in (e.text or "").split()]
    if content == "vector3_array" or content == "vector2_array" or content == "vector4_array":
        n = {"vector2_array": 2, "vector3_array": 3, "vector4_array": 4}[content]
        v = [_atof(x.rstrip(",")) for x in (e.text or "").replace(",", " ").split()]
        return [tuple(v[i:i + n]) for i in range(0, len(v) - n + 1, n)]
    if a.get("type") == "NULL":
        return None
    if not kids:
        if "value" in a:
            return _scalar(a["value"])
        if "x" in a and "y" in a:
            keys = [k for k in ("x", "y", "z", "w") if k in a]
            return tuple(_atof(a[k]) for k in keys)
        txt = (e.text or "").strip()
        return txt
    if all(k.tag == "Item" for k in kids):
        out = [_elem(k) for k in kids]
        return out
    d: dict[str, Any] = {}
    if "type" in a:
        d["_type"] = a["type"]
    for k in kids:
        v = _elem(k)
        if k.tag in d:  # repeated element names (rare): keep them all
            if not isinstance(d[k.tag], list) or not d.get("_rep_" + k.tag):
                d[k.tag] = [d[k.tag]]
                d["_rep_" + k.tag] = True
            d[k.tag].append(v)
        else:
            d[k.tag] = v
    return d


def _clean_xml(text: str) -> str:
    text = text.lstrip("ï»¿").strip()
    # a few DLC files carry stray bytes or doubled declarations before the root
    i = text.find("<", text.find("?>") + 2 if text.startswith("<?xml") else 0)
    body = text[i:] if i >= 0 else text
    return body


def xml_tree(data: bytes | str) -> tuple[str, Any]:
    """RAGE parser XML -> (root tag, tree)."""
    text = data.decode("utf-8", "replace") if isinstance(data, (bytes, bytearray, memoryview)) else data
    body = _clean_xml(text)
    try:
        root = ET.fromstring(body)
    except ET.ParseError as ex:
        # an '&' in free text (e.g. names) is the only malformation seen; escape and retry
        fixed = re.sub(r"&(?!(amp|lt|gt|quot|apos|#\d+|#x[0-9a-fA-F]+);)", "&amp;", body)
        try:
            root = ET.fromstring(fixed)
        except ET.ParseError:
            raise VehMetaError(f"XML: {ex}") from ex
    return root.tag, _elem(root)


def _pso_value(p: Pso, v: Any, depth: int = 0) -> Any:
    if depth > 32:
        raise VehMetaError("PSO tree too deep")
    if isinstance(v, StructValue):
        d: dict[str, Any] = {"_type": v.type_name}
        for k, x in v.values.items():
            d[k] = _pso_value(p, x, depth + 1)
        return d
    if isinstance(v, ArrayRef):
        return [_pso_value(p, x, depth + 1) for x in p.array(v)]
    if isinstance(v, list):
        return [_pso_value(p, x, depth + 1) for x in v]
    return v


def pso_tree(data: bytes) -> tuple[str, Any]:
    p = Pso(bytes(data))
    r = p.root()
    return r.type_name, _pso_value(p, r)


def load_tree(data: bytes) -> tuple[str, str, Any]:
    """(container kind 'pso' | 'xml', root type, tree)."""
    b = bytes(data)
    if is_pso(b):
        root, t = pso_tree(b)
        return "pso", root, t
    root, t = xml_tree(b)
    return "xml", root, t


# ---------------------------------------------------------------------------
# typed records


def _s(v: Any) -> str:
    """XML text / PSO string -> str ('' for empty, None or the literal 'null')."""
    if v is None:
        return ""
    if isinstance(v, str):
        return "" if v.lower() == "null" else v
    return str(v)


def _f(v: Any, default: float = 0.0) -> float:
    try:
        return float(v)
    except (TypeError, ValueError):
        return default


def _list(v: Any) -> list:
    if v is None or v == "":
        return []
    return v if isinstance(v, list) else [v]


@dataclass
class VehicleModel:
    """One ``CVehicleModelInfo::InitData`` (vehicles.meta ``InitDatas`` item)."""

    name: str  # modelName (the YFT, lower case)
    txd: str
    handling_id: str
    game_name: str
    make: str
    type: str  # VEHICLE_TYPE_CAR / _BIKE / _BOAT / _HELI / _PLANE ...
    vehicle_class: str
    layout: str
    lod_distances: list[float]
    flags: list[str]
    wheel_scale: float
    wheel_scale_rear: float
    steer_wheel_mult: float
    max_steering_wheel_angle: float
    pov_camera_offset: tuple
    dashboard_type: str
    plate_type: str
    wheel_type: str
    swankness: str
    dirt_level: tuple[float, float]
    default_body_health: float
    source: str = ""
    raw: dict = field(default_factory=dict, repr=False)

    @classmethod
    def from_tree(cls, d: dict, source: str = "") -> "VehicleModel":
        name = _s(d.get("modelName")).lower()
        if not name:
            raise VehMetaError("vehicle without modelName")
        lods = [float(x) for x in _list(d.get("lodDistances"))]
        return cls(
            name=name,
            txd=_s(d.get("txdName")).lower(),
            handling_id=_s(d.get("handlingId")).upper(),
            game_name=_s(d.get("gameName")),
            make=_s(d.get("vehicleMakeName")),
            type=_s(d.get("type")),
            vehicle_class=_s(d.get("vehicleClass")),
            layout=_s(d.get("layout")),
            lod_distances=lods,
            flags=_s(d.get("flags")).split(),
            wheel_scale=_f(d.get("wheelScale"), 0.0),
            wheel_scale_rear=_f(d.get("wheelScaleRear"), _f(d.get("wheelScale"), 0.0)),
            steer_wheel_mult=_f(d.get("steerWheelMult"), 1.0),
            max_steering_wheel_angle=_f(d.get("maxSteeringWheelAngle"), 0.0),
            pov_camera_offset=tuple(d.get("PovCameraOffset") or (0.0, 0.0, 0.0)),
            dashboard_type=_s(d.get("dashboardType")),
            plate_type=_s(d.get("plateType")),
            wheel_type=_s(d.get("wheelType")),
            swankness=_s(d.get("swankness")),
            dirt_level=(_f(d.get("dirtLevelMin")), _f(d.get("dirtLevelMax"))),
            default_body_health=_f(d.get("defaultBodyHealth"), 1000.0),
            source=source,
            raw=d,
        )


@dataclass
class Handling:
    """One ``CHandlingData`` item plus its ``SubHandlingData`` items.

    ``values``: every field of the item as read (floats, ints, vectors as
    tuples, flag strings); ``sub``: [(type, fields)] for CCarHandlingData,
    CBikeHandlingData, CBoatHandlingData, CFlyingHandlingData,
    CSubmarineHandlingData, CTrailerHandlingData, CSeaPlaneHandlingData,
    CSpecialFlightHandlingData, CVehicleWeaponHandlingData, CBaseSubHandlingData
    (NULL slots dropped)."""

    name: str
    values: dict
    sub: list[tuple[str, dict]] = field(default_factory=list)
    source: str = ""

    def f(self, key: str, default: float = 0.0) -> float:
        return _f(self.values.get(key), default)

    def vec(self, key: str) -> tuple[float, float, float]:
        v = self.values.get(key)
        if isinstance(v, tuple) and len(v) >= 3:
            return (float(v[0]), float(v[1]), float(v[2]))
        return (0.0, 0.0, 0.0)

    def sub_of(self, type_name: str) -> dict | None:
        for t, d in self.sub:
            if t == type_name:
                return d
        return None

    def flags(self, key: str) -> int:
        """strModelFlags / strHandlingFlags / strDamageFlags: hexadecimal text."""
        v = self.values.get(key)
        if isinstance(v, int):
            return int(str(v), 16)
        try:
            return int(_s(v) or "0", 16)
        except ValueError:
            return 0

    @classmethod
    def from_tree(cls, d: dict, source: str = "") -> "Handling":
        name = _s(d.get("handlingName")).upper()
        if not name:
            raise VehMetaError("handling item without handlingName")
        vals = {k: v for k, v in d.items() if k not in ("SubHandlingData", "_type")}
        sub = []
        for it in _list(d.get("SubHandlingData")):
            if isinstance(it, dict):
                sub.append((str(it.get("_type", "")), {k: v for k, v in it.items() if k != "_type"}))
        return cls(name, vals, sub, source)


@dataclass
class ModelColour:
    """carcols ``Colors`` item: the paint palette entry at that index."""

    index: int
    argb: int
    metallic: Any
    name: str

    @property
    def rgb(self) -> tuple[int, int, int]:
        return ((self.argb >> 16) & 255, (self.argb >> 8) & 255, self.argb & 255)


@dataclass
class Variation:
    """carvariations ``variationData`` item."""

    model: str
    colours: list[list[int]]  # each: primary, secondary, pearl, wheel, interior, dashboard
    liveries: list[list[bool]]
    kits: list[str]
    light_settings: int
    siren_settings: int
    windows_with_exposed_edges: list
    plate_probabilities: Any
    source: str = ""

    def plate_weights(self) -> list[tuple[int, float]]:
        """[(plate set name hash, weight)] of plateProbabilities."""
        pp = self.plate_probabilities
        items = _list(pp.get("Probabilities")) if isinstance(pp, dict) else []
        return [(_hash(it.get("Name")), _f(it.get("Value"), 0.0)) for it in items if isinstance(it, dict)]

    @classmethod
    def from_tree(cls, d: dict, source: str = "") -> "Variation":
        name = _s(d.get("modelName")).lower()
        if not name:
            raise VehMetaError("variation without modelName")
        cols, livs = [], []
        for c in _list(d.get("colors")):
            if isinstance(c, dict):
                cols.append([int(x) for x in _list(c.get("indices"))])
                livs.append([bool(x) for x in _list(c.get("liveries"))])
        return cls(name, cols, livs, [_s(k) for k in _list(d.get("kits"))],
                   int(_f(d.get("lightSettings"), 0)), int(_f(d.get("sirenSettings"), 0)),
                   _list(d.get("windowsWithExposedEdges")), d.get("plateProbabilities"), source)


@dataclass
class PlateSet:
    """One licence plate style of carcols' plate table (CVehicleModelInfoVarGlobal
    field 0x235D1478 -> 0x695F4FD7 items 0xB473FE0D; field names are unnamed
    hashes in the PSO, their roles read from the values): the set's name hash
    (the names carvariations plateProbabilities use, e.g. joaat("Standard
    White")), its diffuse / normal texture hashes in vehshare (joaat("plate01")
    ...), the text box in plate UV (u0, v0, u1, v1), the font colour and the
    outline colour (ARGB), whether the outline is drawn, and two vectors kept
    as read (0x4A624F27 (7, 1), 0x4A655433 (0.475, 0.5))."""

    name_hash: int
    texture_hash: int
    normal_hash: int
    text_box: tuple
    font_argb: int
    outline_argb: int
    outline: bool
    v4a624f27: tuple
    v4a655433: tuple


def _hash(v) -> int:
    if isinstance(v, str):
        v = v.strip()
        if v.lower().startswith("0x"):
            return int(v[2:], 16)
        if v.lstrip("-").isdigit() or not v:
            return int(v or 0) & 0xFFFFFFFF
        # XML files (DLC carvariations) name the plate style instead of hashing it
        from .hashes import joaat
        return joaat(v)
    return int(v or 0) & 0xFFFFFFFF


def plate_sets(tree: dict) -> list[PlateSet]:
    out = []
    tbl = tree.get("0x235D1478")
    items = _list(tbl.get("0x695F4FD7")) if isinstance(tbl, dict) else []
    for it in items:
        if not isinstance(it, dict):
            continue
        out.append(PlateSet(_hash(it.get("0x20265BDB")), _hash(it.get("0x40AC92F1")), _hash(it.get("0xA99E297E")),
                            tuple(float(x) for x in (it.get("0x3C152D7A") or (0.08, 0.355, 0.92, 0.816))),
                            _hash(it.get("0x65C55BE6")), _hash(it.get("0x8E393A79")), bool(it.get("0xD72EB171")),
                            tuple(float(x) for x in (it.get("0x4A624F27") or ())),
                            tuple(float(x) for x in (it.get("0x4A655433") or ()))))
    return out


# ---------------------------------------------------------------------------
# per-file parsers


@dataclass
class ParsedFile:
    kind: str  # vehicles | handling | carcols | carvariations | layouts
    source: str
    container: str
    root: str
    tree: Any
    vehicles: list[VehicleModel] = field(default_factory=list)
    txd_relationships: list[tuple[str, str]] = field(default_factory=list)
    handling: list[Handling] = field(default_factory=list)
    colours: list[ModelColour] = field(default_factory=list)
    variations: list[Variation] = field(default_factory=list)
    kits: list[dict] = field(default_factory=list)
    lights: list[dict] = field(default_factory=list)
    sirens: list[dict] = field(default_factory=list)
    layouts: dict[str, list] = field(default_factory=dict)
    plates: list[PlateSet] = field(default_factory=list)


def kind_of(path: str) -> str | None:
    n = path.lower().replace("\\", "/").rsplit("/", 1)[-1]
    if n == "vehicles.meta":
        return "vehicles"
    if n == "handling.meta":
        return "handling"
    if n.startswith("carcols."):
        return "carcols"
    if n.startswith("carvariations."):
        return "carvariations"
    if n.startswith("vehiclelayouts"):
        return "layouts"
    return None


def parse_file(data: bytes, kind: str, source: str = "") -> ParsedFile:
    container, root, tree = load_tree(data)
    pf = ParsedFile(kind, source, container, root, tree)
    if not isinstance(tree, dict):
        raise VehMetaError(f"{kind}: root is not a structure")
    if kind == "vehicles":
        if root != "CVehicleModelInfo__InitDataList":
            raise VehMetaError(f"vehicles.meta root {root}")
        pf.vehicles = [VehicleModel.from_tree(d, source) for d in _list(tree.get("InitDatas")) if isinstance(d, dict)]
        for r in _list(tree.get("txdRelationships")):
            if isinstance(r, dict):
                pf.txd_relationships.append((_s(r.get("parent")).lower(), _s(r.get("child")).lower()))
    elif kind == "handling":
        if root != "CHandlingDataMgr":
            raise VehMetaError(f"handling.meta root {root}")
        pf.handling = [Handling.from_tree(d, source) for d in _list(tree.get("HandlingData")) if isinstance(d, dict)]
    elif kind == "carcols":
        if root != "CVehicleModelInfoVarGlobal":
            raise VehMetaError(f"carcols root {root}")
        for i, c in enumerate(_list(tree.get("Colors"))):
            if isinstance(c, dict):
                pf.colours.append(ModelColour(i, int(_f(c.get("color"), 0)) & 0xFFFFFFFF, c.get("metallicID"),
                                              _s(c.get("colorName"))))
        pf.kits = [k for k in _list(tree.get("Kits")) if isinstance(k, dict)]
        pf.lights = [k for k in _list(tree.get("Lights")) if isinstance(k, dict)]
        pf.sirens = [k for k in _list(tree.get("Sirens")) if isinstance(k, dict)]
        pf.plates = plate_sets(tree)
    elif kind == "carvariations":
        if root != "CVehicleModelInfoVariation":
            raise VehMetaError(f"carvariations root {root}")
        pf.variations = [Variation.from_tree(d, source) for d in _list(tree.get("variationData")) if isinstance(d, dict)]
    elif kind == "layouts":
        for k, v in tree.items():
            if isinstance(v, list):
                pf.layouts[k] = v
    return pf


# ---------------------------------------------------------------------------
# active files and the merged database


_PACK_RE = re.compile(r"^(?:update/x64/dlcpacks|x64\w?\.rpf/dlcpacks)/([^/]+)/dlc\d*\.rpf$", re.I)
SKIPPED_GROUPS = {"GROUP_ON_DEMAND", "GROUP_MAP"}


def _strip_comments(t: str) -> str:
    return re.sub(r"<!--.*?-->", "", t, flags=re.S)


def pack_data_files(content_xml: str, setup2_xml: str) -> list[tuple[str, str, bool]]:
    """Vehicle data files of a DLC pack: [(type kind, device-relative path, active)].

    Active = ``disabled`` false, or named in ``filesToEnable`` of a change set
    of a group the game applies at startup (every group except
    GROUP_ON_DEMAND and GROUP_MAP)."""
    setup = _strip_comments(setup2_xml)
    sets: set[str] = set()
    for g in re.findall(r"<Item>\s*<NameHash>(\w+)</NameHash>\s*<ContentChangeSets>(.*?)</ContentChangeSets>",
                        setup, re.S | re.I):
        if g[0].upper() in SKIPPED_GROUPS:
            continue
        sets.update(x.strip().lower() for x in re.findall(r"<Item>\s*([^<]+?)\s*</Item>", g[1], re.I))
    content = _strip_comments(content_xml)
    enabled: set[str] = set()
    cs = re.search(r"<contentChangeSets>(.*)</contentChangeSets>", content, re.S | re.I)
    if cs:
        for item in re.split(r"<changeSetName>", cs.group(1))[1:]:
            cname = item.split("<", 1)[0].strip().lower()
            if cname not in sets:
                continue
            for blk in re.findall(r"<filesToEnable>(.*?)</filesToEnable>", item, re.S | re.I):
                for x in re.findall(r"<Item>\s*([^<]+?)\s*</Item>", blk, re.I):
                    if ":" in x:
                        enabled.add(x.split(":", 1)[1].strip("/").lower())
    out = []
    df = re.search(r"<dataFiles>(.*?)</dataFiles>", content, re.S | re.I)
    if df:
        for it in re.findall(r"<Item>(.*?)</Item>", df.group(1), re.S | re.I):
            fn = re.search(r"<filename>\s*([^<]+?)\s*</filename>", it, re.I)
            ft = re.search(r"<fileType>\s*([^<]+?)\s*</fileType>", it, re.I)
            if not fn or not ft or ft.group(1).upper() not in DATA_FILE_TYPES:
                continue
            path = fn.group(1).split(":", 1)[-1].strip("/").lower()
            disabled = bool(re.search(r'<disabled value="true"', it, re.I))
            out.append((DATA_FILE_TYPES[ft.group(1).upper()], path, (not disabled) or path in enabled))
    return out


@dataclass
class VehicleDatabase:
    vehicles: dict[str, VehicleModel] = field(default_factory=dict)
    handling: dict[str, Handling] = field(default_factory=dict)
    colours: list[ModelColour] = field(default_factory=list)
    variations: dict[str, Variation] = field(default_factory=dict)
    kits: dict[str, dict] = field(default_factory=dict)
    lights: dict[int, dict] = field(default_factory=dict)
    sirens: dict[int, dict] = field(default_factory=dict)
    layouts: dict[str, dict] = field(default_factory=dict)  # layout name -> CVehicleLayoutInfo tree
    txd_parents: dict[str, str] = field(default_factory=dict)
    files: list[dict] = field(default_factory=list)  # every active file, in apply order
    plates: list[PlateSet] = field(default_factory=list)  # carcols plate styles (by index)

    def apply(self, pf: ParsedFile) -> None:
        for v in pf.vehicles:
            self.vehicles[v.name] = v
        for p, c in pf.txd_relationships:
            if p and c:
                self.txd_parents[c] = p
        for h in pf.handling:
            self.handling[h.name] = h
        if pf.colours:
            # only the base carcols carries the palette; DLC files with Colors replace by index
            for c in pf.colours:
                while len(self.colours) <= c.index:
                    self.colours.append(ModelColour(len(self.colours), 0, None, ""))
                self.colours[c.index] = c
        for v in pf.variations:
            self.variations[v.model] = v
        if pf.plates:
            # a later carcols with a plate table replaces the sets by name
            have = {p.name_hash: i for i, p in enumerate(self.plates)}
            for p in pf.plates:
                if p.name_hash in have:
                    self.plates[have[p.name_hash]] = p
                else:
                    self.plates.append(p)
        for k in pf.kits:
            self.kits[_s(k.get("kitName")).lower() or str(len(self.kits))] = k
        for li in pf.lights:
            self.lights[int(_f(li.get("id"), -1))] = li
        for si in pf.sirens:
            self.sirens[int(_f(si.get("id"), -1))] = si
        for arr in pf.layouts.values():
            for it in arr:
                if isinstance(it, dict) and it.get("Name"):
                    self.layouts[_s(it.get("Name"))] = it

    def handling_for(self, model: str) -> Handling | None:
        v = self.vehicles.get(model.lower())
        return self.handling.get(v.handling_id) if v else None

    def default_colours(self, model: str) -> list[int] | None:
        """The first colour combination of the model's variation (primary,
        secondary, pearl, wheel, interior, dashboard palette indices)."""
        v = self.variations.get(model.lower())
        if v is None or not v.colours:
            return None
        return v.colours[0]

    def colour_rgb(self, index: int) -> tuple[int, int, int] | None:
        if 0 <= index < len(self.colours):
            return self.colours[index].rgb
        return None

    def class_counts(self) -> dict[str, int]:
        out: dict[str, int] = {}
        for v in self.vehicles.values():
            c = CLASS_ALIASES.get(v.vehicle_class, v.vehicle_class) or "?"
            out[c] = out.get(c, 0) + 1
        return dict(sorted(out.items(), key=lambda kv: -kv[1]))

    def validate(self, model_exists: Callable[[str], bool] | None = None) -> list[str]:
        """Consistency checks of the merged data; returns problems (empty = clean)."""
        errs: list[str] = []
        for h in self.handling.values():
            for k in REQUIRED_HANDLING:
                if k not in h.values:
                    errs.append(f"handling {h.name}: missing {k}")
                    continue
                v = h.values[k]
                vs = v if isinstance(v, tuple) else (v,)
                if not all(isinstance(x, (int, float)) and math.isfinite(x) for x in vs):
                    errs.append(f"handling {h.name}: {k} = {v!r}")
        for v in self.vehicles.values():
            if v.handling_id not in self.handling:
                errs.append(f"vehicle {v.name}: handling {v.handling_id} not defined")
            if v.vehicle_class not in VEHICLE_CLASSES and v.vehicle_class not in CLASS_ALIASES:
                errs.append(f"vehicle {v.name}: class {v.vehicle_class!r}")
            if len(v.lod_distances) < 4 or not all(math.isfinite(x) for x in v.lod_distances):
                errs.append(f"vehicle {v.name}: lodDistances {v.lod_distances}")
            if model_exists is not None and not model_exists(v.name):
                errs.append(f"vehicle {v.name}: no {v.name}.yft in the install")
        n = len(self.colours)
        for var in self.variations.values():
            for c in var.colours:
                bad = [x for x in c if not (0 <= x < n)]
                if bad:
                    errs.append(f"variation {var.model}: colour index {bad} outside palette ({n})")
        return errs

