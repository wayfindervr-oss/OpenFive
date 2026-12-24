"""Ammu-Nation price reader (converter/weapon_shop.py) on a synthetic disassembly."""

import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from weapon_shop import Dis, component_prices, weapon_prices  # noqa: E402

W = [101, 102, 103, 104, 105, 106, 107, 108, 109, 110]
LINES = ["func_000000:  ; args 5, frame 10",
         "000000  ENTER 5 10",
         "000005  NATIVE 0x76CD105BCAC6EB9F (0 -> 1)",
         "000009  INOT ",
         "00000A  JZ @000900",
         "00000D  LOCAL_U8_LOAD 0",
         "00000F  SWITCH " + ", ".join(f"{w}:@{0x100 + i * 0x10:06X}" for i, w in enumerate(W))]
for i, w in enumerate(W):
    a = 0x100 + i * 0x10
    LINES += [f"{a:06X}  PUSH_CONST_S16 {w * 10}", f"{a + 3:06X}  LOCAL_U8_LOAD 1", f"{a + 5:06X}  STORE ",
              f"{a + 6:06X}  PUSH_CONST_U8 {w - 100}", f"{a + 8:06X}  LOCAL_U8_LOAD 2", f"{a + 10:06X}  STORE ",
              f"{a + 11:06X}  J @000900"]
LINES += ["000900  LEAVE 5 0",
          "func_001000:  ; args 2, frame 8",
          "001000  ENTER 2 8",
          "001005  NATIVE 0x76CD105BCAC6EB9F (0 -> 1)",
          "001009  INOT ",
          "00100A  JZ @001F00",
          "00100D  LOCAL_U8_LOAD 0",
          "00100F  SWITCH " + ", ".join(f"{w}:@{0x1100 + i * 0x40:06X}" for i, w in enumerate(W))]
for i, w in enumerate(W):
    a = 0x1100 + i * 0x40
    LINES += [f"{a:06X}  LOCAL_U8_LOAD 1", f"{a + 2:06X}  SWITCH 7:@{a + 0x10:06X}, 8:@{a + 0x18:06X}",
              f"{a + 0x10:06X}  PUSH_CONST_U8 120", f"{a + 0x12:06X}  LOCAL_U8_STORE 4", f"{a + 0x14:06X}  J @001F00",
              f"{a + 0x18:06X}  PUSH_CONST_S16 {w + 600}", f"{a + 0x1B:06X}  LOCAL_U8_STORE 4", f"{a + 0x1D:06X}  J @001F00"]
LINES += ["001F00  LEAVE 2 1"]


def test_story_branch_tables() -> None:
    d = Dis(LINES)
    wp = weapon_prices(d, set(W))
    assert wp[101] == (1010, 1) and wp[110] == (1100, 10) and len(wp) == 10
    cp = component_prices(d, set(W))
    assert cp[105] == {7: 120, 8: 705} and len(cp) == 10
