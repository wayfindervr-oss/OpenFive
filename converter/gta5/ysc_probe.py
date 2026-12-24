"""In-game native probe: plan and analysis (``python -m gta5.ysc_probe plan|analyze``).

Tells candidate natives apart by behaviour in the user's running game (story
mode), through ScriptHookVDotNet's ordinary ``Function.Call`` only
(tools/gta5_capture/QuestCityNativeProbe.3.cs):

* the unnamed native T is called by its *current* hash (the one in this
  build's scripts) and each candidate X by its *universal* hash (ScriptHookV
  translates those), with identical arguments, several argument sets each;
* only read-only queries are probed: T must look like a getter (returns a
  value, no pointer arguments at its call sites) and every candidate's name
  must be a query (GET_/IS_/HAS_/DOES_/ARE_/CAN_/WAS_...);
* stage 0 checks that ScriptHookV passes a current hash through, with a pair
  we know (PLAYER_PED_ID and others named by alignment).

``plan`` writes ``<repo>\\bar\\native_probe.txt`` (one target per line:
``T;R;C1,C2,..;argset|argset``, argset tokens ``i:<int>``, ``f:<float>``,
``ped`` (player ped), ``plr`` (player index), ``veh`` (player's vehicle or 0)).
The game writes ``bar\\reference\\native_probe.csv``
(``target,callee,argset,result``); ``analyze`` reads it: a candidate whose
results equal T's on every argset, with T's results varying, is the name.
"""

from __future__ import annotations

import argparse
import csv
import json
import re
from collections import Counter, defaultdict
from dataclasses import dataclass
from pathlib import Path

from .paths import cache_dir
from .ysc_evidence import load as load_evidence
from .ysc_natives import NativeResolver, load_nativedb
from .ysc_types import PTR, Profile

BAR = Path(__file__).resolve().parents[2] / "bar"
QUERY = re.compile(r"^_?(GET|IS|HAS|DOES|ARE|CAN|WAS)_")
# Never called by the probe, as candidates or as plausible identities of a target: anything online, or
# that can load, stream, save, upload, start a process or otherwise block or yield.
UNSAFE_NS = ("NETWORK", "NETSHOPPING", "SAVEMIGRATION", "SOCIALCLUB", "MONEY", "STATS", "DLC", "LOBBY",
             "DATAFILE", "APP", "RECORDING", "REPLAY", "LOADINGSCREEN", "BRAIN")
UNSAFE_WORD = re.compile(r"LOAD|STREAM|REQUEST|SAVE|DOWNLOAD|UPLOAD|UGC|CLOUD|PHOTO|TAKE_|BEGIN_|END_|"
                         r"QUEUE|SPAWNPOINT|NETWORK|NET_|SESSION|TRANSACTION|CATALOG|INSTALL|BENCHMARK|"
                         r"MEMORY_CARD|ASYNC|SOCIAL|ONLINE|GAMER|HEADSHOT|TELEMETRY|POLICIES|STORE|PROFILE|"
                         r"CREDITS|SIGNED|ACHIEVEMENT|PRESENCE|FRIEND|CLAN|_SC_|^SC_|MP_|_MP")
MP_SCRIPT = re.compile(r"^(fm|am|gb|freemode|net|mp|fmmc|apparcade|business|tuner|fixer|gunrunning|heist_island)")
ENTITY_TYPES = {"Ped": "ped", "Entity": "ped", "Player": "plr", "Vehicle": "veh"}
MAX_ARGSETS = 4


def ret_kind(t: str) -> str:
    t = t.strip()
    return {"float": "f", "BOOL": "b", "Vector3": "v"}.get(t, "i")


def _argsets(argc: int, ev: dict, rt: list[dict] | None) -> list[list[str]]:
    """Argument sets from the target's own call sites: entity kinds seen at run time, else the
    constants scripts pass, else 0 / 1. Never anything the target was not seen to receive."""
    per_pos: list[list[str]] = []
    for pos in range(argc):
        kinds: dict = rt[pos] if rt and pos < len(rt) else {}
        top = max(kinds, key=kinds.get) if kinds else ""
        consts = ev["consts"][pos] if pos < len(ev["consts"]) else {}
        vals = [int(v) for v, _c in Counter({int(k): c for k, c in consts.items()}).most_common(MAX_ARGSETS)]
        if top in ("ped", "veh"):
            per_pos.append([top])
        elif top == "float":
            per_pos.append([f"f:{float(v)}" for v in vals] or ["f:0.0", "f:1.0"])
        elif vals:
            per_pos.append([f"i:{v}" for v in vals])
        else:
            per_pos.append(["i:0", "i:1"])
    sets = []
    for k in range(MAX_ARGSETS):
        s = [opts[k % len(opts)] for opts in per_pos]
        if s not in sets:
            sets.append(s)
    return sets


@dataclass(frozen=True)
class Lead:
    """A target named by hand-read call sites rather than by ``candidates.json``: its argument
    sets and the signature its candidates must have (every unnamed nativedb query native with
    that signature is probed), plus already-named natives probed alongside as controls."""

    argsets: tuple[str, ...]
    params: tuple[tuple[str, ...], ...]
    ret: str
    controls: tuple[str, ...] = ()
    note: str = ""


# Run the plan once per situation (flag file label): foot, vehicle, phone, cutscene.
LEADS: dict[int, Lead] = {
    0xFB1E434B5C3D0CEE: Lead(("plr",), (("Player",),), "BOOL", ("IS_PLAYER_CONTROL_ON", "IS_PLAYER_PLAYING"),
                             "first half of the 'player free for a scripted moment' gate, prologue1 0x7E392"),
    0xF7C1BF3F9EB7C65E: Lead(("plr",), (("Player",),), "BOOL", ("IS_PLAYER_CONTROL_ON", "IS_PLAYER_PLAYING"),
                             "second half of the same gate, prologue1 0x7E3A2"),
    0x94A7730DEC6E86C8: Lead(("",), ((),), "BOOL",
                             ("IS_PLAYER_SWITCH_IN_PROGRESS", "IS_CUTSCENE_ACTIVE", "IS_CUTSCENE_PLAYING"),
                             "gate opener, true -> refuse, prologue1 0x7E2D2"),
    0x032CEF99C0D59B73: Lead(("veh",), (("Vehicle",), ("Entity",)), "float", (),
                             "player's vehicle, accepted inside 0.95..1.011, prologue1 0x7E35F"),
    0x8BF5256C439DF778: Lead(("ped",), (("Ped",),), "BOOL", (),
                             "true only while the player ragdolls (probe round 2); armenian2 trigger 53 and the buddy "
                             "locate helper 0x4F788; candidates: the unnamed (Ped) -> BOOL queries (ragdoll / fall / "
                             "get-up family among them)"),
}
def safe_query(info) -> bool:
    """A pure getter by name and type: query prefix, a return value, no pointer parameters, and
    nothing online or that can load, stream, save or otherwise block."""
    return (bool(QUERY.match(info.name)) and info.return_type.strip() not in ("void", "")
            and not any(t.strip().endswith("*") for t, _ in info.params)
            and not info.namespace.startswith(UNSAFE_NS) and not UNSAFE_WORD.search(info.name))


def lead_lines(db: dict, resolver: NativeResolver) -> list[str]:
    named = {n.info.hash for n in resolver.table.values() if n.info}
    by_name = {i.name: i for i in db.values()}
    out = []
    for h, lead in LEADS.items():
        infos = [i for i in db.values() if i.hash not in named and safe_query(i)
                 and i.return_type.strip() == lead.ret and tuple(t.strip() for t, _ in i.params) in lead.params]
        infos.sort(key=lambda i: i.full)
        infos += [by_name[c] for c in lead.controls if c in by_name and safe_query(by_name[c])]
        out.append(f"# lead 0x{h:016X}: {lead.note}")
        out.append(f"0x{h:016X};{ret_kind(lead.ret)};{','.join(f'0x{i.hash:016X}' for i in infos)};"
                   f"{'|'.join(lead.argsets)}")
    return out


_FITS = {"ped": {"Ped", "Entity", "Any"}, "veh": {"Vehicle", "Entity", "Any"}, "plr": {"Player", "Any"},
         "f": {"float", "Any"}, "i": {"int", "Hash", "BOOL", "Any", "Player", "Blip", "Cam", "Interior"}}


def _fits(info, argset: list[str]) -> bool:
    flat = []
    for t, _n in info.params:
        flat += ["float"] * 3 if t.strip() == "Vector3" else [t.strip()]
    if len(flat) != len(argset):
        return False
    for tok, ty in zip(argset, flat):
        kind = tok.split(":")[0]
        if ty not in _FITS.get(kind, set()):
            return False
    return True


def plan(path: Path, top: int) -> int:
    db = load_nativedb()
    resolver = NativeResolver.load(db=db)
    cands = json.loads((cache_dir() / "ysc" / "candidates.json").read_text(encoding="utf-8"))
    ev = load_evidence()
    rt_path = cache_dir() / "ysc" / "runtime_args.json"
    runtime = {k[2:].upper(): v for k, v in json.loads(rt_path.read_text(encoding="utf-8")).items()
               if k.startswith("0x") and "|" not in k} if rt_path.is_file() else {}
    prof_path = cache_dir() / "ysc" / "profiles.json"
    profs = {k: Profile.from_json(v) for k, v in json.loads(prof_path.read_text()).items()} if prof_path.is_file() else {}
    by_full = {i.full: i for i in db.values()}
    lines = []
    # stage 0: pairs we already know (passthrough check)
    for cur, n in list(resolver.table.items()):
        if n.source in ("aligned", "pinned") and n.info and n.info.name in ("PLAYER_PED_ID", "PLAYER_ID", "GET_GAME_TIMER",
                                                                             "GET_FRAME_COUNT", "GET_CLOCK_HOURS"):
            lines.append(f"0x{cur:016X};{ret_kind(n.info.return_type)};0x{n.universal:016X};")
    leads = lead_lines(db, resolver)
    lines += leads
    targets: list[tuple[int, int, str]] = []  # (risk, rank, line)
    for rank, (h, c) in enumerate(cands.items()):
        if int(h, 16) in LEADS:
            continue
        if len(targets) >= top:
            break
        if not c["candidates"] or c["sig"][1] == 0:
            continue
        prof = profs.get(h)
        if prof is not None and any(PTR in pos for pos in prof.args):
            continue  # pointer arguments: not safe to call blind
        names = [n for _s, n, _w in c["candidates"][:5]]
        infos = [by_full[n] for n in names if n in by_full]
        if not all(safe_query(i) for i in infos):
            continue  # the target itself may be one of the unsafe ones: never call it
        if len(infos) < 2:
            continue
        sets = _argsets(c["sig"][0], ev[h], runtime.get(h))
        infos = [i for i in infos if all(_fits(i, s) for s in sets)]
        if len(infos) < 2:
            continue
        argtxt = "|".join(",".join(s) for s in sets)
        line = f"0x{h};{ret_kind(infos[0].return_type)};{','.join(f'0x{i.hash:016X}' for i in infos)};{argtxt}"
        targets.append((target_risk(sets, ev[h]), rank, line))
    targets.sort()
    lines += [line for _r, _k, line in targets]
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text("\n".join(lines) + "\n", encoding="utf-8")
    print(f"probe plan: {len(leads) // 2} leads + {len(targets)} targets (risk "
          f"{dict(sorted(Counter(r for r, _k, _l in targets).items()))}) "
          f"+ {len(lines) - len(targets) - len(leads)} known pairs -> {path}")
    return len(targets)


def target_risk(sets: list[list[str]], ev: dict) -> int:
    """Run order, safest first: entity or no arguments (0), hashes and floats (1), small integers that
    may be pool indices or ids (2); +2 when most call sites are in multiplayer scripts."""
    risk = 0
    for s in sets:
        for tok in s:
            if tok.startswith("f:"):
                risk = max(risk, 1)
            elif tok.startswith("i:"):
                risk = max(risk, 1 if abs(int(tok[2:])) > 0xFFFF else 2)
    scripts: dict = ev.get("scripts", {})
    mp = sum(n for s, n in scripts.items() if MP_SCRIPT.match(s))
    if scripts and mp * 2 > sum(scripts.values()):
        risk += 2
    return risk


def result_files(path: Path) -> list[Path]:
    """``native_probe.csv`` plus every labelled run ``native_probe.<situation>.csv`` beside it."""
    files = sorted(path.parent.glob(f"{path.stem}.*{path.suffix}"))
    return ([path] if path.is_file() else []) + files


def analyze(path: Path) -> dict:
    """Merges every situation's results: an argset is keyed ``<situation>/<argset>``, so a match has
    to hold in all situations, and a result that flips between situations counts as varied."""
    db = load_nativedb()
    rows = defaultdict(lambda: defaultdict(dict))  # target -> callee -> situation/argset -> result
    for fp in result_files(path):
        label = fp.name[len(path.stem) + 1:-len(path.suffix)] if fp != path else "-"
        with open(fp, encoding="utf-8") as f:
            for r in csv.reader(f):
                if len(r) < 4 or r[0] == "target":
                    continue
                rows[r[0]][r[1]][f"{label}/{r[2]}"] = r[3]
    # first-generation rows (argset without a round, "0") sit beside the round-keyed ones ("0.0") of later
    # runs of the same state; keep only the round-keyed ones there
    for by_callee in rows.values():
        keys = {k for res in by_callee.values() for k in res}
        dotted = {k.split("/")[0] for k in keys if "." in k.split("/", 1)[1]}
        for res in by_callee.values():
            for k in [k for k in res if "." not in k.split("/", 1)[1] and k.split("/")[0] in dotted]:
                del res[k]
    named = named_hashes(db)
    verdicts = {}
    for target, by_callee in rows.items():
        # the state vector: the target's result in every situation/argset/round that returned
        mine = {k: v for k, v in by_callee.get("target", {}).items() if not _failed(v)}
        hung = sorted(c for c, res in by_callee.items() if any(v == "hang" for v in res.values()))
        varied = len(set(mine.values())) > 1
        matches = [c for c, res in by_callee.items()
                   if c != "target" and mine and all(res.get(k) == v for k, v in mine.items())]
        # already-named natives are controls: the verdict is about the unnamed candidates
        fresh = [c for c in matches if int(c, 16) not in named]
        verdict = "unique" if len(fresh) == 1 else ("ambiguous" if fresh else "none")
        names = [db[int(c, 16)].full + (" (named)" if int(c, 16) in named else "")
                 for c in matches if int(c, 16) in db]
        states = sorted({k.split("/")[0] for k in mine})
        flips = sorted({k.split("/")[0] for k in mine if mine[k] != Counter(mine.values()).most_common(1)[0][0]})
        # candidates that agree wherever both were called but miss some of the target's calls (a state run
        # before the candidate joined the plan): not a match yet, but not ruled out either
        partial = []
        for c, res in by_callee.items():
            if c == "target" or c in matches:
                continue
            common = [k for k in mine if k in res and not _failed(res[k])]
            if common and len(common) < len(mine) and all(res[k] == mine[k] for k in common):
                nm = db[int(c, 16)].full if int(c, 16) in db else c
                partial.append(f"{nm} ({len(common)}/{len(mine)})")
        verdicts[target] = {"verdict": verdict, "varied": varied, "matches": names, "hung": hung,
                            "states": states, "flips_in": flips, "untested": sorted(partial)}
        print(f"{target}: {verdict}{' (results vary' + (f' in {flips}' if flips else '') + ')' if varied else ' (constant results: weak)'}"
              f" {names}{f' hung: {hung}' if hung else ''}")
        if partial:
            print(f"    consistent where called, not called everywhere: {sorted(partial)}")
    return verdicts


def named_hashes(db: dict) -> set[int]:
    """Universal hashes of natives this build already names (probed only as controls)."""
    try:
        return {n.info.hash for n in NativeResolver.load(db=db).table.values() if n.info}
    except Exception:  # noqa: BLE001 - analysis still works without the resolver cache
        return set()


def _failed(result: str) -> bool:
    return result == "hang" or result.startswith("error")


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("mode", choices=["plan", "analyze"])
    ap.add_argument("--top", type=int, default=150)
    ap.add_argument("--out", type=Path, default=BAR / "native_probe.txt")
    ap.add_argument("--results", type=Path, default=BAR / "reference" / "native_probe.csv")
    a = ap.parse_args()
    if a.mode == "plan":
        plan(a.out, a.top)
    else:
        analyze(a.results)


if __name__ == "__main__":
    main()
