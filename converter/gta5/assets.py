"""Install-wide asset index: where every model, texture dictionary and
archetype lives, plus the parent texture-dictionary chain.

The index is derived from the player's own files, so it is only written to
the gitignored cache (``_tools/cache/gta5_assets.json``). Build it with
``python -m gta5.assets`` (or ``AssetIndex.load_or_build()``).

Locations are ``(archive_path, entry_path)`` where ``archive_path`` is the
``RpfArchive.path`` chain relative to the install, e.g.
``x64i.rpf/levels/gta5/_citye/citye_xr.rpf``; nested archives are reopened by
walking the chain.

Override order: when one name exists in several archives, the patch/DLC copy
wins (``update/`` first, then DLC ``patch`` packs, then other DLC packs, then
the base game), matching how the game mounts them.

Parent texture dictionaries ("gtxd"): ``CMapParentTxds`` documents
(``gtxd.meta`` XML in the base game and ``gtxd.ymt``/``.meta`` in packs) list
``<Item><parent>p</parent><child>c</child></Item>`` pairs; a texture missing
from a child dictionary is looked up in its parent, recursively. DLC
``_manifest.ymf`` files may also carry ``txdRelationships``.
"""

from __future__ import annotations

import json
import os
import re
import sys
import time
from concurrent.futures import ProcessPoolExecutor
from dataclasses import asdict, dataclass, field
from pathlib import Path

import numpy as np

from .hashes import as_hash, joaat
from .keys import load_keys
from .meta import Meta, Pso, is_pso
from .rbf import is_rbf, parent_txds, parse_rbf
from .paths import cache_dir, gta5_dir
from .rpf import BinaryEntry, ResourceEntry, RpfArchive, find_install_rpfs
from .ytyp import parse_ytyp

INDEX_EXTS = ("ydr", "ydd", "yft", "ytd", "ytyp", "ybn")
INDEX_VERSION = 2


def _priority(archive_path: str) -> int:
    p = archive_path.lower()
    if p.startswith("update/"):
        return 0
    if "dlcpacks" in p and "patch" in p:
        return 1
    if "dlcpacks" in p:
        return 2
    return 3


@dataclass
class ArchetypeInfo:
    name: str  # hex hash
    kind: str
    ytyp: str  # "archive_path|entry_path"
    drawable_dictionary: int
    texture_dictionary: int
    asset_name: int
    asset_type: int
    lod_dist: float
    bb_min: tuple
    bb_max: tuple


@dataclass
class AssetIndex:
    files: dict[str, dict[int, list[tuple[str, str]]]] = field(default_factory=dict)  # ext -> hash -> locations
    names: dict[int, str] = field(default_factory=dict)  # hash -> file stem
    archetypes: dict[int, dict] = field(default_factory=dict)
    parent_txd: dict[int, int] = field(default_factory=dict)  # child txd hash -> parent txd hash
    gtxd_sources: list[str] = field(default_factory=list)

    # -- lookups ------------------------------------------------------------
    def locate(self, ext: str, name_or_hash: str | int) -> tuple[str, str] | None:
        h = joaat(name_or_hash) if isinstance(name_or_hash, str) else name_or_hash
        locs = self.files.get(ext, {}).get(h)
        if not locs:
            return None
        return min(locs, key=lambda l: (_priority(l[0]), l[0]))

    def name(self, h: int) -> str:
        return self.names.get(h, f"0x{h:08X}")

    def archetype(self, name_or_hash: str | int) -> dict | None:
        h = joaat(name_or_hash) if isinstance(name_or_hash, str) else name_or_hash
        return self.archetypes.get(h)

    def txd_chain(self, txd_hash: int) -> list[int]:
        out, seen = [], set()
        h = txd_hash
        while h and h not in seen:
            out.append(h)
            seen.add(h)
            h = self.parent_txd.get(h, 0)
        return out

    # -- persistence --------------------------------------------------------
    def save(self, path: Path) -> None:
        path.parent.mkdir(parents=True, exist_ok=True)
        doc = {
            "version": INDEX_VERSION,
            "files": {e: {f"{h:08x}": v for h, v in m.items()} for e, m in self.files.items()},
            "names": {f"{h:08x}": n for h, n in self.names.items()},
            "archetypes": {f"{h:08x}": a for h, a in self.archetypes.items()},
            "parent_txd": {f"{h:08x}": f"{p:08x}" for h, p in self.parent_txd.items()},
            "gtxd_sources": self.gtxd_sources,
        }
        tmp = path.with_suffix(".tmp")
        tmp.write_text(json.dumps(doc))
        os.replace(tmp, path)

    @classmethod
    def load(cls, path: Path) -> "AssetIndex":
        doc = json.loads(path.read_text())
        if doc.get("version") != INDEX_VERSION:
            raise ValueError("stale asset index")
        return cls(
            files={e: {int(h, 16): [tuple(x) for x in v] for h, v in m.items()} for e, m in doc["files"].items()},
            names={int(h, 16): n for h, n in doc["names"].items()},
            archetypes={int(h, 16): a for h, a in doc["archetypes"].items()},
            parent_txd={int(h, 16): int(p, 16) for h, p in doc["parent_txd"].items()},
            gtxd_sources=doc.get("gtxd_sources", []),
        )

    @classmethod
    def default_path(cls) -> Path:
        return cache_dir() / "gta5_assets.json"

    @classmethod
    def load_or_build(cls, rebuild: bool = False, jobs: int | None = None) -> "AssetIndex":
        p = cls.default_path()
        if p.is_file() and not rebuild:
            try:
                return cls.load(p)
            except (ValueError, KeyError):
                pass
        idx = build_index(jobs=jobs)
        idx.save(p)
        save_archetype_bounds(idx)
        return idx


def archetype_bounds_path() -> Path:
    return cache_dir() / "gta5_archetype_bounds.npy"


def save_archetype_bounds(idx: AssetIndex) -> None:
    """Compact (hash, bbMin xyz, bbMax xyz) table for fast lookups in workers."""
    rows = np.zeros((len(idx.archetypes), 7), dtype=np.float64)
    for i, (h, a) in enumerate(idx.archetypes.items()):
        rows[i, 0] = h
        rows[i, 1:4] = a["bb_min"][:3]
        rows[i, 4:7] = a["bb_max"][:3]
    np.save(archetype_bounds_path(), rows)


def load_archetype_bounds() -> dict[int, tuple[tuple, tuple]]:
    """hash -> (bbMin, bbMax) of every archetype; builds the index if needed."""
    p = archetype_bounds_path()
    if not p.is_file():
        AssetIndex.load_or_build(rebuild=not AssetIndex.default_path().is_file())
        if not p.is_file():
            save_archetype_bounds(AssetIndex.load(AssetIndex.default_path()))
    rows = np.load(p)
    return {int(r[0]): (tuple(r[1:4]), tuple(r[4:7])) for r in rows}


# ---------------------------------------------------------------------------
# owning skeletons


def owner_candidates(path: str) -> list[str]:
    """Names of fragments (YFT) that may own the skeleton a drawable at
    ``path`` is skinned or attached to, most specific first.

    * ped prop / component dictionaries: ``.../a_m_y_soucent_01_p.ydd`` ->
      ``a_m_y_soucent_01``; ``.../mp_m_freemode_01_mp_m_2023_01/hair_000_u_3.ydd``
      -> ``mp_m_freemode_01`` (folder name, shortened token by token);
    * vehicle mod parts: ``.../ratel_mods.rpf/ratel_cap_a.yft`` -> ``ratel``.

    Each candidate is offered whole and then with trailing ``_`` tokens
    removed; the caller keeps the first that exists. A YFT is never offered
    as its own owner.
    """
    parts = path.replace("\\", "/").split("/")
    fname = parts[-1].split("[", 1)[0]
    stem, _, ext = fname.rpartition(".")
    stem = stem.lower()
    bases: list[str] = []
    if ext.lower() != "yft":
        bases.append(stem[:-2] if stem.endswith("_p") else stem)
    for p in reversed(parts[:-1]):
        p = p.lower()
        if p.endswith(".rpf"):
            p = p[:-4]
            if p.endswith("_mods"):
                bases.append(p[:-5])
            continue
        bases.append(p)
    out: list[str] = []
    for b in bases:
        toks = b.split("_")
        for n in range(len(toks), 0, -1):
            c = "_".join(toks[:n])
            if c and not (c == stem and ext.lower() == "yft") and c not in out:
                out.append(c)
    return out


# ---------------------------------------------------------------------------
# opening archives by path


class ArchiveCache:
    """Opens (and keeps open) archives by their ``RpfArchive.path`` chain."""

    def __init__(self, root: Path | None = None) -> None:
        self.root = root or gta5_dir()
        self.keys = load_keys()
        self.open: dict[str, RpfArchive] = {}

    def get(self, archive_path: str) -> RpfArchive:
        a = self.open.get(archive_path)
        if a is not None:
            return a
        parts = archive_path.split("/")
        # find the on-disk part: the shortest prefix ending in .rpf that exists
        for i in range(1, len(parts) + 1):
            if parts[i - 1].lower().endswith(".rpf") and (self.root / "/".join(parts[:i])).is_file():
                break
        else:
            raise FileNotFoundError(archive_path)
        disk = "/".join(parts[:i])
        a = self.open.get(disk)
        if a is None:
            a = RpfArchive.open(self.root / disk, self.keys, display_path=disk)
            self.open[disk] = a
        rest = parts[i:]
        cur_path = disk
        j = 0
        while j < len(rest):
            # nested entry path inside `a` ends at the next *.rpf component
            k = j
            while not rest[k].lower().endswith(".rpf"):
                k += 1
            inner = "/".join(rest[j : k + 1])
            cur_path = f"{cur_path}/{inner}"
            sub = self.open.get(cur_path)
            if sub is None:
                e = a.find(inner)
                if not isinstance(e, BinaryEntry):
                    raise FileNotFoundError(cur_path)
                sub = a.open_nested(e)
                self.open[cur_path] = sub
            a = sub
            j = k + 1
        return a

    def read(self, loc: tuple[str, str]):
        a = self.get(loc[0])
        e = a.find(loc[1])
        if e is None:
            raise FileNotFoundError(f"{loc[0]}/{loc[1]}")
        return a.read(e)  # type: ignore[arg-type]

    def close(self) -> None:
        for p, a in self.open.items():
            if "/" not in p:
                a.close()
        self.open.clear()


# ---------------------------------------------------------------------------
# building

_GTXD_ITEM = re.compile(
    r"<Item>\s*<parent>\s*([^<\s]+)\s*</parent>\s*<child>\s*([^<\s]+)\s*</child>\s*</Item>", re.I)


def parse_gtxd_xml(text: str) -> list[tuple[str, str]]:
    """``CMapParentTxds`` XML (also ``vehicles.meta`` ``txdRelationships``)
    -> [(parent, child)]."""
    return [(p, c) for p, c in _GTXD_ITEM.findall(text)]


def parse_ide_txdp(text: str) -> list[tuple[str, str]]:
    """``txdp`` section of an IDE text file (``child, parent`` lines) -> [(parent, child)]."""
    out, on = [], False
    for line in text.splitlines():
        t = line.split("#", 1)[0].strip()
        if not t:
            continue
        low = t.lower()
        if not on:
            on = low == "txdp"
            continue
        if low == "end":
            on = False
            continue
        parts = [x.strip() for x in t.split(",")]
        if len(parts) >= 2 and parts[0] and parts[1]:
            out.append((parts[1], parts[0]))
    return out


def _gtxd_from_container(c) -> list[tuple[int, int]]:
    """Meta/PSO ``CMapParentTxds`` (or a manifest with ``txdRelationships``)."""
    out = []
    try:
        root = c.root()
    except Exception:  # noqa: BLE001
        return out
    arr = root.values.get("txdRelationships")
    if arr is None:
        return out
    try:
        items = c.array(arr)
    except Exception:  # noqa: BLE001
        return out
    for it in items:
        vals = getattr(it, "values", {})
        p, ch = vals.get("parent"), vals.get("child")
        if p is not None and ch is not None:
            out.append((as_hash(p), as_hash(ch)))
    return out


def _index_top(path: str, root: str) -> dict:
    keys = load_keys()
    rel = os.path.relpath(path, root).replace("\\", "/")
    files: dict[str, dict[int, list]] = {e: {} for e in INDEX_EXTS}
    names: dict[int, str] = {}
    archetypes: dict[int, dict] = {}
    gtxd: list[tuple[int, int, int]] = []  # (parent, child, priority)
    gtxd_src: list[str] = []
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
            ln = e.name.lower()
            if ext in INDEX_EXTS:
                stem = ln.rsplit(".", 1)[0]
                h = joaat(stem)
                names[h] = stem
                files[ext].setdefault(h, []).append((a.path, a.entry_path(e)))
                if ext == "ytyp":
                    try:
                        y = parse_ytyp(a.read(e))
                    except Exception as ex:  # noqa: BLE001
                        errors.append(f"{a.path}/{a.entry_path(e)}: {ex}")
                        continue
                    pr = _priority(a.path)
                    for ar in y.archetypes:
                        old = archetypes.get(ar.name)
                        if old is not None and old["_prio"] <= pr:
                            continue
                        archetypes[ar.name] = {
                            "_prio": pr,
                            "kind": ar.kind,
                            "ytyp": [a.path, a.entry_path(e)],
                            "drawable_dictionary": ar.drawable_dictionary,
                            "texture_dictionary": ar.texture_dictionary,
                            "physics_dictionary": ar.physics_dictionary,
                            "asset_name": ar.asset_name,
                            "asset_type": ar.asset_type,
                            "lod_dist": ar.lod_dist,
                            "flags": ar.flags,
                            "bb_min": list(ar.bb_min),
                            "bb_max": list(ar.bb_max),
                            "bs_centre": list(ar.bs_centre),
                            "bs_radius": ar.bs_radius,
                        }
            elif "gtxd" in ln or ln.endswith(".ide") or ln == "vehicles.meta":
                try:
                    data = a.read(e)
                    pr = _priority(a.path)
                    pairs: list[tuple[int, int]] = []
                    if isinstance(data, (bytes, bytearray)):
                        if is_rbf(data):
                            named = parent_txds(parse_rbf(data))
                            pairs = [(joaat(p), joaat(c)) for p, c in named]
                            for p, c in named:
                                names.setdefault(joaat(p), p.lower())
                                names.setdefault(joaat(c), c.lower())
                        elif is_pso(data):
                            pairs = _gtxd_from_container(Pso(data))
                        else:
                            txt = data.decode("utf-8", "replace")
                            named = parse_ide_txdp(txt) if ln.endswith(".ide") else parse_gtxd_xml(txt)
                            pairs = [(joaat(p), joaat(c)) for p, c in named]
                            for p, c in named:
                                names.setdefault(joaat(p), p.lower())
                                names.setdefault(joaat(c), c.lower())
                    else:
                        pairs = _gtxd_from_container(Meta(data.system, data.graphics))
                    if pairs:
                        gtxd_src.append(f"{a.path}/{a.entry_path(e)} ({len(pairs)})")
                    gtxd.extend((p, c, pr) for p, c in pairs)
                except Exception as ex:  # noqa: BLE001
                    errors.append(f"{a.path}/{a.entry_path(e)}: {ex}")

    try:
        with RpfArchive.open(path, keys, display_path=rel) as a:
            visit(a)
    except Exception as ex:  # noqa: BLE001
        errors.append(f"{rel}: {ex}")
    return {"files": files, "names": names, "archetypes": archetypes, "gtxd": gtxd,
            "gtxd_src": gtxd_src, "errors": errors}


def build_index(root: Path | None = None, jobs: int | None = None, verbose: bool = True) -> AssetIndex:
    root = root or gta5_dir()
    rpfs = [str(p) for p in find_install_rpfs(root)]
    rpfs.sort(key=lambda p: -os.path.getsize(p))
    jobs = jobs or max(1, min(8, (os.cpu_count() or 2) - 1))
    idx = AssetIndex(files={e: {} for e in INDEX_EXTS})
    gtxd: list[tuple[int, int, int]] = []
    errors: list[str] = []
    t0 = time.time()
    with ProcessPoolExecutor(max_workers=jobs) as ex:
        for part in ex.map(_index_top, rpfs, [str(root)] * len(rpfs)):
            for e, m in part["files"].items():
                d = idx.files.setdefault(e, {})
                for h, locs in m.items():
                    d.setdefault(h, []).extend(locs)
            idx.names.update(part["names"])
            for h, a in part["archetypes"].items():
                old = idx.archetypes.get(h)
                if old is None or a["_prio"] < old["_prio"]:
                    idx.archetypes[h] = a
            gtxd.extend(part["gtxd"])
            idx.gtxd_sources.extend(part["gtxd_src"])
            errors.extend(part["errors"])
    # lower priority value wins: apply highest priority last
    for p, c, _pr in sorted(gtxd, key=lambda t: -t[2]):
        if p != c:
            idx.parent_txd[c] = p
    if verbose:
        print(f"asset index: {sum(len(m) for m in idx.files.values())} names, {len(idx.archetypes)} archetypes, "
              f"{len(idx.parent_txd)} parent-txd links from {len(idx.gtxd_sources)} files, "
              f"{len(errors)} errors ({time.time() - t0:.0f}s)")
        for e in errors[:10]:
            print("  ", e)
    return idx


def _main() -> None:
    import argparse

    ap = argparse.ArgumentParser(description="Build the install-wide asset index (cache only).")
    ap.add_argument("--jobs", type=int, default=None)
    a = ap.parse_args()
    idx = AssetIndex.load_or_build(rebuild=True, jobs=a.jobs)
    print(f"wrote {AssetIndex.default_path()}")
    for s in idx.gtxd_sources[:20]:
        print("  gtxd:", s)


if __name__ == "__main__":
    sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
    _main()
