"""Ambient animals (animals round 10-27): the game's own animal data for the runtime (``converter/animals.py``).

Sources (the player's install; all derived output is gitignored):

* ``data/ai/scenarios.meta`` (common.rpf): the animal scenario types. A type is an animal's when it carries
  ``ForceModel`` and its ``Models`` set (ambientpedmodelsets.meta) holds ``a_c_*`` models: WORLD_DEER_GRAZING,
  WORLD_COYOTE_WANDER, WORLD_MOUNTAIN_LION_REST, WORLD_RABBIT_EATING, WORLD_PIGEON_FEEDING,
  PROP_BIRD_TELEGRAPH_POLE ... Per type: ``SpawnProbability``, ``SpawnInterval``, ``SpawnHistoryRange``,
  ``MaxNoInRange`` / ``Range`` (at most that many peds of the type within that many metres), ``TimeTilPedLeaves``,
  the flags (``UseRoamTask``: the animal roams about between its plays; ``IgnoreScenarioPointHeading``), the
  condition (``CScenarioConditionRaining`` False: not in the rain), the conditional anims' base / enter / exit /
  variation clip sets and ``NextIdleTime``.
* The scenario points of those types (``scenario/*.ymt`` regions, update.rpf, and the archetype spawn points on the
  placed props: the telegraph poles' birds), island-wide, land only (no interior points, none needing an IMAP, none
  marked MP-only). The sea animals (fish, sharks, dolphins, whales, stingrays) are left to the swimming / water round.
* ``popgroups.ymt`` ped groups with animal models and their flags: ``Birds_City`` / ``Birds_Countryside`` /
  ``Birds_Ocean`` (0x22: ambient + aerial: the birds flying over), ``Birds_Ground_*`` (0x82: ambient + wildlife: birds
  on the ground near the player), ``Fish`` (0x42: aquatic). The bit names are INFERRED from the groups' contents (the
  PSO keeps the values only).
* ``peds.ymt``: each animal model's movement clip set (clip_sets.ymt -> its ``creatures@<animal>@move`` dictionary).
* ``common/data/action/results.meta`` + ``damages.meta``: the animals' attack results (``AR_cougar_attack``,
  ``AR_coyote_attack`` ...: the clip and the damage ``DAR_*`` deals).
* Already exported derived data, copied per model so the runtime has one file: ``gamedata/weapons/ped_combat.json``
  (relationship group, combat info behaviour flags) and ``gamedata/ai/event_responses.json`` (the decision maker's
  responses: what the animal does on an event).

Output: ``gamedata/population/animals.json`` (types, models, groups, reactions, the models' outfits and clips: merged
into the population document at load), ``animal_points.json`` (the points on a 200 m grid), the animal models in ``gamedata/population/peds/<model>/<k>`` (the
ambient peds' format; outfits chosen so each drawable of the first varying component is covered: the deer's doe and
buck) and their clips in ``gamedata/population/anims``.
"""

from __future__ import annotations

import json
import math
import random
import re
from collections import Counter, defaultdict
from dataclasses import dataclass, field
from pathlib import Path

from .paths import REPO_ROOT

OUT = REPO_ROOT / "gamedata" / "population"
# popgroups.ymt ped group flags (bit names INFERRED from the groups holding them)
FLAG_AMBIENT = 0x02
FLAG_AERIAL = 0x20
FLAG_AQUATIC = 0x40
FLAG_WILDLIFE = 0x80
# sea animals: the swimming / water round's (not exported here)
AQUATIC_PREFIXES = ("a_c_fish", "a_c_shark", "a_c_dolphin", "a_c_humpback", "a_c_killerwhale", "a_c_stingray")
# the movement clips a gait / state needs, when the dictionary has them
QUADRUPED_CLIPS = ("idle", "walk", "trot", "canter", "gallop", "run", "dying", "dead_left", "dead_right")
BIRD_CLIPS = ("idle", "walk", "takeoff", "flapping", "glide", "land", "descend", "ascend", "dying", "dead_down", "dead_up")
NO_LOOP = ("dying", "takeoff", "land", "attack", "getup_l", "getup_r", "enter", "exit")
CELL = 200.0  # m: the points' grid cells (the runtime gathers the cells around the camera)
# point model sets meaning "none in particular" (the type's Models set then): Any (0xDF3407B5), UsePopulation
ANY_SET = ("Any", "0xDF3407B5", "UsePopulation", "USEPOPULATION")
OUTFITS = 2


@dataclass
class AnimalType:
    name: str
    kind: str                     # PlayAnimsInfo / WanderingInfo / FleeInfo
    models: str                   # the Models ref (a model set)
    probability: float = 1.0
    interval: float = 0.0
    history_range: float = 0.0
    max_in_range: int = 0
    range: float = 0.0
    ttl: float = -1.0
    next_idle: float = 0.0
    flags: list[str] = field(default_factory=list)
    conditions: list[str] = field(default_factory=list)
    base: list[str] = field(default_factory=list)      # clip sets
    enters: list[str] = field(default_factory=list)
    exits: list[str] = field(default_factory=list)
    idles: list[str] = field(default_factory=list)


def _attr(block: str, tag: str) -> str | None:
    m = re.search(rf"<{tag} (?:value|ref)=\"([^\"]*)\"", block)
    return m.group(1) if m else None


def _clipsets(block: str, tag: str) -> list[str]:
    m = re.search(rf"<{tag}>(.*?)</{tag}>", block, re.S)
    return re.findall(r"<ClipSet>([^<]+)</ClipSet>", m.group(1)) if m else []


def parse_scenario_types(text: str, model_sets: dict[str, list[tuple[str, float]]]) -> dict[str, AnimalType]:
    """The animal scenario types of scenarios.meta (``ForceModel`` and a ``Models`` set of ``a_c_*`` models)."""
    out: dict[str, AnimalType] = {}
    sets_l = {k.lower(): v for k, v in model_sets.items()}
    for it in re.split(r'<Item type="CScenario', text)[1:]:
        kind = it.split('"', 1)[0]
        m = re.search(r"<Name>([^<]+)</Name>", it)
        if not m:
            continue
        name = m.group(1)
        flags_m = re.search(r"<Flags>([^<]*)</Flags>", it)
        flags = flags_m.group(1).split() if flags_m else []
        models = _attr(it, "Models") or ""
        if "ForceModel" not in flags or not models or models == "NULL":
            continue
        members = [mm.lower() for mm, _w in sets_l.get(models.lower(), [])]
        if not members or not all(x.startswith("a_c_") for x in members):
            continue
        conds = []
        for cm in re.finditer(r'<Condition type="([^"]+)">\s*(?:<Result>([^<]*)</Result>)?', it):
            if cm.group(1) != "NULL":
                conds.append(cm.group(1) + ("=" + cm.group(2).lower() if cm.group(2) else ""))
        nidle = re.search(r'<NextIdleTime value="([^"]+)"', it)
        out[name] = AnimalType(
            name, kind, models, float(_attr(it, "SpawnProbability") or 1.0), float(_attr(it, "SpawnInterval") or 0.0),
            float(_attr(it, "SpawnHistoryRange") or 0.0), int(float(_attr(it, "MaxNoInRange") or 0)),
            float(_attr(it, "Range") or 0.0), float(_attr(it, "TimeTilPedLeaves") or -1.0),
            float(nidle.group(1)) if nidle else 0.0, flags, conds,
            _clipsets(it, "BaseAnims"), _clipsets(it, "Enters"), _clipsets(it, "Exits"), _clipsets(it, "Variations"))
    return out


def is_aquatic(model: str) -> bool:
    return model.lower().startswith(AQUATIC_PREFIXES)


def land_types(types: dict[str, AnimalType], model_sets: dict[str, list[tuple[str, float]]]) -> dict[str, AnimalType]:
    """The types whose animals live on land or in the air (the sea animals are the water round's)."""
    sets_l = {k.lower(): v for k, v in model_sets.items()}
    out = {}
    for n, t in types.items():
        members = [m.lower() for m, _w in sets_l.get(t.models.lower(), [])]
        if members and not any(is_aquatic(m) for m in members):
            out[n] = t
    return out


def point_rows(points, type_names: list[str], set_names: list[str], name_of) -> tuple[list[list], Counter]:
    """Scenario points of the listed types -> compact rows
    [type index, x, y, z, heading, start, end, probability, model set index (-1: the type's), ttl, radius] (GTA
    coordinates, heading in radians). Skipped: interior points, points needing an IMAP, MP-only points
    (uAvailableInMpSp 2, INFERRED: 0 both, 1 story only, 2 online only), vehicle points."""
    ti = {n: i for i, n in enumerate(type_names)}
    si = {n: i for i, n in enumerate(set_names)}
    rows: list[list] = []
    skipped: Counter = Counter()
    for p in points:
        tn = name_of(p.type)
        if tn not in ti or p.vehicle:
            continue
        if p.interior:
            skipped["interior"] += 1
            continue
        if p.required_imap:
            skipped["required_imap"] += 1
            continue
        if p.available_mp_sp == 2:
            skipped["mp_only"] += 1
            continue
        ms = name_of(p.model_set) if p.model_set else ""
        if ms in ANY_SET:
            ms = ""   # "use the type's / the population's": the type's Models set
        if ms and ms not in si:
            si[ms] = len(set_names)
            set_names.append(ms)
        prob = int(p.probability)
        rows.append([ti[tn], round(p.pos[0], 2), round(p.pos[1], 2), round(p.pos[2], 2), round(p.heading, 3),
                     int(p.time_start), int(p.time_end), prob, si[ms] if ms else -1, int(p.time_till_leaves),
                     int(getattr(p, "radius", 0) or 0)])
    return rows, skipped


def cell_of(x: float, y: float, size: float = CELL) -> tuple[int, int]:
    return int(math.floor(x / size)), int(math.floor(y / size))


def cell_index(rows: list[list], size: float = CELL) -> tuple[list[list], dict[str, list[int]]]:
    """Rows sorted by grid cell and "i,j" -> [first row, count]."""
    keyed = sorted(rows, key=lambda r: (cell_of(r[1], r[2], size), r[0], r[1], r[2]))
    idx: dict[str, list[int]] = {}
    for k, r in enumerate(keyed):
        c = "%d,%d" % cell_of(r[1], r[2], size)
        if c not in idx:
            idx[c] = [k, 0]
        idx[c][1] += 1
    return keyed, idx


def species_of(move_dict: str) -> str:
    """creatures@<species>@move -> species ("" when not a creature set)."""
    m = re.match(r"creatures@([^@]+)@", move_dict.lower())
    return m.group(1) if m else ""


def kind_of(clips: list[str]) -> str:
    """bird (flies: takeoff / flapping), else quadruped."""
    s = set(clips)
    return "bird" if "flapping" in s or "takeoff" in s else "quadruped"


def attack_results(results: dict[str, dict], damages: dict[str, dict]) -> dict[str, dict]:
    """The animals' standard attacks (results.meta AR_<x>_attack with a creatures@ clip set and RA_IS_STANDARD_ATTACK)
    -> species (the clip set's creatures@<species>@) -> {result, dict, clip, damage, attrs}. Damage: the result's
    DamageAndReaction (damages.meta; its min..max: the same for every animal attack)."""
    out: dict[str, dict] = {}
    for name, r in sorted(results.items()):
        cs = str(r.get("ClipSet", "")).lower()
        attrs = str(r.get("ResultAttrs", "")).split()
        # (the player_action@ sets are the player's own animal actions: peyote, the scratch / moo with no damage)
        if not cs.startswith("creatures@") or "RA_IS_STANDARD_ATTACK" not in attrs or "player_action@" in cs:
            continue
        sp = species_of(cs)
        dar = str(r.get("DamageAndReaction", ""))
        dmg = damages.get(dar, {})
        # one per species: the AR_<x>_attack result over the others (AR_cougar_finish is the 500-damage finisher
        # on a downed target, not the standard bite)
        if not sp or (sp in out and (out[sp]["result"].endswith("_attack") or not name.endswith("_attack"))):
            continue
        out[sp] = {"result": name, "dict": cs, "clip": str(r.get("Anim", "")), "damage_and_reaction": dar,
                   "damage": float(dmg.get("max", 0.0)), "attrs": attrs}
    return out


def outfit_plan(var, k: int, rng: random.Random) -> dict[int, tuple[int, int, int]] | None:
    """Outfit k of an animal: every drawable of the first component with several real drawables is covered (k picks
    drawable k % n there: a_c_deer accs 0 / 1, the doe and the buck), the head's texture k % its textures (the coat),
    the rest the default. None: the default variation (k = 0 with nothing to vary)."""
    comps = {c: dvs for c, dvs in sorted(var.components.items()) if dvs}
    vary = next((c for c, dvs in comps.items() if len(dvs) > 1), None)
    out = {c: (0, 0, 0) for c in comps}
    if vary is not None:
        out[vary] = (k % len(comps[vary]), 0, 0)
    head = comps.get(0)
    if head:
        nt = max(1, len(head[0].textures))
        out[0] = (0, 0, k % nt)
    if k == 0 and vary is None and all(v == (0, 0, 0) for v in out.values()):
        return None
    if k > 0 and vary is None and (not head or len(head[0].textures) <= 1):
        # nothing to vary: a random texture pick like the people's second outfit
        for c, dvs in comps.items():
            nt = len(dvs[0].textures)
            out[c] = (0, 0, rng.randrange(nt) if nt else 0)
    return out


def body_capsule(bones: list[tuple[str, tuple[float, float, float]]]) -> dict:
    """The animal's hit body as a capsule between two bones (the rear and the head), radius INFERRED from the rear
    bone's height over the root's ground (0.3 x, 0.05..0.45 m): {"a", "b", "radius", "height"} (GTA z-up)."""
    pos = {n: p for n, p in bones}
    rear = next((n for n in ("SKEL_Pelvis", "SKEL_Pelvis1", "SKEL_PelvisRoot", "SKEL_Spine_Root") if n in pos), None)
    front = next((n for n in ("SKEL_Head", "SKEL_Neck_2", "SKEL_Neck_1") if n in pos), None)
    if rear is None or front is None:
        return {}
    zs = [p[2] for _n, p in bones]
    ground = min(zs)
    h = pos[rear][2] - ground
    top = max(pos[front][2], pos[rear][2]) - ground
    return {"a": rear, "b": front, "radius": round(min(max(0.3 * h, 0.05), 0.45), 3), "height": round(top, 3)}


def reactions_for(dm: str, er: dict, events: tuple[str, ...]) -> dict[str, list[dict]]:
    """A decision maker's responses (event_responses.json, the parent chain followed) -> event -> its decisions (the
    first response naming the event decides, as gta5.eventresponse's runtime reads it)."""
    dms = er.get("decision_makers", {})
    resp = er.get("responses", {})
    out: dict[str, list[dict]] = {}
    seen = set()
    while dm and dm in dms and dm not in seen:
        seen.add(dm)
        for rn in dms[dm].get("responses", []):
            r = resp.get(rn, {})
            ev = r.get("event", "")
            if ev in events and ev not in out:
                out[ev] = [{"task": d.get("task", ""), "chance_player": d.get("chance_player", 0.0),
                            "chance_other": d.get("chance_other", 0.0), "flags": d.get("flags", []),
                            "distance_min_sq": d.get("distance_min_sq", -1.0),
                            "distance_max_sq": d.get("distance_max_sq", -1.0), "response": rn}
                           for d in r.get("decisions", [])]
        dm = dms[dm].get("parent", "")
    return out


EVENTS = ("EVENT_SHOT_FIRED", "EVENT_SHOT_FIRED_WHIZZED_BY", "EVENT_SHOT_FIRED_BULLET_IMPACT", "EVENT_DAMAGE",
          "EVENT_EXPLOSION", "EVENT_FOOT_STEP_HEARD", "EVENT_ENCROACHING_PED", "EVENT_ACQUAINTANCE_PED_HATE",
          "EVENT_SHOCKING_SEEN_PED_KILLED", "EVENT_SHOCKING_DANGEROUS_ANIMAL", "EVENT_PLAYER_ON_FOOT", "EVENT_CAR_CRASH",
          "EVENT_VEHICLE_HORN", "EVENT_SHOCKING_HORN_SOUNDED", "EVENT_INJURED_PED", "EVENT_SEEN_PED_RUN_OVER",
          "EVENT_SHOCKING_EXPLOSION", "EVENT_SHOCKING_MELEE_ACTION")


# ---------------------------------------------------------------------------
# export (needs the install)


def _move_dict(pd, model: str) -> str:
    pi = pd.peds.get(model)
    cs = pd.clipsets.get(pi.movement_clip_set) if pi else None
    y = pd.ycd.get(cs.dictionary) if cs else None
    return y[2] if y else ""


def _dict_clips(pd, dname: str) -> list[str]:
    from .hashes import joaat
    from .ycd import parse_ycd

    y = pd.ycd.get(joaat(dname))
    if y is None:
        return []
    return parse_ycd(pd.ac.read(y[1])).clip_names()


def _skeleton(pd, model: str):
    from .peds import load_ped, ped_files
    from .popexport import _ped_listing, load_packed_ped

    pf = ped_files(_ped_listing(pd.listing), model, pd.dlc)
    if pf.get(f"{model}.yft") is None:
        return None
    p = load_packed_ped(pd.ac.read, pf)[0] if pf.get(f"{model}.ydd") is not None else load_ped(pd.ac.read, pf)
    return p.skeleton


def export(out: str | None = None, models: bool = True, force: bool = False, log=print) -> dict:
    import time

    from pop_listing import load_listing  # type: ignore

    from melee_data import parse_damages, parse_results  # type: ignore

    from .assets import ArchiveCache
    from .charexport import unique_bone_names
    from .hashes import joaat
    from .meta import Pso
    from .popexport import PopData, _region_points, _spawn_points, export_clips, export_peds
    from . import population as pop

    t0 = time.time()
    root = Path(out) if out else OUT
    root.mkdir(parents=True, exist_ok=True)
    ac = ArchiveCache()
    listing = load_listing()
    pd = PopData(ac, listing)
    text = ac.read(("common.rpf", "data/ai/scenarios.meta")).decode("utf-8", "replace")
    types = land_types(parse_scenario_types(text, pd.ped_sets), pd.ped_sets)
    type_names = sorted(types)
    log(f"animals: {len(type_names)} land animal scenario types ({time.time() - t0:.0f} s)")
    # every story region (vehicles and wildlife round 10-31: the update's 62 only had left the base-only mountchiliad,
    # raton_canyon, cassidy_creek, countryside* ... regions, and their animals, out)
    pts = _region_points(pd, 0.0, 0.0, 1e9, include_base=True) + _spawn_points(pd, 0.0, 0.0, 1e9)
    set_names = sorted({t.models for t in types.values()})
    rows, skipped = point_rows(pts, type_names, set_names, pd.name)
    rows, cells = cell_index(rows)
    log(f"animals: {len(rows)} points ({dict(skipped)} left out) ({time.time() - t0:.0f} s)")
    sets_l = {k.lower(): (k, v) for k, v in pd.ped_sets.items()}
    model_sets = {s: [m.lower() for m, _w in sets_l.get(s.lower(), (s, []))[1]] for s in set_names}
    # popgroups: the animal groups and their flags
    pg = pop.parse_popgroups(Pso(ac.read(("update/update.rpf", "x64/levels/gta5/popgroups.ymt"))))
    groups = {}
    for gh, ms in pg.peds.items():
        names = [pd.name(m).lower() for m in ms]
        if names and all(n.startswith("a_c_") for n in names):
            groups[pd.name(gh)] = {"flags": int(pg.ped_flags.get(gh, 0)), "models": names}
    wanted_models = sorted({m for ms in model_sets.values() for m in ms} |
                           {m for g in groups.values() if not g["flags"] & FLAG_AQUATIC for m in g["models"]})
    wanted_models = [m for m in wanted_models if not is_aquatic(m) and m in pd.peds]
    # behaviour data already exported (combat round 10-27): relationship group, combat flags, decision maker
    pc_path = REPO_ROOT / "gamedata" / "weapons" / "ped_combat.json"
    er_path = REPO_ROOT / "gamedata" / "ai" / "event_responses.json"
    pc = json.loads(pc_path.read_text()) if pc_path.is_file() else {}
    er = json.loads(er_path.read_text()) if er_path.is_file() else {}
    results = parse_results(ac.read(("update/update.rpf", "common/data/action/results.meta")))
    damages = parse_damages(ac.read(("update/update.rpf", "common/data/action/damages.meta")))
    attacks = attack_results(results, damages)
    doc: dict = {"version": 2, "flags": {"ambient": FLAG_AMBIENT, "aerial": FLAG_AERIAL, "aquatic": FLAG_AQUATIC,
                                         "wildlife": FLAG_WILDLIFE},
                 "types": {}, "type_names": type_names, "set_names": set_names, "model_sets": model_sets,
                 "points": rows, "cells": {"size": CELL, "index": cells}, "groups": groups, "models": {},
                 "peds": {}, "clips": {}, "reactions": {},
                 "source": "common.rpf data/ai/scenarios.meta; levels/gta5/scenario/*.ymt (base + update), popgroups.ymt, peds.ymt, "
                           "clip_sets.ymt, ambientpedmodelsets.meta, action/results.meta, damages.meta; "
                           "gamedata/weapons/ped_combat.json; gamedata/ai/event_responses.json"}
    clips_wanted: dict[str, list[str]] = defaultdict(list)
    loop: dict[str, bool] = {}

    def want(dname: str, names: list[str]) -> None:
        for cn in names:
            if cn not in clips_wanted[dname]:
                clips_wanted[dname].append(cn)
            loop[f"{dname}/{cn}"] = not any(cn.startswith(x) or cn.endswith(x) for x in NO_LOOP)

    for n in type_names:
        t = types[n]
        td = {"kind": t.kind, "models": t.models, "probability": t.probability, "interval": t.interval,
              "history_range": t.history_range, "max_in_range": t.max_in_range, "range": t.range, "ttl": t.ttl,
              "next_idle": t.next_idle, "flags": t.flags, "conditions": t.conditions}
        for key, sets in (("base", t.base), ("enter", t.enters), ("exit", t.exits), ("idles", t.idles)):
            ds = []
            for cs in sets:
                r = pd.clip_of_set(cs)
                if r:
                    names = _dict_clips(pd, r[0])
                    if names:
                        ds.append({"dict": r[0], "clips": names})
                        want(r[0], names)
            if ds:
                td[key] = ds
        doc["types"][n] = td
    dm_of = er.get("ped_decision_makers", {})
    for m in wanted_models:
        mv = _move_dict(pd, m)
        names = _dict_clips(pd, mv) if mv else []
        kind = kind_of(names)
        keep = [c for c in (BIRD_CLIPS if kind == "bird" else QUADRUPED_CLIPS) if c in names]
        if mv and keep:
            want(mv, keep)
        sp = species_of(mv)
        getup = f"creatures@{sp}@getup"
        gnames = _dict_clips(pd, getup) if sp else []
        if gnames:
            want(getup, gnames)
        att = dict(attacks.get(sp, {}))
        if att and att.get("clip"):
            want(att["dict"], [att["clip"]])
        info = pc.get("models", {}).get(m, {})
        ci = pc.get("combat_infos", {}).get(info.get("combat_info", ""), {})
        dm = dm_of.get(m, info.get("decision_maker", "")) or "DEFAULT"
        if dm not in doc["reactions"] and er:
            doc["reactions"][dm] = reactions_for(dm, er, EVENTS)
        md = {"move": mv, "species": sp, "kind": kind, "clips": keep, "getup": getup if gnames else "",
              "attack": att, "rel_group": info.get("rel_group", ""), "decision_maker": dm,
              "combat_info": info.get("combat_info", ""), "behaviour_flags": str(ci.get("BehaviourFlags", "")).split(),
              "bravery": info.get("bravery", "")}
        sk = _skeleton(pd, m)
        if sk is not None:
            absm = sk.absolute()
            names_u = unique_bone_names(sk)
            md["body"] = body_capsule([(names_u[i], (float(a[0][3]), float(a[1][3]), float(a[2][3]))) for i, a in enumerate(absm)])
        doc["models"][m] = md
    # the models' outfits and their clips
    have = {m for m in wanted_models if (root / "peds" / m / "0" / "ped.json").is_file()}
    todo = [m for m in wanted_models if force or m not in have]
    tag_to_name: dict[int, str] = {}
    if models and todo:
        info, tag_to_name = export_peds(pd, todo, root, outfit_fn=outfit_plan)
        for m, inf in info.items():
            inf["movement"] = doc["models"].get(m, {}).get("move", "")
            inf["animal"] = True
            doc["peds"][m] = inf
    for m in wanted_models:
        if m in doc["peds"]:
            continue
        outs = []
        for k in range(OUTFITS):
            f = root / "peds" / m / str(k) / "ped.json"
            if f.is_file():
                man = json.loads(f.read_text(encoding="utf-8"))
                outs.append({"dir": f"peds/{m}/{k}", "glb": f"{m}.glb", "stats": man.get("stats"),
                             "components": [c.get("drawable") for c in man.get("components", [])],
                             "skipped": man.get("skipped", [])})
        if outs:
            doc["peds"][m] = {"outfits": outs, "female": False, "movement": doc["models"].get(m, {}).get("move", ""),
                              "animal": True}
    if models:
        # bone tags of every animal skeleton (the models exported before this run too)
        for m in wanted_models:
            sk = _skeleton(pd, m)
            if sk is not None:
                for b, n in zip(sk.bones, unique_bone_names(sk)):
                    tag_to_name.setdefault(b.tag, n)
        for k in clips_wanted:
            clips_wanted[k] = sorted(set(clips_wanted[k]))
        doc["clips"] = export_clips(pd, clips_wanted, tag_to_name, root, loop)
    else:
        old = root / "animals.json"
        if old.is_file():
            doc["clips"] = json.loads(old.read_text()).get("clips", {})
    doc["counts"] = {"types": len(type_names), "points": len(rows), "models": len(doc["models"]),
                     "points_by_type": dict(Counter(type_names[r[0]] for r in rows).most_common()),
                     "skipped": dict(skipped), "seconds": round(time.time() - t0)}
    write(root, doc)
    log(f"animals: {doc['counts']} -> {root / 'animals.json'}")
    return doc


def write(root: Path, doc: dict) -> None:
    """animals.json (everything but the points: the population document merges its peds and clips at load) and
    animal_points.json (the points and their grid: read on a worker by the runtime)."""
    pts = {"type_names": doc["type_names"], "set_names": doc["set_names"], "points": doc["points"], "cells": doc["cells"]}
    meta = {k: v for k, v in doc.items() if k not in ("points", "cells")}
    (root / "animals.json").write_text(json.dumps(meta, separators=(",", ":")))
    (root / "animal_points.json").write_text(json.dumps(pts, separators=(",", ":")))
