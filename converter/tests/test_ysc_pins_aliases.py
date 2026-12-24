"""The engine's hash aliases (scripts/script_vm/natives/natives_pins.gd) are exactly pins with evidence (ysc_pins)."""

from __future__ import annotations

import re
from pathlib import Path

from gta5.ysc_pins import PINS, UNNAMED

ALIASES_GD = Path(__file__).resolve().parents[2] / "scripts" / "script_vm" / "natives" / "natives_pins.gd"


def _aliases() -> dict[int, str]:
    text = ALIASES_GD.read_text(encoding="utf-8")
    text = text[:text.index("const HELD")]  # HELD (bound only by --held-pins) and INFERRED are bound without a pin
    return {int(h, 16): name for h, name in re.findall(r'"0x([0-9A-F]{16})":\s*"([A-Z0-9_]+)"', text)}


def test_aliases_are_pinned():
    aliases = _aliases()
    assert aliases, "no aliases parsed"
    for h, name in aliases.items():
        assert h in PINS, f"0x{h:016X} -> {name} has no pin (evidence) in ysc_pins.PINS"
        assert PINS[h][0].split("::")[-1] == name, f"0x{h:016X}: alias {name} != pin {PINS[h][0]}"
        assert h not in UNNAMED


def test_pins_have_evidence():
    for h, (name, evidence) in PINS.items():
        assert "::" in name and isinstance(evidence, str), f"0x{h:016X}"
