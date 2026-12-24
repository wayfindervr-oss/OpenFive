"""The story flow's mission table as a launch-condition table (``python -m gta5.ysc_flow``).

Input: ``build/flow_table.json`` from ``Godot --headless --path . --script
res://scripts/script_vm/tests/flow_dump.gd`` (the boot's global 93249: count, then 34-field
mission entries). Per mission: its script (field 6, named from gamedata/scripts), id (7), playable
characters (11, bits 0 Michael / 1 Franklin / 2 Trevor, checked against the current character
g_114963.f_2370.f_539.f_4321 by flow_controller and mission_triggerer), field 12, hour window
(13 / 14, -1 = any, checked against the clock by mission_triggerer) and flags (15).
"""

from __future__ import annotations

import json

from .hashes import joaat
from .paths import REPO_ROOT


def table(doc: dict, script_names: list[str]) -> list[dict]:
    names = {joaat(n): n for n in script_names}
    out = []
    for i, r in enumerate(doc["missions"]):
        out.append({"index": i, "script": names.get(r[6] & 0xFFFFFFFF, f"0x{r[6] & 0xFFFFFFFF:08X}"), "id": r[7],
                    "characters": [n for b, n in enumerate(("Michael", "Franklin", "Trevor")) if r[11] >> b & 1],
                    "field12": r[12], "hours": None if r[13] < 0 else [r[13], r[14]], "flags": r[15] & 0xFFFFFFFF})
    return out


def main() -> None:
    doc = json.loads((REPO_ROOT / "build" / "flow_table.json").read_text())
    names = sorted(p.stem for p in (REPO_ROOT / "gamedata" / "scripts").glob("*.qsc"))
    print("| # | script | id | characters | f12 | hours | flags |\n|---|---|---|---|---|---|---|")
    for m in table(doc, names):
        ch = "+".join(c[0] for c in m["characters"]) or "-"
        hrs = "any" if m["hours"] is None else f"{m['hours'][0]:02d}-{m['hours'][1]:02d}"
        print(f"| {m['index']} | {m['script']} | {m['id']} | {ch} | {m['field12']} | {hrs} | 0x{m['flags']:X} |")


if __name__ == "__main__":
    main()
