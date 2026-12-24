"""gta5.ysc_flowcmds on a synthetic flow block (our own numbers, laid out as global 80608 is)."""

from __future__ import annotations

import struct

from gta5.ysc_flowcmds import COMMANDS, STRANDS, commands, describe, strands


def _block() -> list[int]:
    slots = [0] * 12600
    # tables: f_109 (4 slots), f_3590 (2), f_4160 (12), f_4824 (11)
    slots[109] = 2
    slots[110:118] = [74, -2, -1, -2, 40, -2, 124, -2]
    slots[3590] = 1
    slots[3591:3593] = [62, 0]
    label = struct.unpack("<4q", b"letterScraps".ljust(32, b"\0"))
    slots[4160] = 1
    slots[4161:4173] = list(label) + [0, 0, 0, 0, 1424, 0, 0, 0]
    slots[4824] = 1
    slots[4825:4836] = [-1428654185, 2, 14, 0, 6000, 10000, 0, 0, -1, 0, -1]
    cmds = [
        (0x97A31D39, 12, -1),       # strand start
        (0xA4AD8D12, 1, 0),         # if flow flag 74
        (0xF921174D, 2, 0),         # queue code 62
        (0x89D226EE, 0, 1000009),   # wait sync 9 (the arg itself, mod 1000000)
        (0x21C35C41, 4, 0),         # start script
        (0x13348FDE, 7, 0),         # phone call
        (0x83385970, 1, 1),         # do mission 40
        (0x71D8419F, 12, -1),       # strand end
    ]
    slots[COMMANDS] = len(cmds)
    for i, (ty, cls, arg) in enumerate(cmds):
        b = COMMANDS + 1 + i * 3
        slots[b:b + 3] = [ty - (1 << 32) if ty >= 1 << 31 else ty, cls, arg]
    slots[STRANDS] = 1
    slots[STRANDS + 1:STRANDS + 3] = [0, len(cmds) - 1]
    return slots


def test_commands_read_their_own_tables() -> None:
    cmds = commands(_block())
    assert [c.name for c in cmds] == ["strand_start", "if_flow_flag", "queue_code", "wait_sync", "start_script",
                                      "phone_call", "do_mission", "strand_end"]
    assert cmds[1].args == [74, -2, -1, -2]
    assert cmds[2].args == [62, 0]
    assert cmds[3].args == [] and cmds[3].arg == 1000009
    assert cmds[5].args[1] == 2 and cmds[5].args[9] == 0  # to Franklin, no completion code
    assert describe(cmds[4], {}).startswith("start_script letterScraps")
    assert describe(cmds[6], {40: "franklin0"}).startswith("do_mission franklin0")
    assert strands(_block()) == [(0, 7)]
