"""Data-flow types of native arguments and results, for naming natives (``python -m gta5.ysc_flowtypes``).

ysc_types classifies what an argument is *made of* (a float constant, an address...). This module follows
where values *come from and go to*: per function, a stack simulation tags every value with its origin (a
native's result, a local / static / global slot and the field or array element path inside it, a script
function's parameter or return value, a constant), and records the flow edges (stored into, passed to,
returned, compared, used as a condition or in float arithmetic). Seeded with the declared types of the
natives already named (nativedb: Ped, Vehicle, Cam, Blip, a scaleform handle by its parameter name...),
the types spread over the slots, and every argument and the result of each unnamed native get a type
histogram ("argument 0 receives what GET_PLAYER_PED returned, slots CREATE_VEHICLE filled, ...").

Per program the slots are local; globals are shared across scripts and summed over all programs. Output
(``_tools/cache/ysc/flowtypes.json``, derived from game data, never committed): per unnamed native and
position, the label histogram, the known natives the labels came through, and constants / strings seen.

The matcher that turns these histograms into names is ``gta5.ysc_flowmatch``.
"""

from __future__ import annotations

import json
import os
import re
from collections import Counter, defaultdict
from concurrent.futures import ProcessPoolExecutor
from pathlib import Path

from .paths import cache_dir
from .ysc import parse_ysc
from .ysc_natives import NativeInfo
from .ysc_ops import CURRENT, call_entry, detect_layout, functions, sweep

# -- labels -------------------------------------------------------------------------------------------

ENTITY_KIDS = {"PED", "VEHICLE", "OBJECT"}
HANDLES = {"PED", "VEHICLE", "OBJECT", "ENTITY", "PLAYER", "CAM", "BLIP", "PICKUP", "INTERIOR", "FIRE", "SCALEFORM",
           "SYNCSCENE", "SOUNDID", "PTFX", "CHECKPOINT", "ROPE", "SEQUENCE", "PEDGROUP", "COVERPOINT", "DECAL",
           "ITEMSET", "SCENARIOBLOCK", "NAVBLOCK", "TRACKEDPOINT", "SCRHANDLE", "RENDERTARGET", "SHAPETEST",
           "TEXTUREID", "PATROLROUTE", "PERSCHAR"}
GENERIC = {"INT", "BOOL", "FLOAT", "STRING", "HASH", "PTR", "ANY", "VOID"}

_TYPE_LABEL = {"Ped": "PED", "Vehicle": "VEHICLE", "Object": "OBJECT", "Entity": "ENTITY", "Player": "PLAYER",
               "Cam": "CAM", "Blip": "BLIP", "Pickup": "PICKUP", "Interior": "INTERIOR", "FireId": "FIRE",
               "ScrHandle": "SCRHANDLE", "BOOL": "BOOL", "int": "INT", "float": "FLOAT", "const char*": "STRING",
               "char*": "STRING", "Hash": "HASH", "Any": "ANY", "void": "VOID"}

# int / Any / ScrHandle parameters whose name says which handle they are
_NAME_HANDLE: list[tuple[str, str]] = [
    (r"scaleform", "SCALEFORM"), (r"(sync)?scene_?id|^scene$|syncscene", "SYNCSCENE"), (r"sound_?id", "SOUNDID"),
    (r"ptfx|fxhandle|particle", "PTFX"), (r"checkpoint", "CHECKPOINT"), (r"^rope", "ROPE"),
    (r"(task)?sequence|taskseq", "SEQUENCE"), (r"cover_?point", "COVERPOINT"), (r"decal", "DECAL"),
    (r"itemset", "ITEMSET"), (r"render_?target|rendertarget", "RENDERTARGET"), (r"shape_?test", "SHAPETEST"),
    (r"^(ped)?group(_?id|handle)?$", "PEDGROUP"), (r"^cam(era)?(handle)?$", "CAM"), (r"^blip", "BLIP"),
    (r"^ped(handle)?$", "PED"), (r"^veh(icle)?(handle)?$", "VEHICLE"), (r"^entity(handle)?$", "ENTITY"),
    (r"^(object|obj)(handle)?$", "OBJECT"), (r"^player(id|index)?$", "PLAYER"), (r"^interior(id)?$", "INTERIOR"),
    (r"^pickup(id)?$", "PICKUP"), (r"tracked_?point|trackedpoint", "TRACKEDPOINT"),
    (r"scenario_?blocking|blocking_?area_?index", "SCENARIOBLOCK"), (r"txdid|texture_?id|textureid", "TEXTUREID"),
]
# names of natives whose int / ScrHandle / Any result is a handle
_RET_HANDLE: list[tuple[str, str]] = [
    (r"^REQUEST_(SCALEFORM_MOVIE|SC_LEADERBOARD|.*SCALEFORM)", "SCALEFORM"), (r"^CREATE_SYNCHRONIZED_SCENE", "SYNCSCENE"),
    (r"^GET_SOUND_ID$", "SOUNDID"), (r"PARTICLE_FX_LOOPED", "PTFX"), (r"^CREATE_CHECKPOINT", "CHECKPOINT"),
    (r"^ADD_ROPE$", "ROPE"), (r"^CREATE_GROUP$", "PEDGROUP"), (r"^ADD_COVER_POINT$", "COVERPOINT"),
    (r"^ADD_(PETROL_)?DECAL$", "DECAL"), (r"^CREATE_ITEMSET$", "ITEMSET"),
    (r"^ADD_SCENARIO_BLOCKING_AREA$", "SCENARIOBLOCK"), (r"^ADD_NAVMESH_BLOCKING_OBJECT$", "NAVBLOCK"),
    (r"^CREATE_TRACKED_POINT$", "TRACKEDPOINT"), (r"^GET_NAMED_RENDERTARGET_RENDER_ID$", "RENDERTARGET"),
    (r"^START_(EXPENSIVE_)?SHAPE_TEST|^START_SHAPE_TEST", "SHAPETEST"), (r"^CREATE_CAM", "CAM"),
    (r"^GET_RENDERING_CAM$", "CAM"), (r"^ADD_BLIP_FOR", "BLIP"), (r"^CREATE_PICKUP", "PICKUP"),
    (r"^GET_PED_GROUP_INDEX$|^GET_PLAYER_GROUP$", "PEDGROUP"),
]


def param_label(t: str, name: str) -> str:
    """nativedb parameter (type, name) -> label (a pointer becomes ``PTR:<pointee>``)."""
    t = t.strip()
    if t.endswith("*") and t not in ("const char*", "char*"):
        inner = param_label(t[:-1].strip(), name)
        return "PTR:" + inner
    lab = _TYPE_LABEL.get(t, "ANY")
    if lab in ("INT", "ANY", "SCRHANDLE"):
        n = name.lower().lstrip("_")
        for pat, h in _NAME_HANDLE:
            if re.search(pat, n):
                return h
    return lab


def return_label(info: NativeInfo) -> str:
    lab = param_label(info.return_type, "")
    if lab in ("INT", "ANY", "SCRHANDLE"):
        for pat, h in _RET_HANDLE:
            if re.search(pat, info.name):
                return h
    return lab


def slot_labels(info: NativeInfo) -> list[str]:
    """One label per argument slot (a Vector3 is three FLOAT slots)."""
    out: list[str] = []
    for t, n in info.params:
        if t.strip() == "Vector3":
            out.extend(["FLOAT"] * 3)
        else:
            out.append(param_label(t, n))
    return out


def ret_labels(info: NativeInfo) -> list[str]:
    r = info.return_type.strip()
    if r == "void":
        return []
    if r == "Vector3":
        return ["FLOAT"] * 3
    return [return_label(info)]


# -- extraction (one program) ---------------------------------------------------------------------------

_KNOWN: dict[int, tuple[list[str], list[str]]] = {}
_UNKNOWN_ONLY = True
_INT_BIN = {"IADD", "ISUB", "IMUL", "IDIV", "IMOD", "IAND", "IOR", "IXOR"}
_ICMP = {"IEQ", "INE", "IGT", "IGE", "ILT", "ILE"}
_FBIN = {"FADD", "FSUB", "FMUL", "FDIV", "FMOD"}
_FCMP = {"FEQ", "FNE", "FGT", "FGE", "FLT", "FLE"}
_CMPJ = {"IEQ_JZ", "INE_JZ", "IGT_JZ", "IGE_JZ", "ILT_JZ", "ILE_JZ"}


def _init(known: dict[int, tuple[list[str], list[str]]]) -> None:
    global _KNOWN
    _KNOWN = known


def _const(v: int) -> str:
    return "K0" if v == 0 else "K1" if v == 1 else "KM1" if v == -1 else "KI"


class _Prog:
    """Flow edges of one program. Nodes: ('l', fn, idx, path) locals, ('s', idx, path) statics, ('g', idx, path)
    globals, ('fa', fn, i) / ('fr', fn, j) script function parameters / results, ('na', h, pos) / ('nr', h, j)
    native argument / result slots, ('L', label) fixed labels."""

    def __init__(self) -> None:
        self.edges: Counter = Counter()  # (a, b) undirected, a < b not enforced (we add both ways at use)
        self.consts: dict[tuple[int, int], Counter] = defaultdict(Counter)  # unknown native arg -> constants
        self.strings: dict[tuple[int, int], Counter] = defaultdict(Counter)
        self.sites: Counter = Counter()

    def edge(self, v, node) -> None:
        if v is None or node is None:
            return
        k = v[0]
        if k == "c":
            v = ("L", _const(v[1]))
        elif k == "x":
            v = ("L", v[1])
        elif k == "S":
            v = ("L", "STRING")
        elif k == "A":
            v = ("L", "PTR")
        self.edges[(v, node)] += 1


def _extract(path: str) -> dict:
    name = Path(path).stem.rsplit("_", 2)[0]
    try:
        prog = parse_ysc(Path(path).read_bytes(), name)
    except Exception:  # noqa: BLE001
        return {}
    if detect_layout(prog) is not CURRENT:
        return {}
    return extract_program(prog, name)


def extract_program(prog, name: str) -> dict:
    """The per-program readout (see ``_propagate``) of one parsed program, with the module's known table."""
    code = prog.code
    insns = list(sweep(code))
    fns = functions(code)
    fn_ret: dict[int, int] = {}
    cur = None
    for ins in insns:
        n = ins.name
        if n == "ENTER":
            cur = ins.pc
        elif n == "LEAVE" and cur is not None and cur not in fn_ret:
            fn_ret[cur] = ins.args[1]
    fn_argc = {f.start: f.argc for f in fns}
    targets: set[int] = set()
    for ins in insns:
        n = ins.name
        if n == "J" or n.endswith("JZ"):
            targets.add(ins.args[0])
        elif n == "SWITCH":
            targets.update(t for _v, t in ins.args)
    entry_cache: dict[int, int] = {}
    P = _Prog()
    st: list = []
    fn = -1
    argc_here = 0

    def local(i: int, path: tuple = ()):
        if not path and i < argc_here:
            return ("fa", fn, i)
        return ("l", fn, i, path)

    def pop():
        return st.pop() if st else None

    def popn(k: int) -> list:
        if k <= 0:
            return []
        got = st[len(st) - k:] if len(st) >= k else [None] * (k - len(st)) + st[:]
        del st[max(0, len(st) - k):]
        return got

    def addr_of(a, path_add: tuple):
        if a is None or a[0] in ("c", "x", "S", "nr", "fr"):
            return None
        if a[0] != "A":  # a pointer held in a slot (a struct passed by address): its fields, per function
            return ("A", ("d", fn, a, path_add))
        node = a[1]
        return ("A", node[:-1] + (node[-1] + path_add,))

    def use(v, label: str) -> None:
        if v is not None and v[0] not in ("c", "x", "S", "A"):
            P.edges[(v, ("L", "U:" + label))] += 1

    for ins in insns:
        n = ins.name
        a = ins.args
        if ins.pc in targets:
            st = []
        if n == "ENTER":
            st = []
            fn = ins.pc
            argc_here = a[0]
            continue
        if n.startswith("PUSH_CONST_"):
            tail = n[11:]
            if tail == "M1":
                st.append(("c", -1))
            elif tail.isdigit():
                st.append(("c", int(tail)))
            elif tail in ("U8", "S16", "U24"):
                st.append(("c", a[0]))
            elif tail == "U32":
                v = a[0]
                st.append(("c", v - (1 << 32) if v >= 1 << 31 else v))
            elif tail in ("U8_U8", "U8_U8_U8"):
                st.extend(("c", x) for x in a)
            else:  # F, F0..F7, FM1
                st.append(("x", "FLOAT"))
            continue
        if n == "STRING":
            v = pop()
            if v is not None and v[0] == "c":
                try:
                    st.append(("S", prog.string_at(v[1]).decode("latin-1")))
                    continue
                except Exception:  # noqa: BLE001
                    pass
            st.append(("x", "STRING"))
            continue
        if n == "NATIVE":
            argc, retc, idx = a
            h = prog.natives[idx]
            args = popn(argc)
            kn = _KNOWN.get(h)
            P.sites[h] += 1
            for pos, v in enumerate(args):
                node = ("na", h, pos)
                if v is None:
                    continue
                if kn is None:
                    if v[0] == "c":
                        P.consts[(h, pos)][v[1]] += 1
                    elif v[0] == "S":
                        P.strings[(h, pos)][v[1]] += 1
                if v[0] == "A" and kn is not None and pos < len(kn[0]) and kn[0][pos].startswith("PTR:"):
                    P.edges[(v[1], ("L", kn[0][pos][4:]))] += 1  # what the pointer points to
                    continue
                if v[0] == "A" and kn is None:
                    P.edges[(v[1], ("pa", h, pos))] += 1  # pointee of an unknown native's pointer argument
                P.edge(v, node)
            st.extend(("nr", h, j) for j in range(retc))
            continue
        if n == "CALL":
            t = a[0]
            e = entry_cache.get(t)
            if e is None:
                e = entry_cache[t] = call_entry(code, t)
            if e < 0 or e not in fn_argc:
                st = []
                continue
            for i, v in enumerate(popn(fn_argc[e])):
                P.edge(v, ("fa", e, i))
            st.extend(("fr", e, j) for j in range(fn_ret.get(e, 0)))
            continue
        if n == "LEAVE":
            if a[1] == 1 and st:
                P.edge(st[-1], ("fr", fn, 0))
            st = []
            continue
        if n.startswith(("LOCAL_", "STATIC_", "GLOBAL_")):
            sp = n.split("_")[0]
            i = a[0]
            node = local(i) if sp == "LOCAL" else ("s", i, ()) if sp == "STATIC" else ("g", i, ())
            if n.endswith("_LOAD"):
                st.append(node)
            elif n.endswith("_STORE"):
                P.edge(pop(), node)
            else:
                base = ("l", fn, i, ()) if sp == "LOCAL" else node
                st.append(("A", base))
            continue
        if n.startswith("ARRAY_"):
            p = pop()
            pop()
            ad = addr_of(p, ("[]",))
            if n.endswith("_LOAD"):
                st.append(ad[1] if ad else None)
            elif n.endswith("_STORE"):
                v = pop()
                if ad:
                    P.edge(v, ad[1])
            else:
                st.append(ad)
            continue
        if n.startswith("IOFFSET_"):
            p = pop()
            ad = addr_of(p, (a[0],))
            if n.endswith("_LOAD"):
                st.append(ad[1] if ad else None)
            elif n.endswith("_STORE"):
                v = pop()
                if ad:
                    P.edge(v, ad[1])
            else:
                st.append(ad)
            continue
        if n == "IOFFSET":
            pop()
            pop()
            st.append(None)
            continue
        if n == "LOAD":
            p = pop()
            st.append(p[1] if p is not None and p[0] == "A" else None)
            continue
        if n == "STORE":
            p = pop()
            v = pop()
            if p is not None and p[0] == "A":
                P.edge(v, p[1])
            continue
        if n == "STORE_REV":
            v = pop()
            p = st[-1] if st else None
            if p is not None and p[0] == "A":
                P.edge(v, p[1])
            continue
        if n == "DUP":
            st.append(st[-1] if st else None)
            continue
        if n == "DROP":
            pop()
            continue
        if n in ("JZ", "INOT"):
            use(pop(), "BOOL")
            if n == "INOT":
                st.append(("x", "BOOL"))
            continue
        if n in _CMPJ:
            use(pop(), "INT")
            use(pop(), "INT")
            continue
        if n == "SWITCH":
            use(pop(), "INT")
            continue
        if n in _ICMP or n in _INT_BIN:
            use(pop(), "INT")
            use(pop(), "INT")
            st.append(("x", "BOOL" if n in _ICMP else "INT"))
            continue
        if n in ("INEG", "IADD_U8", "IMUL_U8", "IADD_S16", "IMUL_S16"):
            use(pop(), "INT")
            st.append(("x", "INT"))
            continue
        if n in _FBIN or n in _FCMP:
            use(pop(), "FLOAT")
            use(pop(), "FLOAT")
            st.append(("x", "BOOL" if n in _FCMP else "FLOAT"))
            continue
        if n == "FNEG":
            use(pop(), "FLOAT")
            st.append(("x", "FLOAT"))
            continue
        if n == "I2F":
            use(pop(), "INT")
            st.append(("x", "FLOAT"))
            continue
        if n == "F2I":
            use(pop(), "FLOAT")
            st.append(("x", "INT"))
            continue
        if n == "F2V":
            use(pop(), "FLOAT")
            st.extend([("x", "FLOAT")] * 3)
            continue
        if n in ("VADD", "VSUB", "VMUL", "VDIV"):
            for v in popn(6):
                use(v, "FLOAT")
            st.extend([("x", "FLOAT")] * 3)
            continue
        if n == "VNEG":
            for v in popn(3):
                use(v, "FLOAT")
            st.extend([("x", "FLOAT")] * 3)
            continue
        if n == "IS_BIT_SET":
            pop()
            use(pop(), "INT")
            st.append(("x", "BOOL"))
            continue
        if n == "STRINGHASH":
            pop()
            st.append(("x", "INT"))
            continue
        if n == "NOP":
            continue
        st = []  # LOAD_N / STORE_N / TEXT_LABEL_* / CALLINDIRECT / J / CATCH / THROW: give up on the block
    return _propagate(name, P)


# -- propagation (one program) ---------------------------------------------------------------------------

def _is_slot(node) -> bool:
    return node[0] in ("l", "s", "g", "fa", "fr", "d")


def _propagate(name: str, P: _Prog) -> dict:
    """Spreads seed labels over the program's slots (two hops) and reads out every unknown native's argument
    and result slots. Globals are reported with their local evidence and their links to unknown natives so
    the totals over all programs can be added in the parent."""
    adj: dict = defaultdict(Counter)
    for (v, node), c in P.edges.items():
        adj[v][node] += c
        adj[node][v] += c

    def seed(node):
        k = node[0]
        if k == "L":
            return {node[1]: 1.0}, None
        if k == "na":
            kn = _KNOWN.get(node[1])
            if kn is not None:
                labs = kn[0]
                return ({labs[node[2]]: 1.0} if node[2] < len(labs) else {"ANY": 1.0}), node[1]
        if k == "nr":
            kn = _KNOWN.get(node[1])
            if kn is not None:
                labs = kn[1]
                return ({labs[node[2]]: 1.0} if node[2] < len(labs) else {"ANY": 1.0}), node[1]
        return None, None

    seeds: dict = {}
    for node in adj:
        s = seed(node)
        if s[0] is not None:
            seeds[node] = s
    # hop 1: slots from their seeded neighbours (a label that only says "used as an int" is weak)
    d1: dict = {}
    via1: dict = {}
    for node, nb in adj.items():
        if not _is_slot(node):
            continue
        acc: Counter = Counter()
        via: Counter = Counter()
        for m, c in nb.items():
            s = seeds.get(m)
            if s is None:
                continue
            w = min(c, 8)
            for lab, x in s[0].items():
                acc[lab] += w * x
            if s[1] is not None:
                via[s[1]] += w
        if acc:
            d1[node] = acc
            via1[node] = via
    # hop 2: slot <- slot copies (half weight, normalised)
    d2: dict = {}
    for node in set(d1) | {n for n in adj if _is_slot(n)}:
        acc = Counter(d1.get(node, {}))
        for m, c in adj[node].items():
            if m in d1 and _is_slot(m) and m != node:
                tot = sum(d1[m].values())
                for lab, x in d1[m].items():
                    acc[lab] += 0.5 * min(c, 4) * x / tot
        if acc:
            d2[node] = acc
    out_nat: dict = {}

    def readout(key, node) -> None:
        acc: Counter = Counter()
        via: Counter = Counter()
        for m, c in adj[node].items():
            w = min(c, 8)
            s = seeds.get(m)
            if s is not None:
                for lab, x in s[0].items():
                    acc[lab] += c * x
                if s[1] is not None:
                    via[s[1]] += c
                continue
            if m in d2 and m[0] != "g":
                tot = sum(d2[m].values())
                for lab, x in d2[m].items():
                    acc[lab] += w * x / tot
                for vh, vc in via1.get(m, {}).items():
                    via[vh] += vc
        if acc or via:
            out_nat[key] = {"labels": acc, "via": via}

    globals_out: dict = {}
    links: dict = defaultdict(Counter)
    for node in adj:
        k = node[0]
        if k in ("na", "nr", "pa") and node[1] not in _KNOWN:
            readout(f"{k}:{node[1]:016X}:{node[2]}", node)
            for m, c in adj[node].items():
                if m[0] == "g":
                    links[repr(m)][f"{k}:{node[1]:016X}:{node[2]}"] += c
        elif k == "g" and node in d1:
            globals_out[repr(node)] = {"labels": d1[node], "via": via1[node]}
    return {
        "script": name,
        "nat": {k: {"labels": dict(v["labels"]), "via": {f"{h:016X}": c for h, c in v["via"].most_common(5)}}
                for k, v in out_nat.items()},
        "globals": {k: {"labels": dict(v["labels"]), "via": {f"{h:016X}": c for h, c in v["via"].most_common(5)}}
                    for k, v in globals_out.items()},
        "links": {k: dict(v) for k, v in links.items() if k in globals_out},
        "consts": {f"{h:016X}:{p}": dict(c.most_common(12)) for (h, p), c in P.consts.items()},
        "strings": {f"{h:016X}:{p}": dict(c.most_common(8)) for (h, p), c in P.strings.items()},
        "sites": {f"{h:016X}": c for h, c in P.sites.items() if h not in _KNOWN},
    }


# -- driver ----------------------------------------------------------------------------------------------

def flowtypes_path() -> Path:
    return cache_dir() / "ysc" / "flowtypes.json"


def build(known: dict[int, tuple[list[str], list[str]]], files: list[str] | None = None,
          jobs: int | None = None) -> dict:
    """Runs the extraction over every script and sums the per-program readouts (known: hash -> (argument
    slot labels, result slot labels) of the natives treated as named)."""
    if files is None:
        files = sorted(str(p) for p in (cache_dir() / "ysc" / "raw").glob("*.ysc"))
    nat: dict = defaultdict(lambda: {"labels": Counter(), "via": Counter(), "scripts": 0})
    glob_lab: dict = defaultdict(Counter)
    glob_via: dict = defaultdict(Counter)
    links: dict = defaultdict(Counter)
    consts: dict = defaultdict(Counter)
    strings: dict = defaultdict(Counter)
    sites: Counter = Counter()
    scripts: dict = defaultdict(Counter)
    jobs = jobs or max(1, (os.cpu_count() or 2) - 1)
    with ProcessPoolExecutor(jobs, initializer=_init, initargs=(known,)) as ex:
        for res in ex.map(_extract, files, chunksize=2):
            if not res:
                continue
            for k, v in res["nat"].items():
                e = nat[k]
                e["labels"].update(v["labels"])
                e["via"].update(v["via"])
                e["scripts"] += 1
            for k, v in res["globals"].items():
                glob_lab[k].update(v["labels"])
                glob_via[k].update(v["via"])
            for k, v in res["links"].items():
                links[k].update(v)
            for k, v in res["consts"].items():
                consts[k].update(v)
            for k, v in res["strings"].items():
                strings[k].update(v)
            sites.update(res["sites"])
            for h, c in res["sites"].items():
                scripts[h][res["script"]] += c
    # globals: their labels summed over all programs reach the unknown natives they are linked to
    for g, targets in links.items():
        lab = glob_lab.get(g)
        if not lab:
            continue
        tot = sum(lab.values())
        for key, c in targets.items():
            w = min(c, 8)
            e = nat[key]
            for l, x in lab.items():
                e["labels"][l] += w * x / tot
            for vh, vc in glob_via[g].most_common(3):
                e["via"][vh] += vc
    return {
        "nat": {k: {"labels": {l: round(x, 2) for l, x in v["labels"].most_common()},
                    "via": dict(v["via"].most_common(6)), "scripts": v["scripts"]} for k, v in nat.items()},
        "consts": {k: dict(v.most_common(16)) for k, v in consts.items()},
        "strings": {k: dict(v.most_common(10)) for k, v in strings.items()},
        "sites": dict(sites),
        "scripts": {h: dict(c.most_common(6)) | {"_n": len(c)} for h, c in scripts.items()},
    }


def known_table(names: dict[int, NativeInfo]) -> dict[int, tuple[list[str], list[str]]]:
    return {h: (slot_labels(i), ret_labels(i)) for h, i in names.items()}


def main() -> None:
    from .ysc_natives import NativeResolver

    r = NativeResolver.load()
    named = {h: n.info for h, n in r.table.items() if n.info is not None}
    out = build(known_table(named))
    flowtypes_path().write_text(json.dumps(out), encoding="utf-8")
    print(f"flow types for {len(out['sites'])} unnamed natives -> {flowtypes_path()}")


if __name__ == "__main__":
    main()
