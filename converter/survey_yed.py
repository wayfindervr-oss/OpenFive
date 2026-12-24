"""Runs every expression of every YED in the install through the expression
interpreter at neutral input (cache only).

    _tools\\py\\Scripts\\python.exe converter\\survey_yed.py

Neutral input: no clip, every control at 0, input quaternions identity, bone
defaults = identity rotation / unit scale (the skeletons are not loaded, so
the bind-pose check only covers translation offsets and scales, which are
skeleton-independent; TrackValid answers yes for every track). Reports: expressions parsed, streams, instructions by
opcode, streams ending with an empty stack, interpreter errors. Needs
``<cache>/chars/yed_listing.json`` (written by the round-4 scan; rebuilt here
when missing). Writes ``<cache>/chars/survey_yed.json``.
"""

from __future__ import annotations

import json
import sys
import time
from collections import Counter
from concurrent.futures import ProcessPoolExecutor
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

from gta5.paths import cache_dir  # noqa: E402


def _list_yeds() -> list:
    from gta5.keys import load_keys
    from gta5.paths import gta5_dir
    from gta5.rpf import BinaryEntry, RpfArchive, find_install_rpfs
    import os

    keys = load_keys()
    out = []
    for path in find_install_rpfs(gta5_dir()):
        def visit(a):
            for e in a.files():
                if isinstance(e, BinaryEntry) and e.ext == "rpf":
                    try:
                        visit(a.open_nested(e))
                    except Exception:  # noqa: BLE001
                        pass
                    continue
                if e.ext == "yed":
                    out.append((a.path, a.entry_path(e), getattr(e, "version", -1)))
        try:
            with RpfArchive.open(path, keys, display_path=os.path.relpath(path, gta5_dir()).replace("\\", "/")) as a:
                visit(a)
        except Exception:  # noqa: BLE001
            pass
    return out


def _survey(items: list) -> dict:
    from gta5.assets import ArchiveCache
    from gta5.exprvm import TrackStore, run_expression
    from gta5.yed import parse_yed

    ac = ArchiveCache()
    st = {"files": 0, "file_fail": [], "expressions": 0, "streams": 0, "balanced": 0, "unbalanced": [],
          "errors": [], "ops": Counter(), "instructions": 0}
    for arch, entry, _v in items:
        st["files"] += 1
        try:
            exprs = parse_yed(ac.read((arch, entry)))
        except Exception as ex:  # noqa: BLE001
            st["file_fail"].append(f"{arch}/{entry}: {ex}")
            continue
        for e in exprs.values():
            st["expressions"] += 1
            for s in e.streams:
                st["streams"] += 1
                st["instructions"] += len(s.instrs)
                for i in s.instrs:
                    st["ops"][i.name] += 1
            try:
                depths = run_expression(e, TrackStore(all_valid=True))
            except Exception as ex:  # noqa: BLE001
                st["errors"].append(f"{entry}:{e.name}: {ex}")
                continue
            for d in depths:
                if d == 0:
                    st["balanced"] += 1
                else:
                    st["unbalanced"].append(f"{entry}:{e.name}: depth {d}")
    ac.close()
    return st


def main() -> None:
    p = cache_dir() / "chars" / "yed_listing.json"
    items = json.loads(p.read_text()) if p.is_file() else _list_yeds()
    t0 = time.time()
    chunks = [items[i::7] for i in range(7)]
    tot = None
    with ProcessPoolExecutor(7) as ex:
        for s in ex.map(_survey, chunks):
            if tot is None:
                tot = s
            else:
                for k, v in s.items():
                    tot[k] = tot[k] + v if not isinstance(v, Counter) else tot[k] + v
    tot["seconds"] = round(time.time() - t0, 1)
    tot["ops"] = dict(tot["ops"].most_common())
    (cache_dir() / "chars" / "survey_yed.json").write_text(json.dumps(tot, indent=1))
    print(json.dumps({k: (len(v) if isinstance(v, list) else v) for k, v in tot.items() if k != "ops"}, indent=1))
    for k in ("unbalanced", "errors", "file_fail"):
        for line in tot[k][:6]:
            print(k, line)


if __name__ == "__main__":
    main()
