"""The save natives the engine binds by hash (scripts/script_vm/natives/natives_save.gd) are pins with evidence."""

from __future__ import annotations

import re
from pathlib import Path

from gta5.ysc_pins import PINS, UNNAMED
from gta5.ysc_pins_save import SAVE_PINS

NATIVES_SAVE_GD = Path(__file__).resolve().parents[2] / "scripts" / "script_vm" / "natives" / "natives_save.gd"


def _table(name: str) -> dict[int, str]:
    text = NATIVES_SAVE_GD.read_text(encoding="utf-8")
    start = text.index(f"const {name} := {{")
    body = text[start:text.index("}", start)]
    return {int(h, 16): n for h, n in re.findall(r'"0x([0-9A-F]{16})":\s*"([A-Z0-9_]+)"', body)}


def test_save_hashes_are_pinned():
    hashes = _table("HASHES")
    assert len(hashes) == len(SAVE_PINS)
    for h, name in hashes.items():
        assert h in SAVE_PINS, f"0x{h:016X} -> {name} has no pin in ysc_pins_save"
        assert SAVE_PINS[h][0].split("::")[-1] == name
        assert PINS[h] == SAVE_PINS[h], "SAVE_PINS is merged into ysc_pins.PINS"
        assert h not in UNNAMED


def test_inferred_are_not_pins():
    inferred = _table("INFERRED")
    assert inferred
    for h in inferred:
        assert h not in PINS


def test_save_pins_have_evidence():
    for h, (name, evidence) in SAVE_PINS.items():
        assert name.startswith("MISC::") and isinstance(evidence, str), f"0x{h:016X}"
