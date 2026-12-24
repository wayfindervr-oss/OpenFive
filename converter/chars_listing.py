"""Lists the character/animation files of the install (cache only).

    _tools\\py\\Scripts\\python.exe converter\\chars_listing.py

Walks every RPF (in parallel) and writes ``<cache>/chars/listing.json``:
every ``.ycd`` (archive path, entry path, resource version, stored size) and
every file whose path names one of the protagonists (``player_zero``,
``player_one``, ``player_two``) or is a ped metadata file (``peds.meta``,
``peds.ymt``, ``*.ymt`` next to ped models). Also every ``.yed`` (expression
dictionaries: archive path, entry path, resource version) to
``<cache>/chars/yed_listing.json``, which export_chars (the protagonists' facial
idles and gaze rigs) and pedexport (the peds' expressions) read; without it they
silently export no expressions (the 12-07 clean rebuild). Derived from the
player's files, so it is only written to the gitignored cache.
"""

from __future__ import annotations

import json
import os
import sys
import time
from concurrent.futures import ProcessPoolExecutor
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

from gta5.keys import load_keys  # noqa: E402
from gta5.paths import cache_dir, gta5_dir  # noqa: E402
from gta5.rpf import BinaryEntry, ResourceEntry, RpfArchive, find_install_rpfs  # noqa: E402

PLAYERS = ("player_zero", "player_one", "player_two")


def _wanted(path_l: str, ext: str) -> str | None:
    if ext == "ycd":
        return "ycd"
    if any(p in path_l for p in PLAYERS):
        return "player"
    if ext == "ymt" and ("ped" in path_l or "componentpeds" in path_l):
        return "pedmeta"
    if path_l.endswith("peds.meta") or path_l.endswith("peds.ymt") or path_l.endswith("pedpersonality.meta"):
        return "pedmeta"
    if ext == "ymt" and "player" in path_l:
        return "pedmeta"
    return None


def _list_top(path: str, root: str) -> dict:
    keys = load_keys()
    rel = os.path.relpath(path, root).replace("\\", "/")
    out: dict[str, list] = {"ycd": [], "player": [], "pedmeta": [], "yed": [], "errors": []}

    def visit(a: RpfArchive) -> None:
        for e in a.files():
            ext = e.ext
            if isinstance(e, BinaryEntry) and ext == "rpf":
                try:
                    visit(a.open_nested(e))
                except Exception as ex:  # noqa: BLE001
                    out["errors"].append(f"{a.path}/{a.entry_path(e)}: {ex}")
                continue
            ep = a.entry_path(e)
            full_l = f"{a.path}/{ep}".lower()
            if ext == "yed":
                out["yed"].append([a.path, ep, e.version if isinstance(e, ResourceEntry) else -1])
            kind = _wanted(full_l, ext)
            if kind is None:
                continue
            ver = e.version if isinstance(e, ResourceEntry) else -1
            out[kind].append([a.path, ep, ver, e.stored_size])

    try:
        with RpfArchive.open(path, keys, display_path=rel) as a:
            visit(a)
    except Exception as ex:  # noqa: BLE001
        out["errors"].append(f"{rel}: {ex}")
    return out


def listing_path() -> Path:
    return cache_dir() / "chars" / "listing.json"


def build_listing(jobs: int | None = None) -> dict:
    root = gta5_dir()
    rpfs = [str(p) for p in find_install_rpfs(root)]
    rpfs.sort(key=lambda p: -os.path.getsize(p))
    jobs = jobs or max(1, min(8, (os.cpu_count() or 2) - 1))
    total: dict[str, list] = {"ycd": [], "player": [], "pedmeta": [], "yed": [], "errors": []}
    with ProcessPoolExecutor(max_workers=jobs) as ex:
        for part in ex.map(_list_top, rpfs, [str(root)] * len(rpfs)):
            for k, v in part.items():
                total[k].extend(v)
    return total


def load_listing(rebuild: bool = False) -> dict:
    p = listing_path()
    if p.is_file() and not rebuild:
        return json.loads(p.read_text())
    doc = build_listing()
    p.parent.mkdir(parents=True, exist_ok=True)
    yeds = sorted(doc.pop("yed"))
    yed_listing_path().write_text(json.dumps(yeds))
    p.write_text(json.dumps(doc))
    return doc


def yed_listing_path() -> Path:
    return cache_dir() / "chars" / "yed_listing.json"


if __name__ == "__main__":
    t0 = time.time()
    d = load_listing(rebuild=True)
    ny = len(json.loads(yed_listing_path().read_text()))
    print(f"{len(d['ycd'])} ycd, {len(d['player'])} player files, {len(d['pedmeta'])} ped meta, {ny} yed, "
          f"{len(d['errors'])} errors ({time.time() - t0:.0f}s) -> {listing_path()}")
    if not d["ycd"] or not d["player"] or not ny:
        raise SystemExit("the listing is missing a kind of file (keys? install?): nothing may depend on it")
