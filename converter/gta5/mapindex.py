"""Install-wide YMAP index: every map-data file with its extents, parent and
all of its entity placements, so a camera pose can be resolved to the set of
entities the game would stream there without re-reading 19k files.

Written only to the gitignored cache (``_tools/cache/gta5_ymaps.json`` and
``gta5_ymap_entities.npy``); derived from the player's own files.

Also records where a few data files live (``water.xml``, the timecycle
``w_*.xml`` files, ``visualsettings.dat``), found through the archive layer.

    _tools\\py\\Scripts\\python.exe -m gta5.mapindex        (from converter/)
"""

from __future__ import annotations

import json
import os
import sys
import time
from concurrent.futures import ProcessPoolExecutor
from pathlib import Path

import numpy as np

from .assets import _priority
from .hashes import joaat
from .keys import load_keys
from .paths import cache_dir, gta5_dir
from .rpf import BinaryEntry, RpfArchive, find_install_rpfs
from .ymap import parse_ymap

MAPINDEX_VERSION = 3

ENTITY_DTYPE = np.dtype([
    ("ymap", "<i4"),  # index into the ymap list
    ("index", "<i4"),  # index of the entity inside its ymap
    ("archetype", "<u4"),
    ("pos", "<f4", (3,)),
    ("rot", "<f4", (4,)),  # quaternion x, y, z, w as stored
    ("scale_xy", "<f4"),
    ("scale_z", "<f4"),
    ("flags", "<u4"),
    ("parent_index", "<i4"),
    ("lod_dist", "<f4"),
    ("child_lod_dist", "<f4"),
    ("lod_level", "<i4"),
    ("num_children", "<i4"),
    ("priority", "<i4"),
    ("mlo", "u1"),
])

DATA_FILES = ("water.xml", "visualsettings.dat", "timecycle_mods_1.xml", "watertune.xml", "content.xml", "setup2.xml",
              "dlclist.xml", "extratitleupdatedata.meta", "gta5_cache_y.dat", "gta5_cache_ybn.dat")


def _want_data(name: str, path: str) -> bool:
    n = name.lower()
    p = path.lower()
    if n in DATA_FILES:
        return True
    return "timecycle" in p and n.endswith(".xml")


def _index_top(path: str, root: str) -> dict:
    keys = load_keys()
    rel = os.path.relpath(path, root).replace("\\", "/")
    ymaps: list[dict] = []
    ents: list[np.ndarray] = []
    data_files: list[tuple[str, str, str]] = []
    errors: list[str] = []

    def visit(a: RpfArchive) -> None:
        for e in a.files():
            ext = e.ext
            if isinstance(e, BinaryEntry) and ext == "rpf":
                try:
                    visit(a.open_nested(e))
                except Exception as ex:  # noqa: BLE001
                    errors.append(f"{a.path}/{a.entry_path(e)}: {ex}")
                continue
            if ext != "ymap":
                ep = a.entry_path(e)
                if _want_data(e.name, ep):
                    data_files.append((e.name.lower(), a.path, ep))
                continue
            ep = a.entry_path(e)
            try:
                y = parse_ymap(a.read(e))
            except Exception as ex:  # noqa: BLE001
                errors.append(f"{a.path}/{ep}: {ex}")
                continue
            stem = e.name.lower().rsplit(".", 1)[0]
            local_id = len(ymaps)
            ymaps.append({
                "name": stem,
                "hash": joaat(stem),
                "loc": [a.path, ep],
                "prio": _priority(a.path),
                "parent": y.parent,
                "flags": y.flags,
                "content_flags": y.content_flags,
                "smin": list(y.streaming_extents_min),
                "smax": list(y.streaming_extents_max),
                "emin": list(y.entities_extents_min),
                "emax": list(y.entities_extents_max),
                "n_entities": len(y.entities),
                "grass": [
                    {"archetype": b.archetype, "min": list(b.aabb_min), "max": list(b.aabb_max),
                     "count": b.count, "lod_dist": b.lod_dist}
                    for b in y.grass_batches
                ],
            })
            if y.entities:
                arr = np.zeros(len(y.entities), dtype=ENTITY_DTYPE)
                for i, en in enumerate(y.entities):
                    arr[i] = (local_id, i, en.archetype, en.position, en.rotation, en.scale_xy, en.scale_z,
                              en.flags & 0xFFFFFFFF, en.parent_index, en.lod_dist, en.child_lod_dist,
                              en.lod_level, en.num_children, en.priority_level, int(en.is_mlo_instance))
                ents.append(arr)

    try:
        with RpfArchive.open(path, keys, display_path=rel) as a:
            visit(a)
    except Exception as ex:  # noqa: BLE001
        errors.append(f"{rel}: {ex}")
    ent = np.concatenate(ents) if ents else np.zeros(0, dtype=ENTITY_DTYPE)
    return {"ymaps": ymaps, "entities": ent, "data_files": data_files, "errors": errors}


def index_paths() -> tuple[Path, Path]:
    return cache_dir() / "gta5_ymaps.json", cache_dir() / "gta5_ymap_entities.npy"


def build(jobs: int | None = None, verbose: bool = True) -> None:
    root = gta5_dir()
    rpfs = [str(p) for p in find_install_rpfs(root)]
    rpfs.sort(key=lambda p: -os.path.getsize(p))
    jobs = jobs or max(1, min(8, (os.cpu_count() or 2) - 1))
    ymaps: list[dict] = []
    ents: list[np.ndarray] = []
    data_files: list = []
    errors: list[str] = []
    t0 = time.time()
    with ProcessPoolExecutor(max_workers=jobs) as ex:
        for part in ex.map(_index_top, rpfs, [str(root)] * len(rpfs)):
            base = len(ymaps)
            ymaps.extend(part["ymaps"])
            e = part["entities"]
            if len(e):
                e = e.copy()
                e["ymap"] += base
                ents.append(e)
            data_files.extend(part["data_files"])
            errors.extend(part["errors"])
    ent = np.concatenate(ents) if ents else np.zeros(0, dtype=ENTITY_DTYPE)
    jp, npp = index_paths()
    jp.parent.mkdir(parents=True, exist_ok=True)
    np.save(npp, ent)
    jp.write_text(json.dumps({"version": MAPINDEX_VERSION, "ymaps": ymaps, "data_files": data_files,
                              "errors": errors}))
    if verbose:
        print(f"ymap index: {len(ymaps)} ymaps, {len(ent)} entities, {len(data_files)} data files, "
              f"{len(errors)} errors ({time.time() - t0:.0f}s)")
        for e in errors[:10]:
            print("  ", e)


def load() -> tuple[list[dict], np.ndarray, list]:
    jp, npp = index_paths()
    if not jp.is_file() or not npp.is_file():
        build()
    doc = json.loads(jp.read_text())
    if doc.get("version") != MAPINDEX_VERSION:
        build()
        doc = json.loads(jp.read_text())
    return doc["ymaps"], np.load(npp), doc["data_files"]


if __name__ == "__main__":
    sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
    build()
