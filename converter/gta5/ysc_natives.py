"""Naming the natives a script calls (``python -m gta5.ysc_natives``).

Scripts call natives through a per-program table of 64-bit hashes (ysc.py).
Native names and signatures come from alloc8or's community native database
(``natives.json``, https://github.com/alloc8or/gta5-nativedb-data), read
from ``_tools/cache/nativedb`` at convert time and never committed (the
repository has no licence; see THIRD_PARTY.md).

nativedb keys natives by their "universal" hash: the original hash for
natives from the launch builds, the first-seen hash for later ones. The
game re-randomised the registered hashes on most title updates up to b2944;
measured on this install (1.0.3889.0), every native nativedb lists as added
in b2944 or later appears under its nativedb hash, and none of the older
ones do (except the BUILTIN set). So the scripts here need one translation
table, universal -> b2944 ("crossmap"), for the pre-2944 natives.

Sources of that table, strongest first, each recorded per entry:

``direct``   the script hash is a nativedb key (post-2944 natives, BUILTIN);
``pinned``   identified by hand from usage, with the evidence (ysc_pins.py);
``import``   a crossmap file the user supplies in ``_tools/cache/nativedb/
             crossmap*.csv|txt`` (lines ``0xUNIVERSAL,0xCURRENT``; any
             source the user chooses; never committed);
``aligned``  derived here, with no exe access: the DLC pack ``mppilot``
             still carries ``pilot_school.ysc`` compiled before the
             re-randomisation (its table uses universal hashes); matching
             its functions against the same functions in the current
             scripts pairs the natives call site by call site;
``skeleton`` like ``aligned`` but matching only the order of native calls,
             string constants and already-identified natives inside a
             function (iterated to a fixpoint; needs 2+ agreeing functions);
``program``  sequence alignment of the whole old and current pilot_school
             (equal runs only, signature-checked, uncontested);
``inferred`` unique by call signature among what is left (argc/retc
             against nativedb params/return), low confidence, reported but
             never used to bind an implementation.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import re
from collections import Counter, defaultdict
from dataclasses import dataclass, field
from pathlib import Path

from .paths import cache_dir
from .ysc import ScriptProgram
from .ysc_ops import CURRENT, Layout, decode, detect_layout, functions
from .ysc_pins import PINS, UNNAMED

NATIVEDB_DIR_NAME = "nativedb"


def nativedb_dir() -> Path:
    return cache_dir() / NATIVEDB_DIR_NAME


@dataclass
class NativeInfo:
    hash: int
    namespace: str
    name: str
    params: list[tuple[str, str]]
    return_type: str
    build: int

    @property
    def full(self) -> str:
        return f"{self.namespace}::{self.name}"

    @property
    def arg_slots(self) -> int:
        return sum(3 if t.replace("*", "").strip() == "Vector3" and not t.endswith("*") else 1 for t, _n in self.params)

    @property
    def ret_slots(self) -> int:
        r = self.return_type.strip()
        if r == "void":
            return 0
        return 3 if r == "Vector3" else 1


def load_nativedb(path: Path | None = None) -> dict[int, NativeInfo]:
    path = path or nativedb_dir() / "natives.json"
    raw = json.loads(path.read_text(encoding="utf-8"))
    out: dict[int, NativeInfo] = {}
    for ns, d in raw.items():
        for h, v in d.items():
            hv = int(h, 16)
            params = [(p["type"], p["name"]) for p in v.get("params", [])]
            out[hv] = NativeInfo(hv, ns, v["name"], params, v.get("return_type", "void"), int(v.get("build", "0") or 0))
    return out


def load_import_crossmaps(directory: Path | None = None) -> dict[int, int]:
    """current -> universal, from user-supplied ``crossmap*`` files."""
    directory = directory or nativedb_dir()
    out: dict[int, int] = {}
    if not directory.is_dir():
        return out
    pat = re.compile(r"0x([0-9A-Fa-f]{1,16})\s*[,;:\s]\s*0x([0-9A-Fa-f]{1,16})")
    for p in sorted(directory.glob("crossmap*")):
        for line in p.read_text(encoding="utf-8", errors="replace").splitlines():
            m = pat.search(line)
            if m:
                uni, cur = int(m.group(1), 16), int(m.group(2), 16)
                out[cur] = uni
    return out


# ---------------------------------------------------------------------------
# Function fingerprints (hash-independent) for cross-build alignment


_PUSH_IMM = ("PUSH_CONST_U8", "PUSH_CONST_S16", "PUSH_CONST_U24", "PUSH_CONST_U32")


def _norm_tokens(prog: ScriptProgram, start: int, end: int, layout: Layout = CURRENT,
                 skel: list | None = None) -> tuple[list[tuple], list[tuple[int, int, int]]]:
    """Tokens of one function with build-specific operands removed, plus its
    native call sites as (argc, retc, hash) in order. Opcodes are compared
    by name so programs of different layouts compare equal."""
    toks: list[tuple] = []
    nats: list[tuple[int, int, int]] = []
    pending_int = None
    code = prog.code
    pc = start
    while pc < end:
        ins = decode(code, pc, layout)
        pc = ins.end
        name = ins.name
        if name == "NATIVE":
            argc, retc, idx = ins.args
            nats.append((argc, retc, prog.natives[idx]))
            toks.append(("NATIVE", argc, retc))
            if skel is not None:
                skel.append(("N", argc, retc, prog.natives[idx]))
        elif name == "STRING" and pending_int is not None:
            toks.pop()
            try:
                s = prog.string_at(pending_int)
            except Exception:  # noqa: BLE001
                s = b"?"
            toks.append(("STR", s))
            if skel is not None:
                skel.append(("S", s))
        elif name == "NOP":
            pass
        elif name.startswith(("GLOBAL_", "STATIC_")) or name == "CALL" or name.endswith("JZ") or name == "J":
            toks.append((name,))
        elif name == "SWITCH":
            toks.append(("SWITCH", tuple(v for v, _t in ins.args)))
        elif name == "ENTER":
            toks.append(("ENTER", ins.args[0], ins.args[1]))
        else:
            toks.append((name, *ins.args))
        pending_int = None
        if name.startswith("PUSH_CONST_") and name[11:].isdigit():
            pending_int = int(name[11:])
        elif name in _PUSH_IMM:
            pending_int = ins.args[0]
    return toks, nats


@dataclass
class FuncPrint:
    key: bytes
    natives: list[tuple[int, int, int]]
    size: int
    skel: tuple = ()  # ("E", argc) then ("N", argc, retc, hash) / ("S", bytes) in code order


def fingerprints(prog: ScriptProgram, layout: Layout | None = None) -> list[FuncPrint]:
    layout = layout or detect_layout(prog)
    out = []
    for f in functions(prog.code, layout):
        skel: list = [("E", f.argc)]
        toks, nats = _norm_tokens(prog, f.start, f.end, layout, skel)
        if not nats:
            continue
        key = hashlib.sha1(repr(toks).encode("latin-1", "replace")).digest()
        out.append(FuncPrint(key, nats, len(toks), tuple(skel)))
    return out


# -- tier 2: native skeletons, iterated ------------------------------------


def skel_key(skel: tuple, known) -> tuple:
    """A skeleton with every native written as its identity when ``known``
    says it is identified (``known(h) -> universal | None``), else as its
    call signature."""
    out = []
    for it in skel:
        if it[0] == "N":
            u = known(it[3])
            out.append(("N", u) if u is not None else ("N", it[1], it[2]))
        else:
            out.append(it)
    return tuple(out)


def _anchored(key: tuple) -> bool:
    """Enough identity to trust a match: a string, an identified native, or
    at least three native calls."""
    n = sum(1 for it in key if it[0] == "N")
    return any(it[0] == "S" for it in key) or any(it[0] == "N" and len(it) == 2 for it in key) or n >= 3


def iterate_skeletons(old_skels: set[tuple], new_skels: set[tuple], table: dict[int, int], db_keys: set[int],
                      rounds: int = 8, min_votes: int = 2) -> dict[int, tuple[int, int]]:
    """Grows ``table`` (current -> universal) by matching skeletons whose
    shape is unique among the old functions. Returns current -> (universal,
    votes) for the entries it added."""
    added: dict[int, tuple[int, int]] = {}
    for _ in range(rounds):
        uni_known = set(table.values())
        idx: dict[tuple, set[tuple[int, ...]]] = defaultdict(set)
        for sk in old_skels:
            k = skel_key(sk, lambda h: h if h in uni_known else None)
            idx[k].add(tuple(it[3] for it in sk if it[0] == "N"))
        votes: dict[int, Counter] = defaultdict(Counter)
        for sk in new_skels:
            k = skel_key(sk, table.get)
            seqs = idx.get(k)
            if not seqs or len(seqs) != 1 or not _anchored(k):
                continue
            seq = next(iter(seqs))
            for it, uni in zip((i for i in sk if i[0] == "N"), seq):
                cur = it[3]
                if cur not in table and uni in db_keys:
                    votes[cur][uni] += 1
        grew = 0
        taken = set(table.values())
        for cur, c in sorted(votes.items(), key=lambda kv: -max(kv[1].values())):
            (uni, n), *rest = c.most_common()
            if n < min_votes or (rest and rest[0][1] * 4 > n) or uni in taken:
                continue
            table[cur] = uni
            taken.add(uni)
            added[cur] = (uni, n)
            grew += 1
        if not grew:
            break
    return added


@dataclass
class AlignResult:
    votes: dict[int, Counter] = field(default_factory=lambda: defaultdict(Counter))  # current -> Counter(universal)
    functions_matched: int = 0


def old_index(old: ScriptProgram, known_universal: set[int], layout: Layout | None = None) -> dict[bytes, tuple[int, ...]]:
    """Fingerprint -> universal native sequence for the functions of a
    pre-randomisation program (keys whose copies disagree are dropped)."""
    by_key: dict[bytes, set[tuple[int, ...]]] = defaultdict(set)
    for fp in fingerprints(old, layout):
        if all(h in known_universal for _a, _r, h in fp.natives):
            by_key[fp.key].add(tuple(h for _a, _r, h in fp.natives))
    return {k: next(iter(v)) for k, v in by_key.items() if len(v) == 1}


def vote_program(prog: ScriptProgram, index: dict[bytes, tuple[int, ...]], res: AlignResult) -> None:
    for fp in fingerprints(prog, CURRENT):
        old_seq = index.get(fp.key)
        if old_seq is None or len(old_seq) != len(fp.natives):
            continue
        res.functions_matched += 1
        for (_a, _r, cur), uni in zip(fp.natives, old_seq):
            res.votes[cur][uni] += 1


def align_programs(old: ScriptProgram, new_progs: list[ScriptProgram], known_universal: set[int],
                   res: AlignResult | None = None, old_layout: Layout | None = None) -> AlignResult:
    """Votes current->universal by pairing identical functions (same
    normalised body) between a pre-randomisation program ``old`` and
    current programs."""
    res = res or AlignResult()
    index = old_index(old, known_universal, old_layout)
    for prog in new_progs:
        vote_program(prog, index, res)
    return res


def program_stream(prog: ScriptProgram, layout: Layout | None, known) -> tuple[list[tuple], list[int | None]]:
    """The whole program as one token stream of skeleton items."""
    toks: list[tuple] = []
    hs: list[int | None] = []
    for fp in fingerprints(prog, layout):
        for it in fp.skel:
            if it[0] == "N":
                u = known(it[3])
                toks.append(("N", u) if u is not None else ("N", it[1], it[2]))
                hs.append(it[3])
            else:
                toks.append(it)
                hs.append(None)
    return toks, hs


def align_streams(old: ScriptProgram, new: ScriptProgram, table: dict[int, int], db: dict[int, NativeInfo],
                  sigs: dict[int, tuple[int, int]], old_layout: Layout | None = None) -> dict[int, tuple[int, int]]:
    """Sequence-aligns two versions of the same script (difflib over the
    skeleton streams) and pairs natives inside equal runs. A pair is kept
    only when the call signature agrees with nativedb and the votes are
    not contested."""
    import difflib

    uni_known = set(table.values())
    ot, oh = program_stream(old, old_layout, lambda h: h if h in uni_known else None)
    nt, nh = program_stream(new, CURRENT, table.get)
    sm = difflib.SequenceMatcher(None, ot, nt, autojunk=False)
    votes: dict[int, Counter] = defaultdict(Counter)
    for tag, i1, i2, j1, j2 in sm.get_opcodes():
        if tag != "equal" or i2 - i1 < 2:
            continue
        for k in range(i2 - i1):
            u, c = oh[i1 + k], nh[j1 + k]
            if u is not None and c is not None and c not in table and u in db:
                votes[c][u] += 1
    out: dict[int, tuple[int, int]] = {}
    taken = set(uni_known)
    old_n = Counter(h for h in oh if h is not None)
    new_n = Counter(h for h in nh if h is not None)
    for c, cnt in sorted(votes.items(), key=lambda kv: -max(kv[1].values())):
        (u, n), *rest = cnt.most_common()
        if (rest and rest[0][1] * 4 > n) or u in taken or not sig_ok(db[u], sigs.get(c)):
            continue
        a, b = old_n[u], new_n[c]
        if not (abs(a - b) <= 3 or min(a, b) * 3 >= max(a, b)):  # same script: similar call counts
            continue
        if n * 4 < min(a, b):  # most occurrences must sit in aligned runs
            continue
        out[c] = (u, n)
        taken.add(u)
    return out


def sig_ok(info: NativeInfo, sig: tuple[int, int] | None) -> bool:
    """Call-site arity agrees with nativedb (unknown arity passes)."""
    if sig is None:
        return True
    return info.arg_slots == sig[0] and info.ret_slots == sig[1]


_W_INDEX: dict[bytes, tuple[int, ...]] = {}


def _w_init(index: dict[bytes, tuple[int, ...]]) -> None:
    global _W_INDEX
    _W_INDEX = index


def _w_vote(job: tuple[str, str]) -> tuple[dict[int, dict[int, int]], int, set]:
    from .ysc import parse_ysc

    name, path = job
    prog = parse_ysc(Path(path).read_bytes(), name)
    res = AlignResult()
    fps = fingerprints(prog, CURRENT)
    for fp in fps:
        old_seq = _W_INDEX.get(fp.key)
        if old_seq is None or len(old_seq) != len(fp.natives):
            continue
        res.functions_matched += 1
        for (_a, _r, cur), uni in zip(fp.natives, old_seq):
            res.votes[cur][uni] += 1
    return {k: dict(v) for k, v in res.votes.items()}, res.functions_matched, {fp.skel for fp in fps}


# ---------------------------------------------------------------------------


@dataclass
class NativeName:
    current: int
    universal: int | None
    source: str  # direct | pinned | import | aligned | program | skeleton | inferred | unknown
    info: NativeInfo | None = None
    votes: int = 0

    @property
    def label(self) -> str:
        if self.info is not None:
            return self.info.full
        return f"0x{self.current:016X}"


class NativeResolver:
    """current hash -> name, with provenance (see module docstring)."""

    def __init__(self, db: dict[int, NativeInfo], table: dict[int, NativeName]) -> None:
        self.db = db
        self.table = table

    def resolve(self, h: int) -> NativeName:
        n = self.table.get(h)
        if n is not None:
            return n
        if h in self.db:
            return NativeName(h, h, "direct", self.db[h])
        return NativeName(h, None, "unknown")

    def name(self, h: int) -> str | None:
        r = self.resolve(h)
        return r.label if r.info else None

    def save(self, path: Path) -> None:
        rows = {
            f"{h:016X}": {"universal": f"{n.universal:016X}" if n.universal is not None else None, "source": n.source,
                          "name": n.label if n.info else None, "votes": n.votes}
            for h, n in sorted(self.table.items())
        }
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(json.dumps(rows, indent=0), encoding="utf-8")

    @classmethod
    def load(cls, path: Path | None = None, db: dict[int, NativeInfo] | None = None) -> "NativeResolver":
        path = path or cache_dir() / "ysc" / "native_names.json"
        db = db if db is not None else load_nativedb()
        table: dict[int, NativeName] = {}
        if path.is_file():
            for k, v in json.loads(path.read_text(encoding="utf-8")).items():
                cur = int(k, 16)
                uni = int(v["universal"], 16) if v["universal"] else None
                table[cur] = NativeName(cur, uni, v["source"], db.get(uni) if uni is not None else None, v.get("votes", 0))
        # pins apply without rebuilding the table (they win over every derived source)
        by_full = {i.full: u for u, i in db.items()}
        pinned_names = set()
        for cur, (full, _why) in PINS.items():
            if full in by_full:
                table[cur] = NativeName(cur, by_full[full], "pinned", db[by_full[full]])
                pinned_names.add(full)
        # a pin is evidence for its name: a derived (program / skeleton / inferred) entry that gave the
        # same name to another hash is displaced (one native per name)
        for cur, n in list(table.items()):
            if n.source in ("aligned", "program", "skeleton", "inferred") and n.info and n.info.full in pinned_names \
                    and PINS.get(cur, ("",))[0] != n.info.full:
                table[cur] = NativeName(cur, None, "displaced", None)
        # derived names the usage audit (ysc_audit) contradicts: left unnamed (an unbound native returns 0,
        # safer than a binding of the wrong native)
        for cur in UNNAMED:
            if cur in table and table[cur].source != "pinned":
                table[cur] = NativeName(cur, None, "unnamed", None)
        return cls(db, table)


def build_table(used: dict[int, tuple[int, int]], db: dict[int, NativeInfo], imported: dict[int, int],
                votes: dict[int, Counter], min_votes: int = 1) -> dict[int, NativeName]:
    """Combines the sources into one current->name table.

    ``used``: every current hash the scripts call -> (argc, retc) seen.
    """
    table: dict[int, NativeName] = {}
    taken: set[int] = set()
    for h in used:
        if h in db:
            table[h] = NativeName(h, h, "direct", db[h])
            taken.add(h)
    by_full = {i.full: u for u, i in db.items()}
    for h, (full, _why) in PINS.items():
        if h in used and h not in table and full in by_full:
            table[h] = NativeName(h, by_full[full], "pinned", db[by_full[full]])
            taken.add(by_full[full])
    for h, uni in imported.items():
        if h in used and h not in table and uni in db:
            table[h] = NativeName(h, uni, "import", db[uni])
            taken.add(uni)
    for h, c in votes.items():
        if h in table or h not in used:
            continue
        (uni, n), *rest = c.most_common()
        if rest and rest[0][1] * 4 > n:  # contested
            continue
        if n >= min_votes and uni in db and uni not in taken:
            table[h] = NativeName(h, uni, "aligned", db[uni], n)
            taken.add(uni)
    # signature-unique inference over the remainder (pre-2944 natives only)
    left_db: dict[tuple[int, int], list[int]] = defaultdict(list)
    for uni, info in db.items():
        if uni not in taken and info.build < 2944 and info.namespace != "BUILTIN":
            left_db[(info.arg_slots, info.ret_slots)].append(uni)
    left_used: dict[tuple[int, int], list[int]] = defaultdict(list)
    for h, sig in used.items():
        if h not in table:
            left_used[sig].append(h)
    for sig, hs in left_used.items():
        cands = left_db.get(sig, [])
        if len(hs) == 1 and len(cands) == 1:
            table[hs[0]] = NativeName(hs[0], cands[0], "inferred", db[cands[0]])
    for h in used:
        table.setdefault(h, NativeName(h, None, "unknown"))
    return table


def main() -> None:
    ap = argparse.ArgumentParser(description="Build the current-hash -> native name table.")
    ap.add_argument("--min-votes", type=int, default=1)
    ap.add_argument("--skel-votes", type=int, default=2)
    a = ap.parse_args()
    from .ysc_install import dlc_scripts, story_scripts

    db = load_nativedb()
    survey = json.loads((cache_dir() / "ysc" / "survey.json").read_text(encoding="utf-8"))
    used: dict[int, tuple[int, int]] = {}
    for r in survey["scripts"].values():
        for h, sig in r["native_sig"].items():
            used[int(h, 16)] = (sig[0], sig[1])
    imported = load_import_crossmaps()
    import os
    from concurrent.futures import ProcessPoolExecutor

    from .ysc_install import raw_cache_dir

    srcs = story_scripts()
    known = set(db)
    index: dict[bytes, tuple[int, ...]] = {}
    old_skels: set[tuple] = set()
    for s in dlc_scripts():
        if s.name == "pilot_school" and "debug" not in s.where:
            op = s.load()
            index.update(old_index(op, known))
            old_skels |= {fp.skel for fp in fingerprints(op)}
    print(f"old functions indexed: {len(index)}")
    jobs = []
    for n in sorted(srcs):
        srcs[n].raw()
        e = srcs[n].entry
        jobs.append((n, str(raw_cache_dir() / f"{n}_{e.offset:x}_{e.size:x}.ysc")))
    res = AlignResult()
    with ProcessPoolExecutor(max(1, (os.cpu_count() or 2) - 1), initializer=_w_init, initargs=(index,)) as ex:
        new_skels: set[tuple] = set()
        for votes, matched, skels in ex.map(_w_vote, jobs, chunksize=4):
            res.functions_matched += matched
            for k, v in votes.items():
                res.votes[k].update(v)
            new_skels |= skels
    print(f"distinct skeletons: old {len(old_skels)}, current {len(new_skels)}")
    table = build_table(used, db, imported, res.votes, a.min_votes)
    cur2uni = {h: n.universal for h, n in table.items() if n.source in ("direct", "pinned", "import", "aligned") and n.universal is not None}
    old_progs = [s.load() for s in dlc_scripts() if s.name == "pilot_school" and "debug" not in s.where]
    new_pair = srcs["pilot_school"].load() if "pilot_school" in srcs else None
    for rnd in range(6):
        added = iterate_skeletons(old_skels, new_skels, cur2uni, set(db), min_votes=a.skel_votes)
        for cur, (uni, n) in list(added.items()):
            if not sig_ok(db[uni], used.get(cur)):
                cur2uni.pop(cur, None)
                added.pop(cur, None)
                continue
            if cur in table and table[cur].source in ("unknown", "inferred"):
                table[cur] = NativeName(cur, uni, "skeleton", db[uni], n)
        grown = len(added)
        if new_pair is not None:
            for op in old_progs:
                for cur, (uni, n) in align_streams(op, new_pair, cur2uni, db, used).items():
                    cur2uni[cur] = uni
                    if cur in table and table[cur].source in ("unknown", "inferred"):
                        table[cur] = NativeName(cur, uni, "program", db[uni], n)
                        grown += 1
        print(f"round {rnd}: +{grown}")
        if not grown:
            break
    # signature inference again over what is still open
    left = {h: used[h] for h, n in table.items() if n.source in ("unknown", "inferred")}
    taken = {n.universal for n in table.values() if n.source not in ("unknown", "inferred")}
    db_left = {u: i for u, i in db.items() if u not in taken}
    for h, n in build_table(left, db_left, {}, {}).items():
        table[h] = n if n.source == "inferred" else NativeName(h, None, "unknown")
    resolver = NativeResolver(db, table)
    resolver.save(cache_dir() / "ysc" / "native_names.json")
    c = Counter(n.source for n in table.values())
    print(f"{len(used)} natives used; functions aligned {res.functions_matched}; sources {dict(c)}")
    agree = Counter((n.source, sig_ok(n.info, used.get(h))) for h, n in table.items() if n.info is not None)
    print("signature agreement by source:", {f"{s}/{ok}": v for (s, ok), v in sorted(agree.items())})
    if imported:
        # cross-check a user-supplied crossmap against our own derivation
        ours = {h: n.universal for h, n in table.items() if n.source in ("aligned", "program", "skeleton")}
        clash = {h: (u, imported[h]) for h, u in ours.items() if h in imported and imported[h] != u}
        both = sum(1 for h in ours if h in imported)
        print(f"imported crossmap: {len(imported)} entries; agrees with {both - len(clash)}/{both} derived pairs")
        for h, (u, v) in list(clash.items())[:20]:
            print(f"  clash 0x{h:016X}: derived {db[u].full}, imported {db[v].full if v in db else hex(v)}")


if __name__ == "__main__":
    main()
