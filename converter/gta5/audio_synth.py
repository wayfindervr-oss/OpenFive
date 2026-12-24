"""dat10 modular synths (``optamp.dat10.rel``): a bytecode interpreter, rendering a synth to
PCM at convert time.

Bytecode layout (CodeWalker's public RelFile.cs, read for the format; nothing copied):
each instruction is a header byte (high nibble = inputs, low nibble = outputs), an opcode
byte, then 16-bit little-endian parameters. A parameter's high byte selects what it is:
0x00 buffer index (256-sample buffers), 0x01 register, 0x02 constant (id 0 = 0.0, 1 = 1.0,
else constants[id - 2]), 0x03 variable. The instruction sizes are the published per-opcode
table (``SIZES``; a few depend on the input / output counts). 0xFF FINISH ends the program.
The program runs once per 256-sample frame at 48 kHz; the synth's output buffers are
``output_indices``.

Opcode semantics follow CodeWalker's description of the game's synth (Synthesizer.cs, read
for the behaviour; written here from that description). Departures, where its own notes
mark it unsure:
* OSC_RAMP_SCALAR (a once-per-frame phase): the phase advances by f / 187.5 per frame (the
  frame rate, 48000 / 256), wrapping at 1; CodeWalker's ``max(1, f / 187.5)`` would hold the
  phase still for any frequency under 187.5 Hz (the ocean synths run it at 0.09 Hz).
* OSC_RAMP_BUFFER_SCALAR: the textbook phase += f / 48000.
* OnePole LPF / HPF: the per-sample coefficient exp(-2 pi f / 48000).
* exponential envelope release: rendered linear (as CodeWalker does).
* the envelope's remaining-sample counter stops at 0 (no unsigned wrap).
* RANDOM / NOISE use a seeded generator (``seed``), so variants of one synth differ.
READ_INPUT_BUFFER* (synths fed by other sounds) raise ``SynthUnsupported``; TIMED_TRIGGER follows
the envelope state machine (CodeWalker notes the game has more states).
"""

from __future__ import annotations

import math
import struct
import sys
from dataclasses import dataclass, field
from pathlib import Path

import numpy as np

if __package__ in (None, ""):
    sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
    __package__ = "gta5"

RATE = 48000
FRAME = 256
FRAME_RATE = RATE / FRAME   # 187.5


class SynthUnsupported(Exception):
    pass


@dataclass
class Instr:
    op: int
    ins: int
    outs: int
    params: list[int]


OP_NAMES = {
    0x00: "COPY_BUFFER", 0x01: "COPY_REGISTER", 0x02: "CONVERT_BUFFER_TO_DENORMALIZED",
    0x03: "CONVERT_SCALAR_TO_DENORMALIZED", 0x04: "CONVERT_BUFFER_TO_NORMALIZED", 0x05: "CONVERT_SCALAR_TO_NORMALIZED",
    0x06: "FIRST_OF_BUFFER", 0x07: "MULTIPLY_BUFFER_BUFFER", 0x08: "MULTIPLY_BUFFER_SCALAR",
    0x09: "MULTIPLY_SCALAR_SCALAR", 0x0A: "SUM_BUFFER_BUFFER", 0x0B: "SUM_BUFFER_SCALAR", 0x0C: "SUM_SCALAR_SCALAR",
    0x0D: "SUBTRACT_BUFFER_BUFFER", 0x0E: "SUBTRACT_BUFFER_SCALAR", 0x0F: "SUBTRACT_SCALAR_BUFFER",
    0x10: "SUBTRACT_SCALAR_SCALAR", 0x11: "DIVIDE_BUFFER_BUFFER", 0x12: "DIVIDE_BUFFER_SCALAR",
    0x13: "DIVIDE_SCALAR_SCALAR", 0x14: "RESCALE_BUFFER_BUFFER", 0x15: "RESCALE_BUFFER_SCALAR",
    0x16: "RESCALE_SCALAR_SCALAR", 0x17: "HARD_KNEE_BUFFER", 0x18: "HARD_KNEE_SCALAR_SCALAR", 0x19: "NOISE",
    0x1A: "RANDOM", 0x1B: "ABS_BUFFER", 0x1C: "ABS_SCALAR", 0x1D: "FLOOR_BUFFER", 0x1E: "FLOOR_SCALAR",
    0x1F: "CEIL_BUFFER", 0x20: "CEIL_SCALAR", 0x21: "ROUND_BUFFER", 0x22: "ROUND_SCALAR", 0x23: "SIGN_BUFFER",
    0x24: "SIGN_SCALAR", 0x25: "MODULO_BUFFER", 0x26: "MODULO_SCALAR", 0x27: "POW_SCALAR", 0x28: "POW_BUFFER",
    0x29: "MAX_SCALAR", 0x2A: "MAX_BUFFER", 0x2B: "COMPRESS_BUFFER", 0x2D: "LERP_BUFFER", 0x2E: "LERP_BUFFER_2",
    0x2F: "LERP_SCALAR", 0x30: "HARD_CLIP_BUFFER_BUFFER", 0x31: "HARD_CLIP_BUFFER_SCALAR",
    0x32: "HARD_CLIP_SCALAR_SCALAR", 0x33: "SOFT_CLIP_BUFFER_BUFFER", 0x34: "SOFT_CLIP_BUFFER_SCALAR",
    0x35: "SOFT_CLIP_SCALAR_SCALAR", 0x36: "ENVELOPE_FOLLOWER_BUFFER", 0x37: "ENVELOPE_FOLLOWER_SCALAR",
    0x38: "LPF_COEF_1", 0x39: "HPF_COEF_1", 0x3A: "BANDPASS_COEF", 0x3B: "BANDSTOP_COEF", 0x3C: "LPF_COEF_2",
    0x3D: "HPF_COEF_2", 0x3E: "PEAKING_EQ_COEF", 0x3F: "BIQUAD_2POLE", 0x40: "BIQUAD_4POLE",
    0x41: "ONEPOLE_LPF_BB", 0x42: "ONEPOLE_LPF_BS", 0x43: "ONEPOLE_LPF_SS", 0x44: "ONEPOLE_HPF_BB",
    0x45: "ONEPOLE_HPF_BS", 0x46: "ONEPOLE_HPF_SS", 0x47: "OSC_RAMP_BB", 0x48: "OSC_RAMP_BS", 0x49: "OSC_RAMP_SCALAR",
    0x4A: "SINE_BUFFER", 0x4B: "SINE", 0x4C: "COSINE_BUFFER", 0x4D: "COSINE", 0x4E: "TRIANGLE_BUFFER",
    0x4F: "TRIANGLE", 0x50: "SQUARE_BUFFER", 0x51: "SQUARE", 0x52: "SAW_BUFFER", 0x53: "SAW",
    0x54: "TRIGGER_LATCH", 0x55: "ENV_LIN_INTERRUPTIBLE", 0x56: "ENV_LIN_ONE_SHOT", 0x57: "ENV_LIN_RETRIGGER",
    0x58: "ENV_EXP_INTERRUPTIBLE", 0x59: "ENV_EXP_ONE_SHOT", 0x5A: "ENV_EXP_RETRIGGER",
    0x5B: "TIMED_TRIGGER_INTERRUPTIBLE", 0x5C: "TIMED_TRIGGER_ONE_SHOT", 0x5D: "TIMED_TRIGGER_RETRIGGER",
    0x5E: "READ_VARIABLE", 0x5F: "STOP", **{0x60 + i: f"READ_INPUT_BUFFER{i}" for i in range(8)},
    0x68: "NOTE_TO_FREQUENCY_SCALAR", 0x69: "NOTE_TO_FREQUENCY_BUFFER", 0x6A: "SAMPLE_AND_HOLD",
    0x6B: "DECIMATE_BUFFER", 0x6C: "COUNTER", 0x6D: "COUNTER_TRIGGER", 0x6E: "GATE_BUFFER_BUFFER",
    0x6F: "GATE_BUFFER_SCALAR", 0x70: "GATE_SCALAR_SCALAR", 0x71: "SMALL_DELAY_FRAC", 0x72: "SMALL_DELAY_NON_INTERP",
    0x73: "SMALL_DELAY_FRAC_FEEDBACK", 0x74: "SMALL_DELAY_NON_INTERP_FEEDBACK", 0x75: "TRIGGER_DIFF",
    0x76: "RANDOM_ON_INIT", 0x77: "FILL_BUFFER", 0x78: "AWProcess", 0x79: "LERP_BUFFER_BUFFER",
    0x7A: "HIGH_SHELF_COEF_1", 0x7B: "HIGH_SHELF_COEF_2", 0x7C: "LOW_SHELF_COEF_1", 0x7D: "LOW_SHELF_COEF_2",
    0x7E: "SWITCH_NORM_BUFFER", 0x7F: "SWITCH_INDEX_BUFFER", 0x80: "SWITCH_LERP_BUFFER",
    0x81: "SWITCH_EQUAL_POWER_BUFFER", 0x82: "SWITCH_NORM_SCALAR", 0x83: "SWITCH_INDEX_SCALAR",
    0x84: "SWITCH_LERP_SCALAR", 0x85: "SWITCH_EQUAL_POWER_SCALAR", 0x86: "ALLPASS_BS", 0x87: "ALLPASS_BB",
    0xFF: "FINISH"}

# instruction sizes in bytes (header + opcode + 16-bit parameters), the published table
SIZES = {
    0x02: 4, 0x03: 6, 0x04: 4, 0x05: 6, 0x06: 6, 0x07: 6, 0x08: 6, 0x09: 8, 0x0A: 6, 0x0B: 6, 0x0C: 8, 0x0D: 6,
    0x0E: 6, 0x0F: 8, 0x10: 8, 0x11: 6, 0x12: 6, 0x13: 8, 0x14: 12, 0x15: 12, 0x16: 14, 0x17: 6, 0x18: 8, 0x19: 4,
    0x1A: 12, 0x1B: 4, 0x1C: 6, 0x1D: 4, 0x1E: 6, 0x1F: 4, 0x20: 6, 0x21: 4, 0x22: 6, 0x23: 4, 0x24: 6, 0x25: 6,
    0x26: 8, 0x27: 8, 0x28: 6, 0x29: 10, 0x2A: 8, 0x2B: 14, 0x2D: 8, 0x2E: 10, 0x2F: 10, 0x30: 6, 0x31: 6, 0x32: 8,
    0x33: 6, 0x34: 6, 0x35: 8, 0x36: 10, 0x37: 12, 0x38: 16, 0x39: 16, 0x3A: 16, 0x3B: 16, 0x3C: 16, 0x3D: 16,
    0x3E: 18, 0x3F: 16, 0x40: 16, 0x41: 8, 0x42: 8, 0x43: 10, 0x44: 8, 0x45: 8, 0x46: 10, 0x47: 6, 0x48: 8, 0x49: 8,
    0x4A: 4, 0x4B: 6, 0x4C: 4, 0x4D: 6, 0x4E: 4, 0x4F: 6, 0x50: 4, 0x51: 6, 0x52: 4, 0x53: 6, 0x54: 10,
    0x5B: 26, 0x5C: 26, 0x5D: 26, 0x5E: 6, 0x5F: 4, **{0x60 + i: 4 for i in range(8)}, 0x68: 6, 0x69: 4, 0x6A: 10,
    0x6B: 10, 0x6C: 14, 0x6D: 14, 0x6E: 6, 0x6F: 6, 0x70: 8, 0x73: 10, 0x74: 10, 0x75: 10, 0x76: 10, 0x77: 6,
    0x78: 10, 0x79: 8, 0x7A: 18, 0x7B: 18, 0x7C: 18, 0x7D: 18, 0x86: 8, 0x87: 8, 0xFF: 2}
ENVELOPES = (0x55, 0x56, 0x57, 0x58, 0x59, 0x5A)
UNSUPPORTED = {*range(0x60, 0x68)}


def instr_size(op: int, ins: int, outs: int) -> int:
    if op in (0x00, 0x01):
        return 4 + 2 * outs
    if op in ENVELOPES:
        return 22 if outs == 2 else 20
    if op in (0x71, 0x72):
        return 4 + (6 if ins == 3 else 4)
    if 0x7E <= op <= 0x81:
        return 6 + (ins - 2) * 2
    if 0x82 <= op <= 0x85:
        return 6 + (ins - 1) * 2
    if op not in SIZES:
        raise SynthUnsupported(f"opcode 0x{op:02x}")
    return SIZES[op]


def disassemble(code: bytes) -> list[Instr]:
    code = bytes(code)
    out = []
    i = 0
    while i + 1 < len(code):
        hdr, op = code[i], code[i + 1]
        if op == 0xFF:
            out.append(Instr(op, 0, 0, []))
            break
        ins, outs = hdr >> 4, hdr & 15
        n = (instr_size(op, ins, outs) - 2) // 2
        params = list(struct.unpack_from(f"<{n}H", code, i + 2))
        out.append(Instr(op, ins, outs, params))
        i += 2 + 2 * n
    return out


# envelope states
IDLE, PREDELAY, ATTACK, DECAY, HOLD_UNTIL, HOLD, RELEASE, FINISHED = range(8)


def _ramp(seconds: float) -> tuple[int, float]:
    """Samples (a whole number of frames, rounded down) and slope of a 0..1 ramp."""
    n = int(max(0.0, seconds * RATE) // FRAME) * FRAME
    return n, (1.0 / n if n > 0 else 0.0)


def _biquad(x: np.ndarray, c: tuple, z: list) -> np.ndarray:
    b0, b1, b2, a1, a2 = c
    z1, z2 = z
    y = [0.0] * FRAME
    for i, s in enumerate(x.tolist()):
        o = s * b0 + z1
        z1 = s * b1 - o * a1 + z2
        z2 = s * b2 - o * a2
        y[i] = o
    z[0], z[1] = z1, z2
    return np.array(y)


@dataclass
class Synth:
    code: bytes
    constants: list[float]
    variables: dict[int, float]
    buffers: int
    registers: int
    outputs: list[int]
    seed: int = 1
    prog: list[Instr] = field(default_factory=list)

    def __post_init__(self) -> None:
        self.prog = disassemble(self.code)
        for ins in self.prog:
            if ins.op not in OP_NAMES or ins.op in UNSUPPORTED:
                raise SynthUnsupported(f"opcode 0x{ins.op:02x} {OP_NAMES.get(ins.op, '')}")
        self.buf = np.zeros((max(self.buffers, 1), FRAME), np.float64)
        self.reg = np.zeros(max(self.registers, 1))
        self.state: dict[int, dict] = {}
        self.var_list = list(self.variables.values())
        self.stopped = False
        self.rng = np.random.default_rng(self.seed)

    # parameter access
    def scalar(self, p: int) -> float:
        k, v = p >> 8, p & 0xFF
        if k == 1:
            return float(self.reg[v])
        if k == 2:
            return 0.0 if v == 0 else 1.0 if v == 1 else float(self.constants[v - 2])
        if k == 3:
            return float(self.var_list[v]) if v < len(self.var_list) else 0.0
        return float(self.buf[v][0])

    def is_buf(self, p: int) -> bool:
        return (p >> 8) == 0

    def b(self, p: int) -> np.ndarray:
        return self.buf[p & 0xFF]

    def vec(self, p: int) -> np.ndarray:
        return self.buf[p & 0xFF] if self.is_buf(p) else np.full(FRAME, self.scalar(p))

    def setr(self, p: int, v: float) -> None:
        self.reg[p & 0xFF] = v

    def st(self, idx: int) -> dict:
        return self.state.setdefault(idx & 0xFF, {})

    def frame(self) -> np.ndarray:
        self.reg[:] = 0.0
        self.buf[:] = 0.0
        S = self.scalar
        for ins in self.prog:
            op, p = ins.op, ins.params
            if op == 0xFF:
                break
            if op == 0x00:
                for d in p[1:]:
                    self.b(d)[:] = self.b(p[0])
            elif op == 0x01:
                v = S(p[0])
                for d in p[1:]:
                    self.setr(d, v)
            elif op == 0x02:
                self.b(p[0])[:] = self.b(p[0]) * 2.0 - 1.0
            elif op == 0x03:
                self.setr(p[0], S(p[1]) * 2.0 - 1.0)
            elif op == 0x04:
                self.b(p[0])[:] = (self.b(p[0]) + 1.0) * 0.5
            elif op == 0x05:
                self.setr(p[0], (S(p[1]) + 1.0) * 0.5)
            elif op == 0x06:
                self.setr(p[0], float(self.b(p[1])[0]))
            elif op in (0x07, 0x08):
                self.b(p[0])[:] *= self.vec(p[1])
            elif op == 0x09:
                self.setr(p[0], S(p[1]) * S(p[2]))
            elif op in (0x0A, 0x0B):
                self.b(p[0])[:] += self.vec(p[1])
            elif op == 0x0C:
                self.setr(p[0], S(p[1]) + S(p[2]))
            elif op in (0x0D, 0x0E):
                self.b(p[0])[:] -= self.vec(p[1])
            elif op == 0x0F:
                self.b(p[0])[:] = S(p[1]) - self.b(p[0])
            elif op == 0x10:
                self.setr(p[0], S(p[1]) - S(p[2]))
            elif op in (0x11, 0x12):
                with np.errstate(divide="ignore", invalid="ignore"):
                    self.b(p[0])[:] = np.nan_to_num(self.b(p[0]) / self.vec(p[1]))
            elif op == 0x13:
                d = S(p[2])
                self.setr(p[0], S(p[1]) / d if d != 0.0 else 0.0)
            elif op in (0x14, 0x15):
                a = self.b(p[0])
                lo, hi, nlo, nhi = (self.vec(x) for x in p[1:5])
                with np.errstate(divide="ignore", invalid="ignore"):
                    t = np.clip(np.nan_to_num((a - lo) / (hi - lo)), 0.0, 1.0)
                a[:] = (nhi - nlo) * t + nlo
            elif op == 0x16:
                v, lo, hi, nlo, nhi = (S(x) for x in p[1:6])
                t = min(max((v - lo) / (hi - lo), 0.0), 1.0) if hi != lo else 0.0
                self.setr(p[0], (nhi - nlo) * t + nlo)
            elif op in (0x17, 0x18):
                th = self.vec(p[1]) if op == 0x17 else np.full(FRAME, S(p[2]))
                x = self.b(p[0]) if op == 0x17 else np.full(FRAME, S(p[1]))
                with np.errstate(divide="ignore", invalid="ignore"):
                    r = np.where(x < 0.0, 0.0, x / th * 0.5)
                    r = np.where(x >= th, ((x - th) / (1.0 - th) + 1.0) * 0.5, r)
                r = np.where(x >= 1.0, 1.0, np.nan_to_num(r))
                if op == 0x17:
                    self.b(p[0])[:] = r
                else:
                    self.setr(p[0], float(r[0]))
            elif op == 0x19:
                self.b(p[0])[:] = self.rng.uniform(-1.0, 1.0, FRAME)
            elif op in (0x1A, 0x76):
                s = self.st(p[-1])
                nxt = op == 0x1A and S(p[1]) >= 1.0
                lo, hi = (S(p[2]), S(p[3])) if op == 0x1A else (S(p[1]), S(p[2]))
                if not s.get("set") or nxt:
                    s["v"] = float(self.rng.uniform(lo, hi)) if hi > lo else lo
                    s["set"] = True
                self.setr(p[0], s["v"])
            elif op in (0x1B, 0x1D, 0x1F, 0x21, 0x23):
                f = {0x1B: np.abs, 0x1D: np.floor, 0x1F: np.ceil, 0x21: np.round, 0x23: np.sign}[op]
                self.b(p[0])[:] = f(self.b(p[0]))
            elif op in (0x1C, 0x1E, 0x20, 0x22, 0x24):
                f = {0x1C: abs, 0x1E: math.floor, 0x20: math.ceil, 0x22: round,
                     0x24: lambda v: float(np.sign(v))}[op]
                self.setr(p[0], float(f(S(p[1]))))
            elif op == 0x25:
                m = self.vec(p[1])
                with np.errstate(divide="ignore", invalid="ignore"):
                    self.b(p[0])[:] = np.nan_to_num(np.mod(self.b(p[0]), m))
            elif op == 0x26:
                m = S(p[2])
                self.setr(p[0], math.fmod(math.fmod(S(p[1]), m) + m, m) if m else 0.0)
            elif op == 0x27:
                self.setr(p[0], max(S(p[1]), 0.0) ** S(p[2]))
            elif op == 0x28:
                self.b(p[0])[:] = np.maximum(self.b(p[0]), 0.0) ** self.vec(p[1])
            elif op == 0x29:
                s = self.st(p[3])
                m = 0.0 if S(p[2]) >= 1.0 else s.get("x", 0.0)
                m = max(m, abs(S(p[1])))
                s["x"] = m
                self.setr(p[0], m)
            elif op == 0x2A:
                s = self.st(p[2])
                m = 0.0 if S(p[1]) >= 1.0 else s.get("x", 0.0)
                a = np.maximum.accumulate(np.concatenate([[m], np.abs(self.b(p[0]))]))[1:]
                self.b(p[0])[:] = a
                s["x"] = float(a[-1])
            elif op == 0x2B:
                self._compress(p)
            elif op == 0x2D:
                lo, hi = S(p[1]), S(p[2])
                self.b(p[0])[:] = (hi - lo) * self.b(p[0]) + lo
            elif op == 0x2E:
                t = S(p[1])
                lo, hi = (self.b(p[2]), self.b(p[3])) if (p[0] & 0xFF) == (p[2] & 0xFF) else (self.b(p[3]), self.b(p[2]))
                lo[:] = (hi - lo) * t + lo
            elif op == 0x2F:
                t, lo, hi = S(p[1]), S(p[2]), S(p[3])
                self.setr(p[0], (hi - lo) * t + lo)
            elif op in (0x30, 0x31, 0x32, 0x33, 0x34, 0x35):
                soft = op >= 0x33
                if op in (0x32, 0x35):
                    x, th = np.array([S(p[1])]), np.array([S(p[2])])
                else:
                    x, th = self.b(p[0]), self.vec(p[1])
                v = np.clip(np.abs(x) / np.maximum(th, 0.0001), 0.0, 1.0)
                if soft:
                    v = 1.5 * v - 0.5 * v ** 3
                r = v * th * np.sign(x)
                if op in (0x32, 0x35):
                    self.setr(p[0], float(r[0]))
                else:
                    self.b(p[0])[:] = r
            elif op == 0x36:
                self.b(p[0])[:] = self._follow(np.abs(self.b(p[0])), S(p[1]), S(p[2]), self.st(p[3]))
            elif op == 0x37:
                self.setr(p[0], float(self._follow(np.array([abs(S(p[1]))]), S(p[2]), S(p[3]), self.st(p[4]))[0]))
            elif op in (0x38, 0x39, 0x3A, 0x3B, 0x3C, 0x3D, 0x3E, 0x7A, 0x7B, 0x7C, 0x7D):
                for d, v in zip(p[:5], self._coefs(op, p)):
                    self.setr(d, v)
            elif op in (0x3F, 0x40):
                c = tuple(S(x) for x in p[1:6])
                s = self.st(p[6])
                x = self.b(p[0])
                for stage in range(2 if op == 0x40 else 1):
                    z = s.setdefault(f"z{stage}", [0.0, 0.0])
                    x = _biquad(x, c, z)
                self.b(p[0])[:] = x
            elif op in (0x41, 0x42, 0x44, 0x45):
                f = self.vec(p[1])
                s = self.st(p[2])
                yv = s.get("y", 0.0)
                x = self.b(p[0])
                y = [0.0] * FRAME
                c = np.exp(-2 * math.pi * np.maximum(f, 0.0) / RATE).tolist()
                for i, xi in enumerate(x.tolist()):
                    yv = (1 - c[i]) * xi + c[i] * yv
                    y[i] = yv
                s["y"] = yv
                y = np.array(y)
                self.b(p[0])[:] = y if op in (0x41, 0x42) else x - y
            elif op in (0x43, 0x46):
                s = self.st(p[3])
                c = math.exp(-2 * math.pi * max(S(p[2]), 0.0) * FRAME / RATE)
                x = S(p[1])
                y = (1 - c) * x + c * s.get("y", 0.0)
                s["y"] = y
                self.setr(p[0], y if op == 0x43 else x - y)
            elif op in (0x47, 0x48):
                s = self.st(p[-1])
                ph = s.get("ph", 0.0)
                f = self.b(p[0]) if op == 0x47 else np.full(FRAME, S(p[1]))
                inc = np.clip(f, 0.0, RATE / 2) / RATE
                acc = ph + np.cumsum(inc) - inc
                self.b(p[0])[:] = acc - np.floor(acc)
                s["ph"] = float((ph + inc.sum()) % 1.0)
            elif op == 0x49:
                s = self.st(p[2])
                ph = s.get("ph", 0.0)
                self.setr(p[0], ph)
                s["ph"] = (ph + max(S(p[1]), 0.0) / FRAME_RATE) % 1.0
            elif op in (0x4A, 0x4C, 0x4E, 0x50, 0x52):
                self.b(p[0])[:] = self._wave(op, self.b(p[0]))
            elif op in (0x4B, 0x4D, 0x4F, 0x51, 0x53):
                self.setr(p[0], float(self._wave(op - 1, np.array([S(p[1])]))[0]))
            elif op == 0x54:
                s = self.st(p[3])
                if self.is_buf(p[1]):
                    trig = bool(np.any(self.b(p[1]) >= self.vec(p[2]) - 1e-6))
                else:
                    trig = S(p[1]) >= S(p[2]) - 1e-6
                was = s.get("set", False)
                self.setr(p[0], 1.0 if trig and not was else 0.0)
                s["set"] = trig
            elif op in ENVELOPES:
                self._envelope(ins)
            elif op in (0x5B, 0x5C, 0x5D):
                self._timed_trigger(ins)
            elif op == 0x78:
                x, b2, b3 = self.b(p[0]), self.b(p[1]), self.b(p[2])
                s = self.st(p[3])
                sv = s.get("x", 0.0)
                r = self.rng.random(FRAME)
                xs = x.tolist()
                for i in range(FRAME):
                    v12 = r[i] * b3[i] * 64.0 + b2[i] * 127.0 + 1.0
                    sv -= (sv - xs[i]) / v12
                    xs[i] = sv
                x[:] = xs
                s["x"] = sv
            elif op == 0x5E:
                self.setr(p[0], S(p[1]))
            elif op == 0x5F:
                if S(p[0]) >= 1.0:
                    self.stopped = True
            elif op == 0x68:
                self.setr(p[0], 440.0 * 2.0 ** ((S(p[1]) - 69.0) / 12.0))
            elif op == 0x69:
                self.b(p[0])[:] = 440.0 * 2.0 ** ((self.b(p[0]) - 69.0) / 12.0)
            elif op == 0x6A:
                s = self.st(p[3])
                if not s.get("set") or S(p[2]) >= 1.0:
                    s["v"] = S(p[1])
                    s["set"] = True
                self.setr(p[0], s["v"])
            elif op == 0x6B:
                self._decimate(p)
            elif op in (0x6C, 0x6D):
                s = self.st(p[5])
                cnt = s.get("x", 0.0)
                mx = S(p[4])
                trig = 0.0
                if S(p[1]) >= 1.0 or (mx > 0.0 and cnt >= mx):
                    cnt, trig = 0.0, 1.0
                else:
                    cnt += (1.0 if S(p[2]) >= 1.0 else 0.0) - (1.0 if S(p[3]) >= 1.0 else 0.0)
                s["x"] = cnt
                self.setr(p[0], cnt if op == 0x6C else trig)
            elif op in (0x6E, 0x6F):
                self.b(p[0])[:] = np.where(self.b(p[0]) < self.vec(p[1]), 0.0, 1.0)
            elif op == 0x70:
                self.setr(p[0], 0.0 if S(p[1]) < S(p[2]) else 1.0)
            elif op in (0x71, 0x72, 0x73, 0x74):
                fb = S(p[2]) if op in (0x73, 0x74) else 0.0
                blk = p[3] if op in (0x73, 0x74) else p[ins.ins]
                self._small_delay(self.b(p[0]), S(p[1]), fb, self.st(blk), op in (0x71, 0x73))
            elif op == 0x75:
                s = self.st(p[3])
                v = S(p[1])
                d = abs(s.get("x", 0.0) - v)
                s["x"] = v
                self.setr(p[0], 1.0 if d >= S(p[2]) - 1e-6 else 0.0)
            elif op == 0x77:
                self.b(p[0])[:] = S(p[1])
            elif op == 0x79:
                t = self.b(p[0])
                t[:] = (self.b(p[2]) - self.b(p[1])) * t + self.b(p[1])
            elif 0x7E <= op <= 0x85:
                self._switch(ins)
            elif op in (0x86, 0x87):
                self._allpass(p)
        return self.buf[self.outputs[0]].copy()

    # ----------------------------------------------------------------------------------
    @staticmethod
    def _wave(op: int, b: np.ndarray) -> np.ndarray:
        if op == 0x4A:
            return np.sin(b * 2 * math.pi)
        if op == 0x4C:
            return np.cos(b * 2 * math.pi)
        if op == 0x4E:
            return 1.0 - 2.0 * np.abs(1.0 - b * 2.0)
        if op == 0x50:
            return np.where(b >= 0.5, 1.0, -1.0)
        return -(b * 2.0 - 1.0)

    @staticmethod
    def _follow(x: np.ndarray, att: float, rel: float, s: dict) -> np.ndarray:
        att, rel = max(att, 1e-5), max(rel, 1e-5)
        prev = s.get("x", 0.0)
        ka, kr = 0.01 ** (1.0 / (att * 187.5)), 0.01 ** (1.0 / (rel * 187.5))
        out = [0.0] * len(x)
        for i, v in enumerate(x.tolist()):
            k = kr if v < prev else ka
            prev = (prev - v) * k + v
            if prev < 0.0:
                prev = 0.0
            out[i] = prev
        s["x"] = prev
        return np.array(out)

    def _coefs(self, op: int, p: list[int]) -> tuple:
        S = self.scalar
        f = S(p[5])
        if op in (0x38, 0x39, 0x3C, 0x3D):
            f = min(max(f, 0.01), 20000.16)
            w = 2 * math.pi * f / RATE
            v11 = 0.5 if op in (0x3C, 0x3D) else 1.0
            q = S(p[6])
            cw = math.cos(w)
            alpha = math.sin(w) * math.sinh(0.5 / max(v11 * q, 1e-6))
            if op in (0x38, 0x3C):
                b0, b1, b2 = (1 - cw) / 2, 1 - cw, (1 - cw) / 2
            else:
                b0, b1, b2 = (1 + cw) / 2, -(1 + cw), (1 + cw) / 2
            a0, a1, a2 = 1 + alpha, -2 * cw, 1 - alpha
        elif op in (0x3A, 0x3B):
            f = min(max(f, 0.01), 20000.16 if op == 0x3A else 24000.0)
            bw = min(max(S(p[6]), 1e-6), f * 2.0)
            cw = math.cos(2 * math.pi * f / RATE)
            if op == 0x3A:
                k = 1.0 / math.tan(math.pi * bw / RATE)
                b0, b1, b2, a0, a1, a2 = 1.0, 0.0, -1.0, 1 + k, -2 * cw * k, k - 1
            else:
                t = math.tan(math.pi * bw / RATE)
                b0, b1, b2, a0, a1, a2 = 1.0, -2 * cw, 1.0, 1 + t, -2 * cw, 1 - t
        elif op == 0x3E:
            f = min(max(f, 1e-6), 20000.0)
            bw = min(max(S(p[6]), 1e-6), f * 2.0)
            w = 2 * math.pi * f / RATE
            alpha = math.sin(w) / (2 * f / bw)
            cw = math.cos(w)
            A = max(S(p[7]) * math.sqrt(2), 1e-6)
            b0, b1, b2, a0, a1, a2 = 1 + alpha * A, -2 * cw, 1 - alpha * A, 1 + alpha / A, -2 * cw, 1 - alpha / A
        else:
            f = min(max(f, 0.01), 20000.16)
            bw = min(max(S(p[6]), 1e-6), f * 2.0)
            A = max(S(p[7]), 1e-6)
            w = 2 * math.pi * f / RATE
            alpha = math.sin(w) / (2 * f / bw)
            cw = math.cos(w)
            sa = 2 * math.sqrt(A) * alpha
            if op in (0x7A, 0x7B):
                b0, b1, b2 = (A + 1) + (A - 1) * cw + sa, -2 * ((A - 1) + (A + 1) * cw), (A + 1) + (A - 1) * cw - sa
                a0, a1, a2 = A * ((A + 1) - (A - 1) * cw + sa), 2 * A * ((A - 1) - (A + 1) * cw), A * ((A + 1) - (A - 1) * cw - sa)
            else:
                b0, b1, b2 = (A + 1) - (A - 1) * cw + sa, 2 * ((A - 1) - (A + 1) * cw), (A + 1) - (A - 1) * cw - sa
                a0, a1, a2 = A * ((A + 1) + (A - 1) * cw + sa), -2 * A * ((A - 1) + (A + 1) * cw), A * ((A + 1) + (A - 1) * cw - sa)
        return b0 / a0, b1 / a0, b2 / a0, a1 / a0, a2 / a0

    def _compress(self, p: list[int]) -> None:
        S = self.scalar
        x = self.b(p[0])
        th, ratio, t1, t2 = (max(S(q), 1e-6) for q in p[1:5])
        s = self.st(p[5])
        sx = s.get("x", 1.0)
        slope = max(1.0 - 1.0 / ratio, 1e-6)
        thr = th ** slope
        k1, k2 = math.exp(-2.2 / (t1 * RATE)), math.exp(-2.2 / (t2 * RATE))
        for i in range(FRAME):
            v = max(1.0, max(abs(x[i]), 1e-6) ** slope / thr)
            d = v - sx
            k = k2 if d < 0 else k1
            sx = d * (1 - k) + sx
            x[i] = 1.0 / sx
        s["x"] = sx

    def _decimate(self, p: list[int]) -> None:
        S = self.scalar
        x = self.b(p[0])
        step = 2.0 ** (S(p[1]) * 16.0)
        x[:] = np.trunc(x * step) / step
        d = S(p[2])
        s = self.st(p[3])
        if d < 1.0:
            t, last = s.get("t", 0.0), s.get("last", 0.0)
            for i in range(FRAME):
                if t >= 1.0:
                    t -= 1.0
                    last = x[i]
                x[i] = last
                t += d
            s["t"], s["last"] = t, last

    @staticmethod
    def _small_delay(x: np.ndarray, delay: float, fb: float, s: dict, interp: bool) -> None:
        fb = min(max(fb, -1.0), 1.0)
        delay = abs(delay)
        di = int(delay)
        fr = delay - math.floor(delay)
        ring = s.setdefault("ring", [0.0] * 8)
        xs = x.tolist()
        for i in range(FRAME):
            cur = xs[i]
            k = i + di
            s0 = ring[k & 7]
            out = (ring[(k + 1) & 7] - s0) * fr + s0 if interp else s0
            xs[i] = out
            ring[i & 7] = out * fb + cur
        x[:] = xs

    def _allpass(self, p: list[int]) -> None:
        x = self.b(p[0])
        f = self.vec(p[1])
        s = self.st(p[2])
        pu, py = s.get("u", 0.0), s.get("y", 0.0)
        for i in range(FRAME):
            a = math.tan(math.pi * f[i] / RATE)
            a = (a - 1) / (a + 1)
            y = min(max(a * x[i] + pu - a * py, -1.0), 1.0)
            pu, py = x[i], y
            x[i] = y
        s["u"], s["y"] = pu, py

    def _switch(self, ins: Instr) -> None:
        p, op = ins.params, ins.op
        v = self.scalar(p[1])
        if op <= 0x81:
            outb = self.b(p[0])
            items = [outb.copy()] + [self.b(q).copy() for q in p[2:2 + ins.ins - 2]]
        else:
            items = [np.full(FRAME, self.scalar(q)) for q in p[2:2 + ins.ins - 1]]
        n = len(items)
        kind = (op - 0x7E) % 4
        if n == 0:
            return
        if kind == 1:   # index
            r = items[int(min(max(v, 0), n - 1))]
        else:
            pos = min(max(v, 0.0), 1.0) * (n - 1) if kind != 0 else min(max(v, 0.0), 1.0) * (n - 1)
            i0 = int(math.floor(pos))
            i1 = min(i0 + 1, n - 1)
            t = pos - i0
            if kind == 3:
                r = items[i0] * math.cos(t * math.pi / 2) + items[i1] * math.sin(t * math.pi / 2)
            elif kind == 2:
                r = items[i0] * (1 - t) + items[i1] * t
            else:
                r = items[int(round(pos))]
        if op <= 0x81:
            self.b(p[0])[:] = r
        else:
            self.setr(p[0], float(r[0]))

    def _envelope(self, ins: Instr) -> None:
        """Predelay / attack / decay / sustain / hold / release, triggered (the game's
        state machine as CodeWalker describes it). Times in seconds; ramps last whole frames.
        A negative hold sustains until the next trigger. Outputs: the envelope buffer and,
        with two outputs, a register set to 1 when it has finished."""
        p, op = ins.params, ins.op
        o = ins.outs
        pre, att, dec, sus, hold, rel, trig = (self.scalar(x) for x in p[o:o + 7])
        s = self.st(p[o + 7])
        mode = {0x55: "int", 0x58: "int", 0x56: "one", 0x59: "one", 0x57: "re", 0x5A: "re"}[op]
        st, rem = s.get("st", IDLE), s.get("rem", 0)
        rel_y, ry, slope = s.get("rel_y", 0.0), s.get("ry", 0.0), s.get("slope", 0.0)
        triggered = trig >= 1.0
        buf = np.zeros(FRAME)
        fin = 0.0
        if st != IDLE and mode == "int" and triggered:
            st = IDLE

        def ramp() -> np.ndarray:
            nonlocal ry
            r = ry + slope * np.arange(FRAME)
            ry = ry + slope * FRAME
            return r

        done = rem < FRAME
        while True:
            if st == IDLE:
                if triggered:
                    st, rem = PREDELAY, int(max(pre, 0.0) * RATE)
                    done = rem < FRAME
                    continue
                break
            if st == PREDELAY:
                if done:
                    st = ATTACK
                    rem, slope = _ramp(att)
                    ry, done = 0.0, rem < FRAME
                    continue
                break
            if st == ATTACK:
                if done:
                    st = DECAY
                    rem, slope = _ramp(dec)
                    ry, done = 0.0, rem < FRAME
                    continue
                buf = ramp()
                break
            if st == DECAY:
                if done:
                    st = HOLD_UNTIL
                    continue
                buf = ramp() * (sus - 1.0) + 1.0
                break
            if st == HOLD_UNTIL:
                if hold >= 0.0:
                    st = HOLD
                    rem, slope = _ramp(hold)
                    ry, done = 0.0, rem < FRAME
                    continue
                buf = np.full(FRAME, sus)
                break
            if st == HOLD:
                if done:
                    st = RELEASE
                    rem, slope = _ramp(rel)
                    ry, rel_y, done = 0.0, sus, rem < FRAME
                    continue
                buf = np.full(FRAME, sus)
                break
            if st == RELEASE:
                if done:
                    st = FINISHED
                    continue
                buf = ramp() * (0.0 - rel_y) + rel_y
                break
            # FINISHED
            if mode != "one" or not triggered:
                st = IDLE
            fin = 1.0
            break
        s.update(st=st, rem=max(rem - FRAME, 0), rel_y=rel_y, ry=ry, slope=slope)
        self.b(p[0])[:] = buf
        if o == 2:
            self.setr(p[1], fin)

    def _timed_trigger(self, ins: Instr) -> None:
        """The envelope's state machine without a buffer: registers finished / attack / decay /
        hold / release active (CodeWalker's reading; the game's has more states)."""
        p, op = ins.params, ins.op
        trig, pre, att, dec, hold, rel = (self.scalar(x) for x in p[5:11])
        s = self.st(p[11])
        mode = {0x5B: "int", 0x5C: "one", 0x5D: "re"}[op]
        st, rem = s.get("st", IDLE), s.get("rem", 0)
        triggered = trig >= 1.0
        res = [0.0] * 5
        if st != IDLE and mode == "int" and triggered:
            st = IDLE
        done = rem < FRAME
        while True:
            if st == IDLE:
                if triggered:
                    st, rem = PREDELAY, int(max(pre, 0.0) * RATE)
                    done = rem < FRAME
                    continue
                break
            if st == PREDELAY:
                if done:
                    st, rem = ATTACK, int(max(att, 0.0) * RATE)
                    done = rem < FRAME
                    continue
                break
            if st == ATTACK:
                if done:
                    st, rem = DECAY, int(max(dec, 0.0) * RATE)
                    done = rem < FRAME
                    continue
                res[1] = 1.0
                break
            if st == DECAY:
                if done:
                    st = HOLD_UNTIL
                    continue
                res[2] = 1.0
                break
            if st == HOLD_UNTIL:
                if hold >= 0.0:
                    st, rem = HOLD, int(max(hold, 0.0) * RATE)
                    done = rem < FRAME
                    continue
                res[3] = 1.0
                break
            if st == HOLD:
                if done:
                    st, rem = RELEASE, int(max(rel, 0.0) * RATE)
                    done = rem < FRAME
                    continue
                res[3] = 1.0
                break
            if st == RELEASE:
                if done:
                    st = FINISHED
                    continue
                res[4] = 1.0
                break
            if mode != "one" or not triggered:
                st = IDLE
            res[0] = 1.0
            break
        s.update(st=st, rem=max(rem - FRAME, 0))
        for d, v in zip(p[:5], res):
            self.setr(d, v)

    def render(self, max_seconds: float = 5.0) -> np.ndarray:
        frames = []
        for _ in range(int(max_seconds * RATE / FRAME)):
            frames.append(self.frame())
            if self.stopped:
                break
        return np.concatenate(frames) if frames else np.zeros(0)


def synth_from_item(fields: dict, variables: dict[int, float] | None = None, seed: int = 1) -> Synth:
    var = {v["name"]: v.get("value", 0.0) for v in fields.get("variables", [])}
    for k, v in (variables or {}).items():
        if k in var:
            var[k] = v
    return Synth(bytes(fields["bytecode"]), list(fields.get("constants", [])), var, fields["buffers"],
                 fields["registers"], [i for i in fields["output_indices"][: max(fields.get("outputs", 1), 1)]], seed)


def preset_variables(preset_fields: dict | None) -> dict[int, float]:
    """A SynthPreset's variable values (value1; value2 is unknown, INFERRED a second setting)."""
    return {v["name"]: float(v.get("value1", 0.0)) for v in (preset_fields or {}).get("variables", [])}
