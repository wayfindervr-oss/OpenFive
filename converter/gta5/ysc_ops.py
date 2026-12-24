"""YSC opcode set, decoder, disassembler and verifier (debugging only).

Opcode numbering and operand encodings are taken from public documentation
of the GTA V (PC) script VM: the GTAMods wiki opcode tables and the public
GTA V script decompiler projects (see FORMATS.md, "Scripts"). The table was
then checked against every script in the install with :func:`verify`
(linear sweep, jump targets, page boundaries); nothing from GTA5.exe.

Never write disassembly of game scripts into the repository: it is derived
from Rockstar data. Tools print it to the console or ``_tools/cache``.

Operand conventions (little-endian unless noted):

* ``u8``/``u16``/``u24``/``u32``/``s16``: immediates;
* ``NATIVE``: one byte ``argc << 2 | retc``, then the native-table index as
  a **big-endian** u16;
* ``ENTER``: u8 parameter count, u16 frame size, u8 name length, name bytes;
* ``LEAVE``: u8 parameter count, u8 return count;
* jumps: s16 relative to the next instruction; ``CALL``: u24 absolute;
* ``SWITCH``: u8 case count, then per case u32 value and s16 offset
  relative to the end of that case entry.
"""

from __future__ import annotations

import struct
from dataclasses import dataclass
from typing import Iterator

PAGE = 0x4000

# (name, operand kind)
OPCODES: list[tuple[str, str]] = [
    ("NOP", ""), ("IADD", ""), ("ISUB", ""), ("IMUL", ""), ("IDIV", ""), ("IMOD", ""), ("INOT", ""), ("INEG", ""),
    ("IEQ", ""), ("INE", ""), ("IGT", ""), ("IGE", ""), ("ILT", ""), ("ILE", ""),
    ("FADD", ""), ("FSUB", ""), ("FMUL", ""), ("FDIV", ""), ("FMOD", ""), ("FNEG", ""),
    ("FEQ", ""), ("FNE", ""), ("FGT", ""), ("FGE", ""), ("FLT", ""), ("FLE", ""),
    ("VADD", ""), ("VSUB", ""), ("VMUL", ""), ("VDIV", ""), ("VNEG", ""),
    ("IAND", ""), ("IOR", ""), ("IXOR", ""), ("I2F", ""), ("F2I", ""), ("F2V", ""),
    ("PUSH_CONST_U8", "u8"), ("PUSH_CONST_U8_U8", "u8u8"), ("PUSH_CONST_U8_U8_U8", "u8u8u8"),
    ("PUSH_CONST_U32", "u32"), ("PUSH_CONST_F", "f32"), ("DUP", ""), ("DROP", ""),
    ("NATIVE", "native"), ("ENTER", "enter"), ("LEAVE", "u8u8"),
    ("LOAD", ""), ("STORE", ""), ("STORE_REV", ""), ("LOAD_N", ""), ("STORE_N", ""),
    ("ARRAY_U8", "u8"), ("ARRAY_U8_LOAD", "u8"), ("ARRAY_U8_STORE", "u8"),
    ("LOCAL_U8", "u8"), ("LOCAL_U8_LOAD", "u8"), ("LOCAL_U8_STORE", "u8"),
    ("STATIC_U8", "u8"), ("STATIC_U8_LOAD", "u8"), ("STATIC_U8_STORE", "u8"),
    ("IADD_U8", "u8"), ("IMUL_U8", "u8"), ("IOFFSET", ""),
    ("IOFFSET_U8", "u8"), ("IOFFSET_U8_LOAD", "u8"), ("IOFFSET_U8_STORE", "u8"),
    ("PUSH_CONST_S16", "s16"), ("IADD_S16", "s16"), ("IMUL_S16", "s16"),
    ("IOFFSET_S16", "s16"), ("IOFFSET_S16_LOAD", "s16"), ("IOFFSET_S16_STORE", "s16"),
    ("ARRAY_U16", "u16"), ("ARRAY_U16_LOAD", "u16"), ("ARRAY_U16_STORE", "u16"),
    ("LOCAL_U16", "u16"), ("LOCAL_U16_LOAD", "u16"), ("LOCAL_U16_STORE", "u16"),
    ("STATIC_U16", "u16"), ("STATIC_U16_LOAD", "u16"), ("STATIC_U16_STORE", "u16"),
    ("GLOBAL_U16", "u16"), ("GLOBAL_U16_LOAD", "u16"), ("GLOBAL_U16_STORE", "u16"),
    ("J", "rel"), ("JZ", "rel"), ("IEQ_JZ", "rel"), ("INE_JZ", "rel"), ("IGT_JZ", "rel"), ("IGE_JZ", "rel"),
    ("ILT_JZ", "rel"), ("ILE_JZ", "rel"),
    ("CALL", "u24"), ("STATIC_U24", "u24"), ("STATIC_U24_LOAD", "u24"), ("STATIC_U24_STORE", "u24"),
    ("GLOBAL_U24", "u24"), ("GLOBAL_U24_LOAD", "u24"), ("GLOBAL_U24_STORE", "u24"),
    ("PUSH_CONST_U24", "u24"), ("SWITCH", "switch"), ("STRING", ""), ("STRINGHASH", ""),
    ("TEXT_LABEL_ASSIGN_STRING", "u8"), ("TEXT_LABEL_ASSIGN_INT", "u8"),
    ("TEXT_LABEL_APPEND_STRING", "u8"), ("TEXT_LABEL_APPEND_INT", "u8"), ("TEXT_LABEL_COPY", ""),
    ("CATCH", ""), ("THROW", ""), ("CALLINDIRECT", ""),
    ("PUSH_CONST_M1", ""), ("PUSH_CONST_0", ""), ("PUSH_CONST_1", ""), ("PUSH_CONST_2", ""), ("PUSH_CONST_3", ""),
    ("PUSH_CONST_4", ""), ("PUSH_CONST_5", ""), ("PUSH_CONST_6", ""), ("PUSH_CONST_7", ""),
    ("PUSH_CONST_FM1", ""), ("PUSH_CONST_F0", ""), ("PUSH_CONST_F1", ""), ("PUSH_CONST_F2", ""), ("PUSH_CONST_F3", ""),
    ("PUSH_CONST_F4", ""), ("PUSH_CONST_F5", ""), ("PUSH_CONST_F6", ""), ("PUSH_CONST_F7", ""),
    ("IS_BIT_SET", ""),
]

_FIXED = {"": 0, "u8": 1, "u8u8": 2, "u8u8u8": 3, "u32": 4, "f32": 4, "native": 3, "s16": 2, "u16": 2, "rel": 2, "u24": 3}
_JUMP_NAMES = ("J", "JZ", "IEQ_JZ", "INE_JZ", "IGT_JZ", "IGE_JZ", "ILT_JZ", "ILE_JZ")


class Layout:
    """One opcode numbering. ``CURRENT`` is this build's; ``LEGACY`` is the
    launch-era numbering (no STATIC_U24 group), still used by old DLC
    scripts such as mppilot's pilot_school."""

    def __init__(self, name: str, opcodes: list[tuple[str, str]]) -> None:
        self.name = name
        self.opcodes = opcodes
        self.names = [n for n, _k in opcodes]
        self.op = {n: i for i, n in enumerate(self.names)}
        self.kinds = [k for _n, k in opcodes]
        self.jumps = {self.op[n] for n in _JUMP_NAMES}


CURRENT = Layout("current", OPCODES)
LEGACY = Layout("legacy", [o for o in OPCODES if not o[0].startswith("STATIC_U24")])
LAYOUTS = (CURRENT, LEGACY)

OP = CURRENT.op
NAMES = CURRENT.names
JUMPS = CURRENT.jumps


class DecodeError(Exception):
    pass


@dataclass
class Insn:
    pc: int
    op: int
    size: int
    args: tuple
    layout: Layout = CURRENT

    @property
    def name(self) -> str:
        names = self.layout.names
        return names[self.op] if self.op < len(names) else f"OP_{self.op}"

    @property
    def end(self) -> int:
        return self.pc + self.size


def insn_size(code: bytes, pc: int, layout: Layout = CURRENT) -> int:
    op = code[pc]
    if op >= len(layout.kinds):
        raise DecodeError(f"unknown opcode {op} at 0x{pc:X}")
    kind = layout.kinds[op]
    if kind == "enter":
        if pc + 5 > len(code):
            raise DecodeError(f"truncated ENTER at 0x{pc:X}")
        return 5 + code[pc + 4]
    if kind == "switch":
        if pc + 2 > len(code):
            raise DecodeError(f"truncated SWITCH at 0x{pc:X}")
        return 2 + 6 * code[pc + 1]
    return 1 + _FIXED[kind]


def decode(code: bytes, pc: int, layout: Layout = CURRENT) -> Insn:
    op = code[pc]
    size = insn_size(code, pc, layout)
    if pc + size > len(code):
        raise DecodeError(f"instruction at 0x{pc:X} runs past the end of code")
    kind = layout.kinds[op]
    a = pc + 1
    args: tuple
    if kind == "":
        args = ()
    elif kind == "u8":
        args = (code[a],)
    elif kind == "u8u8":
        args = (code[a], code[a + 1])
    elif kind == "u8u8u8":
        args = (code[a], code[a + 1], code[a + 2])
    elif kind == "u32":
        args = struct.unpack_from("<I", code, a)
    elif kind == "f32":
        args = struct.unpack_from("<f", code, a)
    elif kind == "s16":
        args = struct.unpack_from("<h", code, a)
    elif kind == "u16":
        args = struct.unpack_from("<H", code, a)
    elif kind == "rel":
        (off,) = struct.unpack_from("<h", code, a)
        args = (pc + 3 + off,)
    elif kind == "u24":
        args = (code[a] | code[a + 1] << 8 | code[a + 2] << 16,)
    elif kind == "native":
        b = code[a]
        args = (b >> 2, b & 3, code[a + 1] << 8 | code[a + 2])  # argc, retc, index
    elif kind == "enter":
        argc, frame, nlen = struct.unpack_from("<BHB", code, a)
        args = (argc, frame, bytes(code[a + 4 : a + 4 + nlen]).decode("latin-1"))
    elif kind == "switch":
        n = code[a]
        cases = []
        p = a + 1
        for _ in range(n):
            val, off = struct.unpack_from("<Ih", code, p)
            p += 6
            cases.append((val, p + off))
        args = tuple(cases)
    else:  # pragma: no cover
        raise DecodeError(kind)
    return Insn(pc, op, size, args, layout)


def sweep(code: bytes, layout: Layout = CURRENT) -> Iterator[Insn]:
    """Linear sweep over the whole code area."""
    pc = 0
    n = len(code)
    while pc < n:
        ins = decode(code, pc, layout)
        yield ins
        pc += ins.size


@dataclass
class Function:
    start: int
    end: int
    argc: int
    frame: int
    name: str


def functions(code: bytes, layout: Layout = CURRENT) -> list[Function]:
    """Functions = ranges starting at each ENTER."""
    starts = [i for i in sweep(code, layout) if i.op == OP["ENTER"]]
    out = []
    for k, ins in enumerate(starts):
        end = starts[k + 1].pc if k + 1 < len(starts) else len(code)
        out.append(Function(ins.pc, end, ins.args[0], ins.args[1], ins.args[2]))
    return out


def call_entry(code: bytes, target: int) -> int:
    """The ENTER a CALL target reaches. A function placed right before a
    page boundary is entered through page padding: a run of NOPs and/or a
    ``J`` to the ENTER at the start of the next page."""
    pc = target
    for _ in range(PAGE + 2):
        if not 0 <= pc < len(code):
            return -1
        op = code[pc]
        if op == OP["ENTER"]:
            return pc
        if op == OP["NOP"]:
            pc += 1
        elif op == OP["J"]:
            pc = decode(code, pc).args[0]
        else:
            return -1
    return -1


@dataclass
class VerifyReport:
    instructions: int = 0
    functions: int = 0
    errors: list[str] | None = None
    op_counts: dict[int, int] | None = None
    native_sites: int = 0


def detect_layout(prog) -> Layout:
    """The numbering under which the program verifies cleanly."""
    for lay in LAYOUTS:
        if not verify(prog, lay).errors:
            return lay
    return CURRENT


def verify(prog, layout: Layout = CURRENT) -> VerifyReport:
    """Structural check of a program: every byte decodes, no instruction
    straddles a code page, jumps/calls/switch targets land on instruction
    starts (calls on ENTER), native indices are inside the native table,
    the program starts with ENTER."""
    code = prog.code
    errors: list[str] = []
    starts: set[int] = set()
    insns: list[Insn] = []
    counts: dict[int, int] = {}
    J = layout.jumps
    try:
        for ins in sweep(code, layout):
            if (ins.pc // PAGE) != ((ins.end - 1) // PAGE):
                errors.append(f"0x{ins.pc:X}: {ins.name} straddles a code page")
            starts.add(ins.pc)
            insns.append(ins)
            counts[ins.op] = counts.get(ins.op, 0) + 1
    except DecodeError as ex:
        errors.append(str(ex))
    enters = {i.pc for i in insns if i.op == OP["ENTER"]}
    if code and (not insns or insns[0].op != OP["ENTER"]):
        errors.append("program does not start with ENTER")
    starts.add(len(code))  # dead-code jumps to the end of the program
    sites = 0
    for ins in insns:
        if ins.op in J and ins.args[0] not in starts:
            errors.append(f"0x{ins.pc:X}: {ins.name} -> 0x{ins.args[0]:X} not an instruction")
        elif ins.op == OP["CALL"] and call_entry(code, ins.args[0]) not in enters:
            errors.append(f"0x{ins.pc:X}: CALL -> 0x{ins.args[0]:X} not a function")
        elif ins.op == layout.op["SWITCH"]:
            for _v, t in ins.args:
                if t not in starts:
                    errors.append(f"0x{ins.pc:X}: SWITCH -> 0x{t:X} not an instruction")
        elif ins.name.startswith("STATIC_") and ins.args[0] >= len(prog.statics):
            errors.append(f"0x{ins.pc:X}: {ins.name} {ins.args[0]} >= {len(prog.statics)} statics")
        elif ins.op == OP["NATIVE"]:
            sites += 1
            if ins.args[2] >= len(prog.natives):
                errors.append(f"0x{ins.pc:X}: NATIVE index {ins.args[2]} >= {len(prog.natives)}")
    return VerifyReport(len(insns), len(enters), errors, counts, sites)


def format_insn(ins: Insn, prog=None, native_name=None) -> str:
    a = ins.args
    if ins.op == OP["NATIVE"] and prog is not None:
        h = prog.natives[a[2]] if a[2] < len(prog.natives) else 0
        nm = native_name(h) if native_name else None
        return f"{ins.pc:06X}  NATIVE {nm or f'0x{h:016X}'} ({a[0]} -> {a[1]})"
    if ins.op in JUMPS or ins.op == OP["CALL"]:
        return f"{ins.pc:06X}  {ins.name} @{a[0]:06X}"
    if ins.op == OP["SWITCH"]:
        return f"{ins.pc:06X}  SWITCH " + ", ".join(f"{v}:@{t:06X}" for v, t in a)
    return f"{ins.pc:06X}  {ins.name} " + " ".join(str(x) for x in a)


def disassemble(prog, native_name=None) -> Iterator[str]:
    for ins in sweep(prog.code):
        if ins.op == OP["ENTER"]:
            yield ""
            yield f"func_{ins.pc:06X}:  ; args {ins.args[0]}, frame {ins.args[1]} {ins.args[2]}"
        yield format_insn(ins, prog, native_name)
