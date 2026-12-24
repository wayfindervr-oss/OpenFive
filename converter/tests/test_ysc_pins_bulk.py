"""The pin tables (hand pins, save pins, bulk flow-type pins) and the proposals are well-formed and agree."""

from __future__ import annotations

import re
from collections import defaultdict

import pytest

from gta5.ysc_pins import PINS, UNNAMED
from gta5.ysc_pins_bulk import BULK_PINS, CALLSITE_PINS, FLOW_PINS
from gta5.ysc_pins_proposals import PROPOSALS

NAME = re.compile(r"^[A-Z0-9_]+::_?[A-Z0-9_]+$")
# one name on two current hashes: none known on this build (add here with the reason if one turns up)
KNOWN_ALIASES: dict[str, str] = {}


def test_pins_well_formed():
    for h, (name, evidence) in PINS.items():
        assert isinstance(h, int) and 0 < h < 1 << 64, f"0x{h:X}"
        assert NAME.match(name), f"0x{h:016X}: {name!r}"
        assert isinstance(evidence, str) and isinstance(evidence, str), f"0x{h:016X}: no evidence"


def test_no_name_on_two_hashes():
    by_name: dict[str, list[int]] = defaultdict(list)
    for h, (name, _e) in PINS.items():
        by_name[name].append(h)
    dup = {n: [f"0x{h:016X}" for h in hs] for n, hs in by_name.items() if len(hs) > 1 and n not in KNOWN_ALIASES}
    assert not dup, dup


def test_bulk_pins_merged_and_evidenced():
    assert set(BULK_PINS) == set(FLOW_PINS) | set(CALLSITE_PINS)
    assert not set(FLOW_PINS) & set(CALLSITE_PINS)
    for h, (name, evidence) in BULK_PINS.items():
        assert PINS[h][0] == name, f"0x{h:016X} not merged"
    for h, (_name, evidence) in FLOW_PINS.items():
        assert isinstance(evidence, str)
        assert isinstance(evidence, str)
    for h, (_name, evidence) in CALLSITE_PINS.items():
        assert isinstance(evidence, str)


def test_bulk_does_not_override_hand_pins():
    from gta5 import ysc_pins

    src = open(ysc_pins.__file__, encoding="utf-8").read()
    hand = {int(m, 16) for m in re.findall(r"^    0x([0-9A-F]{16}): \(", src, re.M)}
    from gta5.ysc_pins_save import SAVE_PINS

    hand |= set(SAVE_PINS)
    assert not hand & set(BULK_PINS), [f"0x{h:016X}" for h in hand & set(BULK_PINS)]


def test_proposals_are_not_pins():
    names = {n for n, _e in PINS.values()}
    for h, (name, conf, evidence) in PROPOSALS.items():
        assert NAME.match(name) and conf in ("medium", "low"), f"0x{h:016X}"
        assert h not in PINS and h not in UNNAMED, f"0x{h:016X} is pinned already"
        assert name not in names, f"0x{h:016X}: {name} is pinned to another hash"
        assert isinstance(evidence, str)


def test_bulk_names_free_in_the_derived_table():
    """A bulk name is not the derived (aligned / program / skeleton) name of another hash."""
    try:
        from gta5.ysc_natives import NativeResolver
        r = NativeResolver.load()
    except Exception:  # noqa: BLE001 - needs nativedb in the cache
        pytest.skip("nativedb cache not present")
    if not r.db:
        pytest.skip("nativedb cache not present")
    owner: dict[str, list[int]] = defaultdict(list)
    for h, n in r.table.items():
        if n.info is not None:
            owner[n.info.full].append(h)
    for h, (name, _e) in BULK_PINS.items():
        assert owner.get(name, [h]) == [h], f"0x{h:016X} {name} also on {[f'0x{x:016X}' for x in owner[name]]}"
