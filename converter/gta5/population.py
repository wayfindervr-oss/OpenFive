"""Ambient population data: zones, schedules, groups, ped models, scenarios.

Format knowledge: the files themselves (text formats are commented),
CodeWalker's public ``PopZones.cs``, ``Scenarios.cs``, ``MetaXml.cs`` and its
meta name list (field names only; read for behaviour, nothing copied).

* ``popzone.ipl`` (``update/update.rpf/common/data/levels/gta5``): a ``zone``
  section of ``id, x0, y0, z0, x1, y1, z1, label, n`` boxes (1,321 boxes).
  A point can lie in several boxes (``Pbox4`` and ``Legs1`` overlap at Legion
  Square); the smallest box wins (our rule: the game's own tie-break is not
  in the data).
* ``zonebind.ymt`` (PSO ``CPopZoneData``): per box id ``spName`` /
  ``mpName`` = joaat of a popcycle schedule (story mode uses ``spName``),
  ``vfxRegion``, ``plantsMgrTxdIdx``, law response, dirt ranges,
  ``popRangeScaleStart/End``, ``popRangeMultiplier``, ``popBaseRangeScale``,
  ``scumminessLevel`` ...
* ``popcycle.dat``: ``POP_SCHEDULE: <name>`` blocks of 12 rows (2-hour slots
  from midnight; a second block of 12 would be the weekend: none on this
  install): max ambient peds, max scenario peds, max cars, parked cars, low
  priority parked cars, % cop cars, % cop peds, max scenario ped models,
  max scenario vehicle models, max pre-assigned parked, then ``peds <group>
  <percent> ...`` and ``cars <group> <percent> ...``.
* ``popgroups.ymt`` (PSO ``CPopGroupList``): ``pedGroups`` / ``vehGroups``
  (``CPopulationGroup``: ``Name`` hash, ``models`` (``Name`` hash,
  ``Variations``), ``flags``), ``wildlifeHabitats``.
* ``peds.ymt`` (PSO) and DLC ``peds.meta`` (XML): ``CPedModelInfo__InitData``
  per model (``Name``, ``MovementClipSet``, ``Pedtype``, ``Personality``,
  ``Sexiness``, ``Age`` ...).
* ``ambientpedmodelsets.meta`` / ``vehiclemodelsets.meta`` (XML
  ``CAmbientModelSets``): named model sets used by scenario points.
* ``scenarios.meta`` (XML ``CScenarioInfoManager``): scenario types
  (``CScenarioPlayAnimsInfo`` ...) with conditional anims (``BaseAnims`` /
  ``Enters`` / ``Exits`` / ``Variations`` clip sets, male / female
  conditions, prop sets).
* ``clip_sets.ymt`` (PSO ``fwClipSetManager``, maps): clip set -> clip
  dictionary + clip items.
* Scenario regions (``x64/levels/gta5/scenario/*.ymt``, RSC meta
  ``CScenarioPointRegion``, listed by ``sp_manifest.ymt``
  ``CScenarioPointManifest.RegionDefs``): ``Points.MyPoints``
  (``CScenarioPoint``: iType / ModelSetId / iInterior / iRequiredIMapId
  index the region's ``LookUps`` arrays; ``vPositionAndDirection`` = x, y, z,
  heading (rad); ``iTimeStartOverride`` / ``iTimeEndOverride`` hours,
  ``iProbability``, ``iTimeTillPedLeaves``, ``Flags``), ``Clusters``,
  ``EntityOverrides``, ``ChainingGraph`` (nodes, edges, chains).
* Archetype spawn points (YTYP ``CBaseArchetypeDef.extensions``,
  ``CExtensionDefSpawnPoint``: ``offsetPosition``, ``offsetRotation``
  (quaternion), ``spawnType`` (scenario type hash), ``pedType``, ``start`` /
  ``end`` hours, ``probability``, ``timeTillPedLeaves``, ``radius``,
  ``flags``): benches, bus stops ... on every placed copy of the prop.
"""

from __future__ import annotations

import re
import xml.etree.ElementTree as ET
from dataclasses import dataclass, field

from .hashes import as_hash, joaat, meta_hash
from .meta import NAMES, ArrayRef, Meta, Pso, StructValue

_NONE_HASH = joaat("none")

for _n in (
    "CPopGroupList pedGroups vehGroups wildlifeHabitats CPopulationGroup models CPopModelAndVariations Variations "
    "flags Name CPopZoneData zones CPopZoneData__sZone zoneName spName mpName vfxRegion plantsMgrTxdIdx "
    "lawResponseTime lawResponseType specialZoneAttribute vehDirtMin vehDirtMax vehDirtGrowScale pedDirtMin "
    "pedDirtMax dirtRed dirtGreen dirtBlue popRangeScaleStart popRangeScaleEnd popRangeMultiplier popBaseRangeScale "
    "scumminessLevel mpGangTerritoryIndex allowScenarioWeatherExits allowHurryAwayToLeavePavement "
    "CPedModelInfo__InitDataList CPedModelInfo__InitData InitDatas PropsName ClipDictionaryName MovementClipSet "
    "MovementClipSets Pedtype Personality Sexiness Age IsStreamedGfx DefaultSpawningPreference ScenarioPopStreamingSlot "
    "SuperlodType ExpressionDictionaryName ExpressionName FacialClipsetGroupName DefaultGestureClipSet "
    "residentTxd residentAnims txdRelationships multiTxdRelationships "
    "fwClipSetManager clipSets clipDictionaryMetadatas memoryGroupMetadatas memorySituations clipVariationSets fwClipSet "
    "fallbackId clipDictionaryName clipItems moveNetworkFlags Key Item "
    "CScenarioPointManifest RegionDefs CScenarioPointRegionDef AABB Groups InteriorNames CScenarioPointGroup "
    "EnabledByDefault CScenarioPointRegion VersionNumber Points CScenarioPointContainer LoadSavePoints MyPoints "
    "CScenarioPoint iType ModelSetId iInterior iRequiredIMapId iProbability uAvailableInMpSp iTimeStartOverride "
    "iTimeEndOverride iRadius iTimeTillPedLeaves iScenarioGroup Flags vPositionAndDirection EntityOverrides "
    "CScenarioEntityOverride EntityPosition EntityType ScenarioPoints EntityMayNotAlwaysExist "
    "SpecificallyPreventArtPoints ChainingGraph CScenarioChainingGraph Nodes Edges Chains CScenarioChainingNode "
    "Position ScenarioType HasIncomingEdges HasOutgoingEdges CScenarioChainingEdge NodeIndexFrom NodeIndexTo Action "
    "NavMode NavSpeed CScenarioChain EdgeIds AccelGrid Clusters CScenarioPointCluster ClusterSphere LookUps "
    "CScenarioPointLookUps TypeNames PedModelSetNames VehicleModelSetNames GroupNames RequiredIMapNames "
    "rage__spdSphere centerAndRadius rage__spdGrid2D MinCellX MaxCellX MinCellY MaxCellY CellDimX CellDimY "
    "CExtensionDefSpawnPoint offsetPosition offsetRotation spawnType pedType group interior requiredImap "
    "availableInMpSp probability timeTillPedLeaves radius start end highPri extendedRange shortRange "
    "extensions name archetypes CMapTypes CBaseArchetypeDef CTimeArchetypeDef CMloArchetypeDef"
).split():
    NAMES.setdefault(meta_hash(_n), _n)


def _arr(c, v) -> list:
    if isinstance(v, ArrayRef):
        return c.array(v)
    return list(v) if isinstance(v, (list, tuple)) else []


# ---------------------------------------------------------------------------
# zones, schedules, groups


@dataclass
class ZoneBox:
    id: str
    min: tuple[float, float, float]
    max: tuple[float, float, float]
    label: str
    value: float = 0.0

    def contains(self, x: float, y: float, z: float | None = None) -> bool:
        if not (self.min[0] <= x <= self.max[0] and self.min[1] <= y <= self.max[1]):
            return False
        return z is None or self.min[2] <= z <= self.max[2]

    @property
    def area(self) -> float:
        return (self.max[0] - self.min[0]) * (self.max[1] - self.min[1])


def parse_popzone_ipl(text: str) -> list[ZoneBox]:
    out = []
    inzone = False
    for line in text.splitlines():
        t = line.split("#", 1)[0].strip()
        if not t:
            continue
        low = t.lower()
        if low == "zone":
            inzone = True
            continue
        if low == "end":
            inzone = False
            continue
        if not inzone:
            continue
        p = [x.strip() for x in t.split(",")]
        # 9 fields (gta5); the unused "stripped" test level has 8 (no last value)
        if len(p) < 8:
            raise ValueError(f"popzone line with {len(p)} fields: {t!r}")
        out.append(ZoneBox(p[0], tuple(float(x) for x in p[1:4]), tuple(float(x) for x in p[4:7]), p[7],
                           float(p[8]) if len(p) > 8 else 0.0))
    return out


def zone_at(boxes: list[ZoneBox], x: float, y: float) -> ZoneBox | None:
    hits = [b for b in boxes if b.contains(x, y)]
    return min(hits, key=lambda b: b.area) if hits else None


@dataclass
class ScheduleSlot:
    max_peds: int
    max_scenario_peds: int
    max_cars: int
    max_parked: int
    max_low_parked: int
    perc_cop_cars: int
    perc_cop_peds: int
    max_scenario_ped_models: int
    max_scenario_veh_models: int
    max_preassigned_parked: int
    peds: list[tuple[str, int]] = field(default_factory=list)
    cars: list[tuple[str, int]] = field(default_factory=list)


@dataclass
class Schedule:
    name: str
    weekday: list[ScheduleSlot]
    weekend: list[ScheduleSlot] = field(default_factory=list)

    def slot(self, hour: float) -> ScheduleSlot:
        return self.weekday[int(hour // 2) % len(self.weekday)]


def _slot(line: str, header: list[str] | None = None) -> ScheduleSlot:
    toks = line.split()
    nums = []
    i = 0
    while i < len(toks) and re.fullmatch(r"-?\d+", toks[i]):
        nums.append(int(toks[i]))
        i += 1
    if len(nums) != 10 and i == len(toks) and header and len(header) == len(nums) and len(nums) >= 6:
        # legacy column layout (the unused "stripped" test level): #Peds #Scenario
        # #Cars #prkdcrs PercCopCars PercCopPed, then one column per group named
        # by the comment header above the rows
        s = ScheduleSlot(nums[0], nums[1], nums[2], nums[3], 0, nums[4], nums[5], 0, 0, 0)
        for name, v in zip(header[6:], nums[6:]):
            (s.cars if name.upper().startswith("VEH_") else s.peds).append((name, v))
        return s
    if len(nums) != 10:
        raise ValueError(f"popcycle row with {len(nums)} numbers: {line.strip()!r}")
    s = ScheduleSlot(*nums)
    mode = None
    rest = toks[i:]
    k = 0
    while k < len(rest):
        t = rest[k]
        if t.lower() in ("peds", "cars"):
            mode = t.lower()
            k += 1
            continue
        if mode is None or k + 1 >= len(rest):
            raise ValueError(f"popcycle group list: {line.strip()!r}")
        (s.peds if mode == "peds" else s.cars).append((t, int(rest[k + 1])))
        k += 2
    return s


def parse_popcycle(text: str) -> dict[str, Schedule]:
    out: dict[str, Schedule] = {}
    raw = text.splitlines()
    lines = [l.split("//", 1)[0].rstrip() for l in raw]
    i = 0
    while i < len(lines):
        t = lines[i].strip()
        if t.startswith("POP_SCHEDULE:"):
            name = t.split(":", 1)[1].strip()
            i += 1
            while not name and i < len(lines):
                name = lines[i].strip()
                i += 1
            rows = []
            header: list[str] | None = None
            while i < len(lines) and not lines[i].strip().startswith("END_POP_SCHEDULE"):
                c = raw[i].strip()
                if c.startswith("//") and "#Peds" in c:
                    header = c.lstrip("/").split()
                if lines[i].strip():
                    rows.append(_slot(lines[i], header))
                i += 1
            if len(rows) not in (12, 24):
                raise ValueError(f"schedule {name}: {len(rows)} rows")
            out[name] = Schedule(name, rows[:12], rows[12:])
        i += 1
    return out


@dataclass
class ZoneBind:
    zone: str
    sp_schedule: int
    mp_schedule: int
    values: dict


def parse_zonebind(c: Pso | Meta) -> dict[str, ZoneBind]:
    r = c.root()
    zones = r.get("zones")
    out = {}
    for z in _arr(c, zones):
        v = z.values
        name = v.get("zoneName")
        if not isinstance(name, str):
            raise ValueError("zone without a name")
        out[name.lower()] = ZoneBind(name, as_hash(v.get("spName")), as_hash(v.get("mpName")),
                                     {k: x for k, x in v.items() if not isinstance(x, (StructValue, ArrayRef))})
    return out


@dataclass
class PopGroups:
    peds: dict[int, list[int]]
    vehicles: dict[int, list[int]]
    ped_flags: dict[int, int]
    veh_flags: dict[int, int]
    wildlife: list[int]


def parse_popgroups(c: Pso | Meta) -> PopGroups:
    r = c.root()
    pg = PopGroups({}, {}, {}, {}, [as_hash(x) for x in _arr(c, r.get("wildlifeHabitats"))])
    for key, models, flags in (("pedGroups", pg.peds, pg.ped_flags), ("vehGroups", pg.vehicles, pg.veh_flags)):
        for g in _arr(c, r.get(key)):
            h = as_hash(g.get("Name"))
            models[h] = [as_hash(m.get("Name")) for m in _arr(c, g.get("models"))]
            flags[h] = int(g.get("flags", 0) or 0)
    return pg


# ---------------------------------------------------------------------------
# ped models


@dataclass
class PedInfo:
    name: str
    movement_clip_set: int
    ped_type: int
    personality: int
    props: str = ""
    sexiness: int = 0
    age: int = 0
    is_streamed: bool = False
    clip_dictionary: int = 0


def parse_peds_pso(c: Pso | Meta) -> dict[str, PedInfo]:
    out = {}
    for it in _arr(c, c.root().get("InitDatas")):
        v = it.values
        n = v.get("Name")
        if not isinstance(n, str) or not n:
            raise ValueError("ped init data without a name")
        out[n.lower()] = PedInfo(n, as_hash(v.get("MovementClipSet")), as_hash(v.get("Pedtype")),
                                 as_hash(v.get("Personality")), str(v.get("PropsName") or ""),
                                 int(v.get("Sexiness", 0) or 0), int(v.get("Age", 0) or 0),
                                 bool(v.get("IsStreamedGfx", False)), as_hash(v.get("ClipDictionaryName")))
    return out


def _txt(e: ET.Element | None, tag: str, default: str = "") -> str:
    if e is None:
        return default
    x = e.find(tag)
    if x is None:
        return default
    if x.get("value") is not None:
        return x.get("value") or default
    return (x.text or default).strip()


def _h(s: str) -> int:
    return joaat(s) if s else 0


def parse_peds_xml(text: str) -> dict[str, PedInfo]:
    root = ET.fromstring(text)
    out = {}
    lst = root.find("InitDatas")
    for it in (lst if lst is not None else []):
        n = _txt(it, "Name")
        if not n:
            raise ValueError("ped init data without a name")
        out[n.lower()] = PedInfo(n, _h(_txt(it, "MovementClipSet")), _h(_txt(it, "Pedtype")), _h(_txt(it, "Personality")),
                                 _txt(it, "PropsName"), 0, 0, _txt(it, "IsStreamedGfx").lower() == "true",
                                 _h(_txt(it, "ClipDictionaryName")))
    return out


def parse_model_sets(text: str) -> dict[str, list[tuple[str, float]]]:
    """CAmbientModelSets XML: set name -> [(model, probability)]."""
    root = ET.fromstring(text)
    out = {}
    sets = root.find("ModelSets")
    for it in (sets if sets is not None else []):
        name = _txt(it, "Name")
        if not name:
            raise ValueError("model set without a name")
        models = []
        ms = it.find("Models")
        for m in (ms if ms is not None else []):
            models.append((_txt(m, "Name"), float(_txt(m, "Probability", "1") or 1)))
        out[name] = models
    return out


# ---------------------------------------------------------------------------
# scenarios and clips


@dataclass
class ConditionalAnim:
    name: str
    prop_set: str
    probability: float
    male: bool | None  # CScenarioConditionIsMale result, None = either
    base: list[str]
    enters: list[str]
    exits: list[str]
    variations: list[str]


@dataclass
class ScenarioInfo:
    name: str
    kind: str
    prop: str
    flags: list[str]
    anims: list[ConditionalAnim]
    time_til_leaves: float = -1.0


def _clipsets(e: ET.Element | None) -> list[str]:
    if e is None:
        return []
    return [(_txt(i, "ClipSet")) for i in e if _txt(i, "ClipSet")]


def _cond_anim(it: ET.Element) -> ConditionalAnim:
    male = None
    conds = it.find("Conditions")
    for c in (conds if conds is not None else []):
        if c.get("type") == "CScenarioConditionIsMale":
            male = _txt(c, "Result").lower() == "true"
    return ConditionalAnim(_txt(it, "Name"), _txt(it, "PropSet"), float(_txt(it, "Probability", "0") or 0), male,
                           _clipsets(it.find("BaseAnims")), _clipsets(it.find("Enters")), _clipsets(it.find("Exits")),
                           _clipsets(it.find("Variations")))


def parse_scenarios_meta(text: str) -> dict[str, ScenarioInfo]:
    root = ET.fromstring(text)
    out = {}
    sc = root.find("Scenarios")
    for it in (sc if sc is not None else []):
        name = _txt(it, "Name")
        if not name:
            raise ValueError("scenario without a name")
        anims = []
        g = it.find("ConditionalAnimsGroup")
        ca = g.find("ConditionalAnims") if g is not None else None
        for a in (ca if ca is not None else []):
            anims.append(_cond_anim(a))
        out[name] = ScenarioInfo(name, it.get("type", ""), _txt(it, "PropName"), _txt(it, "Flags").split(), anims,
                                 float(_txt(it, "TimeTilPedLeaves", "-1") or -1))
    return out


def parse_conditional_anims(text: str) -> dict[str, list[ConditionalAnim]]:
    root = ET.fromstring(text)
    out = {}
    grp = root.find("ConditionalAnimsGroup")
    for g in (grp if grp is not None else []):
        ca = g.find("ConditionalAnims")
        out[_txt(g, "Name")] = [_cond_anim(a) for a in (ca if ca is not None else [])]
    return out


@dataclass
class ClipSet:
    dictionary: int
    clips: list[int]
    fallback: int


def parse_clip_sets(c: Pso) -> dict[int, ClipSet]:
    r = c.root()
    sets = r.get("clipSets")
    if not isinstance(sets, dict):
        raise ValueError("clip_sets without a clipSets map")
    out = {}
    for k, v in sets.items():
        if v is None:
            continue
        items = v.get("clipItems")
        out[as_hash(k)] = ClipSet(as_hash(v.get("clipDictionaryName")),
                                  [as_hash(x) for x in (items.keys() if isinstance(items, dict) else [])],
                                  as_hash(v.get("fallbackId")))
    return out


def parse_clip_sets_xml(text: str) -> dict[int, ClipSet]:
    """DLC clip_sets.xml (fwClipSetManager XML): <clipSets><Item key=..> <clipDictionaryName> ..."""
    root = ET.fromstring(text)
    out = {}
    cs = root.find("clipSets")
    for it in (cs if cs is not None else []):
        key = it.get("key") or ""
        clips = []
        ci = it.find("clipItems")
        for x in (ci if ci is not None else []):
            if x.get("key"):
                clips.append(joaat(x.get("key")))
        out[joaat(key)] = ClipSet(_h(_txt(it, "clipDictionaryName")), clips, _h(_txt(it, "fallbackId")))
    return out


# ---------------------------------------------------------------------------
# scenario points


@dataclass
class ScenarioPoint:
    type: int  # scenario type hash
    pos: tuple[float, float, float]
    heading: float  # radians, GTA (0 = +Y, counter-clockwise)
    model_set: int
    time_start: int
    time_end: int
    probability: int
    time_till_leaves: int
    flags: int
    interior: int = 0
    required_imap: int = 0
    available_mp_sp: int = 0
    radius: int = 0
    source: str = "region"
    vehicle: bool = False  # model set from VehicleModelSetNames (vehicle scenario types)


@dataclass
class ScenarioRegion:
    points: list[ScenarioPoint]
    cluster_points: int
    entity_overrides: int
    chain_nodes: int
    chain_edges: int
    chains: int
    lookups: dict[str, list[int]]


def _region_point(p: StructValue, lk: dict[str, list[int]], src: str, vehicle_types: set[int] | None) -> ScenarioPoint:
    v = p.values

    def look(key: str, i: int) -> int:
        arr = lk.get(key, [])
        if 0 <= i < len(arr):
            # regions whose look-up lists have entries start them with "none"
            # (index 0 = no interior / no required imap)
            return 0 if arr[i] == _NONE_HASH else arr[i]
        if i == 0:
            return 0
        raise ValueError(f"scenario point {key} index {i} beyond {len(arr)}")

    pd = v["vPositionAndDirection"]
    typ = look("TypeNames", int(v["iType"]))
    # ModelSetId indexes VehicleModelSetNames for vehicle scenario types (planes,
    # parked cars...) and PedModelSetNames otherwise
    msi = int(v.get("ModelSetId", 0))
    if vehicle_types is not None:
        veh = typ in vehicle_types
    else:
        veh = msi >= len(lk.get("PedModelSetNames", [])) and msi < len(lk.get("VehicleModelSetNames", []))
    return ScenarioPoint(typ, (pd[0], pd[1], pd[2]), pd[3],
                         look("VehicleModelSetNames" if veh else "PedModelSetNames", msi), int(v.get("iTimeStartOverride", 0)),
                         int(v.get("iTimeEndOverride", 0)), int(v.get("iProbability", 0)),
                         int(v.get("iTimeTillPedLeaves", 0)), int(v.get("Flags", 0)),
                         look("InteriorNames", int(v.get("iInterior", 0))),
                         look("RequiredIMapNames", int(v.get("iRequiredIMapId", 0))),
                         int(v.get("uAvailableInMpSp", 0)), int(v.get("iRadius", 0)), src, veh)


def parse_scenario_region(c: Meta | Pso, vehicle_types: set[int] | None = None) -> ScenarioRegion:
    r = c.root()
    if r.type_name != "CScenarioPointRegion":
        raise ValueError(f"not a scenario region ({r.type_name})")
    lk_sv = r.get("LookUps")
    lk = {}
    if isinstance(lk_sv, StructValue):
        for k, x in lk_sv.values.items():
            lk[k] = [as_hash(h) for h in _arr(c, x)]
    pts = []
    cont = r.get("Points")
    if isinstance(cont, StructValue):
        for p in _arr(c, cont.get("MyPoints")):
            pts.append(_region_point(p, lk, "region", vehicle_types))
    ncl = 0
    for cl in _arr(c, r.get("Clusters")):
        cc = cl.get("Points")
        if isinstance(cc, StructValue):
            for p in _arr(c, cc.get("MyPoints")):
                pts.append(_region_point(p, lk, "cluster", vehicle_types))
                ncl += 1
    cg = r.get("ChainingGraph")
    cn = ce = ch = 0
    if isinstance(cg, StructValue):
        cn = len(_arr(c, cg.get("Nodes")))
        ce = len(_arr(c, cg.get("Edges")))
        ch = len(_arr(c, cg.get("Chains")))
    return ScenarioRegion(pts, ncl, len(_arr(c, r.get("EntityOverrides"))), cn, ce, ch, lk)


def parse_sp_manifest(c: Pso | Meta) -> list[dict]:
    r = c.root()
    out = []
    for d in _arr(c, r.get("RegionDefs")):
        aabb = d.get("AABB")
        out.append({"name": as_hash(d.get("Name")),
                    "min": list(aabb.get("min", (0, 0, 0))[:3]) if isinstance(aabb, StructValue) else None,
                    "max": list(aabb.get("max", (0, 0, 0))[:3]) if isinstance(aabb, StructValue) else None})
    return out


@dataclass
class SpawnPointDef:
    archetype: int
    offset: tuple[float, float, float]
    rotation: tuple[float, float, float, float]
    spawn_type: int
    ped_type: int
    start: int
    end: int
    probability: float
    time_till_leaves: float
    radius: float
    flags: int


def ytyp_spawn_points(c: Meta | Pso) -> tuple[list[SpawnPointDef], int]:
    """CExtensionDefSpawnPoint extensions of a YTYP's archetypes; also returns
    the number of extensions of any kind seen."""
    r = c.root()
    out = []
    n_ext = 0
    for a in _arr(c, r.get("archetypes")):
        name = as_hash(a.get("name"))
        for e in _arr(c, a.get("extensions")):
            n_ext += 1
            if e.type_name != "CExtensionDefSpawnPoint":
                continue
            v = e.values
            out.append(SpawnPointDef(name, tuple(v.get("offsetPosition", (0, 0, 0))[:3]),
                                     tuple(v.get("offsetRotation", (0, 0, 0, 1))[:4]), as_hash(v.get("spawnType")),
                                     as_hash(v.get("pedType")), int(v.get("start", 0) or 0), int(v.get("end", 0) or 0),
                                     float(v.get("probability", 0) or 0), float(v.get("timeTillPedLeaves", 0) or 0),
                                     float(v.get("radius", 0) or 0), int(v.get("flags", 0) or 0)))
    return out, n_ext


def hours_active(start: int, end: int, hour: float) -> bool:
    """Scenario time window (start == end: always)."""
    if start == end:
        return True
    h = int(hour) % 24
    return start <= h < end if start < end else (h >= start or h < end)
