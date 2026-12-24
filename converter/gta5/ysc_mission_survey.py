"""Map of the story content and what each piece needs (``python -m gta5.ysc_mission_survey``).

Static analysis, no playthroughs. Inputs (all derived from the user's install, all gitignored):

* ``<cache>/ysc/survey.json`` (gta5.ysc_survey): per script native call sites, string literals,
  the scripts it names, and the story set;
* ``build/flow_table.json`` (``scripts/script_vm/tests/flow_dump.gd``, read through gta5.ysc_flow):
  the flow's mission table (script, playable characters, hour window);
* a bytecode sweep of the content scripts (cached in ``build/mission_sweep.json``): model / weapon
  hash constants and the string argument of the request natives (cutscenes, IPLs, interiors,
  movies, clip dictionaries, helper scripts);
* the native names (gta5.ysc_natives with the pins) and the names the engine binds
  (``scripts/**/natives*.gd``: the VM binding layer, the cutscene and ptfx runtimes);
* what is already converted: ``<cache>/cutscenes/batch.json``, ``gamedata/vehicles``, ``gamedata/peds``,
  ``gamedata/ui/movies``; vehicle types from the install's vehicle metadata (``converter/vehicles.py``).

Shared library code is compiled into every mission (vehicle tables, shop helpers, the phone...), so a
native, model or string counts as *the mission's own* only above the library baseline: the most common
count across the main missions (when at least ``LIB_SHARE`` of them have it).

Outputs: ``build/mission_survey.json`` (machine-readable, may hold asset identifiers) and
``docs/MISSIONS.md`` (committed: script names, hashes, counts and our own descriptions only).
"""

from __future__ import annotations

import argparse
import json
import math
import re
from collections import Counter, defaultdict
from dataclasses import dataclass, field
from pathlib import Path
from typing import Callable, Iterable

from .paths import REPO_ROOT, cache_dir

LIB_SHARE = 0.3  # a native / model / string in >= this share of main missions has a library baseline
NATIVES_PER_ROUND = 80  # named natives one builder round binds and tests (rounds 1..N averaged)
NAMES_PER_ROUND = 400
QUERY_PREFIXES = ("IS_", "GET_", "HAS_", "DOES_", "CAN_")
STRONG_STRINGS = 3  # matching string literals that count without other evidence
STRONG_PUSHES = 10  # ... or pushes of them
STRONG_MODELS = 3  # own vehicle models of a feature's types that count as using it without native evidence
WEAPON_TABLE = 12  # more weapons than this above the library line = a weapon table, not the mission's arsenal  # unnamed natives one naming round identifies (crossmaps + pins)

# -- what a script is ---------------------------------------------------------------------------------

THERAPY = ("drf",)
FAMILY_EVENTS = ("me_",)
RC_FAMILIES = ("abigail", "barry", "dreyfuss", "epsilon", "extreme", "fanatic", "hao", "hunting", "josh",
               "maude", "minute", "mrsphilips", "nigel", "omega", "paparazzo", "rampage", "thelastone", "tonya",
               "bailbond", "postrc_", "epscars", "epsdesert", "epsrobes", "epsilontract", "postkilled_bailbond")
ACTIVITIES = ("taxi_", "towing", "traffick_", "pilot_school", "triathlonsp", "offroad_races", "country_race",
              "stunt_plane_races", "golf", "tennis", "darts", "yoga", "bj", "range_modern", "flyunderbridges",
              "shoprobberies", "stripclub", "pm_", "fairgroundhub", "rollercoaster", "bigwheel", "cablecar",
              "carwash", "mission_race", "murdermystery", "ufo", "altruist_cult", "pb_prostitute", "act_cinema",
              "sctv", "spaceshipparts", "letterscraps", "underwaterpickups", "friendactivity", "hunting_ambient",
              "photographywildlife", "photographymonkey", "ambient_diving", "ambient_sonar", "forsalesigns",
              "drunk")
SKIP_ACTIVITY = ("golf_mp", "tennis_network_mp", "stripclub_mp", "pilot_school_mp", "golf_ai_", "tennis_ambient",
                 "tennis_family", "drunk_controller")

CATEGORY_TITLES = {
    "main": "Main story", "heist_prep": "Heist prep (story)", "assassination": "Lester assassinations",
    "family_event": "Family events", "therapy": "Therapy sessions", "credits": "End credits",
    "strangers_freaks": "Strangers & Freaks", "random_event": "Random events", "activity": "Odd jobs & activities",
}


def classify(name: str, in_flow: bool) -> str | None:
    """Content category of a script, or None for engine / controller / launcher scripts."""
    if in_flow:
        if name.startswith(THERAPY):
            return "therapy"
        if name.startswith(FAMILY_EVENTS):
            return "family_event"
        if name == "finale_credits":
            return "credits"
        if name.startswith("assassin_"):
            return "assassination"
        if "_prep" in name:
            return "heist_prep"
        return "main"
    if name.startswith("launcher_") or name.endswith(("_controller", "_launcher")):
        return None
    if name.startswith("re_"):
        return "random_event"
    if name.startswith(SKIP_ACTIVITY):
        return None
    if name.startswith(RC_FAMILIES):
        return "strangers_freaks"
    if name.startswith(ACTIVITIES):
        return "activity"
    return None


# -- features -----------------------------------------------------------------------------------------

@dataclass(frozen=True)
class Feature:
    key: str
    title: str
    natives: frozenset[str] = frozenset()  # short native names that evidence it
    vehicle_types: frozenset[str] = frozenset()  # VEHICLE_TYPE_* of the mission's own vehicle models
    weapons: frozenset[str] = frozenset()  # weapon / gadget names (lower case)
    requests: tuple[str, ...] = ()  # request kinds (see REQUEST_NATIVES) with the mission's own values
    strings: str | None = None  # regex over the mission's own string literals
    multi_character: bool = False  # more than one playable character in the flow entry
    scripts: str | None = None  # regex over the mission's script name


def _f(key: str, title: str, natives: Iterable[str] = (), vehicle_types: Iterable[str] = (),
       weapons: Iterable[str] = (), requests: Iterable[str] = (), strings: str | None = None,
       multi_character: bool = False, scripts: str | None = None) -> Feature:
    return Feature(key, title, frozenset(natives), frozenset(f"VEHICLE_TYPE_{t}" for t in vehicle_types),
                   frozenset(weapons), tuple(requests), strings, multi_character, scripts)


FEATURES: list[Feature] = [
    _f("cutscenes", "Mocap cutscenes", ["REQUEST_CUTSCENE", "REQUEST_CUTSCENE_WITH_PLAYBACK_LIST", "START_CUTSCENE",
                                        "REGISTER_ENTITY_FOR_CUTSCENE"], requests=["cutscene"]),
    _f("synced_scenes", "Synchronised scenes (paired anims)", ["CREATE_SYNCHRONIZED_SCENE", "TASK_SYNCHRONIZED_SCENE",
                                                               "PLAY_SYNCHRONIZED_ENTITY_ANIM", "PLAY_SYNCHRONIZED_CAM_ANIM"]),
    _f("conversations", "Scripted dialogue", ["CREATE_NEW_SCRIPTED_CONVERSATION", "ADD_LINE_TO_CONVERSATION",
                                              "START_SCRIPT_CONVERSATION", "START_PRELOADED_CONVERSATION",
                                              "PRELOAD_SCRIPT_CONVERSATION"]),
    _f("phone_calls", "Phone calls", ["START_SCRIPT_PHONE_CONVERSATION", "PRELOAD_SCRIPT_PHONE_CONVERSATION"]),
    _f("vehicle_recordings", "Vehicle recording playback (chases)",
       ["START_PLAYBACK_RECORDED_VEHICLE", "REQUEST_VEHICLE_RECORDING", "SKIP_TIME_IN_PLAYBACK_RECORDED_VEHICLE",
        "GET_POSITION_OF_VEHICLE_RECORDING_AT_TIME"]),
    _f("waypoint_recordings", "Waypoint recordings (scripted routes)",
       ["TASK_FOLLOW_WAYPOINT_RECORDING", "TASK_VEHICLE_FOLLOW_WAYPOINT_RECORDING", "REQUEST_WAYPOINT_RECORDING"]),
    _f("helicopters", "Helicopters", ["SET_HELI_BLADES_FULL_SPEED", "SET_DISABLE_HELI_EXPLODE_FROM_BODY_DAMAGE"],
       vehicle_types=["HELI"]),
    _f("planes", "Planes / blimps", ["CONTROL_LANDING_GEAR", "SET_PLANE_SECTION_DAMAGE_SCALE"],
       vehicle_types=["PLANE", "BLIMP"]),
    _f("boats", "Boats / jet skis", vehicle_types=["BOAT", "AMPHIBIOUS_AUTOMOBILE", "AMPHIBIOUS_QUADBIKE"]),
    _f("submarines", "Submarines", vehicle_types=["SUBMARINE", "SUBMARINECAR"]),
    _f("trains", "Trains", ["_GET_MISSION_TRAIN_CONFIG_INDEX_BY_NAME"], vehicle_types=["TRAIN"]),
    _f("trailers", "Trailers / towing", ["ATTACH_VEHICLE_TO_TRAILER", "IS_VEHICLE_ATTACHED_TO_TRAILER"],
       vehicle_types=["TRAILER"]),
    _f("bikes", "Motorbikes / bicycles / quads", vehicle_types=["BIKE", "BICYCLE", "QUADBIKE"]),
    _f("parachute", "Parachuting / skydiving", ["GET_PED_PARACHUTE_STATE", "IS_PED_IN_PARACHUTE_FREE_FALL",
                                                "SET_PARACHUTE_TASK_TARGET"], weapons=["gadget_parachute"]),
    _f("swimming", "Swimming / diving", ["TEST_PROBE_AGAINST_WATER"], strings=r"(?i)scuba|dive|underwater"),
    _f("switching", "Character switching", ["IS_PLAYER_SWITCH_IN_PROGRESS"], multi_character=True),
    _f("stealth", "Stealth movement", ["SET_PED_STEALTH_MOVEMENT", "GET_PED_STEALTH_MOVEMENT"]),
    _f("sniper", "Sniper scope", weapons=["weapon_sniperrifle", "weapon_heavysniper", "weapon_marksmanrifle"]),
    _f("heavy_weapons", "Explosives / heavy weapons",
       weapons=["weapon_rpg", "weapon_grenadelauncher", "weapon_minigun", "weapon_stickybomb", "weapon_grenade"]),
    _f("vehicle_weapons", "Vehicle weapons / turrets", ["_GET_AMMO_IN_VEHICLE_WEAPON_CLIP", "_TRIGGER_VEHICLE_WEAPON_RELOAD",
                                                        "SET_SHOULD_RESET_TURRET_IN_SCRIPTED_CAMERAS"]),
    _f("interiors", "Specific interiors (pinning, entity sets)",
       ["PIN_INTERIOR_IN_MEMORY", "ACTIVATE_INTERIOR_ENTITY_SET", "FORCE_ROOM_FOR_ENTITY"], requests=["interior"]),
    _f("ipl_swaps", "Map swaps (IPL states)", ["REQUEST_IPL", "REMOVE_IPL"], requests=["ipl"]),
    _f("scaleform", "Mission UI movies", requests=["scaleform"]),
    _f("screen_fx", "Screen effects (postfx / timecycle)", ["ANIMPOSTFX_PLAY", "CLEAR_TIMECYCLE_MODIFIER"]),
    _f("slow_motion", "Time scale (slow motion)", ["SET_TIME_SCALE"]),
    _f("weather", "Weather override", ["SET_OVERRIDE_WEATHER", "CLEAR_OVERRIDE_WEATHER"]),
    _f("heist_board", "Heist planning (board, crew, approach)",
       scripts=r"^(jewelry_setup1|jewelry_heist|docks_setup|docks_heist|rural_bank_setup|rural_bank_heist|"
               r"agency_heist|finale_heist1|finale_heist2)"),
]
FEATURE_BY_KEY = {f.key: f for f in FEATURES}

# What the engine has for each feature today (hand-kept: update with the merge that changes it).
# ready: a runtime exists and only the mission's natives can still be missing; partial: some of it
# (e.g. the vehicle class drives, but the AI tasks / mission natives do not exist); none: nothing yet.
# Features not listed are "ready" when their natives are bound.
ENGINE_STATUS: dict[str, tuple[str, str]] = {
    "cutscenes": ("ready", "scripts/cutscene runtime; each cutscene must be converted"),
    "helicopters": ("partial", "flying handling in vehicle_dynamics; no heli AI tasks or mission natives"),
    "planes": ("partial", "flying handling in vehicle_dynamics; no plane AI tasks, landing gear unbound"),
    "boats": ("partial", "boat buoyancy in vehicle_dynamics; no boat AI tasks"),
    "submarines": ("partial", "sub handling in vehicle_dynamics; no diving player, sub natives"),
    "trains": ("partial", "ambient trains run; mission trains (create, speed, carriages) unnamed"),
    "trailers": ("partial", "trailers in vehicle_driver; attach and detach natives unbound"),
    "parachute": ("none", "GET_PED_PARACHUTE_STATE stub returns -1; no freefall or canopy"),
    "swimming": ("none", "no swimming or diving locomotion"),
    "switching": ("partial", "short and long switches as the scripts drive them (START_PLAYER_SWITCH types 1-3, the "
                  "switch state held at 8 until the swap, GET_IDEAL_PLAYER_SWITCH_TYPE), per-character health, armour "
                  "and seat on CHANGE_PLAYER_PED, a VR fade for the sky camera (VR-forced); no character-wheel input "
                  "on the headset yet"),
    "stealth": ("none", "no stealth movement mode"),
    "sniper": ("ready", "weapon_scope.gd (VR scope)"),
    "heist_board": ("none", "no planning board or crew choice UI"),
    "vehicle_weapons": ("none", "no vehicle weapons or turrets"),
    "slow_motion": ("partial", "engine time scale exists (death flow); SET_TIME_SCALE unbound"),
}

# Where each mission stands in the engine (hand-kept: update with the merge that changes it). Levels: not started /
# runs to stage N / passes in harness (run_scripted_story.gd plans, shortcuts allowed) / passes from clean boot (the
# --plan=chain run: every mission before it played, no shortcut) / passes on headset. Missions not listed: not started.
MISSION_STATUS: dict[str, tuple[str, str]] = {
    "prologue1": ("passes from clean boot", "run_scripted_story --plan=chain (and --plan=prologue1): all 17 stages, its own "
                  "pass routine, the flow launches armenian1; the drive follows the mission's route areas; no mission "
                  "train is needed on the path played"),
    "armenian1": ("passes from clean boot", "--plan=chain: the race behind Lamar's recording, the cops, the dealership, "
                  "mcs_1, the drive home with Lamar, MISSION PASSED (SP1_MISSIONS_PASSED 0 -> 1); headless police "
                  "evasion is scripted (wanted level cleared)"),
    "armenian2": ("passes from clean boot", "--plan=chain after Simeon's call: MISSION PASSED (1 -> 2); the device's "
                  "--story-start=armenian2 passes its launch test (run_story_start.gd, headless)"),
    "armenian3": ("passes from clean boot", "--plan=chain after armenian2: the dealership trigger after 08:00, the roof "
                  "window, the garage, Michael in the back seat, mcs_6 at the halt point, the ram, the switch to Michael "
                  "and the beat-down, mcs_9: MISSION PASSED (2 -> 3)"),
    "family1": ('passes from clean boot', "--plan=chain as Michael from armenian3's end: the safehouse intro, family_1_int, the highway chase, the breakdown, LSC by the airport, fam_1_mcs_2, the switch to Franklin, then (scripts round 10) LSC: the menu's Repair bought with FRONTEND_ACCEPT (carmod_shop 0x11AF4F: SET_VEHICLE_FIXED, engine 1000), FRONTEND_CANCEL then accept on the shop's exit question, the shop's drive out, Jimmy driven home (FAM1_FJCHAT), fam_1_ext_2, MISSION PASSED at frame 117591 (SP1_MISSIONS_PASSED 3 -> 4). Round 9's blocker was the harness, not the menu: the scripted driver teleport-drove the car back out of the garage while the shop held player control (drives now wait while SET_PLAYER_CONTROL is off); IS_SCREEN_FADED_IN read true during a fade-out, so the shop never faded back in and the drive-home objective (0x4CD7) waited on a black screen (fixed, with IS_SCREEN_FADING_*); 0x4CC1CF98851922CE inferred as SET_INPUT_EXCLUSIVE"),
    "franklin0": ('runs to stage 1 in harness (flag 74 set by hand)', 'flow strand 19 holds franklin0 (mission 40, 09-20) behind command 1130, "if flow flag 74" (family3 waits on the same strand: sync 9 at 1132). Round 12 (flow commands decoded by their own argument tables, FORMATS "Missions round 12"): flag 74\'s only writer is code_controller\'s code 24, and no producer of code 24 was found statically in any script or flow table (round 11\'s "code 24 calls" carry 24 as the sender); the remaining producers queue codes from run-time data. With the flag set by hand (TEST ONLY: --setg=124289:1 after a --fast armenian2) mission_triggerer_A registers the trigger, fra_0_int plays, franklin0\'s stage 0 (FKN0_LFOL1 / LFOL2 following Lamar to the van, FKN0_DRIVE with Lamar and Chop, their conversation) passes and stage 1 (the chase) starts at frame 30516; the chase is not scripted yet. Round 13: flow command 541 is a text from Lamar (delivered to the feed and the inbox, code 0), and code 24 has no producer in any script or flow table of this build (FORMATS "Missions round 13"). NEXT STEP: watch flag 74 / code 24 in the running game (the approved ScriptHookV global reader; the lead\'s call)'),
}

# request natives whose last pushed string names the requested thing
REQUEST_NATIVES = {
    "REQUEST_CUTSCENE": "cutscene", "REQUEST_CUTSCENE_WITH_PLAYBACK_LIST": "cutscene",
    "REQUEST_IPL": "ipl", "REMOVE_IPL": "ipl", "GET_INTERIOR_AT_COORDS_WITH_TYPE": "interior",
    "REQUEST_SCALEFORM_MOVIE": "scaleform", "REQUEST_SCALEFORM_MOVIE_INSTANCE": "scaleform",
    "REQUEST_SCALEFORM_MOVIE_SKIP_RENDER_WHILE_PAUSED": "scaleform",
    "REQUEST_ANIM_DICT": "clip dictionary", "REQUEST_NAMED_PTFX_ASSET": "ptfx", "REQUEST_SCRIPT_AUDIO_BANK": "audio bank",
    "REQUEST_ADDITIONAL_TEXT": "text block", "START_AUDIO_SCENE": "audio scene", "REQUEST_CLIP_SET": "clip set",
    "REQUEST_ANIM_SET": "clip set", "START_NEW_SCRIPT": "script", "START_NEW_SCRIPT_WITH_ARGS": "script",
    "REQUEST_SCRIPT": "script",
    # natives whose model / weapon hash argument is pushed right before the call ("direct" in the sweep)
    "REQUEST_MODEL": "model@", "HAS_MODEL_LOADED": "model@", "CREATE_PED": "model@", "CREATE_VEHICLE": "model@",
    "CREATE_PED_INSIDE_VEHICLE": "model@", "CREATE_OBJECT": "model@", "CREATE_OBJECT_NO_OFFSET": "model@",
    "GIVE_WEAPON_TO_PED": "model@", "SET_CURRENT_PED_WEAPON": "model@", "REQUEST_WEAPON_ASSET": "model@",
}
ARG_NATIVE_KINDS = {"model@"}

HEIST_CONTROLLERS = {"jewelry_": "heist_ctrl_jewel", "docks_": "heist_ctrl_docks", "rural_bank_": "heist_ctrl_rural",
                     "agency_heist": "heist_ctrl_agency", "finale_heist": "heist_ctrl_finale"}

STORY = ("main", "heist_prep", "assassination")

# -- native groups (the work order for the binding layer) -----------------------------------------------

UNNAMED = "UNNAMED (hash not identified yet)"
GROUP_RULES: list[tuple[str, str | None, str]] = [
    # (group, namespace or None, regex over the short name)
    ("Cutscene runtime", "CUTSCENE", r""),
    ("Synchronised scenes", None, r"SYNCHRONIZED_(SCENE|ENTITY_ANIM|CAM_ANIM)"),
    ("Vehicle recordings", "VEHICLE", r"RECORD|PLAYBACK"),
    ("Waypoint recordings", "TASK", r"WAYPOINT"),
    ("Dialogue & speech", "AUDIO", r"CONVERSATION|SPEECH|AMBIENT_SPEECH|VOICE"),
    ("Scaleform movies", "GRAPHICS", r"SCALEFORM"),
    ("HUD, text & blips", "HUD", r""),
    ("Cameras", "CAMERA", r""),
    ("Audio (sounds, music, scenes)", "AUDIO", r""),
    ("Ped tasks (AI)", "TASK", r""),
    ("Ped combat & relationships", "PED", r"COMBAT|RELATIONSHIP|ACCURACY|FIRING|SHOOT|ARMOUR|ALERTNESS|SEEING|HEARING"),
    ("Ped appearance (components, props)", "PED", r"COMPONENT|PROP|HEAD|HAIR|DECORATION|VARIATION|OUTFIT"),
    ("Ped state & config", "PED", r""),
    ("Vehicle (aircraft & boats)", "VEHICLE", r"HELI|PLANE|BOAT|SUB|LANDING|BLIMP|ANCHOR|TRAIN"),
    ("Vehicle", "VEHICLE", r""),
    ("Entity", "ENTITY", r""),
    ("Objects, doors & pickups", "OBJECT", r""),
    ("Weapons", "WEAPON", r""),
    ("Player", "PLAYER", r""),
    ("Interiors", "INTERIOR", r""),
    ("Streaming (models, IPLs, assets)", "STREAMING", r""),
    ("Graphics (fx, decals, draw)", "GRAPHICS", r""),
    ("Fire & explosions", "FIRE", r""),
    ("Physics & ropes", "PHYSICS", r""),
    ("Paths & navmesh", "PATHFIND", r""),
    ("Stats & profile", "STATS", r""),
    ("Controls", "PAD", r""),
    ("Script & system", "SCRIPT", r""),
    ("Script & system", "SYSTEM", r""),
    ("Script & system", "BUILTIN", r""),
    ("Misc (time, weather, game state)", "MISC", r""),
]


def native_group(full: str | None) -> str:
    if not full:
        return UNNAMED
    ns, _, short = full.partition("::")
    for g, gns, rx in GROUP_RULES:
        if (gns is None or gns == ns) and (not rx or re.search(rx, short)):
            return g
    return f"{ns.title()} (other)"


# -- library baseline ---------------------------------------------------------------------------------

def baseline(counts: Iterable[Counter], share: float = LIB_SHARE) -> Counter:
    """key -> the count the library alone reaches, for keys that at least ``share`` of the scripts have
    (else 0, i.e. every use is the script's own). Library code is not compiled in the same amount into
    every mission, so the line is the 90th percentile of the counts over all the scripts, not the mode."""
    rows = list(counts)
    per: dict = defaultdict(list)
    for c in rows:
        for k, v in c.items():
            if v:
                per[k].append(v)
    out: Counter = Counter()
    n = max(len(rows), 1)
    for k, vs in per.items():
        if len(vs) >= max(3, share * n):
            full = sorted(vs + [0] * (n - len(vs)))
            out[k] = full[min(n - 1, int(0.9 * n))]
    return out


def bound_names(root: Path = REPO_ROOT) -> set[str]:
    """Native names the engine registers: the script VM's binding layer plus the subsystems that install
    their own (``scripts/cutscene/natives_cutscene.gd``, ``scripts/fx/natives_ptfx.gd``...)."""
    out: set[str] = set()
    for p in sorted((root / "scripts").rglob("natives*.gd")):
        if "tests" not in p.parts:
            out |= set(re.findall(r'"([A-Z_][A-Z0-9_]{2,})"', p.read_text(encoding="utf-8")))
    return out


def bound_hashes(root: Path = REPO_ROOT) -> set[int]:
    """Unnamed natives the engine binds by hash: the INFERRED aliases and constants of natives_pins.gd and any
    ``vm.register("0x...")`` of the binding layer (a hash with no name in this build still has an answer)."""
    out: set[int] = set()
    for p in sorted((root / "scripts").rglob("natives*.gd")):
        if "tests" not in p.parts:
            out |= {int(h, 16) for h in re.findall(r'"0x([0-9A-Fa-f]{16})"', p.read_text(encoding="utf-8"))}
    return out


def own(c: Counter, base: Counter) -> Counter:
    """The script's own part of a count (above the library baseline)."""
    return Counter({k: v for k, v in c.items() if v > base.get(k, 0)})


# -- the survey ---------------------------------------------------------------------------------------

@dataclass
class Inputs:
    survey: dict  # gta5.ysc_survey output
    flow: list[dict]  # gta5.ysc_flow.table rows
    names: dict[int, str]  # current native hash -> "NS::NAME" (named natives only)
    bound: set[str]  # short names the engine registers
    bound_hashes: set[int] = field(default_factory=set)  # unnamed hashes the engine binds (INFERRED aliases...)
    sweep: dict[str, dict] = field(default_factory=dict)  # script -> {"models": {hash hex: n}, "requests": {kind: {s: n}}}
    model_kind: dict[int, tuple[str, str]] = field(default_factory=dict)  # model hash -> (name, kind / VEHICLE_TYPE_*)
    cutscenes: set[str] = field(default_factory=set)  # every cutscene name of the install
    converted: dict[str, set[str]] = field(default_factory=dict)  # kind -> converted names (cutscene, vehicle...)
    story_order: list[str] = field(default_factory=list)


def _sites(r: dict) -> Counter:
    return Counter({int(h, 16): k for h, k in r.get("native_sites", {}).items()})


def content_scripts(inp: Inputs) -> dict[str, dict]:
    """name -> {category, flow row}, flow entries first (one per script)."""
    out: dict[str, dict] = {}
    for row in inp.flow:
        s = row["script"]
        if s in inp.survey["scripts"] and s not in out:
            out[s] = {"category": classify(s, True), "flow": row}
    for s in inp.survey.get("story", []):
        if s not in out:
            c = classify(s, False)
            if c:
                out[s] = {"category": c, "flow": None}
    return out


def helper_map(inp: Inputs, content: dict[str, dict], max_refs: int = 3) -> dict[str, list[str]]:
    """script -> helper scripts it starts: named by it, not content themselves, named by few scripts."""
    from .hashes import joaat
    from .ysc_survey import script_refs

    scripts = inp.survey["scripts"]
    names = set(scripts)
    by_hash = {joaat(n): n for n in names}
    refs = {n: script_refs(scripts[n], names, by_hash) for n in inp.survey.get("story", []) if n in scripts}
    for n in content:
        if n not in refs and n in scripts:
            refs[n] = script_refs(scripts[n], names, by_hash)
    fan_in: Counter = Counter(t for ts in refs.values() for t in ts)
    out = {}
    for n in content:
        hs = {t for t in refs.get(n, ()) if t not in content and fan_in[t] <= max_refs
              and not t.startswith("launcher_") and not t.endswith("_controller")}
        # the heist strand's controller (planning board, crew) runs beside its setup and finale missions
        for prefix, ctrl in HEIST_CONTROLLERS.items():
            if n.startswith(prefix) and "_prep" not in n and ctrl in scripts:
                hs.add(ctrl)
        out[n] = sorted(hs)
    return out


def build(inp: Inputs) -> dict:
    scripts = inp.survey["scripts"]
    content = content_scripts(inp)
    helpers = helper_map(inp, content)
    main_names = [n for n, c in content.items() if c["category"] in ("main", "heist_prep", "assassination")]
    # library baselines over the main missions
    nat_base = baseline(_sites(scripts[n]) for n in main_names)
    str_base = baseline(Counter(scripts[n].get("strings", {})) for n in main_names)
    def _hc(n: str, key: str) -> Counter:
        return Counter({int(h, 16): k for h, k in inp.sweep.get(n, {}).get(key, {}).items()})

    mdl_base = baseline(_hc(n, "models") for n in main_names)
    dir_base = baseline(_hc(n, "direct") for n in main_names)
    req_base = {kind: baseline(Counter(inp.sweep.get(n, {}).get("requests", {}).get(kind, {})) for n in main_names)
                for kind in set(REQUEST_NATIVES.values())}
    order = {n: i + 1 for i, n in enumerate(inp.story_order)}
    missions = []
    for n, c in content.items():
        r = scripts[n]
        sites = _sites(r)
        for h in helpers[n]:
            sites.update(_sites(scripts.get(h, {})))
        mine = own(sites, nat_base)
        named = {h: inp.names[h] for h in sites if h in inp.names}
        short = {h: v.split("::")[-1] for h, v in named.items()}
        impl = {h for h, s in short.items() if s in inp.bound} | {h for h in sites if h in inp.bound_hashes}
        missing = [h for h in sites if h not in impl]
        # assets the mission itself asks for
        sw = inp.sweep.get(n, {})
        # models: passed straight to a create / request native, or pushed more than library code does;
        # weapons too, unless the mission carries a whole weapon table (loadout checks): then direct only
        direct = own(_hc(n, "direct"), dir_base)
        models = own(_hc(n, "models"), mdl_base) | direct
        table = sum(1 for h in models if inp.model_kind.get(h, ("", ""))[1] == "weapon") > WEAPON_TABLE
        requests = {kind: sorted(own(Counter(v), req_base.get(kind, Counter())))
                    for kind, v in sw.get("requests", {}).items()}
        strings = own(Counter(r.get("strings", {})), str_base)
        cuts = sorted({s.lower() for s in strings if s.lower() in inp.cutscenes}
                      | {s.lower() for s in requests.get("cutscene", [])})
        assets: dict[str, list[str]] = defaultdict(list)
        vtypes: Counter = Counter()  # distinct own models per vehicle type
        vocc: Counter = Counter()  # their pushes
        weapons: set[str] = set()
        for h in models:
            name, kind = inp.model_kind.get(h, ("", ""))
            if kind.startswith("VEHICLE_TYPE_"):
                assets["vehicles"].append(name)
                vtypes[kind] += 1
                vocc[kind] += models[h]
            elif kind == "ped":
                assets["peds"].append(name)
            elif kind == "weapon" and (h in direct or not table):
                assets["weapons"].append(name)
                weapons.add(name)
        own_short = {inp.names[h].split("::")[-1] for h in mine if h in inp.names}
        all_short = set(short.values())
        chars = (c["flow"] or {}).get("characters", [])
        feats = {}
        for f in FEATURES:
            nat_ev = sorted(f.natives & own_short)
            model_ev = sorted(f"{t[13:].lower()} x{vtypes[t]}" for t in f.vehicle_types & set(vtypes))
            n_models = sum(vtypes[t] for t in f.vehicle_types)
            n_occ = sum(vocc[t] for t in f.vehicle_types)
            other: list[str] = sorted(f.weapons & weapons)
            for kind in f.requests:
                if requests.get(kind):
                    other.append(f"{kind} x{len(requests[kind])}")
            if f.key == "cutscenes" and cuts:
                other.append(f"cutscenes x{len(cuts)}")
            hits: list[str] = []
            if f.strings:
                rx = re.compile(f.strings)
                hits = [s for s in list(strings) + helpers[n] if rx.search(s)]
            if f.scripts and re.search(f.scripts, n):
                other.append("heist strand")
            if f.multi_character and len(chars) > 1:
                other.append("characters " + "+".join(ch[0] for ch in chars))
            ev = nat_ev + model_ev + other + ([f"strings x{len(hits)}"] if hits else [])
            if not ev:
                continue
            # weak alone: a few vehicle models (a parked boat needs the model, not boat handling), state queries
            # (IS_ / GET_: library-style checks), one or two matching strings
            actions = [x for x in nat_ev if not x.lstrip("_").startswith(QUERY_PREFIXES)]
            strong = bool(other or actions or len(hits) >= STRONG_STRINGS or n_models >= STRONG_MODELS
                          or n_occ >= STRONG_PUSHES or (nat_ev and model_ev))
            used = f.natives & all_short
            feats[f.key] = {"evidence": sorted(set(ev)), "strong": strong, "natives_bound": sorted(used & inp.bound),
                            "natives_unbound": sorted(used - inp.bound)}
        groups: Counter = Counter()
        group_n: Counter = Counter()
        own_sites: Counter = Counter()
        own_n: Counter = Counter()
        for h in missing:
            g = native_group(named.get(h))
            groups[g] += sites[h]
            group_n[g] += 1
            if h in mine:
                own_sites[g] += sites[h]
                own_n[g] += 1
        conv = inp.converted
        cut_conv = [x for x in cuts if x in conv.get("cutscene", set())]
        missions.append({
            "script": n, "category": c["category"], "story_order": order.get(n),
            "flow_index": (c["flow"] or {}).get("index"), "flow_id": (c["flow"] or {}).get("id"),
            "characters": chars, "hours": (c["flow"] or {}).get("hours"), "helpers": helpers[n],
            "natives": len(sites), "call_sites": sum(sites.values()), "named": len(named), "implemented": len(impl),
            "implemented_share": round(len(impl) / len(sites), 4) if sites else 1.0,
            "implemented_site_share": round(sum(sites[h] for h in impl) / max(sum(sites.values()), 1), 4),
            "missing": len(missing), "missing_unnamed": sum(1 for h in missing if h not in named),
            "own_natives": len(mine),
            "missing_natives": sorted(({"hash": f"{h:016X}", "name": named.get(h), "sites": sites[h],
                                        "group": native_group(named.get(h)), "own": h in mine} for h in missing),
                                      key=lambda x: -x["sites"]),
            "missing_groups": sorted(({"group": g, "natives": group_n[g], "sites": k, "own_natives": own_n[g],
                                       "own_sites": own_sites[g]} for g, k in groups.items()),
                                     key=lambda x: (-x["own_sites"], -x["sites"])),
            "features": feats,
            "cutscenes": cuts, "cutscenes_converted": cut_conv,
            "requests": requests,
            "models": {k: sorted(v) for k, v in assets.items()},
            "models_converted": {k: sorted(x for x in v if x in conv.get(k, set())) for k, v in assets.items()},
        })
    missions.sort(key=lambda m: (list(CATEGORY_TITLES).index(m["category"]), m["story_order"] or 999, m["script"]))
    for m in missions:
        m["blocked_by"] = blocked_by(m)
    return {"missions": missions, "summary": summarize(missions), "ranking": ranking(missions),
            "library_natives": len(nat_base)}


FEATURE_ROUNDS = {"none": 2, "partial": 1}  # builder rounds to bring a feature to "ready"


def engine_status(key: str) -> str:
    return ENGINE_STATUS.get(key, ("ready", ""))[0]


def feature_ready(m: dict, key: str) -> bool:
    """The engine can run this feature for this mission: a runtime exists, the natives that evidence it
    are bound, and (cutscenes) every cutscene the mission names is converted."""
    f = m["features"].get(key)
    if f is None or not f.get("strong", True):
        return True
    if f["natives_unbound"] or engine_status(key) != "ready":
        return False
    if key == "cutscenes":
        return len(m["cutscenes_converted"]) >= len(m["cutscenes"])
    return True


def blocked_by(m: dict, top: int = 3) -> list[str]:
    out = [FEATURE_BY_KEY[k].title for k in m["features"] if not feature_ready(m, k)]
    out += [g["group"] for g in m["missing_groups"][:top] if g["own_natives"]]
    return out


def summarize(missions: list[dict]) -> dict:
    out: dict = {}
    for cat in CATEGORY_TITLES:
        ms = [m for m in missions if m["category"] == cat]
        if not ms:
            continue
        out[cat] = {"scripts": len(ms),
                    "implemented_share": round(sum(m["implemented_share"] for m in ms) / len(ms), 4),
                    "implemented_site_share": round(sum(m["implemented_site_share"] for m in ms) / len(ms), 4),
                    "cutscenes": sum(len(m["cutscenes"]) for m in ms),
                    "cutscenes_converted": sum(len(m["cutscenes_converted"]) for m in ms)}
    return out


def ranking(missions: list[dict]) -> dict:
    """Native groups and features ranked by how many missions need them (story missions first)."""
    groups: dict[str, dict] = defaultdict(lambda: {"missions": 0, "story_missions": 0, "own_missions": 0,
                                                   "own_story_missions": 0, "natives": set(), "sites": 0})
    natives: dict[str, dict] = defaultdict(lambda: {"story_missions": 0, "missions": 0, "own_missions": 0,
                                                    "own_story_missions": 0, "sites": 0})
    n_story = sum(1 for m in missions if m["category"] in STORY)
    for m in missions:
        story = m["category"] in STORY
        for g in m["missing_groups"]:
            e = groups[g["group"]]
            e["missions"] += 1
            e["story_missions"] += story
            e["own_missions"] += bool(g["own_natives"])
            e["own_story_missions"] += story and bool(g["own_natives"])
            e["sites"] += g["sites"]
        for x in m["missing_natives"]:
            groups[x["group"]]["natives"].add(x["hash"])
            e = natives[x["hash"]]
            e.update(name=x["name"], group=x["group"])
            e["missions"] += 1
            e["story_missions"] += story
            e["own_missions"] += x["own"]
            e["own_story_missions"] += story and x["own"]
            e["sites"] += x["sites"]
    g_rows = sorted(({"group": g, "missions": e["missions"], "story_missions": e["story_missions"],
                      "own_missions": e["own_missions"], "own_story_missions": e["own_story_missions"],
                      "distinct_missing": len(e["natives"]), "sites": e["sites"]} for g, e in groups.items()),
                    key=lambda r: (-r["own_story_missions"], -r["own_missions"], -r["sites"]))
    n_rows = sorted(({"hash": h, **e} for h, e in natives.items()),
                    key=lambda r: (-r["own_story_missions"], -r["own_missions"], -r["sites"]))
    core = [r for r in n_rows if n_story and r["story_missions"] >= 0.9 * n_story]
    feats: dict[str, dict] = defaultdict(lambda: {"missions": 0, "story_missions": 0, "not_ready": 0, "weak": 0,
                                                  "unbound": set()})
    for m in missions:
        story = m["category"] in STORY
        for k, f in m["features"].items():
            e = feats[k]
            if not f.get("strong", True):
                e["weak"] += 1
                continue
            e["missions"] += 1
            e["story_missions"] += story
            e["not_ready"] += not feature_ready(m, k)
            e["unbound"] |= set(f["natives_unbound"])
    f_rows = sorted(({"feature": k, "title": FEATURE_BY_KEY[k].title, "missions": e["missions"],
                      "story_missions": e["story_missions"], "not_ready": e["not_ready"], "weak": e["weak"],
                      "unbound_natives": sorted(e["unbound"])} for k, e in feats.items()),
                    key=lambda r: (-r["not_ready"], -r["story_missions"], -r["missions"]))
    # how many missions the unnamed natives alone hold back, and the distinct work overall
    named_missing = {x["hash"] for m in missions for x in m["missing_natives"] if x["name"]}
    unnamed_missing = {x["hash"] for m in missions for x in m["missing_natives"] if not x["name"]}
    return {"native_groups": g_rows, "features": f_rows, "distinct_named_missing": len(named_missing),
            "distinct_unnamed_missing": len(unnamed_missing), "natives": n_rows[:300],
            "core_missing": {"natives": len(core), "named": sum(1 for r in core if r["name"]),
                             "sites": sum(r["sites"] for r in core)}}


def estimate_rounds(doc: dict) -> dict:
    r = doc["ranking"]
    naming = math.ceil(r["distinct_unnamed_missing"] / NAMES_PER_ROUND)
    binding = math.ceil((r["distinct_named_missing"] + r["distinct_unnamed_missing"]) / NATIVES_PER_ROUND)
    features = sum(FEATURE_ROUNDS.get(engine_status(f["feature"]), 0) for f in r["features"] if f["not_ready"])
    return {"naming_rounds": naming, "binding_rounds": binding, "feature_rounds": features,
            "total": naming + binding + features}


# -- markdown -----------------------------------------------------------------------------------------

def _pct(x: float) -> str:
    return f"{100 * x:.0f}%"


def mission_rounds(doc: dict, per_round: int = 3) -> list[dict]:
    """Story missions in story order, a few per round; each round lists the features it is the first to
    need that are not ready (the engine work that round carries besides its natives)."""
    story = sorted((m for m in doc["missions"] if m["category"] in STORY and m["story_order"]),
                   key=lambda m: m["story_order"])
    seen: set[str] = set()
    out = []
    for i in range(0, len(story), per_round):
        chunk = story[i:i + per_round]
        new: list[str] = []
        for m in chunk:
            for k in m["features"]:
                if not feature_ready(m, k) and k not in seen and k != "cutscenes":
                    seen.add(k)
                    new.append(k)
        out.append({"round": len(out) + 1, "missions": [m["script"] for m in chunk], "new_features": new,
                    "own_missing": sum(sum(1 for x in m["missing_natives"] if x["own"]) for m in chunk)})
    return out


def markdown(doc: dict) -> str:
    ms = doc["missions"]
    est = estimate_rounds(doc)
    rk = doc["ranking"]
    story = [m for m in ms if m["category"] in STORY]
    tot_n = sum(m["natives"] for m in story) or 1
    lines = [
        "# Missions: the map of the story work",
        "",
        "Generated by `converter/gta5/ysc_mission_survey.py` from the player's own scripts (static analysis, no "
        "playthroughs). Regenerate from `converter/` with `_tools\\py\\Scripts\\python.exe -m gta5.ysc_mission_survey "
        "--flow <build/flow_table.json> --gamedata <gamedata>` after `scripts/script_vm/tests/flow_dump.gd` has "
        "written the flow table. This page holds script names, native names (nativedb), counts and our own "
        "descriptions only; `build/mission_survey.json` (gitignored) has every mission's missing natives, "
        "cutscenes, IPLs, interiors, movies, models and helper scripts.",
        "",
        "How to read it:",
        "",
        "* **natives**: distinct natives the script and the helper scripts it starts call. Shared library code is "
        "compiled into every mission, so most of the ~950 natives a mission calls are the same everywhere; **own** "
        "is the part above the library line (see the module docstring). **impl.** is the share the engine binds by "
        "name (`scripts/**/natives*.gd`), by distinct native and by call site. An unbound native returns zeros: a "
        "low share is a risk, not a certain failure (the first missions already run in the VM at about a third).",
        "* **unnamed**: missing natives whose current-build hash has no name yet (no crossmap, no pin). Naming comes "
        "before binding.",
        "* **features**: engine features the mission's own code uses (natives, vehicle models by type, weapons, "
        "request arguments, heist strand). Static: a branch a playthrough never takes still counts. A `?` marks "
        "a feature seen only through a few vehicle models (it may be a parked or ambient vehicle); those do not "
        "count as held back.",
        "* **cuts**: cutscenes the script names or requests, converted / total.",
        "* **blocked by**: features that are not ready for it (engine status below, unbound natives, cutscenes not "
        "converted), then the three native groups with the most missing call sites in its own code.",
        "",
        "## Status",
        "",
        "Hand-kept (`MISSION_STATUS`): not started / runs to stage N / passes in harness / passes from clean boot / "
        "passes on headset.",
        "",
        "| mission | status | how |",
        "|---|---|---|",
    ] + [f"| `{k}` | {v[0]} | {v[1]} |" for k, v in MISSION_STATUS.items()] + [
        "",
        "## Totals",
        "",
        "| category | scripts | impl. (natives) | impl. (call sites) | cutscenes converted |",
        "|---|---|---|---|---|",
    ]
    for cat, x in doc["summary"].items():
        lines.append(f"| {CATEGORY_TITLES[cat]} | {x['scripts']} | {_pct(x['implemented_share'])} | "
                     f"{_pct(x['implemented_site_share'])} | {x['cutscenes_converted']}/{x['cutscenes']} |")
    core = rk["core_missing"]
    lines += ["", f"Story missions (main, preps, assassinations): {len(story)} flow entries, "
              f"{_pct(sum(m['implemented'] for m in story) / tot_n)} of their natives bound (summed per mission). "
              f"Distinct natives missing across all content: {rk['distinct_named_missing']} named, "
              f"{rk['distinct_unnamed_missing']} unnamed. {core['natives']} of them ({core['named']} named) are called "
              f"by at least 90% of the story missions: that shared core is the single biggest lever.", ""]
    for cat, title in CATEGORY_TITLES.items():
        rows = [m for m in ms if m["category"] == cat]
        if not rows:
            continue
        lines += [f"## {title}", "",
                  "| # | script | chars | natives (own) | impl. | impl. sites | missing | unnamed | features | cuts "
                  "| blocked by |", "|---|---|---|---|---|---|---|---|---|---|---|"]
        for m in rows:
            chars = "+".join(c[0] for c in m["characters"]) or "-"
            feats = ", ".join(k + ("" if f.get("strong", True) else "?") for k, f in sorted(m["features"].items()))
            helpers = f" (+ {', '.join(f'`{h}`' for h in m['helpers'])})" if m["helpers"] else ""
            cuts = f"{len(m['cutscenes_converted'])}/{len(m['cutscenes'])}" if m["cutscenes"] else "-"
            lines.append(f"| {m['story_order'] or ''} | `{m['script']}`{helpers} | {chars} | {m['natives']} "
                         f"({m['own_natives']}) | {_pct(m['implemented_share'])} | {_pct(m['implemented_site_share'])} | "
                         f"{m['missing']} | {m['missing_unnamed']} | {feats} | {cuts} | {'; '.join(m['blocked_by'])} |")
        lines.append("")
    lines += ["## Work order: features", "",
              "Ranked by missions held back (feature used, not ready), then by story missions using it. Engine "
              "status is hand-kept in `ENGINE_STATUS` (update it with the merge that changes it).", "",
              "| feature | engine | missions using | story missions | held back | models only (`?`) | unbound natives |",
              "|---|---|---|---|---|---|---|"]
    for f in rk["features"]:
        ub = ", ".join(f"`{x}`" for x in f["unbound_natives"][:5]) + (" ..." if len(f["unbound_natives"]) > 5 else "")
        st = ENGINE_STATUS.get(f["feature"], ("ready", "natives bound"))
        lines.append(f"| {f['title']} | {st[0]}: {st[1] or 'natives bound'} | {f['missions']} | {f['story_missions']} | "
                     f"{f['not_ready']} | {f['weak']} | {ub or '-'} |")
    lines += ["", "## Work order: native groups", "",
              "Groups of unbound natives. **own** = missions whose own code (above the library line) calls a missing "
              "native of the group; every mission also reaches every group through the shared library.", "",
              "| group | own: story missions | own: all missions | distinct missing | missing call sites |",
              "|---|---|---|---|---|"]
    for g in rk["native_groups"]:
        lines.append(f"| {g['group']} | {g['own_story_missions']} | {g['own_missions']} | {g['distinct_missing']} | "
                     f"{g['sites']} |")
    lines += ["", "## Most-needed missing natives", "",
              "By story missions whose own code calls them, then all content (unnamed ones by current-build hash).",
              "", "| native | group | own: story missions | own: all missions | call sites |", "|---|---|---|---|---|"]
    for r in rk["natives"][:40]:
        lines.append(f"| `{r['name'] or '0x' + r['hash']}` | {r['group']} | {r['own_story_missions']} | "
                     f"{r['own_missions']} | {r['sites']} |")
    lines += ["", "## Suggested mission rounds", "",
              "Story order (approximate, `gta5.cutbatch.STORY_ORDER`), three missions a round; **new features** are the "
              "not-ready features the round is the first to need, i.e. the engine work it carries besides binding "
              "its natives.", "", "| round | missions | new features | own missing natives |", "|---|---|---|---|"]
    for r in mission_rounds(doc):
        nf = ", ".join(FEATURE_BY_KEY[k].title for k in r["new_features"]) or "-"
        lines.append(f"| {r['round']} | {', '.join(f'`{x}`' for x in r['missions'])} | {nf} | {r['own_missing']} |")
    lines += ["", "## Estimate", "",
              f"* naming: {est['naming_rounds']} rounds ({rk['distinct_unnamed_missing']} unnamed natives at "
              f"~{NAMES_PER_ROUND} a round: crossmaps, alignment, pins with evidence);",
              f"* binding: {est['binding_rounds']} rounds (every missing native, ~{NATIVES_PER_ROUND} bound and tested a "
              "round; many are cheap state stubs, the long tail is tasks, vehicles and cameras);",
              f"* features: {est['feature_rounds']} rounds ({FEATURE_ROUNDS['partial']} per partial feature, "
              f"{FEATURE_ROUNDS['none']} per missing one);",
              f"* total: about {est['total']} builder rounds before every content script runs end to end, then the "
              "fidelity rounds per mission (critic against the bar). Binding and naming run inside the mission rounds "
              "(each round binds what its missions still need), so the shared core makes the first rounds the "
              "heaviest and the later ones lighter.", ""]
    return "\n".join(lines)


# -- bytecode sweep (install / cache side) ------------------------------------------------------------

_W: dict = {}


def _w_init(model_hashes: frozenset, request_hashes: dict) -> None:
    _W["models"] = model_hashes
    _W["requests"] = request_hashes


def sweep_program(prog, model_hashes: frozenset, request_hashes: dict[int, str]) -> dict:
    """Model / weapon hash constants and request-native string arguments of one program."""
    from .ysc_ops import sweep

    models: Counter = Counter()
    direct: Counter = Counter()
    requests: dict[str, Counter] = defaultdict(Counter)
    last = None
    recent: list[str] = []
    ints: list[int] = []
    for ins in sweep(prog.code):
        n = ins.name
        if n == "STRING" and last is not None:
            try:
                recent.append(prog.string_at(last).decode("latin-1"))
            except Exception:  # noqa: BLE001
                pass
            last = None
            continue
        if n == "NATIVE":
            kind = request_hashes.get(prog.natives[ins.args[2]])
            if kind in ARG_NATIVE_KINDS:
                for v in ints:
                    if v in model_hashes:
                        direct[v] += 1
            elif kind and recent:
                requests[kind][recent[-1].lower()] += 1
            recent = []
            ints = []
        last = None
        if n.startswith("PUSH_CONST_") and n[11:].isdigit():
            last = int(n[11:])
        elif n in ("PUSH_CONST_U8", "PUSH_CONST_S16", "PUSH_CONST_U24", "PUSH_CONST_U32"):
            last = ins.args[0]
            if (ins.args[0] & 0xFFFFFFFF) in model_hashes:
                models[ins.args[0] & 0xFFFFFFFF] += 1
                ints = (ints + [ins.args[0] & 0xFFFFFFFF])[-6:]
        if not n.startswith("PUSH_CONST"):
            recent = recent[-2:]
    return {"models": {f"{h:08X}": k for h, k in models.items()},
            "direct": {f"{h:08X}": k for h, k in direct.items()},
            "requests": {k: dict(v) for k, v in requests.items()}}


def _w_sweep(job: tuple[str, str]) -> tuple[str, dict]:
    from .ysc import parse_ysc

    name, path = job
    try:
        prog = parse_ysc(Path(path).read_bytes(), name)
        return name, sweep_program(prog, _W["models"], _W["requests"])
    except Exception as e:  # noqa: BLE001 (a program this build's opcode table does not decode)
        return name, {"error": f"{type(e).__name__}: {e}"}


def raw_paths() -> dict[str, Path]:
    """script -> its decompressed program in the cache (gta5.ysc_install.raw_cache_dir), the entry the
    install's script archive holds now (older cache files of other builds are skipped)."""
    from .paths import install_present
    from .ysc_install import raw_cache_dir, story_scripts

    out: dict[str, Path] = {}
    if install_present():
        for n, src in story_scripts().items():
            src.raw()  # fills the cache when missing
            out[n] = raw_cache_dir() / f"{n}_{src.entry.offset:x}_{src.entry.size:x}.ysc"
        return out
    for p in raw_cache_dir().glob("*.ysc"):
        m = re.match(r"^(.*)_[0-9a-f]+_[0-9a-f]+$", p.stem)
        if m and (m.group(1) not in out or p.stat().st_mtime > out[m.group(1)].stat().st_mtime):
            out[m.group(1)] = p
    return out


def run_sweep(names: list[str], model_hashes: frozenset, request_hashes: dict[int, str], out: Path,
              jobs: int) -> dict[str, dict]:
    from concurrent.futures import ProcessPoolExecutor

    have = json.loads(out.read_text(encoding="utf-8")) if out.is_file() else {}
    paths = raw_paths()
    todo = [(n, str(paths[n])) for n in names if n not in have and n in paths]
    if todo:
        with ProcessPoolExecutor(jobs, initializer=_w_init, initargs=(model_hashes, request_hashes)) as ex:
            for n, r in ex.map(_w_sweep, todo, chunksize=2):
                have[n] = r
        out.parent.mkdir(parents=True, exist_ok=True)
        out.write_text(json.dumps(have), encoding="utf-8")
    return have


def vehicle_types(out: Path) -> dict[str, str]:
    """vehicle model -> VEHICLE_TYPE_*, from the install's merged vehicle metadata (cached)."""
    if out.is_file():
        return json.loads(out.read_text(encoding="utf-8"))
    import sys

    sys.path.insert(0, str(REPO_ROOT / "converter"))
    from vehicles import build_database  # type: ignore[import-not-found]
    from vehicles_listing import load_listing  # type: ignore[import-not-found]

    from .assets import ArchiveCache

    db, _ = build_database(ArchiveCache(), load_listing())
    types = {n.lower(): v.type for n, v in db.vehicles.items()}
    out.parent.mkdir(parents=True, exist_ok=True)
    out.write_text(json.dumps(types), encoding="utf-8")
    return types


def model_table(vtypes: dict[str, str], strings: dict[int, list]) -> dict[int, tuple[str, str]]:
    from .hashes import joaat

    out: dict[int, tuple[str, str]] = {joaat(n): (n, t) for n, t in vtypes.items()}
    for h, (s, kinds) in strings.items():
        low = s.lower()
        if h in out:
            continue
        if low.startswith(("weapon_", "gadget_")) and any(k.startswith("meta:weapon") for k in kinds):
            out[h] = (low, "weapon")
        elif "meta:peds" in kinds:
            out[h] = (low, "ped")
    return out


def converted_sets(gamedata: Path, cutscene_index: Path | None = None) -> dict[str, set[str]]:
    out: dict[str, set[str]] = {"cutscene": set()}
    b = cache_dir() / "cutscenes" / "batch.json"
    if b.is_file():
        out["cutscene"] = {k.lower() for k, v in json.loads(b.read_text(encoding="utf-8")).items() if v.get("ok")}
    ci = cutscene_index or gamedata / "cutscenes" / "index.json"
    if ci.is_file():
        out["cutscene"] |= {k.lower() for k in json.loads(ci.read_text(encoding="utf-8"))}
    for kind, sub in (("vehicles", "vehicles"), ("peds", "peds"), ("weapons", "weapons/models")):
        d = gamedata / sub
        if d.is_dir():
            out[kind] = {p.stem.lower() for p in d.iterdir()}
    mv = gamedata / "ui" / "movies"
    if mv.is_dir():
        out["scaleform"] = {p.name.split(".")[0].lower() for p in mv.iterdir()}
    return out


def main() -> None:
    import os

    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--flow", type=Path, default=REPO_ROOT / "build" / "flow_table.json")
    ap.add_argument("--gamedata", type=Path, default=REPO_ROOT / "gamedata")
    ap.add_argument("--out", type=Path, default=REPO_ROOT / "build" / "mission_survey.json")
    ap.add_argument("--doc", type=Path, default=REPO_ROOT / "docs" / "MISSIONS.md")
    ap.add_argument("--cutscene-index", type=Path, default=None,
                    help="gamedata/cutscenes/index.json of the checkout that holds the converted cutscenes")
    ap.add_argument("--jobs", type=int, default=max(1, (os.cpu_count() or 2) - 1))
    a = ap.parse_args()

    from .cutbatch import STORY_ORDER
    from .ysc_flow import table
    from .ysc_natives import NativeResolver
    from .ysc_strings import load as load_strings

    survey = json.loads((cache_dir() / "ysc" / "survey.json").read_text(encoding="utf-8"))
    flow = table(json.loads(a.flow.read_text()), sorted(survey["scripts"])) if a.flow.is_file() else []
    if not flow:
        print(f"no flow table at {a.flow}: run scripts/script_vm/tests/flow_dump.gd first; classifying by name only")
    resolver = NativeResolver.load()
    names = {}
    for r in survey["scripts"].values():
        for h in r["native_sites"]:
            info = resolver.resolve(int(h, 16)).info
            if info:
                names[int(h, 16)] = info.full
    inp = Inputs(survey=survey, flow=flow, names=names, bound=bound_names(), bound_hashes=bound_hashes(), story_order=STORY_ORDER)
    content = content_scripts(inp)
    helpers = helper_map(inp, content)
    targets = sorted(set(content) | {h for hs in helpers.values() for h in hs})
    vtypes = vehicle_types(a.out.parent / "vehicle_types.json")
    inp.model_kind = model_table(vtypes, load_strings())
    req = {h: REQUEST_NATIVES[v.split("::")[-1]] for h, v in names.items() if v.split("::")[-1] in REQUEST_NATIVES}
    print(f"{len(content)} content scripts, {len(targets)} with helpers; sweeping bytecode...")
    sweep_all = run_sweep(targets, frozenset(inp.model_kind), req, a.out.parent / "mission_sweep.json", a.jobs)
    # a helper's models / requests count for the missions that start it
    inp.sweep = {}
    for n in content:
        s = {"models": Counter(), "requests": defaultdict(Counter)}
        for src in [n, *helpers[n]]:
            r = sweep_all.get(src, {})
            s["models"].update(r.get("models", {}))
            for k, v in r.get("requests", {}).items():
                s["requests"][k].update(v)
        inp.sweep[n] = {"models": dict(s["models"]), "requests": {k: dict(v) for k, v in s["requests"].items()}}
    cs = cache_dir() / "cutscenes" / "survey.json"
    inp.cutscenes = set(json.loads(cs.read_text())["cutscenes"]) if cs.is_file() else set()
    inp.converted = converted_sets(a.gamedata, a.cutscene_index)
    doc = build(inp)
    doc["estimate"] = estimate_rounds(doc)
    a.out.parent.mkdir(parents=True, exist_ok=True)
    a.out.write_text(json.dumps(doc, indent=1), encoding="utf-8")
    a.doc.parent.mkdir(parents=True, exist_ok=True)
    a.doc.write_text(markdown(doc), encoding="utf-8", newline="\n")
    for cat, s in doc["summary"].items():
        print(f"{CATEGORY_TITLES[cat]:28s} {s['scripts']:4d} scripts  impl {_pct(s['implemented_share']):>4s} natives "
              f"{_pct(s['implemented_site_share']):>4s} sites  cutscenes {s['cutscenes_converted']}/{s['cutscenes']}")
    print("top features:", [(f["feature"], f["not_ready"], f["story_missions"]) for f in doc["ranking"]["features"][:10]])
    print("top groups:", [(g["group"], g["story_missions"]) for g in doc["ranking"]["native_groups"][:10]])
    print("estimate:", doc["estimate"])
    print(f"written {a.out} and {a.doc}")


if __name__ == "__main__":
    main()
