"""Interpreter for crExpressions streams (gta5/yed.py): the per-frame
bytecode that turns a ped's facial clip controls (and other tracks) into
bone transforms.

Clean-room: the instruction encoding and names follow CodeWalker's public
``Expression.cs`` (file layout only; it does not evaluate expressions). The
semantics below were worked out against the protagonists' own expressions and
are checked by invariants rather than taken from any source:

* every stream of the three heads ends with an empty stack;
* with every input at its neutral value (controls 0, input quaternions
  identity) the outputs reproduce the bind pose: blended translation offsets
  are 0, scales 1, and blended rotations equal the bind rotations to 1e-4
  (FACIAL_L_cheekInner, _cheekLower, _cheekOuter, _cheekLowerBulge2 ...),
  which fixes the blend layout and the Euler convention (q = Rz Ry Rx).

Machine: a stack of 4-vectors.

* PushFloat / Push0 / Push1: a splatted scalar; PushVector: a vector.
* TrackGet: a track's value (translation / scale vec3, rotation quaternion
  xyzw, float control splatted); TrackGetComp: one component, splatted;
  TrackGetOffset: the value relative to the bone's default (translation -
  bind, bind^-1 * rotation).
* TrackSet / TrackSetComp / TrackSetOffset(Comp): pop and write (absolute /
  one component / relative to the default).
* binary ops pop b then a and push a op b (Add Sub Mul Min Max, QuatMul
  a * b, comparisons -> 1 / 0 per component); VectorMad pops c, b, a ->
  a * b + c;
  VectorLerp pops t, b, a -> a + (b - a) t; VectorClamp pops hi, lo, v.
* ToVector pops z, y, x -> (x.x, y.x, z.x, 0); FromEuler / ToEuler convert
  radians (q = Rz Ry Rx) and quaternions.
* Jump / JumpIfTrue / JumpIfFalse: skip ``target`` instructions; the
  conditional ones test the top of the stack (x != 0) without popping it and
  0x2C ("JumpIfTrue") skips when the condition fails (0x2D the reverse): the
  clamp idiom ``x; limit; GreaterThan; 0x2C +3; Pop; push limit`` and the
  guard ``TrackValid; 0x2C +n; Pop; ...`` (default.yed) only work this way.
* BlendVector: sum over sources of a piecewise-linear function of one input
  component (weights / offsets per segment, segments split by thresholds),
  per axis; BlendQuaternion: the same sum taken as Euler angles.
* Get/SetVariable: named scalars (start at 0). DefineSpring (secondary motion
  springs) and LookAt are not simulated: springs keep their bones at the
  pose, LookAt pops its two operands and pushes identity.
"""

from __future__ import annotations

import math

import numpy as np

from .yed import Expression, Instr


def quat_mul(a: np.ndarray, b: np.ndarray) -> np.ndarray:
    x1, y1, z1, w1 = a
    x2, y2, z2, w2 = b
    return np.array([w1 * x2 + x1 * w2 + y1 * z2 - z1 * y2, w1 * y2 - x1 * z2 + y1 * w2 + z1 * x2,
                     w1 * z2 + x1 * y2 - y1 * x2 + z1 * w2, w1 * w2 - x1 * x2 - y1 * y2 - z1 * z2])


def quat_inv(q: np.ndarray) -> np.ndarray:
    return np.array([-q[0], -q[1], -q[2], q[3]]) / max(float(np.dot(q, q)), 1e-12)


def euler_to_quat(e: np.ndarray) -> np.ndarray:
    """Radians, q = Rz(e.z) * Ry(e.y) * Rx(e.x)."""
    cx, sx = math.cos(e[0] / 2), math.sin(e[0] / 2)
    cy, sy = math.cos(e[1] / 2), math.sin(e[1] / 2)
    cz, sz = math.cos(e[2] / 2), math.sin(e[2] / 2)
    qz = np.array([0.0, 0.0, sz, cz])
    qy = np.array([0.0, sy, 0.0, cy])
    qx = np.array([sx, 0.0, 0.0, cx])
    return quat_mul(quat_mul(qz, qy), qx)


def quat_to_euler(q: np.ndarray) -> np.ndarray:
    """Inverse of euler_to_quat (R = Rz Ry Rx)."""
    x, y, z, w = q / max(np.linalg.norm(q), 1e-12)
    sy = 2 * (w * y - z * x)
    ey = math.asin(max(-1.0, min(1.0, sy)))
    ex = math.atan2(2 * (w * x + y * z), 1 - 2 * (x * x + y * y))
    ez = math.atan2(2 * (w * z + x * y), 1 - 2 * (y * y + z * z))
    return np.array([ex, ey, ez, 0.0])


def splat(v: float) -> np.ndarray:
    return np.array([v, v, v, v], dtype=np.float64)


class TrackStore:
    """Current values of the tracks an expression reads and writes, keyed by
    (bone tag, track): 0 translation, 1 rotation, 2 scale (bones), 24-26 and
    others (controls). ``defaults`` holds the bind values of bone tracks."""

    def __init__(self, defaults: dict[tuple[int, int], np.ndarray] | None = None, all_valid: bool = False) -> None:
        self.defaults = dict(defaults or {})
        self.all_valid = all_valid  # TrackValid answers yes for every track (no skeleton at hand)
        self.values: dict[tuple[int, int], np.ndarray] = {}
        self.written: set[tuple[int, int]] = set()

    def default(self, key: tuple[int, int], fmt: int) -> np.ndarray:
        d = self.defaults.get(key)
        if d is not None:
            return d.copy()
        return np.array([0.0, 0.0, 0.0, 1.0]) if fmt == 1 else np.zeros(4)

    def get(self, key: tuple[int, int], fmt: int) -> np.ndarray:
        v = self.values.get(key)
        return v.copy() if v is not None else self.default(key, fmt)

    def set(self, key: tuple[int, int], v: np.ndarray) -> None:
        self.values[key] = np.asarray(v, dtype=np.float64).copy()
        self.written.add(key)


class ExprError(Exception):
    pass


def _blend(ins: Instr, store: TrackStore, tracks) -> np.ndarray:
    b = ins.blend
    nw = b["weights_per_source"]
    V = b["values"]
    out = np.zeros(3)
    for i, (ti, co) in enumerate(b["sources"]):
        j, k = divmod(i, 4)
        base = j * (6 + 9 * (nw - 1))
        tr = tracks[ti]
        s = float(store.get((tr.bone_id, tr.track), tr.format)[co // 4])
        for ax in range(3):
            n = 0
            for m in range(nw - 1):
                if s >= V[base + 6 + 9 * m + ax][k]:
                    n = m + 1
            if n == 0:
                w, o = V[base + ax][k], V[base + 3 + ax][k]
            else:
                w, o = V[base + 6 + 9 * (n - 1) + 3 + ax][k], V[base + 6 + 9 * (n - 1) + 6 + ax][k]
            out[ax] += w * s + o
    return out


def run_stream(stream, expr: Expression, store: TrackStore, variables: dict[int, float] | None = None,
               time: float = 0.0, dt: float = 1 / 30) -> int:
    """Executes one stream; returns the final stack depth (0 for well-formed streams)."""
    variables = variables if variables is not None else {}
    st: list[np.ndarray] = []
    tracks = expr.tracks
    ins_list = stream.instrs
    pc = 0
    steps = 0

    def pop() -> np.ndarray:
        if not st:
            raise ExprError(f"stack underflow at {pc} ({ins_list[pc].name})")
        return st.pop()

    while pc < len(ins_list):
        steps += 1
        if steps > 100000:
            raise ExprError("runaway stream")
        ins = ins_list[pc]
        op = ins.op
        nxt = pc + 1
        if op == 0x00:  # End
            break
        elif op == 0x01:
            pop()
        elif op == 0x02:
            v = pop(); st += [v, v.copy()]
        elif op == 0x03:
            st.append(splat(0.0))
        elif op == 0x04:
            st.append(splat(1.0))
        elif op == 0x05:
            st.append(splat(ins.value))
        elif op == 0x0B:
            st.append(np.array(ins.vector, dtype=np.float64))
        elif op in (0x06, 0x07, 0x08, 0x09, 0x0A, 0x20):
            tr = tracks[ins.track_index] if ins.track_index < len(tracks) else None
            key = (tr.bone_id, tr.track) if tr else (ins.bone_id, ins.track)
            fmt = ins.format
            if op == 0x20:  # TrackValid: the track has a value (fed or default)
                st.append(splat(1.0 if (store.all_valid or key in store.values or key in store.defaults) else 0.0))
            else:
                v = store.get(key, fmt)
                if op in (0x08, 0x09):  # relative to the default
                    d = store.default(key, fmt)
                    v = quat_mul(quat_inv(d), v) if fmt == 1 else v - d
                if fmt == 2:
                    v = splat(v[0])
                if op in (0x07, 0x09):
                    v = splat(v[ins.component])
                st.append(v)
        elif op in (0x26, 0x27, 0x28, 0x29, 0x2A, 0x23):
            v = pop()
            tr = tracks[ins.track_index] if ins.track_index < len(tracks) else None
            key = (tr.bone_id, tr.track) if tr else (ins.bone_id, ins.track)
            fmt = ins.format
            if op in (0x28, 0x29):
                d = store.default(key, fmt)
                if op == 0x29:
                    cur = store.get(key, fmt)
                    cur[ins.component] = d[ins.component] + v[0]
                    v = cur
                else:
                    v = quat_mul(d, v) if fmt == 1 else d + v
            elif op == 0x27:
                cur = store.get(key, fmt)
                cur[ins.component] = v[0]
                v = cur
            if fmt == 1:
                v = v / max(np.linalg.norm(v), 1e-12)
            store.set(key, v)
        elif op in (0x2B, 0x2C, 0x2D):
            if op == 0x2B:
                nxt = pc + 1 + ins.target
            else:
                if not st:
                    raise ExprError("conditional jump on an empty stack")
                # the branch skips the guarded block when the condition
                # FAILS (opcode 0x2C, "JumpIfTrue" in CodeWalker's naming):
                # "x; 80; GreaterThan; 0x2C +3; Pop; push 80" clamps x to 80,
                # "TrackValid; 0x2C +n; Pop; <use the track>" runs the block
                # only for a present track
                c = bool(st[-1][0] != 0.0)
                if (op == 0x2C and not c) or (op == 0x2D and c):
                    nxt = pc + 1 + ins.target
        elif op in (0x2E, 0x2F, 0x30, 0x31, 0x32, 0x33, 0x35, 0x36, 0x37, 0x38, 0x48, 0x49):
            b = pop(); a = pop()
            if op == 0x2E: r = a + b
            elif op == 0x2F: r = a - b
            elif op == 0x30: r = a * b
            elif op == 0x31: r = np.minimum(a, b)
            elif op == 0x32: r = np.maximum(a, b)
            elif op == 0x33: r = quat_mul(a, b)
            elif op == 0x35: r = (a > b).astype(np.float64)
            elif op == 0x36: r = (a < b).astype(np.float64)
            elif op == 0x37: r = (a >= b).astype(np.float64)
            elif op == 0x38: r = (a <= b).astype(np.float64)
            elif op == 0x48: r = (a == b).astype(np.float64)
            else: r = (a != b).astype(np.float64)
            st.append(r)
        elif op in (0x0F, 0x10, 0x11, 0x12, 0x1B, 0x1C, 0x1D, 0x1E, 0x1F, 0x21, 0x22):
            a = pop()
            if op == 0x0F: r = np.abs(a)
            elif op == 0x10: r = -a
            elif op == 0x11: r = np.where(a != 0, 1.0 / np.where(a != 0, a, 1.0), 0.0)
            elif op == 0x12: r = np.sqrt(np.maximum(a, 0.0))
            elif op == 0x1B: r = np.array([-a[0], -a[1], -a[2], a[3]])
            elif op == 0x1C: r = a * a
            elif op == 0x1D: r = np.radians(a)
            elif op == 0x1E: r = np.degrees(a)
            elif op == 0x1F: r = np.clip(a, 0.0, 1.0)
            elif op == 0x21: r = euler_to_quat(a)
            else: r = quat_to_euler(a)
            st.append(r)
        elif op == 0x39:
            hi = pop(); lo = pop(); v = pop()
            st.append(np.minimum(np.maximum(v, lo), hi))
        elif op == 0x3A:
            t = pop(); b = pop(); a = pop()
            st.append(a + (b - a) * t)
        elif op == 0x3B:
            c = pop(); b = pop(); a = pop()
            st.append(a * b + c)
        elif op == 0x3C:
            t = pop(); b = pop(); a = pop()
            st.append(_slerp(a, b, float(t[0])))
        elif op == 0x3D:
            z = pop(); y = pop(); x = pop()
            st.append(np.array([x[0], y[0], z[0], 0.0]))
        elif op == 0x3F:
            st.append(splat(time))
        elif op == 0x46:
            st.append(splat(dt))
        elif op == 0x42:
            st.append(splat(variables.get(ins.variable, 0.0)))
        elif op == 0x43:
            variables[ins.variable] = float(pop()[0])
        elif op == 0x44:
            st.append(np.array([*_blend(ins, store, tracks), 0.0]))
        elif op == 0x45:
            st.append(euler_to_quat(_blend(ins, store, tracks)))
        elif op == 0x0E:  # DefineSpring: not simulated
            pass
        elif op == 0x3E:  # LookAt: not simulated; consumes its two operands (the
            # stack balance of the 11 p_m_zero clothing expressions using it)
            pop(); pop()
            st.append(np.array([0.0, 0.0, 0.0, 1.0]))
        elif op == 0x40:  # VectorTransform: not used by the heads
            b = pop(); a = pop()
            st.append(a)
        else:
            raise ExprError(f"unknown opcode 0x{op:02X}")
        pc = nxt
    return len(st)


def _slerp(a: np.ndarray, b: np.ndarray, t: float) -> np.ndarray:
    d = float(np.dot(a, b))
    if d < 0:
        b, d = -b, -d
    if d > 0.9995:
        r = a + (b - a) * t
        return r / max(np.linalg.norm(r), 1e-12)
    th = math.acos(min(1.0, d))
    return (math.sin((1 - t) * th) * a + math.sin(t * th) * b) / math.sin(th)


def run_expression(expr: Expression, store: TrackStore, time: float = 0.0) -> list[int]:
    variables: dict[int, float] = {}
    return [run_stream(s, expr, store, variables, time) for s in expr.streams]
