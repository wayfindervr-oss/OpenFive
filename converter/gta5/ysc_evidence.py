"""Per-native call-site evidence across every script (``python -m gta5.ysc_evidence``).

For each native hash, aggregated over all call sites of all programs:

* ``consts[pos]``: integer constants pushed for that argument (joaat hashes
  among them can be read with ysc_strings), ``strings[pos]``: string literals;
* ``globals_in[pos]``: global indices loaded straight into that argument;
* ``result_globals``: globals the result is stored into right away (the real
  game exposes globals to ScriptHookV, so these results are observable there);
* ``sites``, ``scripts``, ``sig`` (argc, retc).

Feeds the naming work (ysc_infer) and the in-game probe list. Output:
``_tools/cache/ysc/evidence.json`` (derived from game data, never committed).
"""

from __future__ import annotations

import json
import os
from collections import Counter, defaultdict
from concurrent.futures import ProcessPoolExecutor
from pathlib import Path

from .paths import cache_dir
from .ysc import parse_ysc
from .ysc_ops import CURRENT, detect_layout, sweep

_STORE_GLOBAL = {"GLOBAL_U16_STORE", "GLOBAL_U24_STORE"}
_LOAD_GLOBAL = {"GLOBAL_U16_LOAD", "GLOBAL_U24_LOAD"}
_PUSH_IMM = ("PUSH_CONST_U8", "PUSH_CONST_S16", "PUSH_CONST_U24", "PUSH_CONST_U32")
TOP = 40


def evidence_path() -> Path:
    return cache_dir() / "ysc" / "evidence.json"


def _program(path: str) -> dict:
    name = Path(path).name.split("_")[0]
    prog = parse_ysc(Path(path).read_bytes(), name)
    if detect_layout(prog) is not CURRENT:
        return {}
    out: dict = {}
    targets: set[int] = set()
    insns = list(sweep(prog.code))
    for ins in insns:
        n = ins.name
        if n == "J" or n.endswith("JZ") or n == "CALL":
            targets.add(ins.args[0])
        elif n == "SWITCH":
            targets.update(t for _v, t in ins.args)
    stack: list = []
    for k, ins in enumerate(insns):
        n = ins.name
        if ins.pc in targets or n == "ENTER":
            stack = []
        if n.startswith("PUSH_CONST_") and n[11:].isdigit():
            stack.append(("c", int(n[11:])))
            continue
        if n == "PUSH_CONST_M1":
            stack.append(("c", -1))
            continue
        if n in _PUSH_IMM:
            v = ins.args[0]
            if n == "PUSH_CONST_U32" and v >= 1 << 31:
                v -= 1 << 32
            stack.append(("c", v))
            continue
        if n == "STRING":
            top = stack.pop() if stack else None
            if top and top[0] == "c":
                try:
                    stack.append(("s", prog.string_at(top[1]).decode("latin-1")))
                    continue
                except Exception:  # noqa: BLE001
                    pass
            stack.append(("?",))
            continue
        if n in _LOAD_GLOBAL:
            stack.append(("g", ins.args[0]))
            continue
        if n == "NATIVE":
            argc, retc, idx = ins.args
            h = f"{prog.natives[idx]:016X}"
            e = out.setdefault(h, {"sig": [argc, retc], "sites": 0, "consts": [Counter() for _ in range(argc)],
                                   "strings": [Counter() for _ in range(argc)],
                                   "globals_in": [Counter() for _ in range(argc)], "result_globals": Counter()})
            e["sites"] += 1
            args = stack[-argc:] if argc and len(stack) >= argc else [("?",)] * argc
            for pos, a in enumerate(args):
                if a[0] == "c":
                    e["consts"][pos][a[1]] += 1
                elif a[0] == "s":
                    e["strings"][pos][a[1]] += 1
                elif a[0] == "g":
                    e["globals_in"][pos][a[1]] += 1
            if argc:
                del stack[max(0, len(stack) - argc):]
            if retc == 1 and k + 1 < len(insns) and insns[k + 1].name in _STORE_GLOBAL:
                e["result_globals"][insns[k + 1].args[0]] += 1
            stack.extend([("?",)] * retc)
            continue
        if n in ("DROP",) and stack:
            stack.pop()
            continue
        stack = []  # anything else: give up on the block (dataflow-free)
    for e in out.values():
        for key in ("consts", "strings", "globals_in"):
            e[key] = [dict(c) for c in e[key]]
        e["result_globals"] = dict(e["result_globals"])
        e["script"] = name
    return out


def build() -> dict[str, dict]:
    raw = cache_dir() / "ysc" / "raw"
    files = sorted(str(p) for p in raw.glob("*.ysc"))
    agg: dict[str, dict] = {}
    with ProcessPoolExecutor(max(1, (os.cpu_count() or 2) - 1)) as ex:
        for res in ex.map(_program, files, chunksize=4):
            for h, e in res.items():
                a = agg.get(h)
                if a is None:
                    a = agg[h] = {"sig": e["sig"], "sites": 0, "scripts": Counter(),
                                  "consts": [Counter() for _ in e["consts"]], "strings": [Counter() for _ in e["strings"]],
                                  "globals_in": [Counter() for _ in e["globals_in"]], "result_globals": Counter()}
                a["sites"] += e["sites"]
                a["scripts"][e["script"]] += e["sites"]
                for key in ("consts", "strings", "globals_in"):
                    for pos, c in enumerate(e[key][: len(a[key])]):
                        a[key][pos].update(c)
                a["result_globals"].update(e["result_globals"])
    out = {}
    for h, a in agg.items():
        out[h] = {
            "sig": a["sig"], "sites": a["sites"], "scripts": dict(a["scripts"].most_common(TOP)), "nscripts": len(a["scripts"]),
            "consts": [dict(Counter(c).most_common(TOP)) for c in a["consts"]],
            "strings": [dict(Counter(c).most_common(TOP)) for c in a["strings"]],
            "globals_in": [dict(Counter(c).most_common(10)) for c in a["globals_in"]],
            "result_globals": dict(Counter(a["result_globals"]).most_common(10)),
        }
    return out


def load() -> dict[str, dict]:
    return json.loads(evidence_path().read_text(encoding="utf-8"))


def main() -> None:
    ev = build()
    evidence_path().write_text(json.dumps(ev), encoding="utf-8")
    print(f"evidence for {len(ev)} natives -> {evidence_path()}")


if __name__ == "__main__":
    main()
