"""Boats round 2 (11-05): every entry point of a layout (gta5.seatclips.layout_entry_points), a boat's deck triangles
from its bound composite (gta5.fragphys.geometry_triangles, gta5.boatdecks), the static boat points' filter
(gta5.vehchains.IDLE_TYPES). Synthetic fixtures only."""

from __future__ import annotations

import numpy as np

from gta5.boatdecks import deck_triangles, to_godot
from gta5.fragphys import composite_children, frag_bound, geometry_triangles
from gta5.rsc7 import ResourceReader
from gta5.seatclips import is_boat_layout, layout_entry_points
from gta5.vehchains import IDLE_TYPES
from synth_resources import ResBuilder

LAYOUT = """<CVehicleMetadataMgr><ClipSetMaps>
  <Item type="CClipSetMap"><Name>E_DS</Name><Maps><Item><ClipSetId>clipset@veh@boat@speed@ds@enter_exit</ClipSetId></Item></Maps></Item>
  <Item type="CClipSetMap"><Name>E_PS</Name><Maps><Item><ClipSetId>clipset@veh@boat@speed@ps@enter_exit</ClipSetId></Item></Maps></Item>
  <Item type="CClipSetMap"><Name>W_PS</Name><Maps><Item><ClipSetId>clipset@veh@common@in_water@ps</ClipSetId></Item></Maps></Item>
</ClipSetMaps><SeatInfos>
  <Item type="CVehicleSeatInfo"><Name>SEAT_L</Name></Item><Item type="CVehicleSeatInfo"><Name>SEAT_R</Name></Item>
</SeatInfos><EntryPointInfos>
  <Item type="CVehicleEntryPointInfo"><Name>EP_L</Name><VehicleSide>SIDE_LEFT</VehicleSide>
    <AccessableSeats><Item ref="SEAT_L" /></AccessableSeats></Item>
  <Item type="CVehicleEntryPointInfo"><Name>EP_R</Name><VehicleSide>SIDE_RIGHT</VehicleSide>
    <AccessableSeats><Seat ref="SEAT_R" /><Seat ref="SEAT_L" /></AccessableSeats></Item>
</EntryPointInfos><EntryPointAnimInfos>
  <Item type="CVehicleEntryPointAnimInfo"><Name>EPA_L</Name><EntryClipSetMap ref="E_DS" /><ExitClipSetMap ref="E_DS" />
    <EntryTranslation x="-1.0" y="0.5" z="0.2" /><EntryPointFlags>HasClimbUpFromWater UseSeatClipSetAnims</EntryPointFlags></Item>
  <Item type="CVehicleEntryPointAnimInfo"><Name>EPA_R</Name><CommonClipSetMap ref="W_PS" /><EntryClipSetMap ref="E_PS" />
    <ExitClipSetMap ref="E_PS" /><EntryPointFlags>HasClimbUpFromWater</EntryPointFlags></Item>
</EntryPointAnimInfos><LayoutInfos>
  <Item type="CVehicleLayoutInfo"><Name>LAYOUT_BOAT_X</Name><Seats><Item><SeatInfo ref="SEAT_L" /></Item><Item><SeatInfo ref="SEAT_R" /></Item></Seats>
    <EntryPoints><Item><EntryPointInfo ref="EP_L" /><EntryPointAnimInfo ref="EPA_L" /></Item>
    <Item><EntryPointInfo ref="EP_R" /><EntryPointAnimInfo ref="EPA_R" /></Item></EntryPoints></Item>
</LayoutInfos></CVehicleMetadataMgr>"""


def test_every_entry_point_with_its_seats_sides_flags_and_sets() -> None:
    eps = layout_entry_points(LAYOUT)["LAYOUT_BOAT_X"]
    assert [e["name"] for e in eps] == ["EP_L", "EP_R"]
    left, right = eps
    assert left["side"] == "SIDE_LEFT" and left["seats"] == [0] and left["entry_set"] == "clipset@veh@boat@speed@ds@enter_exit"
    assert left["flags"] == ["HasClimbUpFromWater", "UseSeatClipSetAnims"] and left["translation"] == [-1.0, 0.5, 0.2]
    # (the <Seat> children of AccessableSeats count, in their order: the passenger's, then the driver's through it)
    assert right["seats"] == [1, 0] and right["common_set"] == "clipset@veh@common@in_water@ps"
    assert right["exit_set"] == "clipset@veh@boat@speed@ps@enter_exit" and right["translation"] is None


def test_boat_layouts_only() -> None:
    assert is_boat_layout("LAYOUT_BOAT_JETSKI") and is_boat_layout("LAYOUT_BOAT_DINGHY5")
    assert not is_boat_layout("LAYOUT_BOAT_SUBMERSIBLE") and not is_boat_layout("LAYOUT_STANDARD")


def _geometry(rb: ResBuilder, kind: int, verts: np.ndarray, polys: list[tuple]) -> int:
    """A geometry / BVH bound: int16 vertices (quantum 0.01, centre 0) and 16-byte polygons (kind in the low bits of
    byte 0, u16 indices at 4 / 6 / 8 (/ 10))."""
    p = rb.alloc(0x130)
    rb.put(p + 0x10, "<B", kind)
    rb.put(p + 0x90, "<3f", 0.01, 0.01, 0.01)
    rb.put(p + 0xA0, "<3f", 0.0, 0.0, 0.0)
    vp = rb.alloc(len(verts) * 6 + 8)
    q = np.round(np.asarray(verts) / 0.01).astype("<i2")
    rb.put(vp, f"<{q.size}h", *q.reshape(-1).tolist())
    pp = rb.alloc(len(polys) * 16 + 8)
    for i, (k, *idx) in enumerate(polys):
        rb.put(pp + 16 * i, "<B", k)
        rb.put(pp + 16 * i + 4, f"<{len(idx)}H", *idx)
    rb.put(p + 0x88, "<Q", pp)
    rb.put(p + 0xB0, "<Q", vp)
    rb.put(p + 0xD0, "<II", len(verts), len(polys))
    return p


def _frag_start(rb: ResBuilder) -> int:
    """The fragment's root structure first (the resource root sits at system offset 0); its physics LOD."""
    root = rb.alloc(0x130)
    grp = rb.alloc(0x30)
    lod = rb.alloc(0x130)
    rb.put(root + 0xF0, "<Q", grp)
    rb.put(grp + 0x10, "<Q", lod)
    return lod


def _frag_finish(rb: ResBuilder, lod: int, children: list[tuple[int, tuple]]) -> ResourceReader:
    a1 = rb.alloc(0xE0)
    comp = rb.alloc(0xB0)
    rb.put(comp + 0x10, "<B", 10)
    chp = rb.alloc(8 * len(children) + 8)
    mats = rb.alloc(64 * len(children) + 8)
    for i, (c, t) in enumerate(children):
        rb.put(chp + 8 * i, "<Q", c)
        rb.put(mats + 64 * i, "<16f", 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, t[0], t[1], t[2], 1)
    rb.put(comp + 0x70, "<QQ", chp, mats)
    rb.put(comp + 0xA0, "<H", len(children))
    rb.put(a1 + 0x20, "<Q", comp)
    rb.put(lod + 0xD8, "<Q", a1)
    return ResourceReader.of(rb.resource("boat.yft", 162))


def test_deck_is_the_bvh_child_moved_by_its_matrix_in_godot_axes() -> None:
    rb = ResBuilder()
    lod = _frag_start(rb)
    # a floor (two triangles, z 0.2) as the BVH child, a convex piece as a geometry child, a box polygon in the BVH
    floor = np.array([[-1, -2, 0.2], [1, -2, 0.2], [1, 2, 0.2], [-1, 2, 0.2], [-0.1, -0.1, 0.5], [0.1, 0.1, 0.5],
                      [0.1, -0.1, 0.7], [-0.1, 0.1, 0.7]])
    bvh = _geometry(rb, 8, floor, [(0, 0, 1, 2), (0, 0, 2, 3), (3, 4, 5, 6, 7)])
    other = _geometry(rb, 4, np.array([[0, 0, 0], [1, 0, 0], [0, 1, 0]]), [(0, 0, 1, 2)])
    rr = _frag_finish(rb, lod, [(bvh, (0.0, 0.0, 1.0)), (other, (0.0, 0.0, 0.0))])
    kids = composite_children(rr, frag_bound(rr))
    assert [k[1] for k in kids] == [8, 4]
    tris, kind, used = deck_triangles(rr)
    assert kind == "bvh" and used == [0]
    assert tris.shape == (2 + 12, 3, 3)   # (two triangles + the box polygon's 12)
    assert np.allclose(tris[:2, :, 2], 1.2, atol=1e-3)   # (the child matrix's +1 z)
    g = to_godot(tris[:2])
    assert np.allclose(g[..., 1], 1.2, atol=1e-3)   # (GTA z up -> Godot y)
    assert np.allclose(g[0, 0], [-1.0, 1.2, 2.0], atol=1e-3)   # (GTA y -2 -> Godot z +2)
    # no BVH: every geometry child
    rb2 = ResBuilder()
    lod2 = _frag_start(rb2)
    g1 = _geometry(rb2, 4, np.array([[0, 0, 0], [1, 0, 0], [0, 1, 0]]), [(0, 0, 1, 2)])
    g2 = _geometry(rb2, 4, np.array([[0, 0, 1], [1, 0, 1], [0, 1, 1]]), [(0, 0, 1, 2)])
    rr2 = _frag_finish(rb2, lod2, [(g1, (0, 0, 0)), (g2, (0, 0, 0))])
    t2, k2, u2 = deck_triangles(rr2)
    assert k2 == "geometry" and u2 == [0, 1] and t2.shape == (2, 3, 3)
    assert geometry_triangles(rr2, g1).shape == (1, 3, 3)


def test_idle_types() -> None:
    for t in ("WORLD_VEHICLE_BOAT_IDLE", "WORLD_VEHICLE_BOAT_IDLE_ALAMO", "WORLD_VEHICLE_BOAT_IDLE_MARQUIS", "WORLD_VEHICLE_EMPTY",
              "WORLD_VEHICLE_PARK_PERPENDICULAR_NOSE_IN"):
        assert IDLE_TYPES.match(t)
    for t in ("WORLD_VEHICLE_DRIVE_SOLO", "DRIVE", "WORLD_VEHICLE_DRIVE_PASSENGERS"):
        assert not IDLE_TYPES.match(t)
