"""CUTSCENE natives for the cutscene runtime: names that are not pinned on master yet.

    _tools\\py\\Scripts\\python.exe -m gta5.cutnatives prologue1 armenian1 [--out gamedata/scripts_cut]

Writes the given scripts' ``.qsc`` with every name the resolver knows (gta5.ysc_natives, pins
included) **plus** the overlay below, into a separate directory (default ``gamedata/scripts_cut``,
gitignored): the cutscene test runs (``scripts/cutscene/tests/run_cutscene_story.gd --script-dir=``)
load the missions from there, every other script from ``gamedata/scripts``. Nothing here changes
gta5/ysc_pins.py: names move into the pins only when the script builder has the evidence.

Status of each entry (from the script builder, agent ab10ec889c0d4cb2e; pinned ones live in gta5/ysc_pins.py):
* ``pinned``: pinned on scripts-round3 (a818949), with its evidence there; here until that is merged;
* ``candidate``: inferred from call sites; one twin cannot be told apart yet. The cutscene runtime logs
  every call with the cutscene clock (``CutsceneRuntime.native_log``) as the evidence for the pin.
"""

from __future__ import annotations

import argparse
import sys
from pathlib import Path

if __package__ in (None, ""):
    sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
    __package__ = "gta5"

from .paths import REPO_ROOT  # noqa: E402

OVERLAY: dict[int, tuple[str, str, str]] = {
    0x15EF8F22A719BE5E: ("CUTSCENE::GET_CUTSCENE_TIME", "candidate",
                         "() -> int; compared with ms thresholds below the cutscene's length (twin: GET_CUTSCENE_PLAY_DURATION)"),
    0xF1FEB57E542C41F1: ("CUTSCENE::HAS_CUTSCENE_CUT_THIS_FRAME", "candidate",
                         "() -> BOOL; always `time > T && X()`"),
    0xD9E3F021F9D8CEF9: ("CUTSCENE::WAS_CUTSCENE_SKIPPED", "candidate",
                         "() -> BOOL after IS_CUTSCENE_ACTIVE; true leads to the skip stage (twin: HAS_CUTSCENE_FINISHED)"),
    0x1837D912F4EDCA95: ("CUTSCENE::SET_CUTSCENE_FADE_VALUES", "candidate",
                         "(4 bools) -> void, right after the skip check"),
    0x4240B5D04F91480C: ("CUTSCENE::GET_ENTITY_INDEX_OF_REGISTERED_ENTITY", "candidate",
                         "(handle, model) -> Entity; feeds DOES_ENTITY_EXIST (twin: GET_ENTITY_INDEX_OF_CUTSCENE_ENTITY)"),
    0x24CAD023099769B1: ("CUTSCENE::DOES_CUTSCENE_ENTITY_EXIST", "candidate",
                         "(handle, model) -> BOOL; true branch calls 0x4240 at 42 of 52 sites "
                         "(twin: CAN_SET_ENTER_STATE_FOR_REGISTERED_ENTITY)"),
    # found by the cutscene runtime's call trace (run_cutscene_story.gd --trace), prologue1 frame 658:
    0xC9BA6D804FA4FAAA: ("CUTSCENE::HAS_CUTSCENE_FINISHED", "candidate",
                         "() -> BOOL, polled every frame of prologue1's pro_mcs_1 loop right after WAS_CUTSCENE_SKIPPED "
                         "(0xD9E3F021F9D8CEF9, its twin); with it true once the cutscene has ended the stage moves on"),
}


# Diagnostics only (--diag-stubs): unnamed gates that stand between a mission and its cutscene in a
# headless run. They get placeholder names that no real native has; run_cutscene_story.gd binds
# them to return 1 when given --diag-stubs. Never part of a game run or the pins.
DIAG_STUBS: dict[int, str] = {
    0xFB1E434B5C3D0CEE: "DIAG::QC_GATE_FB1E434B",  # prologue1 0x7E392 stage-2 gate, (PLAYER_ID) -> BOOL
    0xF7C1BF3F9EB7C65E: "DIAG::QC_GATE_F7C1BF3F",  # same gate, (PLAYER_ID) -> BOOL
}


def names_with_overlay(diag: bool = False) -> dict[int, str]:
    from .ysc_natives import NativeResolver

    resolver = NativeResolver.load()
    names = {h: n.label for h, n in resolver.table.items() if n.info is not None}
    for h, (full, _status, _why) in OVERLAY.items():
        names.setdefault(h, full)
    if diag:
        for h, full in DIAG_STUBS.items():
            names.setdefault(h, full)
    return names


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("scripts", nargs="+")
    ap.add_argument("--out", type=Path, default=REPO_ROOT / "gamedata" / "scripts_cut")
    ap.add_argument("--diag-stubs", action="store_true", help="name the DIAG_STUBS gates (headless diagnostics)")
    a = ap.parse_args()
    from .ysc_export import write_qsc
    from .ysc_install import story_scripts

    names = names_with_overlay(a.diag_stubs)
    srcs = story_scripts()
    a.out.mkdir(parents=True, exist_ok=True)
    for n in a.scripts:
        prog = srcs[n.lower()].load()
        (a.out / f"{n.lower()}.qsc").write_bytes(write_qsc(prog, names))
        hit = [OVERLAY[h][0] for h in prog.natives if h in OVERLAY and names.get(h) == OVERLAY[h][0]]
        print(f"{n}: {len(prog.natives)} natives; overlay names used: {len(hit)}")


if __name__ == "__main__":
    main()
