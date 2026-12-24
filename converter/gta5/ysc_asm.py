"""Tiny YSC assembler for synthetic test programs (no game data involved).

    a = Asm()
    a.enter(0, 2)
    a.op("PUSH_CONST_U8", 7); a.label("loop") ...; a.jump("J", "loop")
    a.native(argc, retc, index)
    prog = a.program("test", natives=[hash, ...], statics=[...], strings=b"...")

Labels are resolved on ``program()``. Instructions are kept off code page
boundaries the way the game compiler does (NOP padding), so programs over
0x4000 bytes work too.
"""

from __future__ import annotations

import struct

from .ysc import PAGE, ScriptProgram
from .ysc_ops import CURRENT, Layout


class Asm:
    def __init__(self, layout: Layout = CURRENT) -> None:
        self.lay = layout
        self.code = bytearray()
        self.labels: dict[str, int] = {}
        self.fixups: list[tuple[int, str, str, int]] = []  # (pos, label, kind, insn_end)

    def _emit(self, b: bytes) -> int:
        room = PAGE - (len(self.code) % PAGE)
        if len(b) > room:
            self.code += bytes(room)  # NOP padding
        at = len(self.code)
        self.code += b
        return at

    def label(self, name: str) -> None:
        self.labels[name] = len(self.code)

    def op(self, name: str, *args) -> "Asm":
        o = self.lay.op[name]
        kind = self.lay.kinds[o]
        if kind == "":
            b = bytes([o])
        elif kind == "u8":
            b = bytes([o, args[0] & 0xFF])
        elif kind == "u8u8":
            b = bytes([o, args[0], args[1]])
        elif kind == "u8u8u8":
            b = bytes([o, args[0], args[1], args[2]])
        elif kind == "u32":
            b = bytes([o]) + struct.pack("<I", args[0] & 0xFFFFFFFF)
        elif kind == "f32":
            b = bytes([o]) + struct.pack("<f", args[0])
        elif kind == "s16":
            b = bytes([o]) + struct.pack("<h", args[0])
        elif kind == "u16":
            b = bytes([o]) + struct.pack("<H", args[0])
        elif kind == "u24":
            v = args[0]
            if isinstance(v, str):
                b = bytes([o, 0, 0, 0])
                at = self._emit(b)
                self.fixups.append((at + 1, v, "u24", at + 4))
                return self
            b = bytes([o, v & 0xFF, (v >> 8) & 0xFF, (v >> 16) & 0xFF])
        elif kind == "rel":
            at = self._emit(bytes([o, 0, 0]))
            self.fixups.append((at + 1, args[0], "rel", at + 3))
            return self
        elif kind == "native":
            argc, retc, idx = args
            b = bytes([o, (argc << 2) | retc, (idx >> 8) & 0xFF, idx & 0xFF])
        elif kind == "enter":
            argc, frame = args[0], args[1]
            name = (args[2] if len(args) > 2 else "").encode("latin-1")
            b = bytes([o]) + struct.pack("<BHB", argc, frame, len(name)) + name
        elif kind == "switch":
            cases = args[0]  # list of (value, label)
            n = len(cases)
            at = self._emit(bytes([o, n]) + bytes(6 * n))
            for k, (val, lab) in enumerate(cases):
                p = at + 2 + 6 * k
                struct.pack_into("<I", self.code, p, val & 0xFFFFFFFF)
                self.fixups.append((p + 4, lab, "rel", p + 6))
            return self
        else:  # pragma: no cover
            raise ValueError(kind)
        self._emit(b)
        return self

    # conveniences
    def enter(self, argc: int, frame: int, name: str = "") -> "Asm":
        return self.op("ENTER", argc, frame, name)

    def leave(self, argc: int, retc: int) -> "Asm":
        return self.op("LEAVE", argc, retc)

    def push(self, v) -> "Asm":
        if isinstance(v, float):
            return self.op("PUSH_CONST_F", v)
        if -1 <= v <= 7:
            return self.op("PUSH_CONST_M1" if v == -1 else f"PUSH_CONST_{v}")
        if 0 <= v < 256:
            return self.op("PUSH_CONST_U8", v)
        if -32768 <= v < 32768:
            return self.op("PUSH_CONST_S16", v)
        if 0 <= v < 1 << 24:
            return self.op("PUSH_CONST_U24", v)
        return self.op("PUSH_CONST_U32", v)

    def native(self, argc: int, retc: int, idx: int) -> "Asm":
        return self.op("NATIVE", argc, retc, idx)

    def call(self, label: str) -> "Asm":
        return self.op("CALL", label)

    def jump(self, name: str, label: str) -> "Asm":
        return self.op(name, label)

    def assemble(self) -> bytes:
        for pos, lab, kind, end in self.fixups:
            target = self.labels[lab]
            if kind == "rel":
                struct.pack_into("<h", self.code, pos, target - end)
            else:
                self.code[pos : pos + 3] = bytes([target & 0xFF, (target >> 8) & 0xFF, (target >> 16) & 0xFF])
        return bytes(self.code)

    def program(self, name: str = "test", natives: list[int] | None = None, statics: list[int] | None = None,
                strings: bytes = b"", arg_count: int = 0, globals_: list[int] | None = None, global_block: int = 0) -> ScriptProgram:
        from .hashes import joaat

        return ScriptProgram(name, joaat(name), 0x1234, self.assemble(), arg_count, list(statics or []),
                             list(natives or []), strings, global_block, list(globals_ or []))
