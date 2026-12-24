"""gta5.seatclips: a DLC pack's layout resolves through the base file's seat infos (synthetic XML)."""

from __future__ import annotations

from gta5.seatclips import layout_seat_clipsets

BASE = """<CVehicleMetadataMgr><ClipSetMaps>
  <Item type="CClipSetMap"><Name>INSIDE_STD_DS</Name><Maps><Item><ClipSetId>clipset@veh@std@ds@base</ClipSetId></Item></Maps></Item>
</ClipSetMaps><SeatAnimInfos>
  <Item type="CVehicleSeatAnimInfo"><Name>SEAT_ANIM_STD_DS</Name><InsideClipSetMap ref="INSIDE_STD_DS" /></Item>
</SeatAnimInfos><LayoutInfos>
  <Item type="CVehicleLayoutInfo"><Name>LAYOUT_STANDARD</Name><Seats><Item><SeatAnimInfo ref="SEAT_ANIM_STD_DS" /></Item></Seats></Item>
</LayoutInfos></CVehicleMetadataMgr>"""

PACK = """<CVehicleMetadataMgr><LayoutInfos>
  <Item type="CVehicleLayoutInfo"><Name>LAYOUT_STD_PANTO</Name><Seats><Item><SeatAnimInfo ref="SEAT_ANIM_STD_DS" /></Item>
  <Item><SeatAnimInfo ref="SEAT_ANIM_MISSING" /></Item></Seats></Item>
</LayoutInfos></CVehicleMetadataMgr>"""


ENTRY = """<CVehicleMetadataMgr><ClipSetMaps>
  <Item type="CClipSetMap"><Name>ENTRY_DS</Name><Maps><Item><ClipSetId>clipset@veh@std@ds@enter_exit</ClipSetId></Item></Maps></Item>
  <Item type="CClipSetMap"><Name>ENTRY_PS</Name><Maps><Item><ClipSetId>clipset@veh@std@ps@enter_exit</ClipSetId></Item></Maps></Item>
</ClipSetMaps><SeatInfos>
  <Item type="CVehicleSeatInfo"><Name>SEAT_FL</Name></Item><Item type="CVehicleSeatInfo"><Name>SEAT_FR</Name></Item>
</SeatInfos><EntryPointInfos>
  <Item type="CVehicleEntryPointInfo"><Name>EP_FR</Name><DoorBoneName>door_pside_f</DoorBoneName><VehicleSide>SIDE_RIGHT</VehicleSide>
    <AccessableSeats><Item ref="SEAT_FR" /></AccessableSeats></Item>
  <Item type="CVehicleEntryPointInfo"><Name>EP_FL</Name><DoorBoneName>door_dside_f</DoorBoneName><VehicleSide>SIDE_LEFT</VehicleSide>
    <AccessableSeats><Item ref="SEAT_FL" /></AccessableSeats></Item>
</EntryPointInfos><EntryPointAnimInfos>
  <Item type="CVehicleEntryPointAnimInfo"><Name>EPA_FL</Name><EntryClipSetMap ref="ENTRY_DS" /><ExitClipSetMap ref="ENTRY_DS" /></Item>
  <Item type="CVehicleEntryPointAnimInfo"><Name>EPA_FR</Name><EntryClipSetMap ref="ENTRY_PS" /></Item>
</EntryPointAnimInfos><LayoutInfos>
  <Item type="CVehicleLayoutInfo"><Name>LAYOUT_X</Name><Seats><Item><SeatInfo ref="SEAT_FL" /></Item><Item><SeatInfo ref="SEAT_FR" /></Item></Seats>
    <EntryPoints><Item><EntryPointInfo ref="EP_FR" /><EntryPointAnimInfo ref="EPA_FR" /></Item>
    <Item><EntryPointInfo ref="EP_FL" /><EntryPointAnimInfo ref="EPA_FL" /></Item></EntryPoints></Item>
</LayoutInfos></CVehicleMetadataMgr>"""


def test_driver_entry_point() -> None:
    from gta5.seatclips import layout_entry_clipsets

    e = layout_entry_clipsets(ENTRY)["LAYOUT_X"]
    assert e["entry"] == "clipset@veh@std@ds@enter_exit" and e["exit"] == "clipset@veh@std@ds@enter_exit"
    assert e["door"] == "door_dside_f" and e["side"] == "SIDE_LEFT" and e["common"] == ""


def test_passenger_entry_point() -> None:
    from gta5.seatclips import layout_entry_clipsets

    e = layout_entry_clipsets(ENTRY, seat=1)["LAYOUT_X"]
    assert e["entry"] == "clipset@veh@std@ps@enter_exit" and e["exit"] == ""
    assert e["door"] == "door_pside_f" and e["side"] == "SIDE_RIGHT"
    assert "LAYOUT_X" not in layout_entry_clipsets(ENTRY, seat=2)


def test_pack_layout_uses_base_items() -> None:
    assert layout_seat_clipsets(BASE)["LAYOUT_STANDARD"] == ["clipset@veh@std@ds@base"]
    out = layout_seat_clipsets(BASE, PACK)
    assert out["LAYOUT_STD_PANTO"] == ["clipset@veh@std@ds@base", ""]
    assert "LAYOUT_STD_PANTO" not in layout_seat_clipsets(BASE)


def test_dict_fallbacks_follow_the_clip_set_chain() -> None:
    """Boats round 11-04: a set's dictionary -> its fallbackId chain's dictionaries (synthetic sets)."""
    from dataclasses import dataclass

    from gta5.seatclips import dict_fallbacks

    @dataclass
    class CS:
        dictionary: int
        fallback: int

    h = {"set_a": 1, "set_b": 2, "set_c": 3, "set_d": 4}
    sets = {1: CS(11, 2), 2: CS(12, 3), 3: CS(13, 0), 4: CS(14, 0)}
    names = {11: "dict_a", 12: "dict_b", 13: "dict_c", 14: "dict_d"}
    out = dict_fallbacks(sets, names, ["set_a", "set_d", "missing"], joaat_fn=lambda s: h.get(s, 99))
    assert out == {"dict_a": ["dict_b", "dict_c"]}


def test_dict_fallbacks_stop_on_a_loop() -> None:
    from dataclasses import dataclass

    from gta5.seatclips import dict_fallbacks

    @dataclass
    class CS:
        dictionary: int
        fallback: int

    sets = {1: CS(11, 2), 2: CS(12, 1)}
    out = dict_fallbacks(sets, {11: "a", 12: "b"}, ["x"], joaat_fn=lambda s: 1)
    assert out == {"a": ["b"]}
