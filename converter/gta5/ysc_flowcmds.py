"""The story flow's command list, decoded (``python -m gta5.ysc_flowcmds [--strand N] [--type HASH]``).

Input: ``build/flow_block.json`` from ``Godot --headless --path . --script res://scripts/script_vm/tests/flow_dump.gd
-- --block=1`` (global 80608 after the boot, raw signed slots) and ``build/flow_table.json`` (mission names).

Layout of global 80608 (read from flow_controller's command loop, funcs 0x27D / 0x371 / 0x774; our own reading):

* ``f_6825``: count, then one entry of 3 slots per command: [type hash, argument table, argument index];
* ``f_12526``: count, then [first, last] command per strand (32 strands);
* the argument tables, each a count then entries: ``f_109`` (4 slots), ``f_3590`` (2), ``f_4160`` (12: a 16-byte
  label in four slots, then 8 fields), ``f_4824`` (11: phone calls and texts), ``f_6684`` (14: emails); a command's
  second slot names its table: 1, 2, 4, 7, 8. Classes 0 and 12 carry the value itself in the argument slot.

Command types named here are the ones whose handler was read (flow_controller offsets in ``TYPES``); the rest print
as their hash. Each strand's state lives in g114963.f_9094.f_2 (3 slots: bits, current command, ...).
"""

from __future__ import annotations

import argparse
import json
import struct
from dataclasses import dataclass

from .paths import REPO_ROOT

BLOCK = 80608
COMMANDS = 6825
STRANDS = 12526
TABLES: dict[int, tuple[int, int]] = {1: (109, 4), 2: (3590, 2), 4: (4160, 12), 7: (4824, 11), 8: (6684, 14)}

# type hash -> (name, what the decoded args mean); from each type's handler in flow_controller (round 12)
TYPES: dict[int, tuple[str, str]] = {
    0x97A31D39: ("strand_start", ""),
    0x71D8419F: ("strand_end", "sets the strand's finished bit"),
    0x1CEFEFC8: ("label", ""),
    0x1FAD056D: ("label", ""),
    0x6400D011: ("activate_strand", "arg = strand"),
    0xC67D8C4B: ("set_sync", "arg % 1000000 = sync id (g114963.f_9094.f_99[id] = 1)"),
    0x89D226EE: ("wait_sync", "arg % 1000000 = sync id: waits until set"),
    0x443AD9F2: ("set_flow_flag", "[flag, value, ...] (g114963.f_9094.f_99.f_58[flag])"),
    0xA4AD8D12: ("if_flow_flag", "[flag, if set, if clear, ...]: -2 next, -1 wait, else a label"),
    0xF921174D: ("queue_code", "[code, delay ms]: code_controller code (g114963.f_8622)"),
    0x83385970: ("do_mission", "[mission index, ...]"),
    0xCC40C9D0: ("do_mission", "[mission index, ...] (variant)"),
    0x350BE59C: ("do_mission", "[mission index, ...] (variant)"),
    0x13348FDE: ("phone_call", "[hash, to (bits M/F/T), from char, ?, delay, ?, flags, ?, location, code, condition]"),
    0x4CE154FC: ("phone_call2", "[hash, hash2, to, from, ?, delay, ?, flags, location, code, condition]"),
    0xC2926DBA: ("text", "[hash, to (bits), from char, ?]"),
    0x21C35C41: ("start_script", "[script name (16 chars), ...]"),
    0x80107E25: ("help", "[help label (16 chars), ...]"),
    0x7DCE8FB9: ("help", "[help label (16 chars), ...] (variant)"),
}


@dataclass
class Command:
    index: int
    type: int
    table: int
    arg: int
    args: list[int]

    @property
    def name(self) -> str:
        return TYPES.get(self.type, (f"{self.type:08x}", ""))[0]


def _label(slots: list[int]) -> str:
    raw = b"".join(struct.pack("<q", v) for v in slots)
    return raw.split(b"\0")[0].decode("latin-1")


def commands(slots: list[int]) -> list[Command]:
    out = []
    for c in range(slots[COMMANDS]):
        base = COMMANDS + 1 + c * 3
        ty, cls, arg = slots[base] & 0xFFFFFFFF, slots[base + 1], slots[base + 2]
        args: list[int] = []
        if cls in TABLES and arg >= 0:
            off, w = TABLES[cls]
            a = arg % 1000000
            if a < slots[off]:
                args = slots[off + 1 + a * w: off + 1 + (a + 1) * w]
        out.append(Command(c, ty, cls, arg, args))
    return out


def strands(slots: list[int]) -> list[tuple[int, int]]:
    return [(slots[STRANDS + 1 + s * 2], slots[STRANDS + 2 + s * 2]) for s in range(slots[STRANDS])]


def describe(cmd: Command, missions: dict[int, str]) -> str:
    a = cmd.args
    if cmd.table == 4 and len(a) >= 4:
        return f"{cmd.name} {_label(a[:4])} {a[4:]}"
    if cmd.name == "do_mission" and a:
        return f"{cmd.name} {missions.get(a[0], a[0])} {a}"
    return f"{cmd.name} {a if a else cmd.arg}"


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--strand", type=int, default=-1)
    ap.add_argument("--type", default="")
    a = ap.parse_args()
    slots = json.loads((REPO_ROOT / "build" / "flow_block.json").read_text())["slots"]
    missions: dict[int, str] = {}
    table_path = REPO_ROOT / "build" / "flow_table.json"
    if table_path.exists():
        from .ysc_flow import table
        names = sorted(p.stem for p in (REPO_ROOT / "gamedata" / "scripts").glob("*.qsc"))
        missions = {m["index"]: m["script"] for m in table(json.loads(table_path.read_text()), names)}
    cmds = commands(slots)
    for s, (lo, hi) in enumerate(strands(slots)):
        if a.strand >= 0 and s != a.strand:
            continue
        for c in cmds[lo:hi + 1]:
            if a.type and f"{c.type:08x}" != a.type.lower() and c.name != a.type:
                continue
            print(f"s{s} {c.index} {describe(c, missions)}")


if __name__ == "__main__":
    main()
