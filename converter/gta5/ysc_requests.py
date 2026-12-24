"""What a mission script can actually request, from data flow (``python -m gta5.ysc_requests armenian1``).

``ysc_assets`` lists every model hash a script pushes anywhere (armenian1: 119 vehicle models,
194 recordings), because shared library code (vehicle / weapon tables, shop and garage helpers)
is compiled into every mission. This narrows it to hashes that reach a *request*:

* request natives taking a model (REQUEST_MODEL, CREATE_PED / _VEHICLE / _OBJECT(_NO_OFFSET),
  CREATE_PED_INSIDE_VEHICLE, HAS_MODEL_LOADED, SET_MODEL_AS_NO_LONGER_NEEDED) and recording
  natives (REQUEST_VEHICLE_RECORDING, START_PLAYBACK_RECORDED_VEHICLE...);
* their model argument traced back through the straight-line code before the call to a constant,
  a static (then every constant stored into that static), a parameter of the enclosing
  function (then every constant pushed for that parameter at that function's call sites, one
  level up), a local the enclosing function stored a value into (each value stored), or the
  result of a script function (the constants that function returns: a model getter's
  ``SWITCH`` on its first parameter answers only the case of a constant argument, so
  franklin0's ``get_model(6)`` names one model and not its whole table);
* recordings: the recording number constants paired with the set's string.

It is static and may still include branches a playthrough does not take, but no table code.
Output: ``_tools/cache/ysc/requests_<script>.json`` (names via the strings dictionary).
"""

from __future__ import annotations

import argparse
import json
from collections import defaultdict

from .paths import cache_dir

MODEL_NATIVES = {"REQUEST_MODEL": 0, "HAS_MODEL_LOADED": 0, "SET_MODEL_AS_NO_LONGER_NEEDED": 0, "CREATE_PED": 1,
                 "CREATE_VEHICLE": 0, "CREATE_OBJECT": 0, "CREATE_OBJECT_NO_OFFSET": 0, "CREATE_PED_INSIDE_VEHICLE": 2}
RECORDING_NATIVES = {"REQUEST_VEHICLE_RECORDING": (0, 1), "HAS_VEHICLE_RECORDING_BEEN_LOADED": (0, 1),
                     "START_PLAYBACK_RECORDED_VEHICLE": (1, 2), "GET_TOTAL_DURATION_OF_VEHICLE_RECORDING": (0, 1),
                     "GET_POSITION_OF_VEHICLE_RECORDING_AT_TIME": (0, 2), "REMOVE_VEHICLE_RECORDING": (0, 1)}
LOOKBACK = 24


def _const(ins) -> int | None:
    n = ins.name
    if n.startswith("PUSH_CONST_") and n[11:].lstrip("M").isdigit():
        return -int(n[12:]) if n[11] == "M" else int(n[11:])
    if n in ("PUSH_CONST_U8", "PUSH_CONST_S16", "PUSH_CONST_U24", "PUSH_CONST_U32"):
        return ins.args[0]
    return None


def _pushes(ins) -> int:
    """Stack slots an instruction leaves (for walking back to an argument); None = unknown."""
    n = ins.name
    if n == "STRING":
        return 0  # replaces the string index pushed before it
    if _const(ins) is not None or n == "PUSH_CONST_F" or n.endswith("_LOAD") or n in ("LOCAL_U8", "STATIC_U16", "GLOBAL_U24", "GLOBAL_U16", "LOCAL_U16", "STATIC_U8"):
        return 1
    return 0


def analyse(prog, resolver) -> dict:
    from .ysc_ops import sweep

    ins = list(sweep(prog.code))
    funcs = []  # (start index, params)
    for k, i in enumerate(ins):
        if i.name == "ENTER":
            funcs.append((k, i.args[0]))
    func_of = {}
    fi = -1
    for k in range(len(ins)):
        if fi + 1 < len(funcs) and funcs[fi + 1][0] == k:
            fi += 1
        func_of[k] = fi
    static_consts: dict[int, set[int]] = defaultdict(set)
    for k, i in enumerate(ins):
        if i.name.startswith("STATIC_") and i.name.endswith("_STORE") and k > 0:
            c = _const(ins[k - 1])
            if c is not None:
                static_consts[i.args[0]].add(c & 0xFFFFFFFF)
    # strings kept in statics: STRING then STATIC_*_STORE n, or STRING, STATIC n, TEXT_LABEL_ASSIGN_STRING
    static_strings: dict[int, set[str]] = defaultdict(set)

    def _str_at(j: int) -> str | None:
        c = _const(ins[j - 1]) if j > 0 else None
        if c is None:
            return None
        try:
            return prog.string_at(c).decode("latin-1").lower()
        except Exception:  # noqa: BLE001
            return None
    for k, i in enumerate(ins):
        if i.name != "STRING" or k + 1 >= len(ins):
            continue
        nx = ins[k + 1]
        st = _str_at(k)
        if st is None:
            continue
        if nx.name.startswith("STATIC_") and nx.name.endswith("_STORE"):
            static_strings[nx.args[0]].add(st)
        elif nx.name.startswith("STATIC_") and k + 2 < len(ins) and ins[k + 2].name.startswith("TEXT_LABEL_ASSIGN_STRING"):
            static_strings[nx.args[0]].add(st)
    callers: dict[int, list[int]] = defaultdict(list)  # function start pc -> CALL indices
    start_pc = {ins[s].pc: n for n, (s, _p) in enumerate(funcs)}
    for k, i in enumerate(ins):
        if i.name == "CALL" and i.args and i.args[0] in start_pc:
            callers[start_pc[i.args[0]]].append(k)
    at_pc = {i.pc: k for k, i in enumerate(ins)}

    def func_range(f: int) -> range:
        return range(funcs[f][0], funcs[f + 1][0] if f + 1 < len(funcs) else len(ins))

    def returns(f: int) -> int:
        """How many values function f returns (its first LEAVE's count; 0 when it has none)."""
        for j in func_range(f):
            if ins[j].name == "LEAVE":
                return ins[j].args[1]
        return 0

    def arg_sources(k: int, argi: int, nargs: int) -> list:
        """Instruction producing argument argi of the call at k (args pushed in order). A script function's
        CALL or a NATIVE before it counts as the values it returns, consuming its own arguments."""
        need = nargs - argi  # walk back over this many pushed slots
        j = k - 1
        while j >= max(0, k - LOOKBACK):
            i = ins[j]
            if i.name == "CALL" and i.args and i.args[0] in start_pc:
                f = start_pc[i.args[0]]
                need -= returns(f)
                if need == 0:
                    return [(i, j)]
                if need < 0:
                    return []
                need += funcs[f][1]
                j -= 1
                continue
            if i.name == "NATIVE":
                need -= i.args[1]
                if need == 0:
                    return [(i, j)]  # a native's result: no constant (values_of answers nothing)
                if need < 0:
                    return []
                need += i.args[0]
                j -= 1
                continue
            p = _pushes(i)
            if p == 0 and i.name not in ("PUSH_CONST_F",):
                if i.name.startswith(("NATIVE", "CALL", "J", "LEAVE", "ENTER", "SWITCH")):
                    return []
                j -= 1
                continue
            need -= p
            if need == 0:
                return [(i, j)]
            j -= 1
        return []

    def returned(f: int, ck: int, depth: int) -> set[int]:
        """The constants function f returns when called at ck: every one-value LEAVE's value, or, when f starts
        with a SWITCH on its first parameter and the call passes a constant there, only that case's."""
        rng = func_range(f)
        leaves = [j for j in rng if ins[j].name == "LEAVE" and ins[j].args[1] == 1]
        s0 = rng.start
        if s0 + 2 < rng.stop and ins[s0 + 1].name in ("LOCAL_U8_LOAD", "LOCAL_U16_LOAD") and ins[s0 + 1].args[0] == 0 \
                and funcs[f][1] >= 1 and ins[s0 + 2].name == "SWITCH":
            consts = set()
            for src, _j in arg_sources(ck, 0, funcs[f][1]):
                c = _const(src)
                if c is not None:
                    consts.add(c & 0xFFFFFFFF)
            if len(consts) == 1:
                c = consts.pop()
                tgt = next((t for v, t in ins[s0 + 2].args if v & 0xFFFFFFFF == c), None)
                j = at_pc.get(tgt, s0 + 3) if tgt is not None else s0 + 3  # (no such case: the default after it)
                leaves = []
                while j < rng.stop and ins[j].name != "LEAVE" and not ins[j].name.startswith("J"):
                    j += 1
                if j < rng.stop and ins[j].name == "J":  # the default case's jump
                    j = at_pc.get(ins[j].args[0], rng.stop)
                    while j < rng.stop and ins[j].name != "LEAVE" and not ins[j].name.startswith("J"):
                        j += 1
                if j < rng.stop and ins[j].name == "LEAVE" and ins[j].args[1] == 1:
                    leaves = [j]
        out: set[int] = set()
        for j in leaves:
            for src, sj in arg_sources(j, 0, 1):
                if src.name in ("LOCAL_U8_LOAD", "LOCAL_U16_LOAD") and src.args[0] < funcs[f][1]:
                    for s2, j2 in arg_sources(ck, src.args[0], funcs[f][1]):  # a parameter passed through
                        out |= values_of(s2, j2, depth + 1)
                else:
                    out |= values_of(src, sj, depth + 1)
        return out

    def values_of(src, k: int, depth: int = 0) -> set[int]:
        out: set[int] = set()
        if depth > 3:
            return out
        c = _const(src)
        if c is not None:
            out.add(c & 0xFFFFFFFF)
        elif src.name.startswith("STATIC_") and src.name.endswith("_LOAD"):
            out |= static_consts.get(src.args[0], set())
        elif src.name == "CALL" and src.args and src.args[0] in start_pc:
            out |= returned(start_pc[src.args[0]], k, depth)
        elif src.name.startswith("LOCAL_") and src.name.endswith("_LOAD"):
            f = func_of.get(k, -1)
            if f >= 0 and src.args[0] < funcs[f][1]:  # a parameter of the enclosing function
                if depth < 1:
                    for ck in callers.get(f, []):
                        for s2, j2 in arg_sources(ck, src.args[0], funcs[f][1]):
                            out |= values_of(s2, j2, depth + 1)
            elif f >= 0:  # a local of the enclosing function: every value stored into it there
                for j in func_range(f):
                    if ins[j].name in ("LOCAL_U8_STORE", "LOCAL_U16_STORE") and ins[j].args[0] == src.args[0]:
                        for s2, j2 in arg_sources(j, 0, 1):
                            out |= values_of(s2, j2, depth + 1)
        return out

    def strings_of(src, j: int, k: int, depth: int = 0) -> set[str]:
        out: set[str] = set()
        if _const(src) is not None and j + 1 < len(ins) and ins[j + 1].name == "STRING":
            st = _str_at(j + 1)
            if st:
                out.add(st)
        elif src.name.startswith("STATIC_") and (src.name.endswith("_LOAD") or src.name in ("STATIC_U16", "STATIC_U8")):
            out |= static_strings.get(src.args[0], set())
        elif src.name.startswith("LOCAL_") and src.name.endswith("_LOAD") and depth < 1:
            f = func_of.get(k, -1)
            if f >= 0 and src.args[0] < funcs[f][1]:
                for ck in callers.get(f, []):
                    for s2, j2 in arg_sources(ck, src.args[0], funcs[f][1]):
                        out |= strings_of(s2, j2, ck, depth + 1)
        return out

    models: dict[str, set[int]] = defaultdict(set)
    recs: set[tuple[int, str]] = set()
    for k, i in enumerate(ins):
        if i.name != "NATIVE":
            continue
        nm = (resolver.name(prog.natives[i.args[2]]) or "").split("::")[-1]
        nargs = i.args[0]
        if nm in MODEL_NATIVES and MODEL_NATIVES[nm] < nargs:
            for s, j in arg_sources(k, MODEL_NATIVES[nm], nargs):
                models[nm] |= values_of(s, j)
        if nm in RECORDING_NATIVES:
            ni, si = RECORDING_NATIVES[nm]
            nums = set()
            for src, j in arg_sources(k, ni, nargs):
                nums |= values_of(src, j)
            sets: set[str] = set()
            for src, j in arg_sources(k, si, nargs):
                sets |= strings_of(src, j, k)
            for n in nums:
                for s in sets:
                    recs.add((n, s))
    return {"models": {k: sorted(v) for k, v in models.items()}, "recordings": sorted(recs)}


def main() -> None:
    from .ysc_install import story_scripts
    from .ysc_natives import NativeResolver
    from .ysc_strings import load as load_strings

    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("scripts", nargs="+")
    a = ap.parse_args()
    resolver = NativeResolver.load()
    strings = load_strings()
    for sname in a.scripts:
        prog = story_scripts()[sname.lower()].load()
        r = analyse(prog, resolver)
        allm = sorted({h for v in r["models"].values() for h in v})
        named = {f"0x{h:08X}": (strings.get(h) or [None])[0] for h in allm}
        out = {"models": named, "by_native": {k: [named[f"0x{h:08X}"] or f"0x{h:08X}" for h in v] for k, v in r["models"].items()},
               "recordings": [f"{s}{n:03d}" for n, s in r["recordings"]]}
        (cache_dir() / "ysc" / f"requests_{sname.lower()}.json").write_text(json.dumps(out, indent=1), encoding="utf-8")
        print(f"== {sname}: {len(named)} models, {len(out['recordings'])} recordings")
        for h, n in named.items():
            print(f"   {h} {n}")
        print("   recordings:", " ".join(out["recordings"]))


if __name__ == "__main__":
    main()
