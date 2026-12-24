"""Exports script programs for the engine VM (``scripts/script_vm``).

``python -m gta5.ysc_export``           every script -> ``gamedata/scripts/*.qsc`` (startup
                                         registers every global block, MP ones included)
``python -m gta5.ysc_export --fixtures`` synthetic conformance fixtures ->
                                         ``scripts/script_vm/tests/fixtures``

QSC (QuestCity script container, little-endian), version 1:

    "QSC1", u32 version
    u32 len, name bytes
    u32 arg_count
    u32 n, n x u64 statics          (raw file values)
    u32 global_block, u32 n, n x u64 globals
    u32 n, n x (u64 hash, u16 len, native name "NS::NAME" or "")
    u32 n, string heap bytes
    u32 n, code bytes (current opcode layout)

Native names come from ysc_natives (the hash is kept so the engine can
log unknown natives). The story-set output is derived from the user's
install and lives in the gitignored ``gamedata/``. The fixtures are our own
synthetic bytecode with expected results from the Python reference VM, so
the GDScript VM is checked against the same semantics.
"""

from __future__ import annotations

import argparse
import json
import struct
from pathlib import Path

from .paths import REPO_ROOT
from .ysc import M64, ScriptProgram
from .ysc_asm import Asm
from .ysc_vm import STATICS, SPACE_SHIFT, Vm, as_float

QSC_VERSION = 1


def write_qsc(prog: ScriptProgram, names: dict[int, str] | None = None) -> bytes:
    names = names or {}
    out = bytearray(b"QSC1")
    out += struct.pack("<I", QSC_VERSION)
    nb = prog.name.encode("latin-1")
    out += struct.pack("<I", len(nb)) + nb
    out += struct.pack("<I", prog.arg_count)
    out += struct.pack("<I", len(prog.statics)) + b"".join(struct.pack("<Q", v & M64) for v in prog.statics)
    out += struct.pack("<II", prog.global_block, len(prog.globals))
    out += b"".join(struct.pack("<Q", v & M64) for v in prog.globals)
    out += struct.pack("<I", len(prog.natives))
    for h in prog.natives:
        n = (names.get(h) or "").encode("latin-1")
        out += struct.pack("<QH", h, len(n)) + n
    out += struct.pack("<I", len(prog.strings)) + prog.strings
    out += struct.pack("<I", len(prog.code)) + prog.code
    return bytes(out)


# ---------------------------------------------------------------------------
# Conformance fixtures (synthetic)

H_WAIT = 0x4EDE34FBADD967A6
H_START_ARGS = 0x7E57000000000003  # fixture hashes are arbitrary: the names drive binding
H_TERMINATE = 0x1090044AD1DA76FA
H_TIMER = 0x9CD27B0045628463
H_VEC = 0x7E57000000000001
H_SUM = 0x7E57000000000002

FIXTURE_NAMES = {
    H_WAIT: "BUILTIN::WAIT",
    H_START_ARGS: "BUILTIN::START_NEW_SCRIPT_WITH_ARGS",
    H_TERMINATE: "SYSTEM::TERMINATE_THIS_THREAD",
    H_TIMER: "MISC::GET_GAME_TIMER",
    H_VEC: "TEST::GET_VEC",
    H_SUM: "TEST::SUM3",
}


def _fx_arith() -> ScriptProgram:
    a = Asm()
    a.enter(0, 2)
    a.push(7).push(5).op("ISUB").op("STATIC_U8_STORE", 0)
    a.push(-7).push(2).op("IDIV").op("STATIC_U8_STORE", 1)
    a.push(0x7FFFFFFF).push(1).op("IADD").op("STATIC_U8_STORE", 2)
    a.push(1.5).push(2.25).op("FMUL").op("STATIC_U8_STORE", 3)
    a.push(9).op("I2F").op("PUSH_CONST_F2").op("FDIV").op("F2I").op("STATIC_U8_STORE", 4)
    a.push(5).push(0).op("IDIV").op("STATIC_U8_STORE", 5)
    a.push(0b1010).push(1).op("IS_BIT_SET").op("STATIC_U8_STORE", 6)
    a.push(-7).push(3).op("IMOD").op("STATIC_U8_STORE", 7)
    a.push(0x0F0F).push(0x00FF).op("IXOR").op("STATIC_U8_STORE", 8)
    a.push(3).op("INEG").op("IMUL_U8", 4).op("IADD_S16", -100).op("STATIC_U8_STORE", 9)
    a.push(2.0).op("FNEG").push(0.5).op("FSUB").op("STATIC_U8_STORE", 10)
    a.push(1.0).push(2.0).op("FLT").push(3).push(3).op("IEQ").op("IAND").op("STATIC_U8_STORE", 11)
    a.op("STATIC_U8_LOAD", 12).op("PUSH_CONST_F1").op("FADD").op("STATIC_U8_STORE", 13)  # float bits from file
    a.push(10.0).push(3.0).op("FMOD").op("STATIC_U8_STORE", 14)
    a.leave(0, 0)
    bits = struct.unpack("<I", struct.pack("<f", 2.5))[0]
    return a.program("fx_arith", statics=[0] * 12 + [bits, 0, 0])


def _fx_calls() -> ScriptProgram:
    """Calls with arguments and results, recursion, and CALLINDIRECT."""
    a = Asm()
    a.enter(0, 3)
    a.push(1).push(2).push(3).call("add3").op("LOCAL_U8_STORE", 2)
    a.op("LOCAL_U8_LOAD", 2).push(10).push(20).call("add3").op("STATIC_U8_STORE", 0)
    a.push(5).call("fact").op("STATIC_U8_STORE", 1)
    a.push(4).push(5).push(6).op("PUSH_CONST_U24", "add3").op("CALLINDIRECT").op("STATIC_U8_STORE", 2)
    a.leave(0, 0)
    a.label("add3")
    a.enter(3, 6)
    a.op("LOCAL_U8_LOAD", 0).op("LOCAL_U8_LOAD", 1).op("IADD").op("LOCAL_U8_STORE", 5)
    a.op("LOCAL_U8_LOAD", 5).op("LOCAL_U8_LOAD", 2).op("IADD")
    a.leave(3, 1)
    a.label("fact")
    a.enter(1, 3)
    a.op("LOCAL_U8_LOAD", 0).push(1).jump("IGT_JZ", "base")
    a.op("LOCAL_U8_LOAD", 0).op("LOCAL_U8_LOAD", 0).op("IADD_S16", -1).call("fact").op("IMUL")
    a.leave(1, 1)
    a.label("base")
    a.push(1)
    a.leave(1, 1)
    return a.program("fx_calls", statics=[0, 0, 0])


def _fx_flow() -> ScriptProgram:
    a = Asm()
    a.enter(0, 3)
    a.push(0).op("LOCAL_U8_STORE", 2)
    a.label("top")
    a.op("LOCAL_U8_LOAD", 2).push(10).jump("ILT_JZ", "done")
    a.op("LOCAL_U8_LOAD", 2).op("SWITCH", [(3, "three"), (7, "seven")])
    a.jump("J", "next")
    a.label("three")
    a.op("STATIC_U8_LOAD", 0).push(100).op("IADD").op("STATIC_U8_STORE", 0).jump("J", "next")
    a.label("seven")
    a.op("STATIC_U8_LOAD", 0).push(1000).op("IADD").op("STATIC_U8_STORE", 0)
    a.label("next")
    a.op("LOCAL_U8_LOAD", 2).op("IADD_U8", 1).op("LOCAL_U8_STORE", 2)
    a.jump("J", "top")
    a.label("done")
    # short-circuit OR pattern: DUP INOT JZ
    a.push(0).op("DUP").op("INOT").jump("JZ", "or_end")
    a.push(1).op("IOR")
    a.label("or_end")
    a.op("STATIC_U8_STORE", 1)
    a.leave(0, 0)
    return a.program("fx_flow", statics=[5, 0])


def _fx_memory() -> ScriptProgram:
    a = Asm()
    a.enter(0, 6)
    a.push(42).push(2).op("STATIC_U8", 0).op("ARRAY_U8_STORE", 1)
    a.push(2).op("STATIC_U8", 0).op("ARRAY_U8_LOAD", 1).push(1).op("IADD").op("STATIC_U8_STORE", 1)
    a.push(1.0).push(2.0).push(3.0).push(3).op("STATIC_U8", 4).op("STORE_N")
    a.push(3).op("STATIC_U8", 4).op("LOAD_N").push(1.0).op("F2V").op("VADD")
    a.push(3).op("STATIC_U8", 4).op("STORE_N")
    a.push(9).op("STATIC_U8", 4).op("IOFFSET_U8_STORE", 2)
    a.op("STATIC_U8", 0).push(3).op("IOFFSET").op("LOAD").op("STATIC_U8_STORE", 2)
    # locals by address, STORE / STORE_REV
    a.push(77).op("LOCAL_U8", 2).op("STORE")
    a.op("LOCAL_U8", 3).push(88).op("STORE_REV").op("DROP")
    a.op("LOCAL_U8_LOAD", 2).op("LOCAL_U8_LOAD", 3).op("IADD").op("STATIC_U8_STORE", 7)
    # 2-element struct array: ARRAY_U8 with element size 2 then IOFFSET_U8
    a.push(5).push(1).op("STATIC_U8", 8).op("ARRAY_U8", 2).op("IOFFSET_U8_STORE", 1)
    a.push(1).op("STATIC_U8", 8).op("ARRAY_U8", 2).op("IOFFSET_U8_LOAD", 1).op("STATIC_U8_STORE", 13)
    a.push(1.0).push(2.0).push(3.0).push(2.0).push(2.0).push(2.0).op("VMUL").op("VNEG")
    a.push(3).op("STATIC_U8", 14).op("STORE_N")
    a.leave(0, 0)
    return a.program("fx_memory", statics=[3, 0, 0, 0, 0, 0, 0, 0, 2, 0, 0, 0, 0, 0, 0, 0, 0])


def _fx_strings() -> ScriptProgram:
    strings = b"main\0abc\0ABCDEFGHIJ\0"
    a = Asm()
    a.enter(0, 2)
    a.push(0).op("STRING").op("STRINGHASH").op("STATIC_U8_STORE", 0)
    a.push(5).op("STRING").op("STATIC_U8", 1).op("TEXT_LABEL_ASSIGN_STRING", 16)
    a.push(42).op("STATIC_U8", 1).op("TEXT_LABEL_APPEND_INT", 16)
    a.push(0).op("STRING").op("STATIC_U8", 1).op("TEXT_LABEL_APPEND_STRING", 16)
    a.push(9).op("STRING").op("STATIC_U8", 3).op("TEXT_LABEL_ASSIGN_STRING", 8)
    a.push(-15).op("STATIC_U8", 4).op("TEXT_LABEL_ASSIGN_INT", 8)
    a.leave(0, 0)
    return a.program("fx_strings", statics=[0, 0, 0, 0, 0], strings=strings)


def _fx_globals() -> tuple[ScriptProgram, ScriptProgram]:
    reg = Asm()
    reg.enter(0, 2).leave(0, 0)
    regp = reg.program("fx_globals_reg", globals_=[11, 22, 33], global_block=1)
    a = Asm()
    a.enter(0, 2)
    a.op("GLOBAL_U24_LOAD", (1 << 18) + 2).op("STATIC_U8_STORE", 0)
    a.push(77).op("GLOBAL_U24_STORE", (1 << 18) + 0)
    a.push(5).op("GLOBAL_U16_STORE", 3)
    a.op("GLOBAL_U16", 3).op("LOAD").op("STATIC_U8_STORE", 1)
    a.leave(0, 0)
    return regp, a.program("fx_globals", statics=[0, 0])


def _fx_threads() -> tuple[ScriptProgram, ScriptProgram]:
    child = Asm()
    child.enter(0, 2)
    child.label("top")
    child.op("STATIC_U8_LOAD", 1).op("GLOBAL_U16_LOAD", 5).op("IADD").op("GLOBAL_U16_STORE", 5)
    child.op("GLOBAL_U16_LOAD", 5).push(40).jump("ILT_JZ", "end")
    child.push(50).native(1, 0, 0)  # WAIT(50): every other 33 ms frame
    child.jump("J", "top")
    child.label("end")
    child.native(0, 1, 2).op("GLOBAL_U16_STORE", 7)  # GET_GAME_TIMER at the end
    child.native(0, 0, 1)  # TERMINATE_THIS_THREAD
    child.push(1).op("GLOBAL_U16_STORE", 6)  # never runs
    child.leave(0, 0)
    childp = child.program("fx_child", statics=[0, 0], arg_count=1, natives=[H_WAIT, H_TERMINATE, H_TIMER])

    parent = Asm()
    parent.enter(0, 4)
    parent.push(7).op("LOCAL_U8_STORE", 2)
    parent.push(0).op("STRING").op("LOCAL_U8", 2).push(1).push(1024).native(4, 1, 0)
    parent.op("STATIC_U8_STORE", 0)
    parent.push(1).push(2.0).push(3).native(3, 3, 1)  # TEST::GET_VEC -> 3 slots
    parent.push(3).op("STATIC_U8", 1).op("STORE_N")
    parent.push(1).push(2).push(3).native(3, 1, 2).op("STATIC_U8_STORE", 4)  # TEST::SUM3
    parent.leave(0, 0)
    parentp = parent.program("fx_threads", statics=[0, 0, 0, 0, 0], strings=b"fx_child\0",
                             natives=[H_START_ARGS, H_VEC, H_SUM])
    return childp, parentp


def fixtures() -> list[ScriptProgram]:
    regp, glob = _fx_globals()
    child, par = _fx_threads()
    return [_fx_arith(), _fx_calls(), _fx_flow(), _fx_memory(), _fx_strings(), regp, glob, child, par]


ROOTS = ["fx_arith", "fx_calls", "fx_flow", "fx_memory", "fx_strings", "fx_globals", "fx_threads"]
FIXTURE_FRAMES = 20


def _slot_json(v):
    if isinstance(v, float):
        return {"f": v}
    if abs(v) > 1 << 52:  # JSON numbers are doubles: keep 64-bit slots exact
        return {"i64": str(v)}
    return v


def expected_results(progs: list[ScriptProgram]) -> dict:
    """Runs each root in a fresh reference VM, returns the observable state."""
    from .ysc_run import install_core

    by_name = {p.name: p for p in progs}
    out = {}
    for root in ROOTS:
        vm = Vm(loader=lambda n: by_name.get(n), namer=lambda h: FIXTURE_NAMES.get(h))
        install_core(vm)
        vm.register("GET_VEC", lambda vm, t, a: [as_float(a[1]) * 2.0, float(a[0]), float(a[2])])
        vm.register("SUM3", lambda vm, t, a: a[0] + a[1] + a[2])
        if root == "fx_globals":
            vm.add_program(by_name["fx_globals_reg"])
        tid = vm.start_thread(root)
        root_thread = vm.threads[tid]
        finals = {}
        for _ in range(FIXTURE_FRAMES):
            for t in list(vm.threads.values()):
                finals[t.name] = t
            vm.tick()
        for t in list(vm.threads.values()):
            finals[t.name] = t
        labels = {}
        if root == "fx_strings":
            sp = (STATICS | root_thread.tid) << SPACE_SHIFT
            labels = {"label1": vm.read_string(root_thread, sp | 8), "label3": vm.read_string(root_thread, sp | 24),
                      "label4": vm.read_string(root_thread, sp | 32)}
        out[root] = {
            "threads": {n: {"state": t.state, "statics": [_slot_json(v) for v in t.statics], "error": t.error}
                        for n, t in finals.items()},
            "globals": {str(i): _slot_json(v) for i, v in enumerate(vm.globals) if v != 0},
            "natives": [c.name for c in vm.log],
            "labels": labels,
        }
    return out


def write_fixtures(directory: Path) -> None:
    directory.mkdir(parents=True, exist_ok=True)
    progs = fixtures()
    for p in progs:
        (directory / f"{p.name}.qsc").write_bytes(write_qsc(p, FIXTURE_NAMES))
    (directory / "expected.json").write_text(json.dumps(expected_results(progs), indent=1, sort_keys=True) + "\n",
                                             encoding="utf-8")


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--fixtures", action="store_true", help="write the synthetic conformance fixtures")
    ap.add_argument("--capture-lists", type=Path, nargs="?", const=REPO_ROOT / "bar", default=None,
                    help="write script_names.txt and script_global_blocks.txt for the game-side script trace "
                         "(default <repo>/bar)")
    ap.add_argument("--out", type=Path, default=None)
    ap.add_argument("--story-only", action="store_true",
                    help="only the story set (the boot still needs the global-block registration scripts of all modes)")
    a = ap.parse_args()
    if a.fixtures:
        write_fixtures(a.out or REPO_ROOT / "scripts" / "script_vm" / "tests" / "fixtures")
        return
    from .paths import cache_dir
    from .ysc_install import story_scripts
    from .ysc_natives import NativeResolver

    resolver = NativeResolver.load()
    names = {h: n.label for h, n in resolver.table.items() if n.info is not None}
    survey = json.loads((cache_dir() / "ysc" / "survey.json").read_text(encoding="utf-8"))
    srcs = story_scripts()
    todo = survey["story"] if a.story_only else sorted(srcs)
    out = a.out or REPO_ROOT / "gamedata" / "scripts"
    out.mkdir(parents=True, exist_ok=True)
    index = {}
    blocks: dict[int, int] = {}
    for n in todo:
        prog = srcs[n].load()
        (out / f"{n}.qsc").write_bytes(write_qsc(prog, names))
        index[n] = {"code": len(prog.code), "natives": len(prog.natives)}
        if prog.globals:
            blocks[prog.global_block] = max(blocks.get(prog.global_block, 0), len(prog.globals))
    (cache_dir() / "ysc" / "global_blocks.json").write_text(json.dumps(sorted(blocks.items())), encoding="utf-8")
    if a.capture_lists is not None:
        a.capture_lists.mkdir(parents=True, exist_ok=True)
        (a.capture_lists / "script_names.txt").write_text("\n".join(sorted(srcs)) + "\n", encoding="utf-8")
        (a.capture_lists / "script_global_blocks.txt").write_text(
            "".join(f"{b},{s}\n" for b, s in sorted(blocks.items())), encoding="utf-8")
        print(f"capture lists written to {a.capture_lists}")
    (out / "index.json").write_text(json.dumps(index, indent=0), encoding="utf-8")
    print(f"wrote {len(index)} scripts to {out}")


if __name__ == "__main__":
    main()
