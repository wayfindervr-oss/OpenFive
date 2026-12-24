"""Consistency audit of derived native names (``python -m gta5.ysc_audit``).

Names that come from alignment or inference (sources program / aligned / skeleton / inferred) are
checked against how the story scripts actually use each native, per call site:

* handle kinds: an argument loaded from a slot (static / global / local) that the same function
  guards with a kind check (DOES_CAM_EXIST, DOES_ENTITY_EXIST, DOES_BLIP_EXIST, IS_PED_INJURED,
  IS_VEHICLE_DRIVEABLE, DOES_PARTICLE_FX_LOOPED_EXIST, ...) must fit the nativedb parameter type at
  that position (a Cam parameter fed an entity is a mismatch);
* the result: a handle result stored to a static that is later guarded by a kind check must fit the
  return type; a BOOL used in float arithmetic, or a float used as a bare condition, is a mismatch;
* the counts (argument and result slots) against nativedb;
* the namespaces of the named natives around the call (weak, reported only).

Writes ``_tools/cache/ysc/audit.json`` (ranked suspects with evidence) and prints the ranking.
Pinned and direct names are not audited (pins carry their own evidence).
"""

from __future__ import annotations

import argparse
import json
from collections import Counter, defaultdict
from dataclasses import dataclass, field

from .paths import cache_dir
from .ysc_install import story_scripts
from .ysc_natives import NativeResolver
from .ysc_ops import sweep

AUDITED = ("program", "aligned", "skeleton", "inferred")

# kind checks: native name -> the kind of its first argument
GUARDS = {
    "DOES_ENTITY_EXIST": "entity", "IS_ENTITY_DEAD": "entity", "IS_PED_INJURED": "ped", "IS_PED_DEAD_OR_DYING": "ped",
    "IS_VEHICLE_DRIVEABLE": "vehicle", "DOES_CAM_EXIST": "cam", "IS_CAM_ACTIVE": "cam", "IS_CAM_RENDERING": "cam",
    "DOES_BLIP_EXIST": "blip", "DOES_PARTICLE_FX_LOOPED_EXIST": "ptfx", "DOES_PICKUP_EXIST": "pickup",
    "DOES_PICKUP_OBJECT_EXIST": "object", "IS_ENTITY_A_PED": "entity", "IS_ENTITY_A_VEHICLE": "entity",
    "IS_ENTITY_AN_OBJECT": "entity", "DOES_ROPE_EXIST": "rope", "IS_VALID_INTERIOR": "interior",
    "IS_INTERIOR_READY": "interior", "DOES_SCRIPTED_COVER_POINT_EXIST_AT_COORDS": None,
}
ENTITY_KINDS = {"entity", "ped", "vehicle", "object"}
# nativedb parameter / return type -> kind (types not listed are not checked)
TYPE_KIND = {"Entity": "entity", "Ped": "ped", "Vehicle": "vehicle", "Object": "object", "Cam": "cam", "Blip": "blip",
             "Pickup": "pickup", "Interior": "interior"}
TYPE_KIND.update({k + "*": v for k, v in list(TYPE_KIND.items())})  # DELETE_OBJECT(Object*), REMOVE_BLIP(Blip*)
COND_NEXT = {"JZ", "INOT", "IAND", "IOR"}
FLOAT_NEXT = {"FADD", "FSUB", "FMUL", "FDIV", "FLT", "FGT", "FLE", "FGE", "FEQ", "FNE", "FMOD", "FNEG", "F2I", "F2V"}
SLOT_LOADS = ("STATIC_U8_LOAD", "STATIC_U16_LOAD", "STATIC_U24_LOAD", "GLOBAL_U16_LOAD", "GLOBAL_U24_LOAD",
              "LOCAL_U8_LOAD", "LOCAL_U16_LOAD")
SLOT_STORES = {"STATIC_U8_STORE": "STATIC", "STATIC_U16_STORE": "STATIC", "STATIC_U24_STORE": "STATIC",
               "GLOBAL_U16_STORE": "GLOBAL", "GLOBAL_U24_STORE": "GLOBAL"}
SIMPLE_PUSH = ("PUSH_CONST", "STRING") + SLOT_LOADS
GUARD_WINDOW = 40


NAME_KIND = (("PARTICLE_FX", "ptfx"), ("PTFX", "ptfx"), ("_CAM", "cam"), ("CAM_", "cam"), ("BLIP", "blip"),
             ("PICKUP", "pickup"), ("ROPE", "rope"), ("INTERIOR", "interior"), ("VEHICLE", "vehicle"),
             ("_PED", "ped"), ("PED_", "ped"), ("ENTITY", "entity"), ("OBJECT", "object"))


def name_kind(name: str) -> str | None:
    """The handle kind a native's name implies for an untyped (int / Any) handle argument."""
    for word, kind in NAME_KIND:
        if word in name:
            return kind
    return None


def kinds_fit(want: str, have: str) -> bool:
    if want == have:
        return True
    if want in ENTITY_KINDS and have in ENTITY_KINDS:
        return want == "entity" or have == "entity"
    return False


SLOT_ADDRS = ("STATIC_U8", "STATIC_U16", "STATIC_U24", "GLOBAL_U16", "GLOBAL_U24", "LOCAL_U8", "LOCAL_U16")


def _slot(i) -> tuple | None:
    """The variable a push reads: a load reads the slot's value; an address push (pointer argument) reads
    the slot itself, keyed like the value so `X(&slot)` matches a guard on `slot`."""
    if i.name in SLOT_LOADS or i.name in SLOT_ADDRS:
        return (i.name.split("_")[0], i.args[0])
    return None


def _guard_slot(ins: list, k: int) -> tuple | None:
    """The variable a one-argument guard at k reads: `slot` or `*ptr` (LOAD of a pointer local), the latter
    keyed as ("PTR", local) to match a call that passes the pointer itself."""
    if k > 0 and ins[k - 1].name == "LOAD" and k > 1 and ins[k - 2].name in SLOT_LOADS:
        return ("PTR",) + _slot(ins[k - 2])[1:]
    return _slot(ins[k - 1]) if k > 0 else None


def _arg_slots(ins: list, k: int, argc: int) -> list:
    """The slot each argument of the NATIVE at k was loaded from (None when not a plain load), by a
    backwards walk over single-value pushes; [] when the walk meets anything else."""
    out = []
    j = k - 1
    while len(out) < argc and j >= 0:
        x = ins[j]
        if x.name == "PUSH_CONST_U8_U8":
            out += [None, None]
        elif x.name == "PUSH_CONST_U8_U8_U8":
            out += [None, None, None]
        elif x.name.startswith(SIMPLE_PUSH):
            out.append(_slot(x))
        else:
            return []
        j -= 1
    return list(reversed(out[:argc])) if len(out) >= argc else []


@dataclass
class Tally:
    sites: int = 0
    scripts: Counter = field(default_factory=Counter)
    arg_guard: dict = field(default_factory=lambda: defaultdict(Counter))  # arg pos -> guard kind -> n
    ret_guard: Counter = field(default_factory=Counter)  # guard kind on the stored result
    ret_use: Counter = field(default_factory=Counter)  # cond / float / store / drop / other
    ns_near: Counter = field(default_factory=Counter)


def scan(resolver: NativeResolver, only: set[str] | None = None) -> dict[int, Tally]:
    audited = {h for h, n in resolver.table.items() if n.source in AUDITED and n.info}
    guard_hashes = {h: GUARDS[n.info.name] for h, n in resolver.table.items()
                    if n.info and n.info.name in GUARDS and GUARDS[n.info.name]}
    tallies: dict[int, Tally] = defaultdict(Tally)
    for name, src in story_scripts().items():
        if only and name not in only:
            continue
        try:
            p = src.load()
        except Exception:  # noqa: BLE001 - unreadable script: skipped
            continue
        if not (audited & set(p.natives)):
            continue
        ins = list(sweep(p.code))
        # guard sites: index -> (kind, slot of its first argument)
        guards = {}
        for k, i in enumerate(ins):
            if i.name == "NATIVE" and p.natives[i.args[2]] in guard_hashes and k > 0:
                s = _guard_slot(ins, k)
                if s:
                    guards[k] = (guard_hashes[p.natives[i.args[2]]], s)
        guard_by_slot = defaultdict(Counter)  # static/global slot -> guard kinds anywhere in the script
        for kind, s in guards.values():
            if s[0] in ("STATIC", "GLOBAL"):
                guard_by_slot[s][kind] += 1
        stored = []  # (native hash, slot)
        for k, i in enumerate(ins):
            if i.name != "NATIVE":
                continue
            h = p.natives[i.args[2]]
            if h not in audited:
                continue
            t = tallies[h]
            t.sites += 1
            t.scripts[name] += 1
            argc, retc = i.args[0], i.args[1]
            slots = _arg_slots(ins, k, argc)
            if slots:
                near = {g: v for g, v in guards.items() if k - GUARD_WINDOW <= g < k}
                for pos, s in enumerate(slots):
                    if s is None:
                        continue
                    ptr = ("PTR",) + s[1:] if s[0] == "LOCAL" else None  # a pointer parameter passed on
                    for kind, gs in near.values():
                        if gs == s or (ptr is not None and gs == ptr):
                            t.arg_guard[pos][kind] += 1
            if retc == 1 and k + 1 < len(ins):
                nx = ins[k + 1]
                if nx.name in COND_NEXT:
                    t.ret_use["cond"] += 1
                elif nx.name in FLOAT_NEXT or (nx.name.startswith("PUSH_CONST_F") and k + 2 < len(ins)
                                               and ins[k + 2].name in FLOAT_NEXT):
                    t.ret_use["float"] += 1
                elif nx.name in SLOT_STORES:
                    t.ret_use["store"] += 1
                    stored.append((h, (SLOT_STORES[nx.name], nx.args[0])))
                elif nx.name == "DROP":
                    t.ret_use["drop"] += 1
                else:
                    t.ret_use["other"] += 1
            for x in ins[max(0, k - 12):k + 12]:
                if x.name == "NATIVE" and x is not i:
                    n = resolver.table.get(p.natives[x.args[2]])
                    if n and n.info and n.source in ("direct", "pinned"):
                        t.ns_near[n.info.namespace] += 1
        for h, s in stored:
            for kind, n in guard_by_slot.get(s, {}).items():
                tallies[h].ret_guard[kind] += n
    return tallies


def judge(resolver: NativeResolver, tallies: dict[int, Tally]) -> list[dict]:
    out = []
    for h, t in tallies.items():
        n = resolver.table[h]
        info = n.info
        flat = []
        for ty, _nm in info.params:
            ty = ty.strip()
            flat += ["float"] * 3 if ty == "Vector3" else [ty]
        ret = info.return_type.strip()
        score = 0
        why = []
        for pos, kinds in t.arg_guard.items():
            want = TYPE_KIND.get(flat[pos]) if pos < len(flat) else None
            total = sum(kinds.values())
            top, cnt = kinds.most_common(1)[0]
            implied = name_kind(info.name) if pos == 0 and pos < len(flat) and flat[pos] in ("int", "Any") else None
            if want and total >= 2 and cnt / total >= 0.8 and not kinds_fit(want, top):
                score += 6
                why.append(f"arg{pos} is a {flat[pos]} but is guarded as {top} ({cnt}/{total})")
            elif implied and total >= 2 and cnt / total >= 0.8 and not kinds_fit(implied, top):
                score += 5
                why.append(f"arg{pos} (untyped, the name implies a {implied}) is guarded as {top} ({cnt}/{total})")
            elif not want and flat and pos < len(flat) and flat[pos] in ("float",) and total >= 2:
                score += 4
                why.append(f"arg{pos} is a float but is guarded as {top} ({cnt}/{total})")
        if t.ret_guard:
            want = TYPE_KIND.get(ret)
            total = sum(t.ret_guard.values())
            top, cnt = t.ret_guard.most_common(1)[0]
            if total >= 2 and cnt / total >= 0.8:
                if want and not kinds_fit(want, top):
                    score += 6
                    why.append(f"returns {ret} but the stored result is guarded as {top} ({cnt}/{total})")
                elif not want and ret in ("BOOL", "float", "void"):
                    score += 4
                    why.append(f"returns {ret} but the stored result is guarded as {top} ({cnt}/{total})")
        uses = sum(t.ret_use.values())
        if uses >= 4:
            if ret == "BOOL" and t.ret_use["float"] / uses >= 0.5:
                score += 4
                why.append(f"returns BOOL but the result goes to float arithmetic ({t.ret_use['float']}/{uses})")
            if ret == "float" and t.ret_use["cond"] / uses >= 0.6:
                score += 3
                why.append(f"returns float but the result is a bare condition ({t.ret_use['cond']}/{uses})")
            if ret in TYPE_KIND and t.ret_use["cond"] / uses >= 0.8:
                score += 2
                why.append(f"returns a {ret} handle but the result is a bare condition ({t.ret_use['cond']}/{uses})")
            if ret == "void":
                pass
        near = sum(t.ns_near.values())
        if score and near >= 5 and t.ns_near[info.namespace] == 0:
            score += 1
            why.append(f"no {info.namespace} natives around its calls ({dict(t.ns_near.most_common(3))})")
        if score:
            out.append({"hash": f"0x{h & 0xFFFFFFFFFFFFFFFF:016X}", "name": info.full, "source": n.source, "score": score,
                        "sites": t.sites, "why": why, "scripts": dict(t.scripts.most_common(8)),
                        "arg_guard": {str(k): dict(v) for k, v in t.arg_guard.items()},
                        "ret_guard": dict(t.ret_guard), "ret_use": dict(t.ret_use)})
    out.sort(key=lambda d: (-d["score"], -d["sites"]))
    return out


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--top", type=int, default=60)
    ap.add_argument("--scripts", default="", help="comma-separated script names (default: all story scripts)")
    a = ap.parse_args()
    resolver = NativeResolver.load()
    tallies = scan(resolver, set(a.scripts.split(",")) if a.scripts else None)
    suspects = judge(resolver, tallies)
    path = cache_dir() / "ysc" / "audit.json"
    path.write_text(json.dumps({"audited": len(tallies), "suspects": suspects}, indent=1), encoding="utf-8")
    print(f"audited {len(tallies)} derived names with call sites; {len(suspects)} suspects -> {path}")
    for d in suspects[:a.top]:
        print(f"{d['score']:3} {d['hash']} {d['name']:52} {d['source']:9} sites {d['sites']:5}  " + "; ".join(d["why"]))


if __name__ == "__main__":
    main()
