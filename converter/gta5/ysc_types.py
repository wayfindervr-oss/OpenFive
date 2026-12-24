"""Call-site type profiles of natives, for naming them by signature.

For every native call site we classify what each argument slot is made of
(a string literal, an address, a float constant/expression, an integer
constant/expression, or unknown) and how the result is consumed (as a float,
as a condition, or unknown), with a small per-basic-block stack simulation.
Aggregated over every script, the profile of a native is compared with the
parameter and return types nativedb lists, which narrows the candidates
far more than the bare argument count.
"""

from __future__ import annotations

from collections import Counter
from dataclasses import dataclass, field

from .ysc import ScriptProgram
from .ysc_ops import CURRENT, Layout, sweep

# value kinds on the simulated stack
STR, PTR, FLT, INT, UNK = "s", "p", "f", "i", "?"

_FLOAT_OPS = {"FADD", "FSUB", "FMUL", "FDIV", "FMOD", "FNEG", "I2F", "PUSH_CONST_F"}
_FLOAT_CONSUMERS = {"FADD", "FSUB", "FMUL", "FDIV", "FMOD", "FNEG", "FEQ", "FNE", "FGT", "FGE", "FLT", "FLE", "F2I", "F2V"}
_BOOL_CONSUMERS = {"JZ", "INOT"}
_INT_RESULT = {"IADD", "ISUB", "IMUL", "IDIV", "IMOD", "IAND", "IOR", "IXOR", "INEG", "INOT", "F2I", "IEQ", "INE", "IGT",
               "IGE", "ILT", "ILE", "FEQ", "FNE", "FGT", "FGE", "FLT", "FLE", "IS_BIT_SET", "STRINGHASH", "IADD_U8",
               "IMUL_U8", "IADD_S16", "IMUL_S16"}
_ADDR = {"LOCAL_U8", "LOCAL_U16", "STATIC_U8", "STATIC_U16", "STATIC_U24", "GLOBAL_U16", "GLOBAL_U24", "ARRAY_U8",
         "ARRAY_U16", "IOFFSET_U8", "IOFFSET_S16", "IOFFSET"}
# stack effect (pops, pushes) for the ops we do not model specially
_POPS = {
    "LOAD": 1, "STORE": 2, "STORE_REV": 1, "DROP": 1, "JZ": 1, "SWITCH": 1, "IEQ_JZ": 2, "INE_JZ": 2, "IGT_JZ": 2,
    "IGE_JZ": 2, "ILT_JZ": 2, "ILE_JZ": 2, "STRING": 1, "STRINGHASH": 1, "TEXT_LABEL_ASSIGN_STRING": 2,
    "TEXT_LABEL_ASSIGN_INT": 2, "TEXT_LABEL_APPEND_STRING": 2, "TEXT_LABEL_APPEND_INT": 2,
    "ARRAY_U8": 2, "ARRAY_U16": 2, "ARRAY_U8_LOAD": 2, "ARRAY_U16_LOAD": 2, "ARRAY_U8_STORE": 3, "ARRAY_U16_STORE": 3,
    "IOFFSET": 2, "IOFFSET_U8": 1, "IOFFSET_S16": 1, "IOFFSET_U8_LOAD": 1, "IOFFSET_S16_LOAD": 1,
    "IOFFSET_U8_STORE": 2, "IOFFSET_S16_STORE": 2, "LOCAL_U8_STORE": 1, "LOCAL_U16_STORE": 1, "STATIC_U8_STORE": 1,
    "STATIC_U16_STORE": 1, "STATIC_U24_STORE": 1, "GLOBAL_U16_STORE": 1, "GLOBAL_U24_STORE": 1,
}


@dataclass
class Profile:
    argc: int = 0
    retc: int = 0
    args: list[Counter] = field(default_factory=list)
    ret: Counter = field(default_factory=Counter)
    sites: int = 0

    def merge(self, o: "Profile") -> None:
        self.argc, self.retc = o.argc, o.retc
        while len(self.args) < len(o.args):
            self.args.append(Counter())
        for a, b in zip(self.args, o.args):
            a.update(b)
        self.ret.update(o.ret)
        self.sites += o.sites

    def to_json(self) -> dict:
        return {"argc": self.argc, "retc": self.retc, "args": [dict(c) for c in self.args], "ret": dict(self.ret),
                "sites": self.sites}

    @classmethod
    def from_json(cls, d: dict) -> "Profile":
        return cls(d["argc"], d["retc"], [Counter(c) for c in d["args"]], Counter(d["ret"]), d["sites"])


def profiles(prog: ScriptProgram, layout: Layout = CURRENT) -> dict[int, Profile]:
    """Per native hash, the kinds seen at its call sites in one program."""
    out: dict[int, Profile] = {}
    insns = list(sweep(prog.code, layout))
    targets: set[int] = set()
    for ins in insns:
        n = ins.name
        if n == "J" or n.endswith("JZ") or n == "CALL":
            targets.add(ins.args[0])
        elif n == "SWITCH":
            targets.update(t for _v, t in ins.args)
    stack: list[str] = []
    pending: tuple[Profile, int] | None = None  # (profile, retc) awaiting use of the result
    for k, ins in enumerate(insns):
        n = ins.name
        if ins.pc in targets or n == "ENTER":
            stack = []
        if pending is not None:
            prof, _r = pending
            if n in _FLOAT_CONSUMERS:
                prof.ret[FLT] += 1
            elif n in _BOOL_CONSUMERS:
                prof.ret["b"] += 1
            elif n in ("IEQ", "INE", "IEQ_JZ", "INE_JZ", "IGT_JZ", "ILT_JZ", "IGE_JZ", "ILE_JZ", "IADD", "ISUB", "IAND", "IOR"):
                prof.ret[INT] += 1
            pending = None
        if n == "NATIVE":
            argc, retc, idx = ins.args
            h = prog.natives[idx]
            prof = Profile(argc, retc, [Counter() for _ in range(argc)], Counter(), 1)
            got = stack[len(stack) - argc :] if argc <= len(stack) else [UNK] * (argc - len(stack)) + stack
            for i, kind in enumerate(got[-argc:] if argc else []):
                prof.args[i][kind] += 1
            if argc:
                del stack[max(0, len(stack) - argc) :]
            stack.extend([UNK] * retc)
            if retc == 1:
                pending = (prof, retc)
            out.setdefault(h, Profile(argc, retc, [Counter() for _ in range(argc)]))
            out[h].merge(prof)
            continue
        if n.startswith("PUSH_CONST_"):
            tail = n[11:]
            if tail == "F" or tail.startswith("F") and tail != "":
                stack.append(FLT)
            elif tail in ("U8_U8",):
                stack.extend([INT, INT])
            elif tail == "U8_U8_U8":
                stack.extend([INT, INT, INT])
            else:
                stack.append(INT)
            continue
        if n == "STRING":
            if stack:
                stack.pop()
            stack.append(STR)
            continue
        if n in _ADDR:
            pops = _POPS.get(n, 0)
            if pops:
                del stack[max(0, len(stack) - pops) :]
            stack.append(PTR)
            continue
        if n == "DUP":
            stack.append(stack[-1] if stack else UNK)
            continue
        if n in ("CALL", "CALLINDIRECT", "LOAD_N", "STORE_N", "LEAVE", "TEXT_LABEL_COPY", "CATCH", "THROW", "J"):
            stack = []  # unknown arity: give up on this block
            continue
        if n in ("VADD", "VSUB", "VMUL", "VDIV"):
            del stack[max(0, len(stack) - 6) :]
            stack.extend([FLT] * 3)
            continue
        if n == "VNEG":
            continue
        if n == "F2V":
            if stack:
                stack.pop()
            stack.extend([FLT] * 3)
            continue
        if n in _FLOAT_OPS or n in _INT_RESULT:
            binary = n not in ("FNEG", "I2F", "INEG", "INOT", "F2I", "STRINGHASH", "IADD_U8", "IMUL_U8", "IADD_S16", "IMUL_S16")
            pops = 2 if binary else 1
            del stack[max(0, len(stack) - pops) :]
            res = FLT if n in _FLOAT_OPS else INT
            stack.append(res)
            continue
        if n.endswith("_LOAD"):
            pops = _POPS.get(n, 0)
            if pops:
                del stack[max(0, len(stack) - pops) :]
            stack.append(UNK)
            continue
        pops = _POPS.get(n)
        if pops is not None:
            del stack[max(0, len(stack) - pops) :]
            continue
        # anything else: unknown effect
        stack = []
    return out


# -- nativedb side ------------------------------------------------------------


def param_kind(t: str) -> str:
    """nativedb type -> the kinds a call site may show for it."""
    t = t.strip()
    if t in ("const char*", "char*"):
        return "s"  # literal or text-label address
    if t.endswith("*"):
        return "p"
    if t == "float":
        return "f"
    if t == "Any":
        return "*"
    if t == "Vector3":
        return "v"
    return "i"


def expand_params(params: list[tuple[str, str]]) -> list[str]:
    out: list[str] = []
    for t, _n in params:
        k = param_kind(t)
        out.extend(["f", "f", "f"] if k == "v" else [k])
    return out


_OK = {
    "s": {STR, PTR},
    "p": {PTR, STR},
    "f": {FLT},
    "i": {INT},
}


def contradictions(prof: Profile, params: list[str], ret_type: str) -> tuple[int, int]:
    """(contradicting, typed) observations of a profile against declared types."""
    bad = total = 0
    for want, seen in zip(params, prof.args):
        for kind, n in seen.items():
            if kind == UNK:
                continue
            total += n
            if want != "*" and kind not in _OK[want]:
                bad += n
    r = ret_type.strip()
    for kind, n in prof.ret.items():
        total += n
        if kind == FLT and r not in ("float", "Any", "Vector3"):
            bad += n
        elif kind in ("b", INT) and r == "float":
            bad += n
    return bad, total


def compatible(prof: Profile, params: list[str], ret_type: str, tolerance: float = 0.1) -> bool:
    """Arity matches and at most ``tolerance`` of the typed observations
    contradict the declared types (the simulation is dataflow-free, so a
    little noise is expected)."""
    if len(params) != prof.argc:
        return False
    bad, total = contradictions(prof, params, ret_type)
    return bad <= tolerance * total


def evidence(prof: Profile) -> int:
    """How many typed observations a profile has (more = more trustworthy)."""
    n = sum(v for c in prof.args for k, v in c.items() if k != UNK)
    return n + sum(prof.ret.values())
