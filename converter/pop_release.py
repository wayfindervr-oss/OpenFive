"""The release pipeline's population glue (release/packs.json: vehicles and population steps).

    {py} converter/pop_release.py car-groups --exclude {cache}/release/vehicle_models.txt --out {cache}/release/car_group_models.txt --export
        # every model of the car groups the island's popzone schedules use (popcycle.dat slots -> popgroups.ymt),
        # minus the ones already in --exclude (exported by the step's first command), listed to --out and, with
        # --export, exported to gamedata/vehicles (vehexport.export_models adds them to index.json)
    {py} converter/pop_release.py extras --export
        # the models the runtime spawns outside the story set and the car groups: the ambient boats / planes /
        # helicopters' model sets (gamedata/vehicles/ambient_chains.json, written by vehicles.py chains: duster,
        # buzzard2, predator...) and the cheat_controller's spawn cheats (FLYSPRAY = duster ...); models this
        # install cannot build are listed and skipped
    {py} converter/pop_release.py fold-tiles --tiles build/pop_tiles
        # population.py tiles' population.json (every schedule, ped / car group and model set of the island) and its
        # areas/t*.json folded into gamedata/population, as the development tree has them (the desktop reads
        # gamedata/population directly; the headset still mounts the tiles pack over the population pack)
    {py} converter/pop_release.py check
        # fails when a car-group model of gamedata/population or build/pop_tiles has no exported gamedata/vehicles folder

Before the 12-14 fix no step exported the car groups' models: vehicle_models.txt was the story set plus the parked
cars, and popexport exports a fixed 14, so 34 of the 182 traffic models (futo, prairie, minivan, sultan, ...) were
missing from a clean rebuild and their slots never spawned. Everything written is derived from the player's files and
stays in the gitignored cache, build/ and gamedata/.
"""

from __future__ import annotations

import argparse
import json
import shutil
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

REPO = Path(__file__).resolve().parents[1]
POP = REPO / "gamedata" / "population"
VEH = REPO / "gamedata" / "vehicles"


def car_group_models() -> tuple[list[str], list[str]]:
    """(model names, unresolved hashes) of every car group in the weekday slots of the schedules the popzones bind
    (the set population.py tiles exports)."""
    from gta5.assets import ArchiveCache
    from gta5.hashes import joaat
    from gta5.popexport import PopData, _vehicle_names
    from pop_listing import load_listing

    ac = ArchiveCache()
    pd = PopData(ac, load_listing())
    vnames = _vehicle_names(ac)
    scheds = set()
    for z in pd.zones:
        zb = pd.zonebind.get(z.id.lower())
        s = pd.name(zb.sp_schedule) if zb else None
        if s and s in pd.schedules:
            scheds.add(s)
    groups = {g for s in scheds for sl in pd.schedules[s].weekday for g, _ in sl.cars}
    names, unresolved = set(), set()
    for g in groups:
        for m in pd.groups.vehicles.get(joaat(g), []):
            n = vnames.get(m)
            if n:
                names.add(n.lower())
            else:
                unresolved.add(f"0x{m:08X}")
    print(f"{len(scheds)} schedules, {len(groups)} car groups, {len(names)} models ({len(unresolved)} unresolved)")
    return sorted(names), sorted(unresolved)


def cmd_car_groups(a: argparse.Namespace) -> None:
    names, unresolved = car_group_models()
    if unresolved:
        raise SystemExit(f"car-group models without a name (vehicles listing?): {unresolved}")
    if len(names) < 50:
        raise SystemExit(f"only {len(names)} car-group models: the population data was not read")
    have = set()
    if a.exclude and Path(a.exclude).is_file():
        have = {ln.strip().lower() for ln in Path(a.exclude).read_text(encoding="utf-8").splitlines() if ln.strip()}
    todo = [n for n in names if n not in have]
    out = Path(a.out)
    out.parent.mkdir(parents=True, exist_ok=True)
    # the header keeps the report non-empty when the story lists already hold every car-group model (12-21: the
    # getter-aware request lists do), which the pipeline's output check would read as a failed step
    head = f"# {len(names)} car-group models, {len(names) - len(todo)} already in {Path(a.exclude).name if a.exclude else '-'}; exported here:\n"
    out.write_text(head + "".join(n + "\n" for n in todo), encoding="utf-8")
    print(f"{len(todo)} car-group models not in {a.exclude} -> {out}: {todo}")
    if a.export and todo:
        from gta5.vehexport import export_models

        export_models(todo)


# cheat_controller's vehicle spawn cheats (CHEAT_SPAWN_VEH1..11; the CREATE_VEHICLE hashes are computed at run time,
# so story_assets' static scan does not see them): BUZZOFF, BANDIT, HOLEIN1, COMET, FLYSPRAY, ROCKET, RAPIDGT, OFFROAD,
# VINEWOOD, BARNSTORM, TRASHED (the hashes are in scripts/script_vm/tests/test_cheats.gd)
CHEAT_VEHICLES = ["buzzard", "bmx", "caddy", "comet2", "duster", "pcj", "rapidgt", "sanchez", "stretch", "stunt", "trash"]


def extra_models() -> list[str]:
    """The ambient air / sea model sets' models and the cheat vehicles."""
    p = VEH / "ambient_chains.json"
    if not p.is_file():
        raise SystemExit(f"{p} missing: run vehicles.py chains first")
    sets = json.loads(p.read_text()).get("sets", {})
    names = {str(m).lower() for v in sets.values() for m in (v if isinstance(v, list) else [])}
    if len(names) < 10:
        raise SystemExit(f"only {len(names)} ambient set models in {p}")
    return sorted(names | set(CHEAT_VEHICLES))


def cmd_extras(a: argparse.Namespace) -> None:
    names = extra_models()
    todo = [n for n in names if not (VEH / n / "vehicle.json").is_file()]
    print(f"{len(names)} ambient-set / cheat models, {len(todo)} not exported: {todo}")
    if a.export and todo:
        from gta5.vehexport import export_models

        skipped = export_models(todo, skip_missing=True)
        if skipped:
            print(f"not in this install (skipped): {skipped}")


def cmd_fold_tiles(a: argparse.Namespace) -> None:
    src = Path(a.tiles)
    if not src.is_absolute():
        src = REPO / src
    doc = json.loads((src / "population.json").read_text())
    if not doc.get("tiles"):
        raise SystemExit(f"{src}/population.json has no tiles: run population.py tiles first")
    (POP / "areas").mkdir(parents=True, exist_ok=True)
    n = 0
    for f in sorted((src / "areas").glob("*.json")):
        shutil.copyfile(f, POP / "areas" / f.name)
        n += 1
    shutil.copyfile(src / "population.json", POP / "population.json")
    print(f"folded {n} tile areas and population.json ({len(doc['schedules'])} schedules, {len(doc['ped_groups'])} ped "
          f"groups, {len(doc['car_groups'])} car groups) from {src} into {POP}")


def cmd_check(_a: argparse.Namespace) -> None:
    bad: dict[str, list[str]] = {}
    for p in (POP / "population.json", REPO / "build" / "pop_tiles" / "population.json"):
        if not p.is_file():
            continue
        doc = json.loads(p.read_text())
        models = sorted({m.lower() for v in doc.get("car_groups", {}).values() for m in v})
        miss = [m for m in models if not (VEH / m / "vehicle.json").is_file()]
        print(f"{p}: {len(models)} car-group models, {len(miss)} without gamedata/vehicles/<model>/vehicle.json")
        if miss:
            bad[str(p)] = miss
    if bad:
        raise SystemExit(f"car-group models not exported: {bad}")


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = ap.add_subparsers(dest="cmd", required=True)
    c = sub.add_parser("car-groups")
    c.add_argument("--exclude", default=None)
    c.add_argument("--out", required=True)
    c.add_argument("--export", action="store_true")
    f = sub.add_parser("fold-tiles")
    f.add_argument("--tiles", default="build/pop_tiles")
    e = sub.add_parser("extras")
    e.add_argument("--export", action="store_true")
    sub.add_parser("check")
    a = ap.parse_args()
    {"car-groups": cmd_car_groups, "extras": cmd_extras, "fold-tiles": cmd_fold_tiles, "check": cmd_check}[a.cmd](a)


if __name__ == "__main__":
    main()
