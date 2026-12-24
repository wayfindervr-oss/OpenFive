"""Candidate names for unnamed natives (``python -m gta5.ysc_infer [--top 60]``).

For each unnamed native (ranked by call sites in prologue1 + armenian1, then
by the story set), scores every unmapped pre-b2944 nativedb native with the
same arity:

* types: call-site kinds (string literal, pointer, float, int; result used as
  float / condition) against the declared types (ysc_types);
* constants: what the constants and string literals passed are (ysc_strings
  kinds: model, animdict, ptfx, scaleform, weapon, audio, restriction tag...)
  against each parameter's name and type;
* BOOL parameters only ever receiving 0/1, Hash parameters receiving hashes.

The output is a review list with the evidence behind each candidate. Nothing
here names a native by itself: a candidate becomes a pin (ysc_pins.py) only
after its evidence is checked (and, where needed, by the in-game probe).
Output: ``_tools/cache/ysc/candidates.json`` + a printed summary.
"""

from __future__ import annotations

import argparse
import json
import math
import re
from collections import Counter

from .hashes import joaat
from .paths import cache_dir
from .ysc_evidence import load as load_evidence
from .ysc_natives import NativeInfo, NativeResolver, load_nativedb
from .ysc_strings import load as load_strings
from .ysc_types import Profile, contradictions, expand_params

# parameter-name keyword -> kinds of strings that fit it
KEYWORD_KINDS: list[tuple[str, set[str]]] = [
    ("anim", {"animdict", "meta:clip_sets", "meta:clipsets"}),
    ("dict", {"animdict", "txd", "ptfx"}),
    ("clip", {"animdict", "meta:clip_sets"}),
    ("model", {"model", "vehicle_or_frag", "meta:peds", "meta:vehicles"}),
    ("vehicle", {"vehicle_or_frag", "meta:vehicles"}),
    ("weapon", {"meta:weapons", "meta:weaponcomponents", "meta:weaponarchetypes"}),
    ("ptfx", {"ptfx"}), ("fx", {"ptfx"}), ("effect", {"ptfx", "meta:animpostfx", "meta:timecycle"}),
    ("particle", {"ptfx"}),
    ("scaleform", {"scaleform"}), ("movie", {"scaleform"}),
    ("ipl", {"ipl"}),
    ("audio", {"audio"}), ("sound", {"audio"}), ("bank", {"audio"}),
    ("texture", {"txd"}), ("txd", {"txd"}),
    ("cutscene", {"cutscene"}),
    ("tag", {"meta:shop_ped_apparel"}),
    ("scenario", {"meta:scenarios"}),
    ("interior", {"ytyp", "model"}),
    ("relationship", {"meta:relationships"}),
    ("zone", {"meta:zones", "meta:popzone"}),
    ("timecycle", {"meta:timecycle_mods"}), ("modifier", {"meta:timecycle_mods"}),
    ("script", {"scriptname"}),
]


def _kinds_of(text: str, strings: dict[int, list]) -> set[str]:
    e = strings.get(joaat(text))
    kinds = set(e[1]) if e else set()
    if re.fullmatch(r"[A-Z0-9_]{3,15}", text):
        kinds.add("label?")
    return kinds


def _expected_kinds(param_name: str) -> set[str]:
    n = param_name.lower()
    out: set[str] = set()
    for kw, kinds in KEYWORD_KINDS:
        if kw in n:
            out |= kinds
    return out


def _flat_params(info: NativeInfo) -> list[tuple[str, str]]:
    """(type, name) per argument slot (Vector3 = three slots)."""
    out = []
    for t, n in info.params:
        if t.strip() == "Vector3":
            out += [("float", n + ".x"), ("float", n + ".y"), ("float", n + ".z")]
        else:
            out.append((t.strip(), n))
    return out


# runtime argument kinds (scripts/script_vm/tests/run_story.gd --profile) each declared type accepts
RUNTIME_OK = {
    "Ped": {"ped", "0/1", "-1"}, "Vehicle": {"veh", "0/1", "-1"}, "Object": {"obj", "0/1", "-1"},
    "Entity": {"ped", "veh", "obj", "0/1", "-1"}, "Player": {"0/1", "small", "-1"},
    "float": {"float", "0/1"}, "BOOL": {"0/1"},
    "int": {"0/1", "small", "-1", "hash"}, "Hash": {"hash", "0/1", "small", "-1"},
    "const char*": {"str", "ptr"}, "char*": {"str", "ptr"},
    "Blip": {"small", "0/1", "-1"}, "Cam": {"small", "0/1", "-1"}, "Interior": {"small", "0/1", "-1"},
}


def runtime_score(info: NativeInfo, rt: list[dict] | None) -> tuple[float, list[str]]:
    """Agreement of the runtime argument kinds with the declared parameter types."""
    if not rt:
        return 0.0, []
    s = 0.0
    why = []
    for pos, (ptype, pname) in enumerate(_flat_params(info)):
        if pos >= len(rt) or not rt[pos]:
            continue
        seen: dict = rt[pos]
        tot = sum(seen.values())
        if ptype.endswith("*"):
            ok = seen.get("ptr", 0) + seen.get("str", 0) + seen.get("0/1", 0)
        elif ptype in RUNTIME_OK:
            ok = sum(n for k, n in seen.items() if k in RUNTIME_OK[ptype])
        else:
            continue
        frac = ok / tot
        s += 2.0 * frac - 1.5 if frac < 0.9 else 0.4
        if ptype in ("Ped", "Vehicle", "Entity", "Object") and frac >= 0.9 and any(k in seen for k in ("ped", "veh", "obj")):
            s += 0.6
            why.append(f"{pname}: {ptype} at run time")
    return s, why


def score(info: NativeInfo, ev: dict, prof: Profile | None, strings: dict[int, list],
          rt: list[dict] | None = None) -> tuple[float, list[str]]:
    why: list[str] = []
    s, why = runtime_score(info, rt)
    if prof is not None:
        bad, total = contradictions(prof, expand_params(info.params), info.return_type)
        if total:
            s -= 6.0 * bad / total
            if bad == 0 and total >= 5:
                s += 0.5
    params = _flat_params(info)
    for pos, (ptype, pname) in enumerate(params):
        if pos >= len(ev["consts"]):
            break
        consts: dict = ev["consts"][pos]
        strs: dict = ev["strings"][pos]
        expect = _expected_kinds(pname)
        # string literals
        if strs:
            if ptype not in ("const char*", "char*", "Any", "Any*"):
                s -= 1.5
            seen = Counter()
            for text, n in strs.items():
                for k in _kinds_of(text, strings):
                    seen[k] += n
            tot = sum(strs.values())
            if expect:
                hit = sum(seen[k] for k in expect) / tot
                s += 2.5 * hit - 0.5
                if hit > 0.3:
                    why.append(f"{pname}: strings are {sorted(expect & set(seen))} ({hit:.0%})")
        # integer constants: hashes and booleans
        if consts:
            vals = {int(k): n for k, n in consts.items()}
            tot = sum(vals.values())
            if ptype == "BOOL":
                nonbool = sum(n for v, n in vals.items() if v not in (0, 1))
                s -= 2.0 * nonbool / tot
            resolved = Counter()
            for v, n in vals.items():
                e = strings.get(v & 0xFFFFFFFF) if abs(v) > 0xFFFF else None
                if e:
                    for k in e[1]:
                        resolved[k] += n
            res_tot = sum(n for v, n in vals.items() if abs(v) > 0xFFFF and strings.get(v & 0xFFFFFFFF))
            if res_tot:
                if ptype in ("Hash", "Any", "int"):
                    s += 0.3
                if expect:
                    hit = sum(resolved[k] for k in expect) / max(res_tot, 1)
                    s += 2.5 * hit - 0.5
                    if hit > 0.3:
                        why.append(f"{pname}: hashes are {sorted(expect & set(resolved))} ({hit:.0%})")
                if ptype == "float":
                    s -= 1.0
    return s, why


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--top", type=int, default=60)
    ap.add_argument("--scope", default="prologue1,armenian1")
    a = ap.parse_args()
    db = load_nativedb()
    resolver = NativeResolver.load(db=db)
    ev = load_evidence()
    strings = load_strings()
    prof_path = cache_dir() / "ysc" / "profiles.json"
    profs = {int(k, 16): Profile.from_json(v) for k, v in json.loads(prof_path.read_text()).items()} if prof_path.is_file() else {}
    survey = json.loads((cache_dir() / "ysc" / "survey.json").read_text(encoding="utf-8"))
    rt_path = cache_dir() / "ysc" / "runtime_args.json"
    runtime: dict = {}
    if rt_path.is_file():  # keyed by the name the VM logged: a hash for unnamed natives
        for k, v in json.loads(rt_path.read_text(encoding="utf-8")).items():
            if k.startswith("0x") and "|" not in k:
                runtime[k[2:].upper()] = v
    scope = a.scope.split(",")
    rank = Counter()
    for n in scope:
        for h, k in survey["scripts"][n]["native_sites"].items():
            rank[int(h, 16)] += k
    taken = {n.universal for n in resolver.table.values() if n.info is not None}
    pool: dict[tuple[int, int], list[NativeInfo]] = {}
    for u, info in db.items():
        if u in taken or info.build >= 2944 or info.namespace == "BUILTIN":
            continue
        pool.setdefault((info.arg_slots, info.ret_slots), []).append(info)
    out = {}
    shown = 0
    for h, sites in rank.most_common():
        if resolver.resolve(h).info is not None:
            continue
        e = ev.get(f"{h:016X}")
        if e is None:
            continue
        sig = tuple(e["sig"])
        cands = []
        for info in pool.get(sig, []):
            s, why = score(info, e, profs.get(h), strings, runtime.get(f"{h:016X}"))
            cands.append((s, info.full, why))
        cands.sort(key=lambda x: -x[0])
        top = cands[:5]
        margin = top[0][0] - top[1][0] if len(top) > 1 else math.inf
        out[f"{h:016X}"] = {"sites_scope": sites, "sites_all": e["sites"], "sig": sig, "pool": len(cands),
                            "margin": margin, "candidates": [[round(s, 2), n, w] for s, n, w in top]}
        if shown < a.top:
            shown += 1
            print(f"0x{h:016X} {sig} scope {sites} all {e['sites']} pool {len(cands)} margin {margin:.2f}")
            for s, n, w in top[:3]:
                print(f"     {s:6.2f} {n}  {'; '.join(w)}")
    (cache_dir() / "ysc" / "candidates.json").write_text(json.dumps(out, indent=0), encoding="utf-8")


if __name__ == "__main__":
    main()
