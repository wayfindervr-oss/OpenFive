"""Env pack rows (env round 23, PACK_REBUILD_QUEUE "Env round 23"): which
placements gather() drops as reflection-only. Synthetic flags only."""
from __future__ import annotations

import sys
from pathlib import Path

import pytest

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

import build_quest_pack as bq  # noqa: E402

B24, B25, B27, B29 = 1 << 24, 1 << 25, 1 << 27, 1 << 29


@pytest.mark.parametrize("flags", [0x21180002, 0x21180000, 0x215C0002, 0x21580002])
def test_interior_entity_with_bits_29_and_24_is_drawn(flags: int) -> None:
    # v_franklins: v_ilev_fa_dinedoor, v_57_franklin_int, v_57_lamp2outeron, v_57_kitchdirt2
    assert flags & B29 and flags & B24
    assert not bq.reflection_only_entity(flags, interior=True)


@pytest.mark.parametrize("flags", [0x20580000, 0x02580000, 0x08000000])
def test_interior_reflection_proxies_stay_dropped(flags: int) -> None:
    # v_57_mirrorproxy* (bit 29 without 24), v_57_reflect (bit 25), bit 27
    assert bq.reflection_only_entity(flags, interior=True)


@pytest.mark.parametrize("flags,dropped", [(B29 | B24, True), (B25, True), (B27, True), (B24, False), (0, False)])
def test_map_placements_keep_the_map_rule(flags: int, dropped: bool) -> None:
    assert bq.reflection_only_entity(flags, interior=False) is dropped


def test_interior_rule_matches_interior_entities_filter() -> None:
    # gather() and interior_entities() now agree on every combination of the four bits
    for f in range(16):
        flags = (B24 if f & 1 else 0) | (B25 if f & 2 else 0) | (B27 if f & 4 else 0) | (B29 if f & 8 else 0)
        assert bq.reflection_only_entity(flags, interior=True) == bq.interior_reflection_only(flags)


@pytest.mark.parametrize("flags,inside", [(0x21180002, True), (0x21180000, True), (0x21580002, True), (0x1580002, False),
                                          (0x20580000, False), (0x02580000, False), (0x2A180002, False)])
def test_interior_only_entities(flags: int, inside: bool) -> None:
    # bits 29 + 24 without 25 / 27: v_57_frkbedframe, v_57_franklin_int, the doors -> drawn only from inside
    assert bq.interior_only_entity(flags) is inside


def test_inside_key_is_a_room_key() -> None:
    k = bq.inside_key("v_franklins#0", 4)
    assert k == "@v_franklins#0:4^" and k.startswith(bq.room_key("v_franklins#0", 4))
    assert bq.inside_key("v_franklins#0", 0).endswith(":0^")

@pytest.mark.parametrize("room", [0, 1, 4])
def test_limbo_interior_only_entities_kept_inside(room: int) -> None:
    # env round 33: v_franklins' shell v_57_franklin_int (limbo, 0x21180000) goes into the inside-only unit
    # "@v_franklins#0:0^" (round 30 dropped it: pack v14's hall had no skylight, walls or carpet)
    assert bq.interior_entity_key("v_franklins#0", room, 0x21180000) == f"@v_franklins#0:{room}^"


@pytest.mark.parametrize("flags", [0x1580002, 0x1180002, 0x1180000])
def test_plain_interior_entities_get_no_inside_key(flags: int) -> None:
    assert bq.interior_entity_key("v_franklins#0", 0, flags) == ""


@pytest.mark.parametrize("num,kids,mlo,area,openable", [
    (1, 0, 1, True, True),     # v_franklins' LOD parent: its one child is the MLO instance
    (1, 0, 0, True, False),    # the MLO's interior not built: drawn as before
    (3, 2, 1, True, True),     # a building LOD over its exterior HD pieces and an MLO
    (3, 2, 1, False, False),   # a child outside the pack's area
    (0, 0, 0, True, False),
])
def test_mlo_instances_hand_over_their_lod_parent(num: int, kids: int, mlo: int, area: bool, openable: bool) -> None:
    assert bq.mlo_handover(num, kids, mlo, area) is openable
