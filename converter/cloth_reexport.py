"""The cloth re-export of the batched world-pack rebuild (PACK_REBUILD_QUEUE
rows "cloth re-export", step 1 rounds 14 / 16 / 20): every environment-cloth
archetype's glb / json in gamedata/models/map is exported again with today's
cloth rules, before build_quest_pack.py's data stage (whose export step only
exports what is missing):

* ``build_scene.drop_cloth_duplicates``: the fragment drawable's copy of the
  cloth mesh is dropped (1,527 of 1,574 fragments drew it twice);
* ``clothsim.HANG_REACH`` 0.5 m: only hanging cloth (bunting, banners, flags)
  is settled; awnings, canopies and parasols keep their taut rest pose;
* ``build_scene.WIND_FRACTION`` 0.13 (1.56 m/s, Paleto's pennants ~45 deg).

An environment-cloth archetype is one whose json "source" names a cloth
drawable (build_scene.drawable_by_hash: "<n> cloth drawable(s) merged"). Nothing
is deleted: the old glb / json pairs are moved into a dated backup folder
(``--backup-root``/<YYYYmmdd-HHMMSS>, with ``moved.txt``), on the same volume so
the move is a rename. An archetype whose re-export fails gets its old pair back.
``--restore <backup dir>`` moves a backup back (replacing the re-export).

    _tools\\py\\Scripts\\python.exe converter\\cloth_reexport.py --dry-run          (list only)
    _tools\\py\\Scripts\\python.exe converter\\cloth_reexport.py [--jobs 10]        (back up + re-export all)
    _tools\\py\\Scripts\\python.exe converter\\cloth_reexport.py --only hw1_07_can_07_,cs1_05_festival_banners02d
    _tools\\py\\Scripts\\python.exe converter\\cloth_reexport.py --restore _tools\\cache\\cloth_reexport_backup\\<stamp>

It works on the checkout it runs from (build_scene.MODEL_DIR). The pack's merge
cache does not key on the glbs: run the data stage after a MERGE_VERSION bump
or with --clean (PACK_REBUILD_QUEUE).
"""

from __future__ import annotations

import argparse
import json
import os
import sys
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

from gta5.paths import REPO_ROOT, build_cache_dir  # noqa: E402

BACKUP_ROOT = build_cache_dir() / "cloth_reexport_backup"
# the values the queue rows were previewed with (step 1 rounds 14 and 20)
WANT = {"WIND_FRACTION": 0.13, "HANG_REACH": 0.5}


def is_cloth_json(path: Path) -> bool:
    """Whether an exported archetype's json names a cloth drawable in its "source"."""
    try:
        src = json.loads(path.read_text()).get("source", [])
    except Exception:  # noqa: BLE001
        return False
    return any("cloth drawable" in str(s) for s in src)


def cloth_archetypes(model_dir: Path) -> list[str]:
    """Names of every environment-cloth archetype exported in ``model_dir``
    (a json naming a cloth drawable, with its glb next to it)."""
    out = []
    for js in sorted(model_dir.glob("*.json")):
        if is_cloth_json(js) and js.with_suffix(".glb").is_file():
            out.append(js.stem)
    return out


def arch_hash(name: str) -> int:
    from gta5.hashes import joaat
    return int(name, 16) if name.startswith("0x") else joaat(name)


def backup(model_dir: Path, names: list[str], dest: Path) -> list[str]:
    """Moves each name's glb + json from ``model_dir`` into ``dest`` (created);
    writes dest/moved.txt. Returns the names moved."""
    dest.mkdir(parents=True, exist_ok=False)
    moved = []
    for n in names:
        pair = [model_dir / f"{n}.glb", model_dir / f"{n}.json"]
        if not all(p.is_file() for p in pair):
            continue
        for p in pair:
            os.replace(p, dest / p.name)
        moved.append(n)
    (dest / "moved.txt").write_text("\n".join(moved) + "\n")
    (dest / "from.txt").write_text(str(model_dir.resolve()) + "\n")
    return moved


def restore(model_dir: Path, src: Path, names: list[str] | None = None) -> int:
    """Moves backed-up pairs back into ``model_dir`` (replacing what is there);
    ``names``: only these. Returns how many."""
    want = names if names is not None else [n for n in (src / "moved.txt").read_text().split("\n") if n]
    k = 0
    for n in want:
        for ext in (".glb", ".json"):
            p = src / f"{n}{ext}"
            if p.is_file():
                os.replace(p, model_dir / p.name)
        k += 1
    return k


def check_rules() -> list[str]:
    """Differences between the loaded cloth rules and the ones the queue rows were
    previewed with (empty = ready)."""
    import build_scene as bs
    from gta5 import clothsim
    bad = []
    if abs(bs.WIND_FRACTION - WANT["WIND_FRACTION"]) > 1e-9:
        bad.append(f"build_scene.WIND_FRACTION {bs.WIND_FRACTION} (want {WANT['WIND_FRACTION']}; QC_WIND_FRACTION set?)")
    if abs(clothsim.HANG_REACH - WANT["HANG_REACH"]) > 1e-9:
        bad.append(f"clothsim.HANG_REACH {clothsim.HANG_REACH} (want {WANT['HANG_REACH']})")
    import inspect
    if not hasattr(bs, "drop_cloth_duplicates") or "drop_cloth_duplicates" not in inspect.getsource(bs.merge_cloths):
        bad.append("build_scene.merge_cloths does not call drop_cloth_duplicates")
    return bad


def reexport(model_dir: Path, names: list[str], backup_dir: Path, jobs: int, export_all=None, log=print) -> dict:
    """Backs the pairs up, re-exports them (``export_all(hashes, jobs)``, default
    build_scene.export_all) and puts the old pair back for any that failed."""
    if export_all is None:
        import build_scene as bs
        export_all = bs.export_all
    moved = backup(model_dir, names, backup_dir)
    log(f"moved {len(moved)} glb / json pairs to {backup_dir}")
    hashes = {arch_hash(n): n for n in moved}
    t0 = time.time()
    res = export_all(sorted(hashes), jobs)
    failed = []
    for h, n in hashes.items():
        r = res.get(h, {})
        ok = "error" not in r and (model_dir / f"{n}.glb").is_file() and (model_dir / f"{n}.json").is_file()
        if not ok:
            failed.append(n)
            log(f"  {n}: re-export failed ({r.get('error', 'no output')}); old export put back")
    if failed:
        restore(model_dir, backup_dir, failed)
    (backup_dir / "failed.txt").write_text("\n".join(failed) + "\n")
    still = sum(1 for n in moved if n not in failed and is_cloth_json(model_dir / f"{n}.json"))
    log(f"re-exported {len(moved) - len(failed)} of {len(moved)} cloth archetypes in {time.time() - t0:.0f}s "
        f"({still} name a cloth drawable), {len(failed)} failed (kept their old export)")
    return {"moved": moved, "failed": failed}


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--dry-run", action="store_true", help="list the cloth archetypes, change nothing")
    ap.add_argument("--only", default="", help="comma-separated archetype names (a subset, for tests)")
    ap.add_argument("--backup-root", default=str(BACKUP_ROOT))
    ap.add_argument("--restore", default="", help="a backup directory to move back")
    ap.add_argument("--jobs", type=int, default=max(1, min(12, (os.cpu_count() or 2) - 2)))
    ap.add_argument("--force", action="store_true", help="run even if the cloth rules differ from the queue's")
    a = ap.parse_args()
    import build_scene as bs
    model_dir = bs.MODEL_DIR
    if a.restore:
        n = restore(model_dir, Path(a.restore))
        print(f"restored {n} archetypes from {a.restore} into {model_dir}")
        return 0
    bad = check_rules()
    for b in bad:
        print("RULE: " + b)
    if bad and not a.force and not a.dry_run:
        print("cloth rules differ from the queue rows (see above); --force to run anyway")
        return 1
    names = cloth_archetypes(model_dir)
    if a.only:
        want = {s.strip() for s in a.only.split(",") if s.strip()}
        names = [n for n in names if n in want]
    print(f"{len(names)} environment-cloth archetypes in {model_dir}; wind {bs.WIND_FRACTION}, "
          f"heading {bs.WIND_HEADING_DEG} deg")
    if a.dry_run:
        for n in names:
            print("  " + n)
        return 0
    if not names:
        return 0
    stamp = time.strftime("%Y%m%d-%H%M%S")
    r = reexport(model_dir, names, Path(a.backup_root) / stamp, a.jobs)
    # step 1 round 29: the pack's merge cache keys the units holding these archetypes on their glbs' mtimes
    # (build_quest_pack._unit_key, CLOTH_LIST): only those units are re-merged after a re-export
    from gta5.paths import cache_dir
    (cache_dir() / "cloth_archetypes.json").write_text(json.dumps(sorted(cloth_archetypes(model_dir))))
    print(f"backup: {Path(a.backup_root) / stamp} (restore with --restore)")
    return 1 if r["failed"] and len(r["failed"]) == len(r["moved"]) else 0


if __name__ == "__main__":
    raise SystemExit(main())
