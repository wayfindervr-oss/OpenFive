"""Survey the user's whole GTA V install through the gta5 format layer.

Walks every *.rpf on disk (base game, update, DLC packs) and every RPF nested
inside them, lists every entry, parses every YTYP and YMAP, and reports:

* RPF counts (top-level / nested, by encryption, max depth) and open failures,
* entries by extension,
* archetypes (by kind) and entity placements by LOD level,
* how many YMAP entity archetype hashes resolve to a YTYP archetype,
* parse failures with examples.

Writes ``_tools/cache/survey.json`` and the hash->name dictionary
``_tools/cache/gta5_names.json`` (both derived from game data, gitignored).
Streams entries; archives are never loaded whole. Work is split across
processes by top-level archive.

    _tools\\py\\Scripts\\python.exe converter\\survey.py [--jobs N] [--verify-binaries] [--resources]

``--resources`` also parses every YDR, YDD, YFT and YTD (models and
textures): counts, failures by kind, texture formats (each one decoded),
vertex declarations, vertex/triangle totals per LOD level, and sanity checks
(finite positions, indices in range, vertices inside the declared bounding
box). Any sanity violation counts as a failure.
"""

from __future__ import annotations

import argparse
import json
import os
import re
import sys
import time
import traceback
from collections import Counter, defaultdict
from concurrent.futures import ProcessPoolExecutor, as_completed
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

from gta5.hashes import NameDict, joaat  # noqa: E402
from gta5.keys import ENC_AES, ENC_NG, ENC_NONE, ENC_OPEN, KeyError_, load_keys  # noqa: E402
from gta5.paths import cache_dir, gta5_dir  # noqa: E402
from gta5.rpf import BinaryEntry, ResourceEntry, RpfArchive, find_install_rpfs  # noqa: E402
from gta5.ymap import LOD_LEVELS, parse_ymap  # noqa: E402
from gta5.ytyp import parse_ytyp  # noqa: E402
from gta5 import resources_survey as rsv  # noqa: E402

ENC_NAMES = {ENC_NONE: "none", ENC_OPEN: "open", ENC_AES: "aes", ENC_NG: "ng"}
EXAMPLES_PER_KIND = 5
_NUM = re.compile(r"0x[0-9A-Fa-f]+|\d+")


def error_kind(msg: str) -> str:
    """'path: Type: message 0x60001234 (3/7)' -> 'Type: message N (N/N)'."""
    tail = msg.split(": ", 1)[1] if ": " in msg else msg
    return _NUM.sub("N", tail.splitlines()[0])[:200]


def group_failures(fails: list[str]) -> list[dict]:
    groups: dict[str, list[str]] = {}
    for f in fails:
        groups.setdefault(error_kind(f), []).append(f)
    return [
        {"kind": k, "count": len(v), "examples": v[:EXAMPLES_PER_KIND]}
        for k, v in sorted(groups.items(), key=lambda kv: -len(kv[1]))
    ]


def _err(ex: BaseException) -> str:
    return f"{type(ex).__name__}: {ex}"


def survey_top(path: str, root: str, verify_binaries: bool, resources: bool = False) -> dict:
    """Processes one on-disk RPF and everything nested inside it."""
    keys = load_keys(require_ng=False)
    rel = os.path.relpath(path, root).replace("\\", "/")
    out: dict = {
        "rpf_top": 0,
        "rpf_nested": 0,
        "rpf_by_enc": Counter(),
        "rpf_failed": [],
        "max_depth": 0,
        "entries": 0,
        "dirs": 0,
        "by_ext": Counter(),
        "resource_versions": defaultdict(Counter),
        "names": set(),
        "ytyp_ok": 0,
        "ytyp_pso": 0,
        "ytyp_fail": [],
        "ymap_ok": 0,
        "ymap_pso": 0,
        "ymap_fail": [],
        "arch_kinds": Counter(),
        "arch_hashes": set(),
        "arch_count": 0,
        "mlo_entities": 0,
        "mlo_entity_hashes": Counter(),
        "ent_lod": Counter(),
        "ent_hashes": Counter(),
        "ent_mlo_instances": 0,
        "grass_batches": 0,
        "grass_instances": 0,
        "grass_hashes": Counter(),
        "binary_checked": 0,
        "binary_fail": [],
    }
    if resources:
        out.update(rsv.new_stats())

    def visit(a: RpfArchive, depth: int) -> None:
        out["rpf_by_enc"][ENC_NAMES.get(a.encryption, hex(a.encryption))] += 1
        out["max_depth"] = max(out["max_depth"], depth)
        out["names"].add(a.name)
        for e in a.entries:
            if not isinstance(e, (BinaryEntry, ResourceEntry)):
                out["dirs"] += 1
                if e.name:
                    out["names"].add(e.name)
                continue
            out["entries"] += 1
            ext = e.ext or "(none)"
            out["by_ext"][ext] += 1
            out["names"].add(e.name)
            if isinstance(e, ResourceEntry):
                out["resource_versions"][ext][e.version] += 1
            if isinstance(e, BinaryEntry) and ext == "rpf":
                try:
                    sub = a.open_nested(e)
                except Exception as ex:  # noqa: BLE001
                    out["rpf_failed"].append(f"{a.path}/{a.entry_path(e)}: {_err(ex)}")
                    continue
                out["rpf_nested"] += 1
                visit(sub, depth + 1)
                continue
            if ext in ("ytyp", "ymap"):
                where = f"{a.path}/{a.entry_path(e)}"
                try:
                    src = a.read(e)
                    if ext == "ytyp":
                        y = parse_ytyp(src)
                        out["ytyp_ok"] += 1
                        out["ytyp_pso"] += y.form == "pso"
                        for ar in y.archetypes:
                            out["arch_count"] += 1
                            out["arch_kinds"][ar.kind] += 1
                            out["arch_hashes"].add(ar.name)
                            for me in ar.mlo_entities:
                                out["mlo_entities"] += 1
                                out["mlo_entity_hashes"][me.archetype] += 1
                    else:
                        m = parse_ymap(src)
                        out["ymap_ok"] += 1
                        out["ymap_pso"] += m.form == "pso"
                        for en in m.entities:
                            out["ent_lod"][LOD_LEVELS.get(en.lod_level, str(en.lod_level))] += 1
                            out["ent_hashes"][en.archetype] += 1
                            out["ent_mlo_instances"] += en.is_mlo_instance
                        for gb in m.grass_batches:
                            out["grass_batches"] += 1
                            out["grass_instances"] += gb.count
                            out["grass_hashes"][gb.archetype] += gb.count
                except Exception as ex:  # noqa: BLE001
                    out[f"{ext}_fail"].append(f"{where}: {_err(ex)}")
            elif resources and ext in rsv.EXTS and isinstance(e, ResourceEntry):
                rsv.survey_entry(a, e, out)
            elif verify_binaries and isinstance(e, BinaryEntry) and (e.encrypted or e.size):
                try:
                    data = a.read_binary(e)
                    if len(data) != e.usize:
                        raise ValueError(f"size {len(data)} != {e.usize}")
                    out["binary_checked"] += 1
                except Exception as ex:  # noqa: BLE001
                    out["binary_fail"].append(f"{a.path}/{a.entry_path(e)}: {_err(ex)}")

    try:
        a = RpfArchive.open(path, keys, display_path=rel)
    except Exception as ex:  # noqa: BLE001
        out["rpf_failed"].append(f"{rel}: {_err(ex)}")
        return out
    out["rpf_top"] = 1
    try:
        visit(a, 0)
    except Exception as ex:  # noqa: BLE001
        out["rpf_failed"].append(f"{rel}: walk aborted: {_err(ex)}\n{traceback.format_exc()}")
    finally:
        a.close()
    return out


def merge(total: dict, part: dict) -> None:
    for k, v in part.items():
        if k == "max_depth":
            total[k] = max(total.get(k, 0), v)
        elif isinstance(v, Counter):
            total.setdefault(k, Counter()).update(v)
        elif isinstance(v, set):
            total.setdefault(k, set()).update(v)
        elif isinstance(v, list):
            total.setdefault(k, []).extend(v)
        elif isinstance(v, defaultdict):
            d = total.setdefault(k, defaultdict(Counter))
            for kk, c in v.items():
                d[kk].update(c)
        else:
            total[k] = total.get(k, 0) + v


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--root", type=Path, default=gta5_dir())
    ap.add_argument("--jobs", type=int, default=max(1, min(8, (os.cpu_count() or 2) - 1)))
    ap.add_argument("--verify-binaries", action="store_true",
                    help="also decrypt+inflate every compressed/encrypted binary entry")
    ap.add_argument("--resources", action="store_true",
                    help="also parse every ydr/ydd/yft/ytd and check models and textures")
    ap.add_argument("--only", default=None, help="substring filter on RPF paths (debugging)")
    ap.add_argument("--out", type=Path, default=cache_dir() / "survey.json")
    a = ap.parse_args()

    t0 = time.time()
    try:
        keys = load_keys(require_ng=False)
    except KeyError_ as ex:
        print(f"keys: {ex}", file=sys.stderr)
        return 2
    if not keys.has_ng:
        print("WARNING: NG keys/tables unavailable; NG-encrypted archives will fail to open.", file=sys.stderr)
    if a.resources:
        # archetype boxes (from the asset index) back up the drawable-box check
        from gta5.assets import load_archetype_bounds

        print(f"archetype boxes: {len(load_archetype_bounds())}", flush=True)

    root = str(a.root)
    rpfs = [str(p) for p in find_install_rpfs(a.root)]
    if a.only:
        rpfs = [p for p in rpfs if a.only.lower() in p.lower()]
    # biggest first for better load balance
    rpfs.sort(key=lambda p: -os.path.getsize(p))
    total: dict = {}
    done = 0
    if a.jobs <= 1:
        for p in rpfs:
            merge(total, survey_top(p, root, a.verify_binaries, a.resources))
            done += 1
    else:
        with ProcessPoolExecutor(max_workers=a.jobs) as ex:
            futs = {ex.submit(survey_top, p, root, a.verify_binaries, a.resources): p for p in rpfs}
            for f in as_completed(futs):
                merge(total, f.result())
                done += 1
                if done % 20 == 0 or done == len(rpfs):
                    print(f"  {done}/{len(rpfs)} archives  ({time.time() - t0:.0f}s)", flush=True)

    # names
    nd = NameDict()
    for n in total.get("names", ()):
        nd.add_file_name(n)
    nd.save(str(cache_dir() / "gta5_names.json"))

    arch = total.get("arch_hashes", set())
    ent_h: Counter = total.get("ent_hashes", Counter())
    placements = sum(ent_h.values())
    resolved = sum(c for h, c in ent_h.items() if h in arch)
    uniq = len(ent_h)
    uniq_res = sum(1 for h in ent_h if h in arch)
    unresolved = Counter({h: c for h, c in ent_h.items() if h not in arch})
    mlo_h: Counter = total.get("mlo_entity_hashes", Counter())
    mlo_res = sum(c for h, c in mlo_h.items() if h in arch)

    rpf_total = total.get("rpf_top", 0) + total.get("rpf_nested", 0)
    rpf_failed = total.get("rpf_failed", [])
    ytyp_fail, ymap_fail = total.get("ytyp_fail", []), total.get("ymap_fail", [])
    ytyp_n = total.get("ytyp_ok", 0) + len(ytyp_fail)
    ymap_n = total.get("ymap_ok", 0) + len(ymap_fail)
    lod_order = [LOD_LEVELS[i] for i in (0, 1, 2, 3, 4, 6, 5)]
    ent_lod = total.get("ent_lod", Counter())

    def pct(a_: int, b_: int) -> float:
        return round(100.0 * a_ / b_, 4) if b_ else 0.0

    report = {
        "install": root,
        "elapsed_s": round(time.time() - t0, 1),
        "keys": {"aes": keys.has_aes, "ng": keys.has_ng, "sources": keys.sources},
        "rpf": {
            "on_disk": len(rpfs),
            "top_level_opened": total.get("rpf_top", 0),
            "nested_opened": total.get("rpf_nested", 0),
            "total_opened": rpf_total,
            "failed": len(rpf_failed),
            "opened_pct": pct(rpf_total, rpf_total + len(rpf_failed)),
            "by_encryption": dict(total.get("rpf_by_enc", Counter())),
            "max_nesting_depth": total.get("max_depth", 0),
            "failures_by_kind": group_failures(rpf_failed),
        },
        "entries": {
            "files_listed": total.get("entries", 0),
            "directories": total.get("dirs", 0),
            "by_extension": dict(total.get("by_ext", Counter()).most_common()),
            "resource_versions": {k: dict(v) for k, v in sorted(total.get("resource_versions", {}).items())},
        },
        "ytyp": {
            "files": ytyp_n,
            "parsed": total.get("ytyp_ok", 0),
            "pso_form": total.get("ytyp_pso", 0),
            "failed": len(ytyp_fail),
            "failures_by_kind": group_failures(ytyp_fail),
        },
        "ymap": {
            "files": ymap_n,
            "parsed": total.get("ymap_ok", 0),
            "pso_form": total.get("ymap_pso", 0),
            "failed": len(ymap_fail),
            "failures_by_kind": group_failures(ymap_fail),
        },
        "archetypes": {
            "definitions": total.get("arch_count", 0),
            "unique_hashes": len(arch),
            "by_kind": dict(total.get("arch_kinds", Counter())),
            "mlo_interior_entities": total.get("mlo_entities", 0),
            "mlo_interior_entities_resolved_pct": pct(mlo_res, sum(mlo_h.values())),
        },
        "placements": {
            "total": placements,
            "by_lod_level": {k: ent_lod.get(k, 0) for k in lod_order},
            "mlo_instances": total.get("ent_mlo_instances", 0),
            "grass_batches": total.get("grass_batches", 0),
            "grass_instances": total.get("grass_instances", 0),
            "grass_instances_archetype_resolved_pct": pct(
                sum(c for h, c in total.get("grass_hashes", Counter()).items() if h in arch),
                total.get("grass_instances", 0)),
        },
        "resolution": {
            "placements_resolved": resolved,
            "placements_resolved_pct": pct(resolved, placements),
            "unique_archetype_hashes": uniq,
            "unique_resolved": uniq_res,
            "unique_resolved_pct": pct(uniq_res, uniq),
            "top_unresolved": [
                {"hash": f"0x{h:08X}", "name": nd.get(h), "placements": c} for h, c in unresolved.most_common(25)
            ],
        },
        "binaries_verified": {
            "checked": total.get("binary_checked", 0),
            "failed": len(total.get("binary_fail", [])),
            "failures_by_kind": group_failures(total.get("binary_fail", [])),
        },
        "name_dictionary_size": len(nd),
    }
    if a.resources:
        report["resources"] = rsv.report(total, group_failures)
    a.out.parent.mkdir(parents=True, exist_ok=True)
    a.out.write_text(json.dumps(report, indent=2))
    r = report
    print(json.dumps({k: r[k] for k in ("rpf", "ytyp", "ymap", "archetypes", "placements")}, indent=1)[:4000])
    print(f"resolution: {r['resolution']['placements_resolved_pct']}% of placements, "
          f"{r['resolution']['unique_resolved_pct']}% of unique hashes")
    if a.resources:
        print(json.dumps(rsv.summary(report["resources"]), indent=1))
    print(f"report: {a.out}  ({r['elapsed_s']}s)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
