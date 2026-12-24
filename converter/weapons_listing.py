"""Lists the combat and police files of the install (cache only).

    _tools\\py\\Scripts\\python.exe converter\\weapons_listing.py

Walks every RPF (in parallel) and writes ``<cache>/weapons/listing.json``:

* ``meta``: weapon and police metadata (``weapons*.meta``, ``weaponcomponents*.meta``,
  ``weaponanimations*.meta``, ``weaponarchetypes*.meta``, ``pickups*.meta``,
  ``dispatch.meta``, ``wanted*.meta``, ``crimeinfo*.meta``, ``dlclist.xml``, ``content.xml``,
  ``setup2.xml``) with archive path, entry path, resource version (-1 = binary) and stored size;
* ``models``: every ``.ydr`` / ``.ytd`` / ``.ydd`` inside a ``weapons.rpf`` archive.

Derived from the player's files, so it is only written to the gitignored cache.
"""

from __future__ import annotations

import json
import os
import re
import sys
import time
from concurrent.futures import ProcessPoolExecutor
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

from gta5.keys import load_keys  # noqa: E402
from gta5.paths import cache_dir, gta5_dir  # noqa: E402
from gta5.rpf import BinaryEntry, ResourceEntry, RpfArchive, find_install_rpfs  # noqa: E402

META_RE = re.compile(
    # weapon*.meta: the DLC packs' own weapon files are named after the weapon too (mpapartment's weaponRevolver.meta,
    # weaponSwitchblade.meta: content.xml WEAPONINFO_FILE), not only weapons*.meta; shop_weapon.meta: the DLC shop items
    r"(^|/)(weapon[^/]*\.meta|shop_weapon[^/]*\.meta|"
    r"weaponarchetypes[^/]*\.meta|pickups[^/]*\.meta|dispatch[^/]*\.meta|wanted[^/]*\.meta|"
    r"crimeinfo[^/]*\.meta|dlclist\.xml|content\.xml|setup2\.xml|loadouts[^/]*\.meta)$")


def _kind(full_l: str, ext: str) -> str | None:
    if META_RE.search(full_l):
        return "meta"
    if ext in ("ydr", "ytd", "ydd") and "/weapons.rpf/" in full_l:
        return "models"
    return None


def _list_top(path: str, root: str) -> dict:
    keys = load_keys()
    rel = os.path.relpath(path, root).replace("\\", "/")
    out: dict[str, list] = {"meta": [], "models": [], "errors": []}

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
            kind = _kind(full_l, ext)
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
    return cache_dir() / "weapons" / "listing.json"


def build_listing(jobs: int | None = None) -> dict:
    root = gta5_dir()
    rpfs = [str(p) for p in find_install_rpfs(root)]
    rpfs.sort(key=lambda p: -os.path.getsize(p))
    jobs = jobs or max(1, min(8, (os.cpu_count() or 2) - 1))
    total: dict[str, list] = {"meta": [], "models": [], "errors": []}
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
    p.write_text(json.dumps(doc))
    return doc


if __name__ == "__main__":
    t0 = time.time()
    d = load_listing(rebuild=True)
    print(f"{len(d['meta'])} meta files, {len(d['models'])} weapon models/txds, "
          f"{len(d['errors'])} errors ({time.time() - t0:.0f}s) -> {listing_path()}")
