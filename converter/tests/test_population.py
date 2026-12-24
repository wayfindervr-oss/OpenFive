"""Peds and traffic data parsers on synthetic files (no game data)."""

from __future__ import annotations

import json
import struct

import numpy as np
import pytest

from gta5 import population as pop
from gta5.hashes import joaat, meta_hash
from gta5.meta import Pso
from gta5.paths import cache_dir, install_present
from gta5.ynd import parse_ynd, parse_ynd_file
from gta5.ynv import cell_name, parse_ynv
from synth import PsoBuilder
from synth_resources import ResBuilder

# ---------------------------------------------------------------------------
# YND


def _node(area: int, nid: int, x: float, y: float, z: float, first_link: int, nlinks: int,
          flags=(0, 0, 0, 0, 0), speed: int = 1, street: int = 0) -> bytes:
    f0, f1, f2, f3, f4 = flags
    return b"\0" * 16 + struct.pack("<HHIHHhhBBhBBBB", area, nid, street, 0, first_link, int(x * 4), int(y * 4),
                                    f0, f1, int(z * 32), f2, (nlinks << 3) | (speed << 1), f3, f4)


def _link(area: int, nid: int, fwd: int, back: int, length: int, offset: int = 0, neg: bool = False,
          narrow: bool = False) -> bytes:
    f1 = (offset << 4) | (0x80 if neg else 0) | (2 if narrow else 0)
    f2 = (fwd << 5) | (back << 2)
    return struct.pack("<HHBBBB", area, nid, 0, f1, f2, length)


def build_ynd():
    rb = ResBuilder()
    root = rb.alloc(0x70)
    # three vehicle nodes in a line (the middle one a traffic-light junction) + one ped crossing node
    nodes = (_node(5, 0, 10.0, 20.0, 30.0, 0, 1, speed=2)
             + _node(5, 1, 20.0, 20.0, 30.5, 1, 2, flags=(0, 15 << 3, 4, 0, 7))
             + _node(5, 2, 30.0, 20.0, 31.0, 3, 1)
             + _node(5, 3, 20.0, 25.0, 30.5, 4, 0, flags=(0, 10 << 3, 0, 0, 0)))
    links = (_link(5, 1, 2, 1, 10) + _link(5, 0, 1, 2, 10) + _link(5, 2, 1, 1, 10, offset=7, neg=True)
             + _link(5, 1, 1, 1, 10, narrow=True))
    np_ = rb.data(nodes)
    lp = rb.data(links)
    hm = rb.data(bytes([1, 2, 3, 4]))
    jp = rb.data(struct.pack("<hhhhHBB", int(31.0 * 32), 80, 80, int(30.0 * 32), 0, 2, 2))
    rp = rb.data(struct.pack("<HHHH", 5, 1, 0, 0))
    rb.put(root, "<IIQ", 0, 1, 0)
    rb.put(root + 0x10, "<QIII", np_, 4, 3, 1)
    rb.put(root + 0x28, "<QI", lp, 4)
    rb.put(root + 0x38, "<QQ", jp, hm)
    rb.put(root + 0x50, "<QHH", rp, 1, 1)
    rb.put(root + 0x60, "<II", 1, 4)
    return rb.resource("nodes5.ynd", 1)


def test_ynd_nodes_links_junctions() -> None:
    f = parse_ynd_file(build_ynd())
    assert f.vehicle_count == 3 and f.ped_count == 1 and len(f.nodes) == 4
    a, j, b, ped = f.nodes
    assert a.pos == (10.0, 20.0, 30.0) and a.vehicle and a.speed == 2
    assert j.special == 15 and j.is_junction and j.density == 7 and j.junction == 0
    assert ped.is_ped and not ped.vehicle and ped.special == 10
    l0 = a.link_info[0]
    assert (l0.lanes_forward, l0.lanes_backward, l0.length) == (2, 1, 10)
    assert j.link_info[1].lane_offset == pytest.approx(-0.5) and b.link_info[0].narrow
    assert len(f.junctions) == 1 and f.junctions[0].pos == (20.0, 20.0) and f.junctions[0].heightmap == bytes([1, 2, 3, 4])
    # the old API is unchanged
    assert [n.links for n in parse_ynd(build_ynd())][1] == [(5, 0, 10), (5, 2, 10)]


def test_ynd_junction_record_and_right_of_way_flags() -> None:
    f = parse_ynd_file(build_ynd())
    a, j, b, _ped = f.nodes
    rec = j.jrec
    assert rec is f.junctions[0] and a.jrec is None
    # 2 x 2 samples 2 m apart from the record's corner (20, 20); bytes 0..255 between min and max z
    assert rec.box == (20.0, 20.0, 22.0, 22.0)
    assert rec.height_at(20.0, 20.0) == pytest.approx(30.0 + 1 / 255.0)
    assert rec.height_at(22.0, 22.0) == pytest.approx(30.0 + 4 / 255.0)
    assert rec.height_at(25.0, 20.0) is None
    assert not (a.cannot_go_left or a.slip_road or a.keep_left or a.keep_right or a.no_big_vehicles)


def test_junction_rows_and_tiles() -> None:
    from gta5 import popexport as pe
    from gta5.ynd import PathNode, YndJunction

    rec = YndJunction((100.0, -50.0), 29.0, 31.0, (5, 3), bytes(15))
    hub = PathNode(1, 7, (104.0, -48.0, 30.0), 0, True, (0, 0, 4, 0, 0), jrec=rec)
    stop = PathNode(1, 8, (90.0, -48.0, 30.0), 0, True, (128 | 2, 15 << 3, 0, 0, 0))
    plain = PathNode(1, 9, (80.0, -48.0, 30.0), 0, True, (2, 0, 0, 0, 0))
    ped = PathNode(1, 10, (80.0, -40.0, 30.0), 0, False, (128, 0, 0, 0, 0))
    unflagged_rec = PathNode(1, 11, (300.0, 10.0, 30.0), 0, True, (0, 1 | 4, 0, 0, 0), jrec=rec)
    assert pe.junction_row(hub) == [1, 7, pe.JX_RECORD, 100.0, -50.0, 108.0, -46.0, 29.0, 31.0]
    assert pe.junction_row(stop) == [1, 8, pe.JX_CANNOT_GO_LEFT]
    assert pe.junction_row(plain) is None and pe.junction_row(ped) is None
    # a record on a node without the junction flag: only its other bits
    assert pe.junction_row(unflagged_rec) == [1, 11, pe.JX_SLIP | pe.JX_KEEP_RIGHT]
    tiles = pe.junction_tiles({(1, 7): hub, (1, 8): stop, (1, 9): plain, (1, 11): unflagged_rec}, 500.0, 40.0)
    assert sorted(tiles) == ["t0_-1", "t0_0"]
    assert [r[1] for r in tiles["t0_-1"]] == [7, 8, 11] and [r[1] for r in tiles["t0_0"]] == [11]


_TEMPLATE_XML = """<?xml version="1.0" encoding="UTF-8"?>
<CJunctionTemplateArray>
  <Entries>
    <Item>
      <iFlags value="1" />
      <iNumJunctionNodes value="1" />
      <iNumEntrances value="2" />
      <iNumPhases value="3" />
      <fSearchDistance value="0.000000" />
      <fPhaseOffset value="2.500000" />
      <vJunctionNodePositions content="vector3_array">
        104.000000 -48.000000 30.000000
        0.000000 0.000000 0.000000
      </vJunctionNodePositions>
      <Entrances>
        <Item>
          <vNodePosition x="90.000000" y="-48.000000" z="30.000000" />
          <iPhase value="1" />
          <fStoppingDistance value="1.800000" />
          <bCanTurnRightOnRedLight value="true" />
          <bLeftLaneIsAheadOnly value="true" />
          <bRightLaneIsRightOnly value="false" />
          <iLeftFilterLanePhase value="-1" />
        </Item>
        <Item>
          <vNodePosition x="118.000000" y="-48.000000" z="30.000000" />
          <iPhase value="0" />
          <fStoppingDistance value="0.500000" />
          <bCanTurnRightOnRedLight value="false" />
          <bLeftLaneIsAheadOnly value="false" />
          <bRightLaneIsRightOnly value="true" />
          <iLeftFilterLanePhase value="0" />
        </Item>
        <Item>
          <vNodePosition x="0.000000" y="0.000000" z="0.000000" />
          <iPhase value="0" />
        </Item>
      </Entrances>
      <PhaseTimings>
        <Item><fStartTime value="0.000000" /><fDuration value="10.000000" /></Item>
        <Item><fStartTime value="10.000000" /><fDuration value="10.000000" /></Item>
        <Item><fStartTime value="20.000000" /><fDuration value="15.000000" /></Item>
        <Item><fStartTime value="0.000000" /><fDuration value="0.000000" /></Item>
      </PhaseTimings>
    </Item>
    <Item>
      <iFlags value="0" />
      <iNumJunctionNodes value="0" />
      <iNumEntrances value="0" />
      <iNumPhases value="0" />
    </Item>
  </Entries>
</CJunctionTemplateArray>
"""


def test_junction_templates_parse_and_match() -> None:
    """junctions.xml (CJunctionTemplateArray, synthetic): the used slots only, then matched onto YND nodes."""
    from gta5 import popexport as pe
    from gta5.ynd import PathNode

    ts = pe.parse_junction_templates(_TEMPLATE_XML)
    assert len(ts) == 2
    t = ts[0]
    assert t["nodes"] == [(104.0, -48.0, 30.0)] and t["offset"] == pytest.approx(2.5)
    assert [p[1] for p in t["phases"]] == [10.0, 10.0, 15.0]
    assert len(t["entrances"]) == 2
    e0, e1 = t["entrances"]
    assert e0["phase"] == 1 and e0["right_on_red"] and e0["left_ahead_only"] and not e0["right_right_only"]
    assert e1["phase"] == 0 and e1["right_right_only"] and e1["left_filter"] == 0
    assert e0["stop"] == pytest.approx(1.8)
    hub = PathNode(1, 7, (104.2, -48.1, 30.2), 0, True, (0, 0, 4, 0, 0))
    west = PathNode(1, 8, (90.1, -48.0, 30.0), 0, True, (0, 15 << 3, 0, 0, 0))
    plain = PathNode(1, 9, (60.0, -48.0, 30.0), 0, True, (0, 0, 0, 0, 0))
    rows, st = pe.template_rows(ts, {(1, 7): hub, (1, 8): west, (1, 9): plain})
    assert st["templates"] == 1 and st["no_phases"] == 1 and st["entrance_unmatched"] == 1
    assert rows == [[1, 7, 2.5, [10.0, 10.0, 15.0], [
        [1, 8, 90.0, -48.0, 1, 1.8, pe.JT_RIGHT_ON_RED | pe.JT_LEFT_AHEAD_ONLY, -1],
        [-1, -1, 118.0, -48.0, 0, 0.5, pe.JT_RIGHT_RIGHT_ONLY, 0]]]]
    tiles = pe.template_tiles(rows, {(1, 7): hub}, 500.0, 120.0)
    assert sorted(tiles) == ["t-1_-1", "t-1_0", "t0_-1", "t0_0"]
    # a junction node that is not a YND junction: no row
    hub_plain = PathNode(1, 7, (104.0, -48.0, 30.0), 0, True, (0, 0, 0, 0, 0))
    assert pe.template_rows(ts, {(1, 7): hub_plain})[0] == []


@pytest.mark.skipif(not install_present() or not (cache_dir() / "gta5_keys").exists(), reason="needs the install + keys")
def test_junction_templates_legion_real() -> None:
    """The install's junctions.xml: Legion's (255.5, -946) junction (464:159) has its own plan of 3 phases, its north
    and south light stops (464:171, 464:127) in different phases."""
    from gta5.assets import ArchiveCache
    from gta5.popexport import load_junction_templates

    ts = load_junction_templates(ArchiveCache())
    assert len(ts) > 100
    t = next(t for t in ts if t["nodes"] and abs(t["nodes"][0][0] - 255.5) < 0.5 and abs(t["nodes"][0][1] + 946.0) < 0.5)
    assert len(t["phases"]) == 3
    ph = {(round(e["pos"][0]), round(e["pos"][1])): e["phase"] for e in t["entrances"]}
    assert ph[(252, -932)] != ph[(258, -963)]


@pytest.mark.skipif(not install_present() or not (cache_dir() / "gta5_keys").exists(), reason="needs the install + keys")
def test_junctions_legion_hub_real() -> None:
    """Legion's (172.5, -818.2) hub (nodes464.ynd): a junction record whose 48 x 52 m grid has the node near its
    centre, and "cannot go left" on its two-lane east / west light stops (464:420, 464:424)."""
    import sys
    from pathlib import Path

    sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
    from pop_listing import load_listing  # type: ignore

    from gta5.assets import ArchiveCache
    from gta5.popexport import PATHS_RPF_UPDATE

    listing = load_listing()
    loc = next((a, e) for a, e, _v, _s in listing["paths"] if a.lower() == PATHS_RPF_UPDATE and e.lower() == "nodes464.ynd")
    nodes = {n.id: n for n in parse_ynd_file(ArchiveCache().read(loc)).nodes}
    hub = nodes[425]
    assert hub.is_junction and hub.jrec is not None
    x0, y0, x1, y1 = hub.jrec.box
    assert x0 < hub.pos[0] < x1 and y0 < hub.pos[1] < y1 and x1 - x0 > 40.0
    assert nodes[420].cannot_go_left and nodes[424].cannot_go_left and nodes[420].special == 15


def test_ynd_rejects_bad_counts() -> None:
    r = build_ynd()
    data = bytearray(r.data)
    struct.pack_into("<I", data, 0x18, 9)  # node count != vehicle + ped
    r.data = bytes(data)
    with pytest.raises(ValueError):
        parse_ynd_file(r)


# ---------------------------------------------------------------------------
# YNV


def _navlist(rb: ResBuilder, items: bytes, count: int) -> int:
    ip = rb.data(items)
    part = rb.data(struct.pack("<QII", ip, count, 0))
    offs = rb.data(struct.pack("<I", 0))
    lst = rb.alloc(48)
    rb.put(lst, "<IIIIQQI", 0, 1, count, 0, part, offs, 1)
    return lst


def build_ynv():
    rb = ResBuilder()
    root = rb.alloc(0x170)
    size = (150.0, 150.0, 20.0)
    mn = (-900.0, -900.0, 10.0)
    q = lambda x, y, z: struct.pack("<HHH", round((x - mn[0]) / size[0] * 65535), round((y - mn[1]) / size[1] * 65535),  # noqa: E731
                                    round((z - mn[2]) / size[2] * 65535))
    verts = q(-890, -890, 15) + q(-880, -890, 15) + q(-880, -880, 15) + q(-890, -880, 15) + q(-870, -890, 15)
    vl = _navlist(rb, verts, 5)
    idx = struct.pack("<7H", 0, 1, 2, 3, 1, 4, 2)
    il = _navlist(rb, idx, 7)
    none = 0x3FFF << 5
    # poly 0 (quad) shares edge 1-2 with poly 1 (triangle)
    edges = b"".join(struct.pack("<II", 0, v) for v in (none, 1 << 5, none, none, none, none, 0 << 5))
    el = _navlist(rb, edges, 7)
    poly = lambda f0, f1, n, s: struct.pack("<HHHH", f0, n << 5, s, 3434) + b"\0" * 16 + b"\0" * 12 + struct.pack("<III", f1, 0, 0)  # noqa: E731
    pl = _navlist(rb, poly(4, 0, 4, 0) + poly(0, 1024, 3, 4), 2)
    pts = rb.data(struct.pack("<HHHBB", 100, 200, 300, 64, 1))
    sdata = rb.data(struct.pack("<IIQQHHI", 0, 0, 0, pts, 0, 1, 0))
    sector = rb.alloc(96)
    rb.put(sector, "<4f4f", mn[0], mn[1], mn[2], float("nan"), mn[0] + 150, mn[1] + 150, mn[2] + 20, float("nan"))
    rb.put(sector + 0x2C, "<QQQQQ", sdata, 0, 0, 0, 0)
    rb.put(root, "<IIQ", 0, 1, 0)
    rb.put(root + 0x10, "<II", 3, 0x10011)
    rb.put(root + 0x60, "<3f", *size)
    rb.put(root + 0x70, "<Q", vl)
    rb.put(root + 0x80, "<QQI", il, el, 7)
    rb.put(root + 0x94, "<3I", 2, 3434, 3435)
    rb.put(root + 0x118, "<QQQQ", pl, sector, 0, 0)
    rb.put(root + 0x138, "<7I", 5, 2, 3434, 0, 1, 0, 0)
    return rb.resource("navmesh[102][102].ynv", 2)


def test_ynv_polys_neighbours_points() -> None:
    nm = parse_ynv(build_ynv())
    assert nm.area_id == 3434 and len(nm.vertices) == 5 and len(nm.polys) == 2
    assert np.allclose(nm.poly_vertices(0)[0], (-890, -890, 15), atol=0.01)
    assert nm.polys["flags0"][0] & 4 and nm.polys["flags1"][1] & 1024
    assert nm.poly_neighbours(0) == [(3434, 1)] and nm.poly_neighbours(1) == [(3434, 0)]
    assert np.allclose(nm.centroids()[0], (-885, -885, 15), atol=0.01)
    assert len(nm.points) == 1 and nm.points[0][3:] == (64, 1)
    assert cell_name(-885, -885) == "navmesh[102][102].ynv" and cell_name(195, -934) == "navmesh[123][99].ynv"


# ---------------------------------------------------------------------------
# text formats

POPZONE = """# test
zone
Z_A, 0.0, 0.0, 0.0, 100.0, 100.0, 50.0, Big, 0
Z_B, 10.0, 10.0, 0.0, 20.0, 20.0, 50.0, Small, 0
end
"""

ROW = "      04     30        60      20         40           1           0           8          5                   5"


def _popcycle(n: int = 12) -> str:
    rows = "\n".join(f"{ROW}   peds  Group_A 70  Group_B 30  cars  VEH_MID 100" for _ in range(n))
    return f"// comment\nPOP_SCHEDULE:\nTEST_SCHED\n// Weekday\n{rows}\nEND_POP_SCHEDULE\n"


def test_popzone_and_zone_at() -> None:
    z = pop.parse_popzone_ipl(POPZONE)
    assert [b.id for b in z] == ["Z_A", "Z_B"] and z[1].label == "Small"
    assert pop.zone_at(z, 15, 15).id == "Z_B" and pop.zone_at(z, 50, 50).id == "Z_A" and pop.zone_at(z, -1, 5) is None
    with pytest.raises(ValueError):
        pop.parse_popzone_ipl("zone\nZ, 1, 2\nend\n")


def test_popcycle() -> None:
    s = pop.parse_popcycle(_popcycle())["TEST_SCHED"]
    sl = s.slot(14.5)
    assert len(s.weekday) == 12 and not s.weekend
    assert (sl.max_peds, sl.max_scenario_peds, sl.max_cars) == (4, 30, 60)
    assert sl.peds == [("Group_A", 70), ("Group_B", 30)] and sl.cars == [("VEH_MID", 100)]
    with pytest.raises(ValueError):
        pop.parse_popcycle(_popcycle(5))
    legacy = ("POP_SCHEDULE:\nOLD\n//  #Peds  #Scenario #Cars  #prkdcrs    PercCopCars PercCopPed  _GROUP_A  VEH_BORING\n"
              + "\n".join("  15 15 4 25 3 0 -100 7" for _ in range(12)) + "\nEND_POP_SCHEDULE\n")
    old = pop.parse_popcycle(legacy)["OLD"].weekday[0]
    assert old.max_peds == 15 and old.peds == [("_GROUP_A", -100)] and old.cars == [("VEH_BORING", 7)]


SCENARIOS = """<?xml version="1.0"?>
<CScenarioInfoManager><Scenarios>
  <Item type="CScenarioPlayAnimsInfo"><Name>WORLD_HUMAN_SMOKING</Name><PropName />
    <Flags>AllowConversations BlockGestures</Flags><TimeTilPedLeaves value="-1.0" />
    <ConditionalAnimsGroup><Name>WORLD_HUMAN_SMOKING</Name><ConditionalAnims>
      <Item><Name>SMOKE_MALE</Name><PropSet>CIGARETTES</PropSet><Probability value="50.0" />
        <Conditions><Item type="CScenarioConditionIsMale"><Result>True</Result></Item></Conditions>
        <BaseAnims><Item type="CConditionalClipSet"><ClipSet>AMB@SMOKE@BASE</ClipSet></Item></BaseAnims>
        <Enters><Item type="CConditionalClipSet"><ClipSet>AMB@SMOKE@ENTER</ClipSet></Item></Enters>
        <Exits /><Variations /></Item>
    </ConditionalAnims></ConditionalAnimsGroup></Item>
  <Item type="CScenarioVehicleInfo"><Name>WORLD_VEHICLE_PARK</Name></Item>
</Scenarios></CScenarioInfoManager>"""

MODELSETS = """<CAmbientModelSets><ModelSets><Item type="CAmbientModelSet"><Name>BUSINESS</Name><Models>
  <Item><Name>A_M_Y_Business_01</Name><Variations type="NULL" /><Probability value="0.5" /></Item>
</Models></Item></ModelSets></CAmbientModelSets>"""

PEDS_XML = """<CPedModelInfo__InitDataList><InitDatas><Item><Name>A_M_Y_Test_01</Name><PropsName>null</PropsName>
  <MovementClipSet>move_m@generic</MovementClipSet><Pedtype>CIVMALE</Pedtype><Personality>YOUNGAVERAGEMALE</Personality>
  <IsStreamedGfx value="false" /></Item></InitDatas></CPedModelInfo__InitDataList>"""


def test_xml_metas() -> None:
    sc = pop.parse_scenarios_meta(SCENARIOS)
    s = sc["WORLD_HUMAN_SMOKING"]
    assert s.kind == "CScenarioPlayAnimsInfo" and s.flags == ["AllowConversations", "BlockGestures"]
    a = s.anims[0]
    assert a.male is True and a.base == ["AMB@SMOKE@BASE"] and a.enters == ["AMB@SMOKE@ENTER"] and a.prop_set == "CIGARETTES"
    assert sc["WORLD_VEHICLE_PARK"].anims == []
    assert pop.parse_model_sets(MODELSETS) == {"BUSINESS": [("A_M_Y_Business_01", 0.5)]}
    p = pop.parse_peds_xml(PEDS_XML)["a_m_y_test_01"]
    assert p.movement_clip_set == joaat("move_m@generic") and p.ped_type == joaat("civmale")
    assert pop.hours_active(11, 15, 14) and not pop.hours_active(11, 15, 16) and pop.hours_active(20, 6, 2)
    assert pop.hours_active(0, 0, 13)


# ---------------------------------------------------------------------------
# PSO formats

ST, U32, F32, S32, U8, BOOL = 11, 6, 7, 5, 2, 0
STRUCT, ARRAY, MAP, VEC4 = 12, 13, 16, 10


def _array_cell(block: int, count: int) -> bytes:
    return struct.pack(">IIHHI", block, 0, count, count, 0)


def test_popgroups_and_zonebind_pso() -> None:
    b = PsoBuilder()
    models = b.add_block(meta_hash("CPopModelAndVariations"), struct.pack(">II", joaat("a_m_y_one"), 0)
                         + struct.pack(">II", joaat("a_m_y_two"), 0))
    grp = b.add_block(meta_hash("CPopulationGroup"), struct.pack(">I", joaat("group_a")) + b"\0" * 4
                      + _array_cell(models, 2) + struct.pack(">I", 6) + b"\0" * 4)
    root = b.add_block(meta_hash("CPopGroupList"), _array_cell(grp, 1) + _array_cell(0, 0))
    b.add_struct("CPopModelAndVariations", 8, [("Name", ST, 7, 0, 0), ("Variations", U32, 0, 4, 0)])
    b.add_struct("CPopulationGroup", 32, [("Name", ST, 7, 0, 0), ("ARRAYINFO", STRUCT, 0, 0, meta_hash("CPopModelAndVariations")),
                                          ("models", ARRAY, 0, 8, 1), ("flags", U32, 0, 24, 0)])
    b.add_struct("CPopGroupList", 32, [("ARRAYINFO", STRUCT, 0, 0, meta_hash("CPopulationGroup")), ("pedGroups", ARRAY, 0, 0, 0),
                                       ("vehGroups", ARRAY, 0, 16, 0)])
    g = pop.parse_popgroups(Pso(b.build(root)))
    assert g.peds == {joaat("group_a"): [joaat("a_m_y_one"), joaat("a_m_y_two")]} and g.ped_flags[joaat("group_a")] == 6

    z = PsoBuilder()
    zb = z.add_block(meta_hash("CPopZoneData__sZone"), b"Legs1".ljust(16, b"\0") + struct.pack(">II", joaat("pillbox"), joaat("net_down_town")))
    zr = z.add_block(meta_hash("CPopZoneData"), _array_cell(zb, 1))
    z.add_struct("CPopZoneData__sZone", 24, [("zoneName", ST, 0, 0, 16 << 16), ("spName", ST, 7, 16, 0), ("mpName", ST, 7, 20, 0)])
    z.add_struct("CPopZoneData", 16, [("ARRAYINFO", STRUCT, 0, 0, meta_hash("CPopZoneData__sZone")), ("zones", ARRAY, 0, 0, 0)])
    zbd = pop.parse_zonebind(Pso(z.build(zr)))
    assert zbd["legs1"].sp_schedule == joaat("pillbox") and zbd["legs1"].mp_schedule == joaat("net_down_town")


def test_clip_sets_map() -> None:
    """fwClipSetManager.clipSets is a PSO map (Key hash -> fwClipSet pointer)."""
    b = PsoBuilder()
    cs = b.add_block(meta_hash("fwClipSet"), struct.pack(">II", joaat("amb@smoke@dict"), 0) + b"\0" * 24)
    entries = b.add_block(meta_hash("ClipSetMapEntry"), struct.pack(">I", joaat("amb@smoke@base")) + b"\0" * 4
                          + struct.pack(">I", cs) + b"\0" * 4)
    root = b.add_block(meta_hash("fwClipSetManager"), b"\0" * 8 + _array_cell(entries, 1) + b"\0" * 8)
    b.add_struct("fwClipSet", 32, [("clipDictionaryName", ST, 7, 0, 0), ("fallbackId", ST, 7, 4, 0)])
    b.add_struct("ClipSetMapEntry", 16, [("Key", ST, 7, 0, 0), ("Item", STRUCT, 3, 8, 0)])
    b.add_struct("fwClipSetManager", 32, [("clipSets", MAP, 1, 0, 0)])
    sets = pop.parse_clip_sets(Pso(b.build(root)))
    assert sets[joaat("amb@smoke@base")].dictionary == joaat("amb@smoke@dict")


def test_scenario_region_pso() -> None:
    b = PsoBuilder()
    pt = lambda t, ms, x: struct.pack(">BBBBBBBBBBBB", t, ms, 0, 0, 0, 0, 11, 15, 0, 0, 0, 0) + struct.pack(">I", 0) + struct.pack(">4f", x, 2.0, 3.0, 1.5)  # noqa: E731
    pts = b.add_block(meta_hash("CScenarioPoint"), pt(1, 1, 1.0) + pt(0, 0, 5.0))
    types = b.add_block(0x4A, struct.pack(">II", joaat("WORLD_HUMAN_SMOKING"), joaat("WORLD_VEHICLE_PARK")))
    psets = b.add_block(0x4A, struct.pack(">I", joaat("none")))
    vsets = b.add_block(0x4A, struct.pack(">II", joaat("none"), joaat("cars")))
    lk = b.add_block(meta_hash("CScenarioPointLookUps"), _array_cell(types, 2) + _array_cell(psets, 1) + _array_cell(vsets, 2))
    cont = b.add_block(meta_hash("CScenarioPointContainer"), _array_cell(0, 0) + _array_cell(pts, 2))
    root = b.add_block(meta_hash("CScenarioPointRegion"), struct.pack(">I", cont) + b"\0" * 4 + struct.pack(">I", lk) + b"\0" * 4)
    b.add_struct("CScenarioPoint", 32, [("iType", U8, 0, 0, 0), ("ModelSetId", U8, 0, 1, 0), ("iTimeStartOverride", U8, 0, 6, 0),
                                        ("iTimeEndOverride", U8, 0, 7, 0), ("Flags", U32, 0, 12, 0),
                                        ("vPositionAndDirection", VEC4, 0, 16, 0)])
    hash_arr = [("ARRAYINFO", ST, 7, 0, 0)]
    b.add_struct("CScenarioPointLookUps", 48, hash_arr + [("TypeNames", ARRAY, 0, 0, 0), ("PedModelSetNames", ARRAY, 0, 16, 0),
                                                          ("VehicleModelSetNames", ARRAY, 0, 32, 0)])
    b.add_struct("CScenarioPointContainer", 32, [("ARRAYINFO", STRUCT, 0, 0, meta_hash("CScenarioPoint")),
                                                 ("LoadSavePoints", ARRAY, 0, 0, 0), ("MyPoints", ARRAY, 0, 16, 0)])
    b.add_struct("CScenarioPointRegion", 16, [("Points", STRUCT, 3, 0, 0), ("LookUps", STRUCT, 3, 8, 0)])
    reg = pop.parse_scenario_region(Pso(b.build(root)), {joaat("WORLD_VEHICLE_PARK")})
    a, v = reg.points
    assert a.type == joaat("WORLD_VEHICLE_PARK") and a.vehicle and a.model_set == joaat("cars")
    assert v.type == joaat("WORLD_HUMAN_SMOKING") and not v.vehicle and v.pos == (5.0, 2.0, 3.0)
    assert (v.time_start, v.time_end) == (11, 15) and v.heading == pytest.approx(1.5)
    # without the vehicle type list an index past the ped sets resolves to the vehicle sets
    reg2 = pop.parse_scenario_region(Pso(b.build(root)))
    assert reg2.points[0].vehicle and reg2.points[0].model_set == joaat("cars") and not reg2.points[1].vehicle


@pytest.mark.skipif(not install_present(), reason="needs the GTA V install")
def test_install_survey_clean() -> None:
    p = cache_dir() / "peds" / "survey.json"
    if not p.is_file():
        pytest.skip("run converter/population.py survey first")
    d = json.loads(p.read_text())
    assert d["failures"] == []
    c = d["counts"]
    assert c["ynd_files"] >= 1000 and c["ynv_files"] >= 4000 and c["scenario_points"] > 100000


# ---------------------------------------------------------------------------
# island tiles (popexport.export_tiles helpers)


def test_tile_crop_keeps_margin_and_link_ends() -> None:
    from gta5 import popexport as pe

    assert pe.tile_of(-0.1, 499.9) == (-1, 0)
    # road nodes: inside, inside the 40 m margin, outside but linked to the margin node, far away
    roads = {"nodes": [[10.0, 10.0, 0, 1, 0, 32, 0, 0], [530.0, 10.0, 0, 1, 0, 32, 0, 0],
                       [900.0, 10.0, 0, 1, 0, 32, 0, 0], [2000.0, 2000.0, 0, 1, 0, 32, 0, 0]],
             "links": [[0, 1, 1, 1, 0.0, 0, 10], [1, 2, 1, 1, 0.0, 0, 10], [3, 3, 1, 0, 0.0, 0, 1]],
             "node_keys": [[1, 0], [1, 1], [1, 2], [1, 3]]}
    r = pe.crop_roads(roads, 0.0, 0.0)
    assert r["node_keys"] == [[1, 0], [1, 1], [1, 2]]
    assert r["links"] == [[0, 1, 1, 1, 0.0, 0, 10], [1, 2, 1, 1, 0.0, 0, 10]]
    walk = {"nodes": [[5.0, 5.0, 0, 1, 0, 1], [520.0, 5.0, 0, 1, 0, 1], [700.0, 5.0, 0, 1, 0, 1]],
            "edges": [[0, 1], [1, 2]], "crossings": [[0, 1, 0]], "meshes": [7]}
    w = pe.crop_walk(walk, 0.0, 0.0)
    assert len(w["nodes"]) == 2 and w["edges"] == [[0, 1]] and w["crossings"] == [[0, 1, 0]]
