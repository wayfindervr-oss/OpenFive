"""YSC scripts: container, opcodes, verifier, interpreter, native naming.

Every program here is synthetic, assembled with gta5.ysc_asm.
"""

from __future__ import annotations

import struct
from collections import Counter

import pytest

from gta5.hashes import joaat
from gta5.ysc import ScriptProgram, build_ysc, parse_ysc, rotl64, rotr64
from gta5.ysc_asm import Asm
from gta5.ysc_natives import AlignResult, NativeInfo, align_programs, build_table, load_import_crossmaps
from gta5.ysc_ops import CURRENT, LEGACY, OP, detect_layout, functions, sweep, verify
from gta5.ysc_run import Runner, install_core
from gta5.ysc_vm import STATE_ERROR, STATE_KILLED, STATE_WAITING, Vm, as_float, as_int

H_WAIT = 0x4EDE34FBADD967A6
H_A, H_B, H_C = 0x1111222233334444, 0x5555666677778888, 0x9999AAAABBBBCCCC


def names_for(table: dict[int, str]):
    return lambda h: table.get(h)


# ---------------------------------------------------------------- container


def test_rotation_round_trip():
    for n in (0, 1, 13, 63, 64, 200):
        assert rotl64(rotr64(0x0123456789ABCDEF, n), n) == 0x0123456789ABCDEF


def test_build_parse_round_trip_with_pages():
    a = Asm()
    a.enter(0, 2)
    for _ in range(9000):  # > two code pages, forces NOP padding
        a.push(300).op("DROP")
    a.leave(0, 0)
    strings = b"hello\0" + b"x" * 0x5000 + b"\0world\0"
    prog = a.program("roundtrip", natives=[H_A, H_B, H_WAIT], statics=[1, 2, 0xFFFFFFFF, 3], strings=strings,
                     arg_count=1, globals_=list(range(0x4100)), global_block=3)
    data = build_ysc(prog)
    p2 = parse_ysc(data, "roundtrip")
    assert p2.code == prog.code and len(p2.code) > 0x8000
    assert p2.natives == prog.natives
    assert p2.statics == prog.statics and p2.arg_count == 1
    assert p2.strings == strings and p2.string_at(len(strings) - 6) == b"world"
    assert p2.global_block == 3 and p2.globals == prog.globals
    assert p2.name == "roundtrip" and p2.name_hash == joaat("roundtrip")
    assert not verify(p2).errors


def test_natives_are_stored_rotated():
    a = Asm()
    a.enter(0, 2).leave(0, 0)
    prog = a.program("rot", natives=[H_A, H_B])
    data = build_ysc(prog)
    nat_p = struct.unpack_from("<Q", data, 0x40)[0] & 0x0FFFFFFF
    raw0, raw1 = struct.unpack_from("<2Q", data, nat_p)
    assert rotl64(raw0, len(prog.code)) == H_A and rotl64(raw1, len(prog.code) + 1) == H_B
    assert raw0 != H_A


# ---------------------------------------------------------------- opcodes / verifier


def test_opcode_table_shape():
    assert OP["NATIVE"] == 44 and OP["ENTER"] == 45 and OP["CALL"] == 93
    assert OP["STATIC_U24"] == 94 and OP["GLOBAL_U24"] == 97 and OP["STRING"] == 102
    assert OP["PUSH_CONST_0"] == 113 and OP["IS_BIT_SET"] == 130
    assert LEGACY.op["GLOBAL_U24"] == 94 and LEGACY.op["IS_BIT_SET"] == 127


def test_verifier_flags_bad_jump_and_native_index():
    a = Asm()
    a.enter(0, 2)
    a.native(0, 0, 5)  # index outside a 1-entry table
    a.leave(0, 0)
    code = bytearray(a.assemble())
    code += bytes([OP["J"]]) + struct.pack("<h", 1)  # jumps into its own operand
    prog = ScriptProgram("bad", 0, 0, bytes(code), 0, [], [H_A], b"")
    errs = verify(prog).errors
    assert any("NATIVE index" in e for e in errs) and any("not an instruction" in e for e in errs)


def test_call_through_page_padding_is_accepted():
    a = Asm()
    a.enter(0, 2)
    a.call("f")
    a.leave(0, 0)
    a.code += bytes(PAD := 0x4000 - len(a.code) - 3)  # NOPs
    a.label("f")
    a.op("J", "f2")
    a.label("f2")
    a.enter(0, 2).leave(0, 0)
    prog = a.program()
    assert PAD > 0
    assert not verify(prog).errors
    assert [f.start for f in functions(prog.code)][1] == 0x4000


def test_layout_detection():
    for lay in (CURRENT, LEGACY):
        a = Asm(lay)
        a.enter(0, 3)
        a.op("PUSH_CONST_2").op("STATIC_U8_STORE", 0)
        a.op("PUSH_CONST_0").op("STRING").op("DROP")
        a.op("PUSH_CONST_1").op("PUSH_CONST_0").op("IS_BIT_SET").op("DROP")
        if lay is CURRENT:
            a.op("PUSH_CONST_F7").op("DROP")  # opcode 129: not in the legacy set
        else:
            a.op("GLOBAL_U24_LOAD", 0x40000).op("DROP")  # reads as STATIC_U24_* in the current set
        a.leave(0, 0)
        prog = a.program(statics=[0], strings=b"a\0")
        assert detect_layout(prog) is lay


# ---------------------------------------------------------------- interpreter


def run_prog(prog: ScriptProgram, natives: dict[int, str] | None = None, frames: int = 1, vm: Vm | None = None):
    vm = vm or Vm(namer=names_for(natives or {}))
    install_core(vm)
    tid = vm.start_thread(prog)
    t = vm.threads[tid]
    for _ in range(frames):
        vm.tick()
    return vm, t


def test_arithmetic_and_statics():
    a = Asm()
    a.enter(0, 2)
    a.push(7).push(5).op("ISUB").op("STATIC_U8_STORE", 0)  # 2
    a.push(-7).push(2).op("IDIV").op("STATIC_U8_STORE", 1)  # -3 (truncates)
    a.push(0x7FFFFFFF).push(1).op("IADD").op("STATIC_U8_STORE", 2)  # wraps
    a.push(1.5).push(2.25).op("FMUL").op("STATIC_U8_STORE", 3)
    a.push(9).op("I2F").op("PUSH_CONST_F2").op("FDIV").op("F2I").op("STATIC_U8_STORE", 4)  # 4
    a.push(5).push(0).op("IDIV").op("STATIC_U8_STORE", 5)  # 0, no trap
    a.push(0b1010).push(1).op("IS_BIT_SET").op("STATIC_U8_STORE", 6)
    a.leave(0, 0)
    vm, t = run_prog(a.program(statics=[0] * 7))
    assert t.state == STATE_KILLED
    s = t.statics
    assert s[0] == 2 and s[1] == -3 and s[2] == -0x80000000 and as_float(s[3]) == 3.375 and s[4] == 4 and s[5] == 0 and s[6] == 1


def test_float_bits_from_file_reinterpret():
    a = Asm()
    a.enter(0, 2)
    a.op("STATIC_U8_LOAD", 0).op("PUSH_CONST_F1").op("FADD").op("STATIC_U8_STORE", 1)
    a.leave(0, 0)
    bits = struct.unpack("<I", struct.pack("<f", 2.5))[0]
    _vm, t = run_prog(a.program(statics=[bits, 0]))
    assert as_float(t.statics[1]) == 3.5


def test_calls_locals_and_returns():
    # func add3(a, b, c) -> a + b + c, called twice
    a = Asm()
    a.enter(0, 3)
    a.push(1).push(2).push(3).call("add3").op("LOCAL_U8_STORE", 2)
    a.op("LOCAL_U8_LOAD", 2).push(10).push(20).call("add3").op("STATIC_U8_STORE", 0)
    a.leave(0, 0)
    a.label("add3")
    a.enter(3, 6)  # 3 args + ret + fp + 1 local
    a.op("LOCAL_U8_LOAD", 0).op("LOCAL_U8_LOAD", 1).op("IADD").op("LOCAL_U8_STORE", 5)
    a.op("LOCAL_U8_LOAD", 5).op("LOCAL_U8_LOAD", 2).op("IADD")
    a.leave(3, 1)
    _vm, t = run_prog(a.program(statics=[0]))
    assert t.state == STATE_KILLED and t.statics[0] == 36 and t.stack == []


def test_loop_switch_and_conditional_jumps():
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
    a.leave(0, 0)
    _vm, t = run_prog(a.program(statics=[5]))
    assert t.statics[0] == 1105


def test_arrays_pointers_and_n_ops():
    a = Asm()
    a.enter(0, 2)
    # statics: [0]=array len 3, [1..3] elements; [4..6] vector
    a.push(42).push(2).op("STATIC_U8", 0).op("ARRAY_U8_STORE", 1)
    a.push(2).op("STATIC_U8", 0).op("ARRAY_U8_LOAD", 1).push(1).op("IADD").op("STATIC_U8_STORE", 1)
    a.push(1.0).push(2.0).push(3.0).push(3).op("STATIC_U8", 4).op("STORE_N")
    a.push(3).op("STATIC_U8", 4).op("LOAD_N").push(1.0).op("F2V").op("VADD")
    a.push(3).op("STATIC_U8", 4).op("STORE_N")
    a.push(9).op("STATIC_U8", 4).op("IOFFSET_U8_STORE", 2)  # overwrite z
    a.op("STATIC_U8", 0).push(3).op("IOFFSET").op("LOAD").op("STATIC_U8_STORE", 2)  # [3] via IOFFSET -> 42
    a.leave(0, 0)
    _vm, t = run_prog(a.program(statics=[3, 0, 0, 0, 0, 0, 0]))
    s = t.statics
    assert s[1] == 43 and s[2] == 42 and s[3] == 42
    assert as_float(s[4]) == 2.0 and as_float(s[5]) == 3.0 and s[6] == 9


def test_array_bounds_error_stops_thread():
    a = Asm()
    a.enter(0, 2)
    a.push(5).op("STATIC_U8", 0).op("ARRAY_U8_LOAD", 1).op("DROP")
    a.leave(0, 0)
    _vm, t = run_prog(a.program(statics=[2, 0, 0]))
    assert t.state == STATE_ERROR and "out of range" in t.error


def test_globals_from_registering_program():
    reg = Asm()
    reg.enter(0, 2).leave(0, 0)
    regp = reg.program("reg", globals_=[11, 22, 33], global_block=1)
    a = Asm()
    a.enter(0, 2)
    a.op("GLOBAL_U24_LOAD", (1 << 18) + 2).op("STATIC_U8_STORE", 0)
    a.push(77).op("GLOBAL_U24_STORE", (1 << 18) + 0)
    a.leave(0, 0)
    vm = Vm()
    vm.add_program(regp)
    _vm, t = run_prog(a.program(statics=[0]), vm=vm)
    assert t.statics[0] == 33 and vm.globals[(1 << 18)] == 77


def test_strings_text_labels_and_hash():
    strings = b"main\0abc\0"
    a = Asm()
    a.enter(0, 2)
    a.push(0).op("STRING").op("STRINGHASH").op("STATIC_U8_STORE", 0)
    a.push(5).op("STRING").op("STATIC_U8", 1).op("TEXT_LABEL_ASSIGN_STRING", 16)
    a.push(42).op("STATIC_U8", 1).op("TEXT_LABEL_APPEND_INT", 16)
    a.push(0).op("STRING").op("STATIC_U8", 1).op("TEXT_LABEL_APPEND_STRING", 16)
    a.leave(0, 0)
    vm, t = run_prog(a.program(statics=[0, 0, 0], strings=strings))
    assert t.statics[0] == as_int(joaat("main"))
    from gta5.ysc_vm import STATICS, SPACE_SHIFT

    assert vm.read_string(t, ((STATICS | t.tid) << SPACE_SHIFT) | 8) == "abc42main"


def test_text_label_truncates_to_size():
    a = Asm()
    a.enter(0, 2)
    a.push(0).op("STRING").op("STATIC_U8", 0).op("TEXT_LABEL_ASSIGN_STRING", 8)
    a.leave(0, 0)
    vm, t = run_prog(a.program(statics=[0, 0], strings=b"ABCDEFGHIJ\0"))
    from gta5.ysc_vm import STATICS, SPACE_SHIFT

    assert vm.read_string(t, ((STATICS | t.tid) << SPACE_SHIFT)) == "ABCDEFG"


def test_wait_scheduling_and_timers():
    a = Asm()
    a.enter(0, 2)
    a.label("top")
    a.op("STATIC_U8_LOAD", 0).op("IADD_U8", 1).op("STATIC_U8_STORE", 0)
    a.push(100).native(1, 0, 0)  # WAIT(100)
    a.jump("J", "top")
    vm, t = run_prog(a.program(statics=[0], natives=[H_WAIT]), natives={H_WAIT: "BUILTIN::WAIT"}, frames=10)
    # frame_ms 33: runs at t=0, 132, 264 (first time >= wake) -> frames 0,4,8
    assert t.state == STATE_WAITING and t.statics[0] == 3


def test_native_args_results_and_vectors():
    seen = []
    a = Asm()
    a.enter(0, 2)
    a.push(1).push(2.0).push(3).native(3, 3, 0)  # -> vector
    a.op("STATIC_U8_STORE", 2).op("STATIC_U8_STORE", 1).op("STATIC_U8_STORE", 0)
    a.leave(0, 0)
    vm = Vm(namer=names_for({H_A: "X::GET_VEC"}))
    vm.register("GET_VEC", lambda vm, t, args: (seen.append(list(args)), [4.0, 5.0, 6.0])[1])
    _vm, t = run_prog(a.program(statics=[0, 0, 0], natives=[H_A]), vm=vm)
    assert seen == [[1, 2.0, 3]] and t.statics == [4.0, 5.0, 6.0]
    assert vm.log[0].name == "X::GET_VEC"


def test_start_new_script_with_args_and_terminate():
    child = Asm()
    child.enter(0, 2)
    child.op("STATIC_U8_LOAD", 1).push(2).op("IMUL").op("GLOBAL_U16_STORE", 5)
    child.native(0, 0, 0)  # TERMINATE_THIS_THREAD
    child.push(1).op("GLOBAL_U16_STORE", 6)  # never runs
    child.leave(0, 0)
    childp = child.program("child", statics=[0, 0], arg_count=1, natives=[H_C])

    parent = Asm()
    parent.enter(0, 4)
    parent.push(21).op("LOCAL_U8_STORE", 2)
    parent.push(0).op("STRING").op("LOCAL_U8", 2).push(1).push(1024).native(4, 1, 0)  # START_NEW_SCRIPT_WITH_ARGS
    parent.op("STATIC_U8_STORE", 0)
    parent.leave(0, 0)
    parentp = parent.program("parent", statics=[0], strings=b"child\0", natives=[H_B])

    run = Runner(None, programs={"child": childp, "parent": parentp})
    run.vm.namer = names_for({H_B: "SYSTEM::START_NEW_SCRIPT_WITH_ARGS", H_C: "SYSTEM::TERMINATE_THIS_THREAD"})
    run.vm.add_program(parentp)
    res = run.run("parent", frames=3)
    assert run.vm.globals[5] == 42 and len(run.vm.globals) == 6  # global 6 never written
    assert res["frames"] >= 1 and not run.vm.threads


def test_runner_detects_stall_on_polling_loop():
    a = Asm()
    a.enter(0, 2)
    a.label("top")
    a.native(0, 1, 1)  # unknown native polled forever (stub returns 0)
    a.jump("JZ", "wait")
    a.leave(0, 0)
    a.label("wait")
    a.push(0).native(1, 0, 0)
    a.jump("J", "top")
    prog = a.program("poll", natives=[H_WAIT, H_A])
    run = Runner(None, programs={"poll": prog})
    run.vm.namer = names_for({H_WAIT: "BUILTIN::WAIT"})
    res = run.run("poll", frames=200, stall_frames=10)
    assert res["stalled_at"] is not None and run.stub_calls[H_A] >= 10


# ---------------------------------------------------------------- native naming


def _db(*rows) -> dict[int, NativeInfo]:
    return {h: NativeInfo(h, ns, n, [("int", f"p{i}") for i in range(argc)], ret, b) for h, ns, n, argc, ret, b in rows}


def _shared_func(asm: Asm, label: str, natives: list[int]) -> None:
    asm.label(label)
    asm.enter(1, 4)
    asm.op("LOCAL_U8_LOAD", 0).native(1, 1, natives[0])
    asm.push(3).op("IADD").native(1, 0, natives[1])
    asm.push(0).op("STRING").op("DROP")
    asm.leave(1, 0)


def test_alignment_pairs_natives_across_layouts():
    U1, U2 = 0xAAAA000000000001, 0xAAAA000000000002
    C1, C2 = 0xCCCC000000000001, 0xCCCC000000000002
    old = Asm(LEGACY)
    old.enter(0, 2).leave(0, 0)
    _shared_func(old, "f", [0, 1])
    oldp = old.program("pilot", natives=[U1, U2], strings=b"same\0")
    new = Asm(CURRENT)
    new.enter(0, 2).push(1).op("DROP").leave(0, 0)  # different root
    _shared_func(new, "f", [1, 0])  # table order differs
    newp = new.program("pilot", natives=[C2, C1], strings=b"same\0")
    res = align_programs(oldp, [newp], {U1, U2}, old_layout=LEGACY)
    assert res.functions_matched == 1
    assert res.votes[C1].most_common(1)[0][0] == U1 and res.votes[C2].most_common(1)[0][0] == U2


def test_alignment_ignores_functions_with_different_strings():
    U1, C1 = 0xAAAA000000000001, 0xCCCC000000000001
    old = Asm(LEGACY)
    old.enter(0, 2).leave(0, 0)
    _shared_func(old, "f", [0, 0])
    new = Asm(CURRENT)
    new.enter(0, 2).leave(0, 0)
    _shared_func(new, "f", [0, 0])
    res = align_programs(old.program(natives=[U1], strings=b"one\0"), [new.program(natives=[C1], strings=b"two\0")], {U1},
                         old_layout=LEGACY)
    assert res.functions_matched == 0


def test_build_table_sources():
    db = _db((0xD1, "BUILTIN", "WAIT", 1, "void", 323), (0xA1, "PLAYER", "PLAYER_ID", 0, "Player", 323),
             (0xA2, "PED", "IS_PED_X", 2, "BOOL", 323), (0xA3, "HUD", "ONLY_THREE_ARGS", 3, "void", 323),
             (0xA4, "HUD", "AMBIG_A", 4, "void", 323), (0xA5, "HUD", "AMBIG_B", 4, "void", 323))
    used = {0xD1: (1, 0), 0xC1: (0, 1), 0xC2: (2, 1), 0xC3: (3, 0), 0xC4: (4, 0)}
    votes = {0xC2: Counter({0xA2: 3})}
    table = build_table(used, db, {0xC1: 0xA1}, votes)
    assert table[0xD1].source == "direct"
    assert table[0xC1].source == "import" and table[0xC1].info.name == "PLAYER_ID"
    assert table[0xC2].source == "aligned" and table[0xC2].votes == 3
    assert table[0xC3].source == "inferred" and table[0xC3].info.name == "ONLY_THREE_ARGS"
    assert table[0xC4].source == "unknown"


def test_import_crossmap_parsing(tmp_path):
    (tmp_path / "crossmap_x.txt").write_text("// comment\n0x00000000000000A1, 0x00000000000000C1\n{0xA2, 0xC2},\n")
    m = load_import_crossmaps(tmp_path)
    assert m == {0xC1: 0xA1, 0xC2: 0xA2}


# ---------------------------------------------------------------- engine fixtures, digests


def test_engine_fixtures_are_current():
    """scripts/script_vm/tests/fixtures must match what the reference VM produces
    (regenerate with `python -m gta5.ysc_export --fixtures`)."""
    import json

    from gta5.paths import REPO_ROOT
    from gta5.ysc_export import FIXTURE_NAMES, expected_results, fixtures, write_qsc

    d = REPO_ROOT / "scripts" / "script_vm" / "tests" / "fixtures"
    progs = fixtures()
    for p in progs:
        assert (d / f"{p.name}.qsc").read_bytes() == write_qsc(p, FIXTURE_NAMES), p.name
    assert json.loads((d / "expected.json").read_text(encoding="utf-8")) == json.loads(
        json.dumps(expected_results(progs), sort_keys=True))


def test_qsc_layout():
    from gta5.ysc_export import write_qsc

    a = Asm()
    a.enter(0, 2).leave(0, 0)
    prog = a.program("q", natives=[H_A], statics=[7], strings=b"s\0", globals_=[1, 2], global_block=3)
    b = write_qsc(prog, {H_A: "NS::NAME"})
    assert b[:4] == b"QSC1" and struct.unpack_from("<I", b, 4)[0] == 1
    assert b"NS::NAME" in b and b.endswith(prog.code)


def test_state_digest_format():
    from gta5.ysc_run import fnv64_low32, state_digest

    vm = Vm()
    vm.globals = [0] * 600 + [1.5]
    lines = state_digest(vm, [(0, 601)]).splitlines()
    assert lines[0].startswith("timer,") and lines[1].startswith("frame,")
    assert lines[2] == f"globals,0,0,{fnv64_low32([0] * 512):016x}"
    # floats hash as their float32 bits, ints as their low 32 bits
    assert fnv64_low32([1.5]) == fnv64_low32([0x3FC00000]) and fnv64_low32([-1]) == fnv64_low32([0xFFFFFFFF])


# ---------------------------------------------------------------- the user's install (skipped without it)


def _install_present() -> bool:
    from gta5.paths import install_present

    return install_present()


@pytest.mark.skipif(not _install_present(), reason="GTA V install not present")
def test_real_scripts_parse_and_verify():
    from gta5.keys import KeyError_

    try:
        from gta5.ysc_install import story_scripts

        srcs = story_scripts()
    except KeyError_ as ex:
        pytest.skip(str(ex))
    for n in ("startup", "main", "standard_global_reg"):
        prog = srcs[n].load()
        rep = verify(prog)
        assert not rep.errors, (n, rep.errors[:3])
        assert detect_layout(prog) is CURRENT


def test_pins_name_documented_natives():
    """Every pin names a nativedb entry and carries its evidence (skipped without the cached nativedb)."""
    from gta5.ysc_natives import nativedb_dir, load_nativedb
    from gta5.ysc_pins import PINS

    if not (nativedb_dir() / "natives.json").is_file():
        pytest.skip("nativedb not cached")
    full = {i.full for i in load_nativedb().values()}
    assert not [n for n, _why in PINS.values() if n not in full]
    assert all(len(why) > 20 for _n, why in PINS.values())
    assert len({n for n, _why in PINS.values()}) == len(PINS)  # one hash per name


def test_probe_leads_and_situations(tmp_path, monkeypatch):
    """Leads probe every unnamed query native of the lead's signature plus named controls; analysis
    keys results by situation, so a candidate has to match the target in every situation."""
    from types import SimpleNamespace

    from gta5 import ysc_probe

    def ni(h, ns, name, params, ret):
        return NativeInfo(hash=h, namespace=ns, name=name, params=params, return_type=ret, build=323)

    db = {i.hash: i for i in [
        ni(1, "PLAYER", "IS_PLAYER_A", [("Player", "p")], "BOOL"),
        ni(2, "PLAYER", "IS_PLAYER_B", [("Player", "p")], "BOOL"),
        ni(3, "PLAYER", "SET_PLAYER_C", [("Player", "p")], "BOOL"),       # not a query
        ni(4, "NETWORK", "NETWORK_IS_PLAYER_D", [("Player", "p")], "BOOL"),  # online namespace
        ni(5, "PLAYER", "IS_PLAYER_CONTROL_ON", [("Player", "p")], "BOOL"),  # named: control only
        ni(6, "PLAYER", "GET_PLAYER_E", [("Player", "p")], "int"),          # wrong return
    ]}
    resolver = SimpleNamespace(table={0xAB: SimpleNamespace(info=db[5])})
    monkeypatch.setattr(ysc_probe, "LEADS", {0xFB1E434B5C3D0CEE: ysc_probe.Lead(
        ("plr",), (("Player",),), "BOOL", ("IS_PLAYER_CONTROL_ON",), "gate")})
    lines = ysc_probe.lead_lines(db, resolver)
    assert lines[0].startswith("# lead 0xFB1E434B5C3D0CEE")
    target, kind, cands, sets = lines[1].split(";")
    assert (kind, sets) == ("b", "plr")
    assert cands.split(",") == ["0x0000000000000001", "0x0000000000000002", "0x0000000000000005"]

    monkeypatch.setattr(ysc_probe, "load_nativedb", lambda: db)
    rows = {"foot": {"target": 1, "0x1": 1, "0x2": 1}, "vehicle": {"target": 0, "0x1": 1, "0x2": 0}}
    for label, res in rows.items():
        (tmp_path / f"native_probe.{label}.csv").write_text(
            "target,callee,argset,result\n" + "".join(f"{target},{c},0,{v}\n" for c, v in res.items()))
    monkeypatch.setattr(ysc_probe, "named_hashes", lambda _db: set())
    verdict = ysc_probe.analyze(tmp_path / "native_probe.csv")[target]
    assert (verdict["verdict"], verdict["varied"], verdict["matches"], verdict["hung"]) == (
        "unique", True, ["PLAYER::IS_PLAYER_B"], [])
    assert verdict["states"] == ["foot", "vehicle"] and verdict["flips_in"] in (["foot"], ["vehicle"])


def test_probe_safety_and_hangs(tmp_path, monkeypatch):
    """Only pure getters are probed; hung or failed calls never count as matches and are reported."""
    from gta5 import ysc_probe

    def ni(h, ns, name, params=(), ret="BOOL"):
        return NativeInfo(hash=h, namespace=ns, name=name, params=list(params), return_type=ret, build=323)

    assert ysc_probe.safe_query(ni(1, "PLAYER", "IS_PLAYER_FREE_AIMING", [("Player", "p")]))
    for bad in [ni(2, "STREAMING", "HAS_MODEL_LOADED", [("Hash", "m")]), ni(3, "STREAMING", "REQUEST_MODEL"),
                ni(4, "NETWORK", "NETWORK_IS_SESSION_STARTED"), ni(5, "AUDIO", "GET_SOUND_ID_FROM_NETWORK_ID"),
                ni(6, "MISC", "IS_AUTO_SAVE_IN_PROGRESS"), ni(7, "PED", "GET_GROUP_SIZE", [("int", "g"), ("Any*", "u")]),
                ni(8, "HUD", "IS_THING_ON", ret="void")]:
        assert not ysc_probe.safe_query(bad), bad.name

    assert ysc_probe.target_risk([["ped"]], {"scripts": {"prologue1": 3}}) == 0
    assert ysc_probe.target_risk([["i:-1762644250"]], {"scripts": {}}) == 1
    assert ysc_probe.target_risk([["i:3"]], {"scripts": {"fm_mission": 9, "prologue1": 1}}) == 4

    monkeypatch.setattr(ysc_probe, "load_nativedb", lambda: {1: ni(1, "PLAYER", "IS_A"), 2: ni(2, "PLAYER", "IS_B")})
    (tmp_path / "native_probe.foot.csv").write_text(
        "target,callee,argset,result\n0xT,target,0,1\n0xT,target,1,hang\n0xT,0x1,0,1\n0xT,0x2,0,hang\n"
        "0xU,target,0,error:AccessViolation\n0xU,0x1,0,error:AccessViolation\n")
    monkeypatch.setattr(ysc_probe, "named_hashes", lambda _db: set())
    v = ysc_probe.analyze(tmp_path / "native_probe.csv")
    assert (v["0xT"]["verdict"], v["0xT"]["matches"], v["0xT"]["hung"]) == ("unique", ["PLAYER::IS_A"], ["0x2", "target"])
    assert v["0xU"]["verdict"] == "none"


def test_probe_state_vector_with_controls(tmp_path, monkeypatch):
    """Sessions: argsets are "<set>.<round>" per state; a candidate must equal the target's whole state
    vector, and a named control that matches does not make the verdict (it is reported as named)."""
    from gta5 import ysc_probe

    db = {h: NativeInfo(hash=h, namespace="PLAYER", name=n, params=[("Player", "p")], return_type="BOOL", build=323)
          for h, n in [(1, "CAN_PLAYER_START_MISSION"), (2, "IS_PLAYER_FREE_FOR_AMBIENT_TASK"), (3, "IS_PLAYER_CONTROL_ON")]}
    monkeypatch.setattr(ysc_probe, "load_nativedb", lambda: db)
    monkeypatch.setattr(ysc_probe, "named_hashes", lambda _db: {3})
    states = {"foot": (1, 1, 1, 1), "control_off": (0, 1, 0, 0), "scenario": (0, 0, 1, 0), "veh_moving": (0, 0, 1, 0)}
    for label, (t, a, b, c) in states.items():
        (tmp_path / f"native_probe.{label}.csv").write_text("target,callee,argset,result\n" + "".join(
            f"0xT,{callee},0.{r},{v}\n" for r in range(3) for callee, v in [("target", t), ("0x1", a), ("0x2", b), ("0x3", c)]))
    v = ysc_probe.analyze(tmp_path / "native_probe.csv")["0xT"]
    assert v["verdict"] == "none" and v["varied"]  # target = control_on there but not in scenario / vehicle
    (tmp_path / "native_probe.scenario.csv").write_text("target,callee,argset,result\n" + "".join(
        f"0xT,{callee},0.{r},{val}\n" for r in range(3) for callee, val in [("target", 0), ("0x1", 1), ("0x2", 0), ("0x3", 1)]))
    (tmp_path / "native_probe.veh_moving.csv").write_text("target,callee,argset,result\n" + "".join(
        f"0xT,{callee},0.{r},{val}\n" for r in range(3) for callee, val in [("target", 0), ("0x1", 1), ("0x2", 0), ("0x3", 1)]))
    v = ysc_probe.analyze(tmp_path / "native_probe.csv")["0xT"]
    assert v["verdict"] == "unique" and v["matches"] == ["PLAYER::IS_PLAYER_FREE_FOR_AMBIENT_TASK"]


def test_resolver_one_native_per_name():
    """Pins displace a derived guess that gave the same name to another hash (skipped without the cache)."""
    from gta5.ysc_natives import NativeResolver, nativedb_dir

    if not (nativedb_dir() / "natives.json").is_file():
        pytest.skip("nativedb not cached")
    try:
        r = NativeResolver.load()
    except FileNotFoundError:
        pytest.skip("native table not built")
    names = Counter(n.info.full for n in r.table.values() if n.info)
    assert not [k for k, v in names.items() if v > 1]
    assert r.table[0x444B1E9E9A9D726B].source == "displaced"


def test_audit_flags_kind_mismatches():
    """A derived name whose argument is guarded as another kind, or whose BOOL feeds float maths, is a suspect;
    a consistent one is not."""
    from types import SimpleNamespace

    from gta5 import ysc_audit as A

    def info(name, params, ret, ns="GRAPHICS"):
        return NativeInfo(hash=1, namespace=ns, name=name, params=params, return_type=ret, build=323)

    table = {
        1: SimpleNamespace(source="aligned", info=info("REMOVE_PARTICLE_FX", [("int", "h"), ("BOOL", "p")], "void")),
        2: SimpleNamespace(source="program", info=info("DESTROY_CAM", [("Cam", "cam"), ("BOOL", "p")], "void", "CAMERA")),
        3: SimpleNamespace(source="program", info=info("IS_THING", [], "BOOL")),
        4: SimpleNamespace(source="skeleton", info=info("GET_PED_THING", [("Ped", "ped")], "Ped", "PED")),
    }
    res = SimpleNamespace(table=table)
    t = {k: A.Tally() for k in table}
    t[1].arg_guard[0]["cam"] = 10          # untyped handle whose name implies a ptfx, guarded as a cam: suspect
    t[2].arg_guard[0]["entity"] = 9        # Cam param guarded as an entity: suspect
    t[3].ret_use.update({"float": 6, "cond": 1})  # BOOL in float maths: suspect
    t[4].arg_guard[0]["ped"] = 5           # consistent
    t[4].ret_guard["entity"] = 3
    flagged = {d["name"] for d in A.judge(res, t)}
    assert flagged == {"GRAPHICS::REMOVE_PARTICLE_FX", "CAMERA::DESTROY_CAM", "GRAPHICS::IS_THING"}
    assert A.kinds_fit("entity", "vehicle") and not A.kinds_fit("cam", "entity") and not A.kinds_fit("ped", "vehicle")


def test_unnamed_derived_names_stay_unnamed():
    from gta5.ysc_natives import NativeResolver, nativedb_dir
    from gta5.ysc_pins import UNNAMED

    if not (nativedb_dir() / "natives.json").is_file():
        pytest.skip("nativedb not cached")
    try:
        r = NativeResolver.load()
    except FileNotFoundError:
        pytest.skip("native table not built")
    assert all(r.table[h].info is None for h in UNNAMED if h in r.table)