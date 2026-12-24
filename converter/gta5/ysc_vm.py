"""Reference interpreter for YSC programs (Python, for fast iteration).

This is the executable specification the GDScript VM (scripts/script_vm/)
is checked against: both run the same synthetic fixtures in the tests.
Semantics follow public descriptions of the RAGE script VM (GTAMods wiki,
public decompiler projects); see FORMATS.md "Scripts".

Value model (shared with the GDScript port)
-------------------------------------------
* A slot holds a Python ``int`` or ``float``. Integer opcodes work on
  signed 32-bit values, float opcodes on float32. A slot written by one
  kind and read by the other is reinterpreted bit-for-bit (statics and
  globals arrive from the file as raw bits), so mixed use is exact.
* Pointers are ints >= 2**32: ``space << 32 | byte_offset``. Spaces:
  ``GLOBALS`` (1), a thread's statics (``STATICS | tid``), a thread's stack
  (``STACK | tid``) and a program's string heap (``STRINGS | pid``). Slots
  are 8 bytes, so ``IOFFSET n`` adds ``8 * n``. Integer arithmetic only
  wraps to 32 bits when neither operand is a pointer.
* Text labels are byte buffers packed little-endian into consecutive slots.

Frames: ``CALL`` pushes the return address; ``ENTER argc, frame`` pushes the
caller's frame pointer and sets ``fp`` to the first argument, so locals
``0..argc-1`` are the arguments, ``argc`` the return address, ``argc + 1``
the saved frame pointer and the rest (up to ``frame``) zeroed locals.
``LEAVE argc, retc`` pops the results, the frame and the arguments, and
pushes the results back. Returning from the root function ends the thread.
"""

from __future__ import annotations

import math
import struct
from dataclasses import dataclass, field
from typing import Callable

from .hashes import joaat
from .ysc import ScriptProgram
from .ysc_ops import CURRENT, Layout, decode

_F = struct.Struct("<f")
_I = struct.Struct("<i")
_U = struct.Struct("<I")

GLOBALS = 1
STATICS = 0x1000
STACK = 0x2000
STRINGS = 0x3000
SPACE_SHIFT = 32
RET_SENTINEL = -1  # return address of the root function

STATE_RUNNING, STATE_WAITING, STATE_KILLED, STATE_ERROR = "running", "waiting", "killed", "error"


class VmError(Exception):
    pass


def f32(x: float) -> float:
    try:
        return _F.unpack(_F.pack(x))[0]
    except OverflowError:
        return math.copysign(math.inf, x)


def as_float(v) -> float:
    if isinstance(v, float):
        return v
    return _F.unpack(_U.pack(v & 0xFFFFFFFF))[0]


def as_int(v) -> int:
    """Signed 32-bit view (pointers pass through untouched)."""
    if isinstance(v, float):
        try:
            return _I.unpack(_F.pack(v))[0]
        except OverflowError:
            return _I.unpack(_F.pack(math.copysign(math.inf, v)))[0]
    if v >= 1 << SPACE_SHIFT:
        return v
    v &= 0xFFFFFFFF
    return v - (1 << 32) if v & 0x80000000 else v


def wrap32(v: int) -> int:
    v &= 0xFFFFFFFF
    return v - (1 << 32) if v & 0x80000000 else v


def slot_bytes(v) -> bytes:
    """The 8 bytes a slot holds (floats are float32 bits, upper half zero)."""
    if isinstance(v, float):
        return _F.pack(f32(v)) + b"\0\0\0\0"
    return struct.pack("<Q", v & 0xFFFFFFFFFFFFFFFF)


def is_ptr(v) -> bool:
    return isinstance(v, int) and v >= 1 << SPACE_SHIFT


def iarith(a, b, fn) -> int:
    a, b = as_int(a), as_int(b)
    r = fn(a, b)
    return r if (a >= 1 << SPACE_SHIFT or b >= 1 << SPACE_SHIFT) else wrap32(r)


def from_file(v: int) -> int:
    """A raw u64 static/global from the file -> slot value (low 32 bits, signed)."""
    return wrap32(v)


@dataclass
class Thread:
    tid: int
    prog: ScriptProgram
    pid: int
    statics: list
    stack: list = field(default_factory=list)
    pc: int = 0
    fp: int = 0
    state: str = STATE_RUNNING
    wake_at: int = 0
    name: str = ""
    error: str = ""
    catch: list = field(default_factory=list)
    insns: int = 0
    start_ms: int = 0

    @property
    def stack_space(self) -> int:
        return STACK | self.tid

    @property
    def static_space(self) -> int:
        return STATICS | self.tid


NativeFn = Callable[["Vm", Thread, list], object]


@dataclass
class NativeCall:
    thread: str
    hash: int
    name: str | None
    args: list
    result: object
    frame: int


class Vm:
    """A set of script threads sharing globals; one ``tick`` = one game frame."""

    def __init__(self, loader: Callable[[str], ScriptProgram | None] | None = None,
                 namer: Callable[[int], str | None] | None = None, layout: Layout = CURRENT) -> None:
        self.loader = loader
        self.namer = namer or (lambda h: None)
        self.layout = layout
        self.globals: list = []
        self.threads: dict[int, Thread] = {}
        self.programs: dict[int, ScriptProgram] = {}  # pid -> program
        self.program_ids: dict[str, int] = {}
        self.next_tid = 1
        self.natives: dict[str, NativeFn] = {}  # by name
        self.natives_by_hash: dict[int, NativeFn] = {}
        self.unknown: Callable[[Vm, Thread, int, list, int], object] | None = None
        self.log: list[NativeCall] = []
        self.log_enabled = True
        self.frame = 0
        self.time_ms = 0
        self.frame_ms = 33
        self.max_insns_per_slice = 5_000_000
        self._decoded: dict[int, dict[int, tuple]] = {}  # pid -> pc -> decoded

    # -- programs and threads --------------------------------------------
    def add_program(self, prog: ScriptProgram) -> int:
        key = prog.name.lower()
        if key in self.program_ids:
            return self.program_ids[key]
        pid = len(self.programs) + 1
        self.programs[pid] = prog
        self.program_ids[key] = pid
        self._decoded[pid] = {}
        if prog.globals:
            base = prog.global_block << 18
            need = base + len(prog.globals)
            if len(self.globals) < need:
                self.globals.extend([0] * (need - len(self.globals)))
            for i, v in enumerate(prog.globals):
                self.globals[base + i] = from_file(v)
        return pid

    def load_program(self, name: str) -> int | None:
        key = name.lower()
        if key in self.program_ids:
            return self.program_ids[key]
        if self.loader is None:
            return None
        prog = self.loader(key)
        return self.add_program(prog) if prog is not None else None

    def start_thread(self, name_or_prog, args: list | None = None) -> int:
        if isinstance(name_or_prog, ScriptProgram):
            pid = self.add_program(name_or_prog)
        else:
            pid = self.load_program(name_or_prog)
            if pid is None:
                return 0
        prog = self.programs[pid]
        tid = self.next_tid
        self.next_tid += 1
        statics = [from_file(v) for v in prog.statics]
        args = args or []
        if args:
            base = len(statics) - prog.arg_count
            for i, v in enumerate(args[: prog.arg_count]):
                statics[base + i] = v
        t = Thread(tid, prog, pid, statics, name=prog.name, start_ms=self.time_ms)
        t.stack = [RET_SENTINEL]  # the root ENTER finds its "return address"
        t.pc = 0
        self.threads[tid] = t
        return tid

    def kill(self, tid: int) -> None:
        t = self.threads.get(tid)
        if t is not None:
            t.state = STATE_KILLED

    # -- natives ----------------------------------------------------------
    def register(self, name: str, fn: NativeFn) -> None:
        self.natives[name] = fn

    def _native(self, t: Thread, argc: int, retc: int, idx: int) -> None:
        h = t.prog.natives[idx]
        st = t.stack
        args = st[len(st) - argc :] if argc else []
        if argc:
            del st[len(st) - argc :]
        fn = self.natives_by_hash.get(h)
        name = None
        if fn is None:
            name = self.namer(h)
            fn = self.natives.get(name.split("::")[-1]) if name else None
            if fn is not None:
                self.natives_by_hash[h] = fn
        if fn is not None:
            res = fn(self, t, args)
        elif self.unknown is not None:
            res = self.unknown(self, t, h, args, retc)
        else:
            res = None
        if self.log_enabled:
            self.log.append(NativeCall(t.name, h, name or self.namer(h), list(args), res, self.frame))
        if retc:
            if res is None:
                res = [0] * retc
            elif not isinstance(res, (list, tuple)):
                res = [res]
            if len(res) != retc:
                res = (list(res) + [0] * retc)[:retc]
            st.extend(res)

    # -- memory -----------------------------------------------------------
    def space(self, t: Thread | None, ptr: int) -> tuple[list, int]:
        if not is_ptr(ptr):
            raise VmError(f"dereference of non-pointer {ptr!r}")
        sp, off = ptr >> SPACE_SHIFT, ptr & 0xFFFFFFFF
        if off & 7:
            raise VmError(f"unaligned slot pointer 0x{ptr:X}")
        idx = off >> 3
        if sp == GLOBALS:
            if idx >= len(self.globals):
                self.globals.extend([0] * (idx + 1 - len(self.globals)))
            return self.globals, idx
        kind, tid = sp & 0xF000, sp & 0x0FFF
        th = self.threads.get(tid) if t is None or t.tid != tid else t
        if th is None:
            raise VmError(f"pointer into a dead thread 0x{ptr:X}")
        if kind == STATICS:
            return th.statics, idx
        if kind == STACK:
            return th.stack, idx
        raise VmError(f"cannot address 0x{ptr:X} as slots")

    def load(self, t: Thread | None, ptr: int):
        mem, i = self.space(t, ptr)
        if i >= len(mem):
            raise VmError(f"read past end of space at 0x{ptr:X}")
        return mem[i]

    def store(self, t: Thread | None, ptr: int, v) -> None:
        mem, i = self.space(t, ptr)
        if i >= len(mem):
            raise VmError(f"write past end of space at 0x{ptr:X}")
        mem[i] = v

    def read_string(self, t: Thread | None, ptr) -> str | None:
        """A C string argument: string-heap pointer or a text label in slots."""
        if not is_ptr(ptr):
            return None if ptr == 0 else ""
        sp, off = ptr >> SPACE_SHIFT, ptr & 0xFFFFFFFF
        if sp & 0xF000 == STRINGS:
            prog = self.programs[sp & 0x0FFF]
            return prog.string_at(off).decode("latin-1")
        mem, i = self.space(t, ptr & ~7)
        out = bytearray()
        bo = off & 7
        while i < len(mem):
            b = slot_bytes(mem[i])
            for c in b[bo:]:
                if c == 0:
                    return out.decode("latin-1")
                out.append(c)
            bo = 0
            i += 1
        return out.decode("latin-1")

    def write_label(self, t: Thread, ptr: int, text: bytes, size: int) -> None:
        """Writes a NUL-terminated text label of ``size`` bytes at ``ptr``."""
        mem, i = self.space(t, ptr)
        data = bytearray(text[: size - 1]) + b"\0"
        data += b"\0" * (-len(data) % 8)
        nslots = max(1, (size + 7) // 8)
        for k in range(min(nslots, len(data) // 8)):
            mem[i + k] = struct.unpack_from("<q", data, 8 * k)[0]
        # clear the rest of the label
        for k in range(len(data) // 8, nslots):
            if i + k < len(mem):
                mem[i + k] = 0

    def string_ptr(self, t: Thread, offset: int) -> int:
        return ((STRINGS | t.pid) << SPACE_SHIFT) | offset

    # -- scheduling ---------------------------------------------------------
    def tick(self) -> None:
        """One frame: every thread whose wait expired runs to its next WAIT."""
        for tid in list(self.threads):
            t = self.threads[tid]
            if t.state == STATE_WAITING and self.time_ms >= t.wake_at:
                t.state = STATE_RUNNING
            if t.state == STATE_RUNNING:
                self.run(t)
        for tid in [k for k, t in self.threads.items() if t.state in (STATE_KILLED,)]:
            del self.threads[tid]
        self.frame += 1
        self.time_ms += self.frame_ms

    def wait(self, t: Thread, ms: int) -> None:
        t.state = STATE_WAITING
        t.wake_at = self.time_ms + max(0, ms)

    # -- interpreter ------------------------------------------------------
    def run(self, t: Thread) -> None:
        try:
            self._run(t)
        except VmError as ex:
            t.state = STATE_ERROR
            t.error = f"{t.name}@0x{t.pc:X}: {ex}"
        except IndexError as ex:
            t.state = STATE_ERROR
            t.error = f"{t.name}@0x{t.pc:X}: stack underflow ({ex})"

    def _run(self, t: Thread) -> None:  # noqa: C901 (one big dispatch)
        code = t.prog.code
        cache = self._decoded[t.pid]
        lay = self.layout
        names = lay.names
        st = t.stack
        budget = self.max_insns_per_slice
        pc = t.pc
        while t.state == STATE_RUNNING:
            budget -= 1
            if budget < 0:
                t.pc = pc
                raise VmError("instruction budget exhausted (infinite loop without WAIT?)")
            d = cache.get(pc)
            if d is None:
                ins = decode(code, pc, lay)
                d = (names[ins.op], ins.args, ins.end)
                cache[pc] = d
            op, a, nxt = d
            t.insns += 1
            t.pc = pc
            pc = nxt
            # -- constants
            if op.startswith("PUSH_CONST_"):
                k = op[11:]
                if k == "U8":
                    st.append(a[0])
                elif k == "S16" or k == "U24":
                    st.append(a[0])
                elif k == "U32":
                    st.append(wrap32(a[0]))
                elif k == "F":
                    st.append(a[0])
                elif k == "U8_U8":
                    st.extend(a)
                elif k == "U8_U8_U8":
                    st.extend(a)
                elif k == "M1":
                    st.append(-1)
                elif k == "FM1":
                    st.append(-1.0)
                elif k[0] == "F":
                    st.append(float(int(k[1:])))
                else:
                    st.append(int(k))
                continue
            if op == "NOP":
                continue
            # -- locals / statics / globals
            if op.startswith("LOCAL_"):
                idx = t.fp + a[0]
                if op.endswith("_LOAD"):
                    st.append(st[idx])
                elif op.endswith("_STORE"):
                    st[idx] = st.pop()
                else:
                    st.append((t.stack_space << SPACE_SHIFT) | (idx * 8))
                continue
            if op.startswith("STATIC_"):
                idx = a[0]
                if op.endswith("_LOAD"):
                    st.append(t.statics[idx])
                elif op.endswith("_STORE"):
                    t.statics[idx] = st.pop()
                else:
                    st.append((t.static_space << SPACE_SHIFT) | (idx * 8))
                continue
            if op.startswith("GLOBAL_"):
                idx = a[0]
                g = self.globals
                if idx >= len(g):
                    g.extend([0] * (idx + 1 - len(g)))
                if op.endswith("_LOAD"):
                    st.append(g[idx])
                elif op.endswith("_STORE"):
                    g[idx] = st.pop()
                else:
                    st.append((GLOBALS << SPACE_SHIFT) | (idx * 8))
                continue
            # -- control flow
            if op == "J":
                pc = a[0]
                continue
            if op == "JZ":
                if as_int(st.pop()) == 0:
                    pc = a[0]
                continue
            if op.endswith("_JZ"):
                b = as_int(st.pop())
                x = as_int(st.pop())
                c = op[:-3]
                ok = (x == b if c == "IEQ" else x != b if c == "INE" else x > b if c == "IGT" else
                      x >= b if c == "IGE" else x < b if c == "ILT" else x <= b)
                if not ok:
                    pc = a[0]
                continue
            if op == "CALL":
                st.append(pc)
                pc = a[0]
                continue
            if op == "CALLINDIRECT":
                target = as_int(st.pop())
                st.append(pc)
                pc = target
                continue
            if op == "ENTER":
                argc, frame = a[0], a[1]
                st.append(t.fp)
                t.fp = len(st) - argc - 2
                need = t.fp + frame - len(st)
                if need > 0:
                    st.extend([0] * need)
                continue
            if op == "LEAVE":
                argc, retc = a
                rets = st[len(st) - retc :] if retc else []
                fp = t.fp
                ret = st[fp + argc]
                old_fp = st[fp + argc + 1]
                del st[fp:]
                st.extend(rets)
                t.fp = old_fp
                if ret == RET_SENTINEL:
                    t.state = STATE_KILLED
                    return
                pc = ret
                continue
            if op == "SWITCH":
                v = as_int(st.pop())
                for cv, target in a:
                    if wrap32(cv) == v:
                        pc = target
                        break
                continue
            if op == "NATIVE":
                t.pc = pc
                self._native(t, a[0], a[1], a[2])
                if t.state != STATE_RUNNING:
                    t.pc = pc
                    return
                continue
            # -- stack
            if op == "DUP":
                st.append(st[-1])
                continue
            if op == "DROP":
                st.pop()
                continue
            # -- integer
            if op in _IBIN:
                b = st.pop()
                x = st.pop()
                st.append(_IBIN[op](x, b))
                continue
            if op in _ICMP:
                b = as_int(st.pop())
                x = as_int(st.pop())
                st.append(1 if _ICMP[op](x, b) else 0)
                continue
            if op == "INOT":
                st.append(1 if as_int(st.pop()) == 0 else 0)
                continue
            if op == "INEG":
                st.append(wrap32(-as_int(st.pop())))
                continue
            if op == "IADD_U8" or op == "IADD_S16":
                st.append(iarith(st.pop(), a[0], lambda p, q: p + q))
                continue
            if op == "IMUL_U8" or op == "IMUL_S16":
                st.append(iarith(st.pop(), a[0], lambda p, q: p * q))
                continue
            if op == "IS_BIT_SET":
                bit = as_int(st.pop())
                v = as_int(st.pop())
                st.append((v >> (bit & 31)) & 1)
                continue
            # -- float
            if op in _FBIN:
                b = as_float(st.pop())
                x = as_float(st.pop())
                st.append(_FBIN[op](x, b))
                continue
            if op in _FCMP:
                b = as_float(st.pop())
                x = as_float(st.pop())
                st.append(1 if _FCMP[op](x, b) else 0)
                continue
            if op == "FNEG":
                st.append(-as_float(st.pop()))
                continue
            if op == "I2F":
                st.append(f32(float(as_int(st.pop()))))
                continue
            if op == "F2I":
                f = as_float(st.pop())
                st.append(wrap32(int(f)) if math.isfinite(f) else 0)
                continue
            if op == "F2V":
                f = st.pop()
                st.extend((f, f, f))
                continue
            if op in _VBIN:
                b = [as_float(x) for x in st[-3:]]
                del st[-3:]
                x = [as_float(v) for v in st[-3:]]
                del st[-3:]
                st.extend(f32(_VBIN[op](p, q)) for p, q in zip(x, b))
                continue
            if op == "VNEG":
                v = [-as_float(x) for x in st[-3:]]
                del st[-3:]
                st.extend(v)
                continue
            # -- memory
            if op == "LOAD":
                st.append(self.load(t, st.pop()))
                continue
            if op == "STORE":
                p = st.pop()
                self.store(t, p, st.pop())
                continue
            if op == "STORE_REV":
                v = st.pop()
                self.store(t, st[-1], v)
                continue
            if op == "LOAD_N":
                p = st.pop()
                n = as_int(st.pop())
                mem, i = self.space(t, p)
                st.extend(mem[i : i + n])
                continue
            if op == "STORE_N":
                p = st.pop()
                n = as_int(st.pop())
                vals = st[len(st) - n :] if n else []
                if n:
                    del st[len(st) - n :]
                mem, i = self.space(t, p)
                mem[i : i + n] = vals
                continue
            if op.startswith("ARRAY_"):
                p = st.pop()
                idx = as_int(st.pop())
                n = self.load(t, p)
                if not 0 <= idx < as_int(n):
                    raise VmError(f"array index {idx} out of range {as_int(n)}")
                ep = p + 8 + idx * a[0] * 8
                if op.endswith("_LOAD"):
                    st.append(self.load(t, ep))
                elif op.endswith("_STORE"):
                    self.store(t, ep, st.pop())
                else:
                    st.append(ep)
                continue
            if op == "IOFFSET":
                off = as_int(st.pop())
                p = st.pop()
                st.append(p + off * 8)
                continue
            if op.startswith("IOFFSET_"):
                p = st.pop()
                ep = p + a[0] * 8
                if op.endswith("_LOAD"):
                    st.append(self.load(t, ep))
                elif op.endswith("_STORE"):
                    self.store(t, ep, st.pop())
                else:
                    st.append(ep)
                continue
            # -- strings
            if op == "STRING":
                st.append(self.string_ptr(t, as_int(st.pop())))
                continue
            if op == "STRINGHASH":
                s = self.read_string(t, st.pop())
                st.append(wrap32(joaat(s)) if s else 0)
                continue
            if op.startswith("TEXT_LABEL_"):
                self._text_label(t, op, a)
                continue
            if op == "CATCH":
                t.catch.append((pc, len(st), t.fp))
                st.append(-1)
                continue
            if op == "THROW":
                v = st.pop()
                if not t.catch:
                    raise VmError("THROW without CATCH")
                cpc, depth, fp = t.catch.pop()
                del st[depth:]
                t.fp = fp
                st.append(v)
                pc = cpc
                continue
            raise VmError(f"opcode {op} not implemented")

    def _text_label(self, t: Thread, op: str, a: tuple) -> None:
        st = t.stack
        if op == "TEXT_LABEL_COPY":
            dst = st.pop()
            dst_n = as_int(st.pop())
            src_n = as_int(st.pop())
            vals = st[len(st) - src_n :] if src_n else []
            if src_n:
                del st[len(st) - src_n :]
            n = min(dst_n, src_n)
            mem, i = self.space(t, dst)
            mem[i : i + n] = vals[:n]
            # keep the last byte a terminator (on the slot's raw bits)
            if n == dst_n and n:
                v = mem[i + n - 1]
                raw = struct.unpack("<I", _F.pack(f32(v)))[0] if isinstance(v, float) else v
                mem[i + n - 1] = raw & 0x00FFFFFFFFFFFFFF
            return
        size = a[0]
        dst = st.pop()
        src = st.pop()
        cur = b""
        if "APPEND" in op:
            cur = (self.read_string(t, dst) or "").encode("latin-1")
        if op.endswith("_STRING"):
            add = (self.read_string(t, src) or "").encode("latin-1")
        else:
            add = str(as_int(src)).encode("latin-1")
        self.write_label(t, dst, cur + add, size)


def _idiv(a, b):
    a, b = as_int(a), as_int(b)
    if b == 0:
        return 0
    q = abs(a) // abs(b)
    return wrap32(q if (a >= 0) == (b >= 0) else -q)


def _imod(a, b):
    a, b = as_int(a), as_int(b)
    if b == 0:
        return 0
    r = abs(a) % abs(b)
    return wrap32(r if a >= 0 else -r)


_IBIN = {
    "IADD": lambda x, y: iarith(x, y, lambda p, q: p + q),
    "ISUB": lambda x, y: iarith(x, y, lambda p, q: p - q),
    "IMUL": lambda x, y: iarith(x, y, lambda p, q: p * q),
    "IDIV": _idiv,
    "IMOD": _imod,
    "IAND": lambda x, y: iarith(x, y, lambda p, q: p & q),
    "IOR": lambda x, y: iarith(x, y, lambda p, q: p | q),
    "IXOR": lambda x, y: iarith(x, y, lambda p, q: p ^ q),
}
_ICMP = {
    "IEQ": lambda x, y: x == y, "INE": lambda x, y: x != y, "IGT": lambda x, y: x > y,
    "IGE": lambda x, y: x >= y, "ILT": lambda x, y: x < y, "ILE": lambda x, y: x <= y,
}


def _fdiv(x, y):
    if y == 0.0:
        return math.copysign(math.inf, x) if x != 0 else math.nan
    return f32(x / y)


def _fmod(x, y):
    return f32(math.fmod(x, y)) if y != 0.0 else 0.0


_FBIN = {
    "FADD": lambda x, y: f32(x + y), "FSUB": lambda x, y: f32(x - y), "FMUL": lambda x, y: f32(x * y),
    "FDIV": _fdiv, "FMOD": _fmod,
}
_FCMP = {
    "FEQ": lambda x, y: x == y, "FNE": lambda x, y: x != y, "FGT": lambda x, y: x > y,
    "FGE": lambda x, y: x >= y, "FLT": lambda x, y: x < y, "FLE": lambda x, y: x <= y,
}
_VBIN = {
    "VADD": lambda x, y: x + y, "VSUB": lambda x, y: x - y, "VMUL": lambda x, y: x * y,
    "VDIV": lambda x, y: x / y if y != 0.0 else 0.0,
}
