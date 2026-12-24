"""Names for unnamed natives from their data-flow types (``python -m gta5.ysc_flowmatch``).

Input: ``gta5.ysc_flowtypes`` (per unnamed native, what flows into each argument and where the result goes,
typed by the natives already named), the constants and strings at the call sites (kinds from ysc_strings),
the run-time argument kinds of the VM profile, and each native's slot signature (argc, retc) from the
scripts' NATIVE instructions.

For an unnamed native U and each nativedb native C still unmapped with the same slot signature, every
observation is checked against C's declared parameter / return types (Ped, Vehicle, Entity, Cam, Blip,
float, const char*, a pointer to a Ped, a scaleform handle by the parameter's name, a model hash...):

* *consistent*: no position where a real share of the observations contradicts the declared type (a float
  expression into an int, a vehicle into a Cam, a result used in float arithmetic from a BOOL native...);
* *support*: observations that confirm a specific type (a handle, a pointer to one, a string of the kind the
  parameter's name asks for), weighted by how rare that type is among the candidates.

**High** confidence: C is the only consistent candidate of U's signature, the support is real, no other
unnamed native claims C, and the same holds after every earlier assignment (elimination is iterated). The
threshold is validated by hiding a quarter of the natives already named and checking what the matcher gives
them (``--validate``). **Medium**: the best supported of a few consistent candidates (review list only).

Outputs ``_tools/cache/ysc/flowmatch.json``; the reviewed results are committed as pins
(``ysc_pins_bulk.py``, high) and proposals (``ysc_pins_proposals.py``, medium).
"""

from __future__ import annotations

import argparse
import hashlib
import json
import math
import random
from collections import Counter, defaultdict
from dataclasses import dataclass, field

from .hashes import joaat
from .paths import cache_dir
from .ysc_flowtypes import ENTITY_KIDS, HANDLES, known_table, ret_labels, slot_labels
from .ysc_infer import _expected_kinds
from .ysc_natives import NativeInfo

INTLIKE = {"K0", "K1", "KM1", "KI", "INT", "BOOL", "U:INT", "U:BOOL", "HASH", "ANY", "SCRHANDLE"}
_RT = {"ped": "PED", "veh": "VEHICLE", "obj": "OBJECT", "float": "FLOAT", "str": "STRING", "ptr": "PTR",
       "0/1": "K0", "-1": "KM1", "small": "KI", "hash": "KI"}


@dataclass
class Obs:
    """What one unnamed native's call sites show."""
    h: int
    argc: int
    retc: int
    sites: int
    args: list[Counter] = field(default_factory=list)
    rets: list[Counter] = field(default_factory=list)
    pointee: dict[int, Counter] = field(default_factory=dict)
    via: dict[str, Counter] = field(default_factory=dict)
    strings: dict[int, Counter] = field(default_factory=dict)
    consts: dict[int, Counter] = field(default_factory=dict)
    scripts: dict = field(default_factory=dict)

    def mass(self) -> float:
        return sum(sum(c.values()) for c in [*self.args, *self.rets, *self.pointee.values()])


def _generic_name(n: str) -> bool:
    return n.startswith("p") and n[1:].isdigit() or n in ("", "unk", "unknown")


def compat(o: str, d: str, pname: str = "") -> tuple[bool, float]:
    """(consistent, specific support) of one observed label against a declared one."""
    if d in ("ANY", "VOID"):
        return True, 0.0
    weak = _generic_name(pname)
    if d.startswith("PTR:"):
        if o.startswith("PTR"):
            return True, 1.0 if o == d else 0.4
        return (o in ("STRING", "K0", "ANY", "U:INT", "U:BOOL")), 0.0
    if d == "STRING":
        if o == "STRING" or o.startswith("S:"):
            return True, 0.6
        return (o in ("PTR", "K0", "ANY") or o.startswith("PTR:")), 0.0
    if d == "FLOAT":
        if o in ("FLOAT", "U:FLOAT"):
            return True, 0.25
        return o == "ANY", 0.0
    if d in HANDLES:
        if o == d:
            return True, 1.0
        if d == "ENTITY" and o in ENTITY_KIDS:
            return True, 0.8
        if o == "ENTITY" and d in ENTITY_KIDS:
            return True, 0.3
        if o in ("K0", "KM1", "U:INT", "U:BOOL", "INT", "ANY", "SCRHANDLE", "BOOL"):
            return True, 0.0
        if o in ("KI", "K1") and d in ("PLAYER", "SCRHANDLE", "INTERIOR", "PEDGROUP", "SOUNDID", "SYNCSCENE",
                                      "RENDERTARGET", "TEXTUREID", "SCALEFORM"):
            return True, 0.0
        return False, 0.0
    # int-like declarations
    if o in ("FLOAT", "U:FLOAT", "STRING") or o.startswith(("S:", "PTR")):
        return False, 0.0
    if o in HANDLES:
        # nativedb types some handles as int: only an unnamed or handle-like int parameter takes one
        return weak or (d == "INT" and any(k in pname.lower() for k in ("handle", "id", "index"))), 0.0
    if d == "BOOL":
        if o in ("K0", "K1", "U:BOOL", "BOOL"):
            return True, 0.1
        if o in ("KI", "KM1") or o.startswith("KH:"):
            return weak, 0.0
        return True, 0.0
    if d == "HASH":
        if o.startswith("KH:") or o == "HASH":
            return True, 0.5
        return True, 0.0
    return True, 0.0  # INT


def _pos_score(obs: Counter, d: str, pname: str) -> tuple[float, float, float]:
    """(contradicting mass, support mass, total mass) of one position."""
    bad = sup = tot = 0.0
    expect = _expected_kinds(pname) if pname else set()
    for lab, x in obs.items():
        if x <= 0:
            continue
        tot += x
        if lab.startswith(("KH:", "S:")) and expect and lab.split(":", 1)[1] in expect:
            sup += x * 1.5
            continue
        ok, s = compat(lab, d, pname)
        if not ok:
            bad += x
        else:
            sup += x * s
    return bad, sup, tot


NEUTRAL = {"K0", "K1", "KM1", "KI", "INT", "BOOL", "U:INT", "U:BOOL", "ANY", "SCRHANDLE", "VOID"}


def specific(c: Counter) -> str | None:
    """The label most of a position's observations agree on, when it says more than "an int": a handle, a
    float, a string, a pointer, a hash of a known kind."""
    tot = sum(c.values())
    spec: Counter = Counter()
    for lab, x in c.items():
        if lab in NEUTRAL:
            continue
        key = "FLOAT" if lab == "U:FLOAT" else lab
        spec[key] += x
    if not spec:
        return None
    lab, x = spec.most_common(1)[0]
    if lab == "ENTITY":  # an entity seen as both a ped and a vehicle: ENTITY is what all of them agree on
        pass
    elif lab in ENTITY_KIDS and spec.get("ENTITY", 0) + sum(spec.get(k, 0) for k in ENTITY_KIDS) > 1.5 * x:
        lab, x = "ENTITY", spec.get("ENTITY", 0) + sum(spec.get(k, 0) for k in ENTITY_KIDS)
    if x >= max(2.0, 0.5 * tot):
        return lab
    return None


@dataclass
class Score:
    consistent: bool
    contra: float
    support: float
    detail: list[tuple[str, str, float, float, float]]  # (position, declared, bad, support, total)
    explained: int = 0  # specific positions the declared types confirm
    specific: int = 0  # specific positions of the observations
    strength: float = 0.0  # idf of the declared types at the explained positions

    @property
    def full(self) -> bool:
        return self.explained == self.specific


def _explains(spec: str, d: str, pname: str) -> bool:
    if spec.startswith(("KH:", "S:")):
        expect = _expected_kinds(pname) if pname else set()
        if expect and spec.split(":", 1)[1] in expect:
            return True
        return d == ("HASH" if spec.startswith("KH:") else "STRING")
    ok, s = compat(spec, d, pname)
    return ok and s > 0


def score(o: Obs, info: NativeInfo, idf: dict[str, float]) -> Score:
    slots = slot_labels(info)
    rets = ret_labels(info)
    names: list[str] = []
    for t, n in info.params:
        names.extend([n + ".x", n + ".y", n + ".z"] if t.strip() == "Vector3" else [n])
    detail = []
    bad_all = tot_all = sup_all = 0.0
    ok = True
    pos_list = [(f"arg{i}", slots[i] if i < len(slots) else "ANY", names[i] if i < len(names) else "", c)
                for i, c in enumerate(o.args)]
    pos_list += [(f"ret{j}", rets[j] if j < len(rets) else "ANY", "", c) for j, c in enumerate(o.rets)]
    for i, c in o.pointee.items():
        d = slots[i] if i < len(slots) else "ANY"
        if d.startswith("PTR:"):
            pos_list.append((f"*arg{i}", d[4:], names[i] if i < len(names) else "", c))
    explained = nspec = 0
    strength = 0.0
    for pos, d, pname, c in pos_list:
        if not c:
            continue
        bad, sup, tot = _pos_score(c, d, pname)
        w = idf.get(d, 1.0)
        detail.append((pos, d, bad, sup, tot))
        bad_all += bad
        tot_all += tot
        sup_all += w * min(1.0, sup / max(tot, 1e-9)) * min(1.0, tot / 3.0)
        if tot >= 1.0 and bad > max(1.0, 0.15 * tot):
            ok = False
        sp = specific(c) if not pos.startswith("*") else None
        if sp is not None:
            nspec += 1
            if _explains(sp, d, pname):
                explained += 1
                strength += w
    if tot_all and bad_all > 0.08 * tot_all + 0.5:
        ok = False
    return Score(ok, bad_all / tot_all if tot_all else 0.0, sup_all, detail, explained, nspec, strength)


# -- observations ----------------------------------------------------------------------------------------

def _const_labels(consts: dict, strings_dict: dict[int, list]) -> Counter:
    out: Counter = Counter()
    for v, n in consts.items():
        v = int(v)
        e = strings_dict.get(v & 0xFFFFFFFF) if v not in (0, 1, -1) and abs(v) > 1000 else None
        if e and e[1]:
            for k in e[1][:3]:
                out["KH:" + k] += n / min(3, len(e[1]))
    return out


def _string_labels(strs: dict, strings_dict: dict[int, list]) -> Counter:
    out: Counter = Counter()
    for s, n in strs.items():
        e = strings_dict.get(joaat(s))
        kinds = [k for k in (e[1] if e else []) if k != "script"][:3]
        for k in kinds:
            out["S:" + k] += n / len(kinds)
    return out


def observations(flow: dict, evidence: dict, strings_dict: dict[int, list], runtime: dict,
                 hashes: set[int]) -> dict[int, Obs]:
    out: dict[int, Obs] = {}
    for h in hashes:
        e = evidence.get(f"{h:016X}")
        if not e:
            continue
        argc, retc = e["sig"]
        o = Obs(h, argc, retc, e["sites"], [Counter() for _ in range(argc)], [Counter() for _ in range(retc)])
        o.scripts = flow.get("scripts", {}).get(f"{h:016X}", {})
        for pos in range(argc):
            key = f"{h:016X}:{pos}"
            r = flow["nat"].get(f"na:{key}")
            if r:
                o.args[pos].update(r["labels"])
                o.via[f"arg{pos}"] = Counter(r["via"])
            if key in flow["consts"]:
                o.consts[pos] = Counter(flow["consts"][key])
                o.args[pos].update(_const_labels(flow["consts"][key], strings_dict))
            if key in flow["strings"]:
                o.strings[pos] = Counter(flow["strings"][key])
                o.args[pos].update(_string_labels(flow["strings"][key], strings_dict))
            p = flow["nat"].get(f"pa:{key}")
            if p:
                o.pointee[pos] = Counter(p["labels"])
            rt = runtime.get(f"0x{h:016X}")
            if rt and pos < len(rt) and rt[pos]:
                for k, n in rt[pos].items():
                    if k in _RT:
                        o.args[pos][_RT[k]] += min(n, 20) * 0.5
        for j in range(retc):
            r = flow["nat"].get(f"nr:{h:016X}:{j}")
            if r:
                o.rets[j].update(r["labels"])
                o.via[f"ret{j}"] = Counter(r["via"])
        out[h] = o
    return out


def idf_table(pool: list[NativeInfo]) -> dict[str, float]:
    c: Counter = Counter()
    for i in pool:
        for lab in slot_labels(i) + ret_labels(i):
            c[lab] += 1
    tot = sum(c.values()) or 1
    return {lab: max(0.3, math.log(tot / n) / 3.0) for lab, n in c.items()}


# -- matching --------------------------------------------------------------------------------------------

@dataclass
class Match:
    h: int
    name: str
    confidence: str  # high | medium
    consistent: int  # consistent candidates of the signature
    pool: int  # candidates of the signature
    support: float
    runner_up: str | None
    detail: list
    rounds: int
    strength: float = 0.0
    shadows: int = 0  # consistent candidates that only fit because nativedb leaves those types open (Any)
    outer: int = 0  # outer round (flow rebuilt with the earlier rounds' names)


STRONG = 2.0  # strength (idf of the confirmed specific positions) that is high on its own
MAX_SHADOWS = 10  # with a fair strength (>= min_support): Any-typed rivals tolerated
MIN_SITES = 10


def match(obs: dict[int, Obs], pool: dict[int, NativeInfo], min_support: float = 1.5, min_mass: float = 5.0,
          max_rounds: int = 20) -> dict[int, Match]:
    """Iterated elimination. ``pool``: universal hash -> NativeInfo of the names still free."""
    by_sig: dict[tuple[int, int], list[int]] = defaultdict(list)
    for u, i in pool.items():
        by_sig[(i.arg_slots, i.ret_slots)].append(u)
    idf = idf_table(list(pool.values()))
    free = set(pool)
    open_ = {h for h, o in obs.items() if (o.argc, o.retc) in by_sig}
    cons: dict[int, list[tuple[int, Score]]] = {}
    shadow: dict[int, list[int]] = {}
    for h in open_:
        o = obs[h]
        lst = []
        sh = []
        for u in by_sig[(o.argc, o.retc)]:
            s = score(o, pool[u], idf)
            if s.consistent and s.full:
                lst.append((u, s))
            elif s.consistent:
                sh.append(u)
        cons[h] = lst
        shadow[h] = sh
    out: dict[int, Match] = {}
    for rnd in range(1, max_rounds + 1):
        claims: dict[int, list[int]] = defaultdict(list)
        for h in open_:
            o = obs[h]
            live = [(u, s) for u, s in cons[h] if u in free]
            if len(live) != 1 or o.mass() < min_mass or o.sites < MIN_SITES:
                continue
            st = live[0][1].strength
            shadows = sum(1 for x in shadow[h] if x in free)
            # validated gate: a strong fit, or a fair one with few Any-typed natives that might fit instead
            if st >= STRONG or (st >= min_support and shadows <= MAX_SHADOWS):
                claims[live[0][0]].append(h)
        new = 0
        for u, hs in claims.items():
            if len(hs) != 1:
                continue
            h = hs[0]
            o = obs[h]
            s = next(s for uu, s in cons[h] if uu == u)
            sig = (o.argc, o.retc)
            out[h] = Match(h, pool[u].full, "high", 1, len(by_sig[sig]), round(s.support, 2), None, s.detail, rnd,
                           round(s.strength, 2), sum(1 for x in shadow[h] if x in free))
            free.discard(u)
            open_.discard(h)
            new += 1
        if not new:
            break
    # medium: a clear best among few consistent candidates
    for h in open_:
        o = obs[h]
        live = sorted(((u, s) for u, s in cons[h] if u in free), key=lambda t: -t[1].support)
        if not live or o.mass() < min_mass:
            continue
        best, s = live[0]
        second = live[1][1].support if len(live) > 1 else 0.0
        single = len(live) == 1 and s.strength >= 1.0 and o.sites >= 3  # the only fit, below the high gate
        if single or (len(live) <= 4 and s.support >= 2 * min_support and s.support >= 1.6 * second + 0.5):
            sig = (o.argc, o.retc)
            out[h] = Match(h, pool[best].full, "medium", len(live), len(by_sig[sig]), round(s.support, 2),
                           pool[live[1][0]].full if len(live) > 1 else None, s.detail, 0, round(s.strength, 2),
                           sum(1 for x in shadow[h] if x in free))
    return out


# -- evidence text ---------------------------------------------------------------------------------------

def evidence_text(m: Match, o: Obs, names: dict[int, NativeInfo]) -> str:
    parts = []
    for pos, d, bad, sup, tot in m.detail:
        if tot < 1:
            continue
        key = pos.lstrip("*")
        c = (o.pointee.get(int(key[3:])) if pos.startswith("*") else
             o.args[int(key[3:])] if key.startswith("arg") else o.rets[int(key[3:])])
        top = ", ".join(f"{lab} {x:.0f}" for lab, x in c.most_common(3) if x >= 0.5)
        via = o.via.get(key) if not pos.startswith("*") else None
        vtxt = ""
        if via:
            vn = [names[int(v, 16)].name for v, _n in via.most_common(3) if int(v, 16) in names]
            if vn:
                vtxt = " via " + "/".join(vn)
        strs = o.strings.get(int(key[3:])) if key.startswith("arg") and not pos.startswith("*") else None
        stxt = ""
        if strs:
            stxt = " '" + "', '".join(list(strs)[:2]) + "'"
        parts.append(f"{pos} {d}: {top}{vtxt}{stxt}")
    scr = o.scripts or {}
    tail = (f"; the only candidate of the {m.pool} unmapped ({o.argc},{o.retc})-slot natives whose declared types "
            f"fit and explain these (round {m.outer}.{m.rounds})" if m.confidence == "high" else
            f"; best of {m.consistent} consistent (runner-up {m.runner_up}) of {m.pool}")
    return (f"flow types ({o.sites} sites, {scr.get('_n', '?')} scripts): " + "; ".join(parts) + tail)


# -- driver ----------------------------------------------------------------------------------------------

def load_inputs():
    from .ysc_evidence import load as load_evidence
    from .ysc_strings import load as load_strings

    ev = load_evidence()
    sd = load_strings()
    rt_p = cache_dir() / "ysc" / "runtime_args.json"
    rt = json.loads(rt_p.read_text(encoding="utf-8")) if rt_p.is_file() else {}
    return ev, sd, rt


def pool_of(db: dict[int, NativeInfo], taken: set[int], extra: set[int] = frozenset()) -> dict[int, NativeInfo]:
    return {u: i for u, i in db.items()
            if (u not in taken and i.build < 2944 and i.namespace != "BUILTIN") or u in extra}


def _flow_for(named: dict[int, NativeInfo], tag: str, jobs: int | None = None) -> dict:
    """ysc_flowtypes.build for this known set, cached under ``_tools/cache/ysc/flowtypes_<tag>.json``."""
    from .ysc_flowtypes import build

    key = hashlib.md5(",".join(f"{h:016X}={i.full}" for h, i in sorted(named.items())).encode()).hexdigest()
    fp = cache_dir() / "ysc" / f"flowtypes_{tag}.json"
    if fp.is_file():
        flow = json.loads(fp.read_text(encoding="utf-8"))
        if flow.get("key") == key:
            return flow
    flow = build(known_table(named), jobs=jobs)
    flow["key"] = key
    fp.write_text(json.dumps(flow), encoding="utf-8")
    return flow


def run_rounds(named: dict[int, NativeInfo], pool: dict[int, NativeInfo], inputs: tuple, rounds: int, tag: str,
               jobs: int | None = None) -> dict[int, tuple[Match, Obs]]:
    """Outer rounds: the high-confidence names of one round join the known natives (their declared types seed
    the flow) for the next. Returns current hash -> (match, observations) for every high and medium answer."""
    ev, sd, rt = inputs
    named = dict(named)
    pool = dict(pool)
    out: dict[int, tuple[Match, Obs]] = {}
    for k in range(1, rounds + 1):
        flow = _flow_for(named, f"{tag}_r{k}", jobs)
        unknown = {int(h, 16) for h in ev} - set(named)
        obs = observations(flow, ev, sd, rt, unknown)
        res = match(obs, pool)
        by_full = {i.full: u for u, i in pool.items()}
        high = 0
        for h, m in res.items():
            m.outer = k
            if h in out and out[h][0].confidence == "high":
                continue
            out[h] = (m, obs[h])
            if m.confidence == "high":
                named[h] = pool.pop(by_full[m.name])
                high += 1
        print(f"{tag} round {k}: {high} high, {sum(1 for m in res.values() if m.confidence == 'medium')} medium")
        if not high:
            break
    # a medium answer whose name a later round gave to another native is dropped
    taken = {m.name for m, _o in out.values() if m.confidence == "high"}
    return {h: v for h, v in out.items() if v[0].confidence == "high" or v[0].name not in taken}


def validate(seed: int = 7, share: float = 0.3, rounds: int = 3, jobs: int | None = None) -> dict:
    """Hides ``share`` of the named natives, rebuilds the flow types without them and matches: the precision
    of the answers on the hidden ones (an answer giving a hidden native's name to another hash is wrong too)."""
    from .ysc_natives import NativeResolver

    r = NativeResolver.load()
    bulk = _bulk()
    # hidden natives like the unnamed ones: pre-b2944 (a b2944+ native always appears under its nativedb hash,
    # so it is never unnamed in production; those newer rows are often typed Any)
    truth = {h: n for h, n in r.table.items() if n.info is not None and n.source in ("pinned", "aligned", "program")
             and n.info.build < 2944 and h not in bulk}
    rng = random.Random(seed)
    hidden = set(rng.sample(sorted(truth), int(len(truth) * share)))
    named = {h: n.info for h, n in r.table.items() if n.info is not None and h not in hidden and h not in bulk}
    pool = pool_of(r.db, {i.hash for i in named.values()}, {truth[h].universal for h in hidden})
    res = run_rounds(named, pool, load_inputs(), rounds, f"validate{seed}", jobs)
    hidden_names = {truth[h].info.full for h in hidden}
    stats: Counter = Counter()
    wrong = []
    right = []
    for h, (m, _o) in res.items():
        if h not in hidden and m.name not in hidden_names:
            continue
        ok = h in hidden and truth[h].info.full == m.name
        stats[f"{m.confidence}_{'ok' if ok else 'wrong'}"] += 1
        row = (f"{h:016X}", m.name, truth[h].info.full if h in hidden else "(not hidden)", m.confidence, m.outer,
               m.strength, m.shadows)
        (right if ok else wrong).append(row)
    return {"hidden": len(hidden), "stats": dict(stats), "wrong": wrong, "right": right,
            "assigned_total": Counter(m.confidence for m, _o in res.values())}


def _bulk() -> dict[int, tuple[str, str]]:
    """The generated flow-type pins (regenerated each run, so not taken as known); the hand-written call-site
    pins of the same file stay known."""
    try:
        from .ysc_pins_bulk import FLOW_PINS
    except ImportError:  # before the first bulk round
        return {}
    return FLOW_PINS


def main() -> None:
    from .ysc_natives import NativeResolver

    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--validate", action="store_true")
    ap.add_argument("--seed", type=int, default=7)
    ap.add_argument("--rounds", type=int, default=3)
    ap.add_argument("--write", action="store_true", help="write ysc_pins_bulk.py / ysc_pins_proposals.py")
    a = ap.parse_args()
    if a.validate:
        v = validate(a.seed, rounds=a.rounds)
        print(json.dumps({k: v[k] for k in ("hidden", "stats", "wrong", "assigned_total")}, indent=1, default=str))
        (cache_dir() / "ysc" / f"flowmatch_validate_{a.seed}.json").write_text(json.dumps(v, indent=1, default=str))
        return
    r = NativeResolver.load()
    bulk = _bulk()  # regenerated from scratch: the earlier bulk pins are not taken as known
    named = {h: n.info for h, n in r.table.items() if n.info is not None and h not in bulk}
    pool = pool_of(r.db, {i.hash for i in named.values()})
    res = run_rounds(named, pool, load_inputs(), a.rounds, "main")
    all_named = dict(named)
    by_full = {i.full: i for i in r.db.values()}
    all_named.update({h: by_full[m.name] for h, (m, _o) in res.items() if m.confidence == "high"})
    rows = {f"{h:016X}": {"name": m.name, "confidence": m.confidence, "support": m.support, "strength": m.strength,
                          "shadows": m.shadows, "consistent": m.consistent, "pool": m.pool, "runner_up": m.runner_up,
                          "round": m.outer, "evidence": evidence_text(m, o, all_named), "sites": o.sites}
            for h, (m, o) in sorted(res.items())}
    p = cache_dir() / "ysc" / "flowmatch.json"
    p.write_text(json.dumps(rows, indent=1), encoding="utf-8")
    print(f"{Counter(m.confidence for m, _o in res.values())} -> {p}")
    if a.write:
        write_pin_files(rows)


_BULK_HEAD = '''"""Natives named in bulk (the naming round after scripts round 7): merged into ``ysc_pins.PINS``.

Each entry: current-build hash (1.0.3889.0) -> (nativedb name, evidence). Two tables:

* ``CALLSITE_PINS`` (hand-written, kept by the generator): natives read off their call sites, mostly the shared
  core every story mission links in. The evidence names the decisive call-site facts (the string and constant
  arguments, how the result is used, the natives around it).
* ``FLOW_PINS`` (generated by ``python -m gta5.ysc_flowmatch --write``): the evidence is what the call sites of
  every script show per argument and result (gta5.ysc_flowtypes: the types of the values that flow in and out,
  through which named natives, the constants and strings passed) and why the name is the only one left: of the
  unmapped nativedb natives with the same slot signature, it is the only one whose declared types fit every
  observation and confirm each specific one (a handle, a float, a string, a pointer, a hash). High confidence
  only; the gate was validated by hiding 30% of the pre-b2944 natives already named and matching them again
  (``--validate``: 51 of 51 right over three seeds). The medium answers are in ``ysc_pins_proposals.py``.

Identifiers only, no game content.
"""

from __future__ import annotations

'''
_CALLSITE_START = "# -- call-site pins (hand-written; the generator keeps this block) --"
_FLOW_START = "# -- flow-type pins (generated) --"

_PROP_HEAD = '''"""Proposed names for natives (generated by ``python -m gta5.ysc_flowmatch --write``): not pins.

Medium confidence: the best supported of a few candidates whose declared types fit the call sites. They are
not in ``ysc_pins.PINS`` and nothing binds them; the missions builder confirms one in play (or with the native
probe) and moves it into a pin with that evidence. Entry: current-build hash -> (nativedb name, confidence,
evidence). Identifiers only, no game content.
"""

from __future__ import annotations

PROPOSALS: dict[int, tuple[str, str, str]] = {
'''


def write_pin_files(rows: dict[str, dict]) -> None:
    from pathlib import Path

    here = Path(__file__).resolve().parent
    bulk = here / "ysc_pins_bulk.py"
    old = bulk.read_text(encoding="utf-8") if bulk.is_file() else ""
    if _CALLSITE_START in old and _FLOW_START in old:
        callsite = old[old.index(_CALLSITE_START):old.index(_FLOW_START)]
    else:
        callsite = _CALLSITE_START + "\nCALLSITE_PINS: dict[int, tuple[str, str]] = {\n}\n\n"
    hi = [f"    0x{h}: (\n        {json.dumps(v['name'])},\n        {json.dumps(v['evidence'])},\n    ),\n"
          for h, v in sorted(rows.items()) if v["confidence"] == "high"]
    md = [f"    0x{h}: (\n        {json.dumps(v['name'])}, \"medium\",\n        {json.dumps(v['evidence'])},\n    ),\n"
          for h, v in sorted(rows.items()) if v["confidence"] == "medium"]
    bulk.write_text(_BULK_HEAD + callsite + _FLOW_START + "\nFLOW_PINS: dict[int, tuple[str, str]] = {\n" + "".join(hi)
                    + "}\n\nBULK_PINS: dict[int, tuple[str, str]] = {**FLOW_PINS, **CALLSITE_PINS}\n",
                    encoding="utf-8", newline="\n")
    (here / "ysc_pins_proposals.py").write_text(_PROP_HEAD + "".join(md) + "}\n", encoding="utf-8", newline="\n")
    print(f"wrote {len(hi)} pins, {len(md)} proposals")


if __name__ == "__main__":
    main()
