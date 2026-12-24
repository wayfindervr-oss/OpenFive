"""Peds fighting back, blood and hit reactions (roadmap step 6, combat round 2 checkpoint 4) from the player's install.

    _tools\\py\\Scripts\\python.exe converter\\ped_combat.py
        -> gamedata/weapons/ped_combat.json, gamedata/weapons/anims/<dict>/<clip>.tres

* ``x64/data/metadata/pedpersonality.ymt`` (update.rpf, PSO): the personalities (PersonalityName, Bravery,
  DefaultWeaponLoadout, IsGang, AttackStrengthMin / Max ...) and the bravery types (Name, Flags,
  TakedownProbability, ThreatResponseUnarmed / Melee / Armed -> Action -> Weights -> Fight / Flee,
  FleeDuringCombat). The PSO keeps only name hashes: the field names are put back from NAMES (the names the
  public pedpersonality.meta layout uses, matched by their hash).
* ``x64/data/peds.ymt`` (update.rpf, PSO): each ped model's Personality, CombatInfo and DecisionMakerName.
* ``common/data/ai/loadouts.meta`` (update.rpf): the weapon loadouts (CLoadOutWeapon, CLoadOutRandom with its
  Chance per item).
* ``common/data/ai/combatbehaviour.meta`` (update.rpf): the combat infos (WeaponAccuracy, WeaponShootRateModifier,
  FightProficiency, FiringPatternHash, CombatAbility, CombatMovement, AttackRanges ...).
* ``common/data/effects/bloodfx.dat``: the blood effects, per body part and weapon effect group (alive / dead
  tables), each id's entry and exit info (the particle effect, its size evolution and chance).
* ``data/relationships.dat`` (common.rpf, text; combat round 10-27): the relationship groups and how each feels
  about the others (Hate / Dislike / Like / Respect; a pair not listed is neutral) -> ``relationships``, with each
  ped model's RelationshipGroup (peds.ymt) -> the models' ``rel_group``.
* Clips: the attacker's strike clips of the melee results peds use (AR_forward_short / AR_running, with the knife
  variants), the writhe clips (combat@damage@injured_pistol@to_writhe, combat@damage@writhe,
  combat@death@from_writhe) and the injured movement (move_injured_generic).

Everything written is derived from the player's files (gitignored).
"""

from __future__ import annotations

import json
import sys
import xml.etree.ElementTree as ET
from pathlib import Path
from typing import Any

sys.path.insert(0, str(Path(__file__).resolve().parent))

from gta5.hashes import joaat, meta_hash  # noqa: E402
from gta5.paths import REPO_ROOT  # noqa: E402

OUT = REPO_ROOT / "gamedata" / "weapons"
NAMES = """PedPersonalities BraveryTypes CriminalityTypes PersonalityName DefaultWeaponLoadout Bravery Criminality Agility
WitnessPersonality WeaponAnimations IsMale IsHuman ShouldRewardMoneyOnDeath IsGang IsSecurity IsWeird IsDangerousAnimal
CausesRumbleWhenCollidesWithPlayer AllowSlowCruisingWithMusic AllowRoadCrossHurryOnLightChange AttackStrengthMin
AttackStrengthMax StaminaEfficiency ArmourEfficiency HealthRegenEfficiency ExplosiveDamageMod HandGunDamageMod
RifleDamageMod SmgDamageMod PopulationFleeMod HotwireRate MotivationMin MotivationMax DrivingAbilityMin
DrivingAbilityMax DrivingAggressivenessMin DrivingAggressivenessMax MovementModes Name Flags TakedownProbability
ThreatResponseUnarmed ThreatResponseMelee ThreatResponseArmed FleeDuringCombat Enabled
ChancesWhenBuddyKilledWithScaryWeapon Action Weights Fight Flee InitDatas Personality CombatInfo DecisionMakerName
Pedtype RelationshipGroup DefaultUnarmedWeapon DefaultBrawlingStyle""".split()
# bloodfx.dat table columns (its header): the weapon effect groups, in order
BLOOD_GROUPS = ["PUNCH_KICK", "MELEE_WOOD", "MELEE_METAL", "MELEE_SHARP", "MELEE_GENERIC",
                "PISTOL_SMALL", "PISTOL_LARGE", "PISTOL_SILENCED", "RUBBER", "SMG",
                "SHOTGUN", "RIFLE_ASSAULT", "RIFLE_SNIPER",
                "ROCKET", "GRENADE", "MOLOTOV", "FIRE", "EXPLOSION", "LASER",
                "STUNGUN", "HEAVY_MG", "VEHICLE_MG", "CLOWN", "ALIEN", "SKELETON"]
FP_PISTOL = "weapons@first_person@aim_rng@generic@pistol@shared@core"
FP_RIFLE = "weapons@first_person@aim_rng@generic@assault_rifle@shared@core"
FP_THROWN = "weapons@first_person@aim_rng@generic@projectile@shared@core"
# the other groups' first-person sets (combat round 3): the SMG and shotgun sets have their own aim_med_loop; the
# sniper rifle and machine gun sets only the hands' grip (grip_med: over the assault rifle's aim)
FP_SMG = "weapons@first_person@aim_rng@generic@submachine_gun@shared@core"
FP_SHOTGUN = "weapons@first_person@aim_rng@generic@shotgun@shared@core"
FP_SNIPER = "weapons@first_person@aim_rng@generic@sniper_rifle@shared@core"
FP_LMG = "weapons@first_person@aim_rng@generic@light_machine_gun@shared@core"
STRIKES = ["AR_forward_short", "AR_running", "AR_forward_short_knife", "AR_running_knife"]
CLIPS = {"combat@damage@injured_pistol@to_writhe": [], "combat@damage@writhe": [], "combat@death@from_writhe": [],
         "move_injured_generic": ["idle", "walk", "run", "sprint"],
         # the game's animated deaths (CTaskDyingDead without NM: dam_ko@shot by hit side / part, dam_ko for a
         # fall, the lying poses of dead)
         "dam_ko@shot": [], "dam_ko": ["ko_back", "ko_front", "ko_left", "ko_right", "ko_collapse"], "dead": [],
         # the officers' aim and fire up / down (aim_med_loop and fire_med are in melee.json)
         "weapons@pistol@": ["aim_high_loop", "aim_low_loop", "fire_high", "fire_low"],
         # combat round 10-27: drawing a one-handed gun (weaponanimations.meta WeaponSwapData SWAP_DEFAULT on the right
         # arm: SwapWeaponFilterHash RightArm_NoSpine_filter) and the rifle aim / fire (the WEAPON_CARBINERIFLE of the
         # SWAT and army loadouts: weapons@rifle@hi@, the pistol set's counterpart)
         "weapons@holster_1h": ["unholster"],
         "weapons@rifle@hi@": ["aim_med_loop", "aim_high_loop", "aim_low_loop", "fire_med", "fire_high", "fire_low"],
         # the player's grip (VR): the first-person aim poses, whose PH_R_Hand is the weapon's frame and whose
         # hands and fingers hold it
         FP_PISTOL: ["aim_med_loop", "grip_med"], FP_RIFLE: ["aim_med_loop", "grip_med"], FP_THROWN: ["aim_med_loop"],
         FP_SMG: ["aim_med_loop", "grip_med"], FP_SHOTGUN: ["aim_med_loop", "grip_med"], FP_SNIPER: ["grip_med"],
         FP_LMG: ["grip_med"]}


def named(v: Any, names: dict[str, str]) -> Any:
    """A plain PSO tree with the known field names put back (unknown ones stay "0x........")."""
    if isinstance(v, dict):
        return {names.get(k, k): named(x, names) for k, x in v.items() if k != "_type"}
    if isinstance(v, list):
        return [named(x, names) for x in v]
    return v


def name_table(extra: list[str] = ()) -> dict[str, str]:
    return {f"0x{meta_hash(n):08X}": n for n in [*NAMES, *extra]}


def _w(t: dict) -> dict[str, float]:
    w = (t.get("Action") or {}).get("Weights") or {}
    return {"fight": float(w.get("Fight", 0.0)), "flee": float(w.get("Flee", 0.0))}


def bravery_types(doc: dict) -> dict[int, dict]:
    """pedpersonality BraveryTypes (named) -> name hash -> flags, takedown chance, threat responses (fight / flee
    weights per the threat's weapon: unarmed, melee, armed) and flee-during-combat."""
    out = {}
    for b in doc.get("BraveryTypes", []):
        fd = b.get("FleeDuringCombat") or {}
        out[int(b["Name"])] = {"flags": int(b.get("Flags", 0)), "takedown": float(b.get("TakedownProbability", 0.0)),
                               "threat": {k: _w(b.get("ThreatResponse" + k.capitalize()) or {}) for k in ("unarmed", "melee", "armed")},
                               "flee_during_combat": {"enabled": bool(fd.get("Enabled", False)),
                                                      "buddy_killed_scary": float(fd.get("ChancesWhenBuddyKilledWithScaryWeapon", 0.0))}}
    return out


def personalities(doc: dict) -> dict[int, dict]:
    out = {}
    for p in doc.get("PedPersonalities", []):
        out[int(p["PersonalityName"])] = {
            "bravery": int(p.get("Bravery", 0)), "loadout": int(p.get("DefaultWeaponLoadout", 0)),
            "gang": bool(p.get("IsGang", False)), "security": bool(p.get("IsSecurity", False)),
            "human": bool(p.get("IsHuman", True)),
            "attack_strength": [float(p.get("AttackStrengthMin", 1.0)), float(p.get("AttackStrengthMax", 1.0))]}
    return out


def _loadout_items(items: ET.Element | None) -> list:
    out: list = []
    for it in items if items is not None else []:
        t = it.get("type", "")
        if t == "CLoadOutWeapon":
            out.append({"weapon": it.findtext("WeaponName") or "", "ammo": int(float(it.find("Ammo").get("value", 0)) if it.find("Ammo") is not None else 0),
                        "flags": (it.findtext("Flags") or "").split()})
        elif t == "CLoadOutRandom":
            choices = []
            for c in it.find("Items") if it.find("Items") is not None else []:
                ch = c.find("Chance")
                choices.append({"items": _loadout_items(c), "chance": float(ch.get("value", 1.0)) if ch is not None else 1.0})
            out.append({"random": choices})
    return out


def parse_loadouts(xml: str | bytes) -> dict[str, list]:
    root = ET.fromstring(xml)
    lo = root.find("LoadOuts")
    return {it.findtext("Name") or "": _loadout_items(it.find("Items")) for it in (lo if lo is not None else [])}


def parse_combat_infos(xml: str | bytes) -> dict[str, dict]:
    root = ET.fromstring(xml)
    out = {}
    ci = root.find("CombatInfos")
    for it in ci if ci is not None else []:
        d: dict[str, Any] = {}
        for e in it:
            if e.tag == "Name":
                continue
            d[e.tag] = float(e.get("value")) if e.get("value") is not None else (e.text or "").strip()
        out[it.findtext("Name") or ""] = d
    return out


def _num(s: str) -> bool:
    try:
        float(s)
        return True
    except ValueError:
        return False


def parse_bloodfx(text: str) -> dict:
    """bloodfx.dat -> {"groups": [...], "tables": {ALIVE / DEAD / ALIVE_MP / DEAD_MP: {part: [id per group]}},
    "entry" / "exit": {id: {fx, fx_armour, fx_heavy_armour, fx_underwater, size_evo, prob, damage}}}."""
    tables: dict[str, dict] = {}
    info: dict[str, dict] = {"entry": {}, "exit": {}}
    cur = None
    kind = ""
    for raw in text.splitlines():
        line = raw.split("#", 1)[0].strip()
        if not line:
            continue
        if line.startswith("BLOODFX_TABLE_") and line.endswith("_START"):
            cur, kind = line[len("BLOODFX_TABLE_"):-len("_START")], "table"
            tables[cur] = {}
            continue
        if line.startswith("BLOODFX_") and line.endswith("_INFO_START"):
            cur, kind = line[len("BLOODFX_"):-len("_INFO_START")].lower(), "info"
            continue
        if line.endswith("_END"):
            cur, kind = None, ""
            continue
        if cur is None:
            continue
        tok = line.split()
        if kind == "table":
            tables[cur][tok[0]] = [int(x) for x in tok[1:1 + len(BLOOD_GROUPS)]]
        else:
            i = next((k for k in range(2, len(tok)) if not _num(tok[k])), len(tok))
            fx = [None if t == "-" else t for t in tok[i:i + 4]]
            rest = tok[i + 4:]
            info[cur][int(tok[0])] = {"prob": float(tok[1]), "fx": fx[0], "fx_armour": fx[1] if len(fx) > 1 else None,
                                      "fx_heavy_armour": fx[2] if len(fx) > 2 else None,
                                      "fx_underwater": fx[3] if len(fx) > 3 else None,
                                      "size_evo": float(rest[0]) if rest else 0.0,
                                      "fx_prob": float(rest[1]) if len(rest) > 1 else 1.0,
                                      "damage": [None if t == "-" else t for t in rest[2:5]]}
    return {"groups": BLOOD_GROUPS, "tables": tables, **info}


REL_TYPES = ("Hate", "Dislike", "Like", "Respect", "Neutral")


def parse_relationships(text: str) -> dict:
    """relationships.dat -> {"groups": [names in file order], "relations": {group: {other: type}}}. The file lists
    the group names, then each group (a line at column 0) followed by indented lines "<Type> <group> <group> ...";
    '#' starts a comment (several of the CIVMALE / CIVFEMALE lines are commented out). A pair not listed is
    neutral."""
    groups: list[str] = []
    rel: dict[str, dict[str, str]] = {}
    cur = ""
    for raw in text.splitlines():
        line = raw.split("#", 1)[0].rstrip()
        if not line.strip():
            continue
        tok = line.split()
        indented = line[0].isspace()
        if not indented and len(tok) == 1:
            cur = tok[0]
            if cur not in groups:
                groups.append(cur)
            continue
        if indented and tok[0] in REL_TYPES and cur:
            for g in tok[1:]:
                rel.setdefault(cur, {})[g] = tok[0]
    return {"groups": groups, "relations": rel}


def models(peds: list[dict], pers: dict[int, dict], brav: dict[int, dict], loadout_names: dict[int, str],
           info_names: dict[int, str], rel_names: dict[int, str] | None = None) -> dict[str, dict]:
    """Per ped model (lower case): its bravery / loadout / gang flag through its personality, its combat info and
    decision maker (names where known), its relationship group (peds.ymt RelationshipGroup)."""
    out = {}
    for it in peds:
        n = it.get("Name")
        if not isinstance(n, str) or not n:
            continue
        p = pers.get(int(it.get("Personality", 0) or 0))
        if p is None:
            continue
        out[n.lower()] = {"bravery": f"{p['bravery']:08X}" if p["bravery"] in brav else "",
                          "loadout": loadout_names.get(p["loadout"], ""), "gang": p["gang"],
                          "attack_strength": p["attack_strength"],
                          "combat_info": info_names.get(int(it.get("CombatInfo", 0) or 0), ""),
                          "decision_maker": info_names.get(int(it.get("DecisionMakerName", 0) or 0), ""),
                          "rel_group": (rel_names or {}).get(int(it.get("RelationshipGroup", 0) or 0), "")}
    return out


MELEE_FP = ["WEAPON_KNIFE", "WEAPON_NIGHTSTICK", "WEAPON_HAMMER", "WEAPON_BAT", "WEAPON_CROWBAR", "WEAPON_GOLFCLUB"]


def melee_fp_holds(ac, weapons: list[str] | None = None) -> dict[str, dict]:
    """weapon -> {"dict", "clip"}: its first-person weapon clip set's aim_med_loop (the weapon's own set only: the
    streamed fallback of the bat and knife is the pistol's)."""
    from weapons import ReloadClips  # type: ignore

    rc = ReloadClips(ac)
    out = {}
    for w in (MELEE_FP if weapons is None else weapons):
        r = rc.clip(w, "aim_med_loop", keys=("WeaponClipSetHash",))
        if r:
            out[w] = {"dict": r["dict"], "clip": r["clip"], "clip_set": r["clip_set"]}
    return out


# combat round 6: the guns' first-person holds the same way (weaponanimations.meta FirstPerson WeaponClipSetHash: the
# aim_idle sets, weapons@first_person@aim_idle@generic@pistol@shared@core ...): the weapon in the closed hand as the
# game's first-person idle holds it, measured from the hand bone like the melee holds (the generic aim_rng sets and a
# fitted 3 cm shift before)
GUN_FP = ["WEAPON_PISTOL", "WEAPON_COMBATPISTOL", "WEAPON_APPISTOL", "WEAPON_PISTOL50", "WEAPON_STUNGUN",
          "WEAPON_MICROSMG", "WEAPON_SMG", "WEAPON_ASSAULTSMG", "WEAPON_ASSAULTRIFLE", "WEAPON_CARBINERIFLE",
          "WEAPON_ADVANCEDRIFLE", "WEAPON_MG", "WEAPON_COMBATMG", "WEAPON_PUMPSHOTGUN", "WEAPON_SAWNOFFSHOTGUN",
          "WEAPON_ASSAULTSHOTGUN", "WEAPON_BULLPUPSHOTGUN", "WEAPON_SNIPERRIFLE", "WEAPON_HEAVYSNIPER",
          "WEAPON_GRENADELAUNCHER", "WEAPON_RPG", "WEAPON_MINIGUN"]


# combat round 7 (the 10-20 playtest: "throwables need to get the same hand treatment, they are currently outside of
# the hand"): the thrown weapons' first-person holds the same way (FirstPerson WeaponClipSetHash: the projectile aim_idle
# sets, weapons@first_person@aim_idle@generic@projectile@shared@core for the grenades, ...@misc@stickybomb@ and
# ...@misc@shared@core for the sticky bomb and the molotov); before, the generic aim_rng projectile set
THROWN_FP = ["WEAPON_GRENADE", "WEAPON_STICKYBOMB", "WEAPON_SMOKEGRENADE", "WEAPON_MOLOTOV", "WEAPON_BZGAS"]


def fp_hold_refs(holds: dict[str, dict]) -> dict[str, str]:
    """dict -> the weapon its clip is drawn for: the set's first weapon in GUN_FP order (the set shared by the assault
    rifle, the SMG, the shotguns and the snipers is the assault rifle's; its left hand sits on that weapon's
    Gun_GripL)."""
    pref = {"weapons@first_person@aim_idle@generic@assault_rifle@shared@core": "WEAPON_ASSAULTRIFLE",
            "weapons@first_person@aim_idle@generic@assault_rifle@advanced_rifle@": "WEAPON_ADVANCEDRIFLE"}
    out: dict[str, str] = {}
    for w in GUN_FP:
        d = holds.get(w, {}).get("dict")
        if d and d not in out:
            out[d] = pref.get(d, w)
    return out


def main() -> int:
    from gta5.assets import ArchiveCache
    from gta5.cutfile import plain
    from gta5.meta import Pso
    from gta5.popexport import PopData
    from gta5.ptfx_export import _read_text
    from ped_reactions import export_clip_dicts
    from pop_listing import load_listing  # type: ignore

    ac = ArchiveCache()
    nt = name_table()
    pp = Pso(ac.read(("update/update.rpf", "x64/data/metadata/pedpersonality.ymt")))
    pdoc = named(plain(pp, pp.root()), nt)
    brav = bravery_types(pdoc)
    pers = personalities(pdoc)
    pso = Pso(ac.read(("update/update.rpf", "x64/data/peds.ymt")))
    peds = named(plain(pso, pso.root()), nt).get("InitDatas", [])
    loadouts = parse_loadouts(ac.read(("update/update.rpf", "common/data/ai/loadouts.meta")))
    infos = parse_combat_infos(ac.read(("update/update.rpf", "common/data/ai/combatbehaviour.meta")))
    ev = ET.fromstring(ac.read(("update/update.rpf", "common/data/events.meta")))
    dm_names = [it.findtext("Name") or "" for it in ev.iter("Item") if it.findtext("DecisionMakerParentRef") is not None]
    info_names = {joaat(n): n for n in [*infos, *dm_names] if n}
    rel = parse_relationships(bytes(ac.read(("common.rpf", "data/relationships.dat"))).decode("latin-1"))
    rel_names = {joaat(n): n for n in [*rel["groups"], *rel["relations"]]}
    doc = {"bravery": {f"{k:08X}": v for k, v in brav.items()},
           "models": models(peds, pers, brav, {joaat(n): n for n in loadouts}, info_names, rel_names),
           "relationships": rel,
           "loadouts": loadouts, "combat_infos": infos,
           "blood": parse_bloodfx(_read_text(ac, "bloodfx.dat")),
           "source": "update.rpf pedpersonality.ymt, peds.ymt, common/data/ai/loadouts.meta, combatbehaviour.meta; "
                     "effects/bloodfx.dat; common.rpf data/relationships.dat"}
    # clips: the strikes' own (attacker) clips, the writhe and the injured movement
    melee = json.loads((OUT / "melee.json").read_text()) if (OUT / "melee.json").is_file() else {}
    wanted = {d: list(c) for d, c in CLIPS.items()}
    for s in STRIKES:
        r = melee.get("results", {}).get(s)
        if r and r.get("Anim"):
            wanted.setdefault(r["ClipSet"], [])
            if r["Anim"] not in wanted[r["ClipSet"]]:
                wanted[r["ClipSet"]].append(r["Anim"])
    # combat round 5: the melee weapons' first-person holds (weaponanimations.meta FirstPerson WeaponClipSetHash ->
    # clip_sets.ymt -> the dictionary; its aim_med_loop holds the weapon in the hand), for the VR grip
    fp_melee = melee_fp_holds(ac)
    for v in fp_melee.values():
        wanted.setdefault(v["dict"], [])
        if v["clip"] not in wanted[v["dict"]]:
            wanted[v["dict"]].append(v["clip"])
    doc["fp_melee"] = fp_melee
    fp_guns = melee_fp_holds(ac, GUN_FP)
    for v in fp_guns.values():
        wanted.setdefault(v["dict"], [])
        if v["clip"] not in wanted[v["dict"]]:
            wanted[v["dict"]].append(v["clip"])
    doc["fp_guns"] = fp_guns
    doc["fp_gun_refs"] = fp_hold_refs(fp_guns)
    fp_thrown = melee_fp_holds(ac, THROWN_FP)
    for v in fp_thrown.values():
        wanted.setdefault(v["dict"], [])
        if v["clip"] not in wanted[v["dict"]]:
            wanted[v["dict"]].append(v["clip"])
    doc["fp_thrown"] = fp_thrown
    pd = PopData(ac, load_listing())
    loop = {"combat@damage@writhe/writhe_loop": True}
    loop.update({f"move_injured_generic/{c}": True for c in CLIPS["move_injured_generic"]})
    loop.update({"weapons@pistol@/aim_high_loop": True, "weapons@pistol@/aim_low_loop": True})
    loop.update({f"weapons@rifle@hi@/{c}": True for c in ("aim_med_loop", "aim_high_loop", "aim_low_loop")})
    for d in ("combat@damage@injured_pistol@to_writhe", "combat@death@from_writhe", "dam_ko@shot", "dead"):
        from ped_reactions import clip_names
        for c in clip_names(pd, d):
            loop[f"{d}/{c}"] = False
    for d, cs in wanted.items():
        for c in cs:
            loop.setdefault(f"{d}/{c}", False)
    doc["clips"] = export_clip_dicts(pd, wanted, loop, OUT)
    doc["strikes"] = {s: melee.get("results", {}).get(s, {}) for s in STRIKES}
    OUT.mkdir(parents=True, exist_ok=True)
    (OUT / "ped_combat.json").write_text(json.dumps(doc, indent=1))
    fighters = sum(1 for m in doc["models"].values() if m["bravery"] and max(
        doc["bravery"][m["bravery"]]["threat"]["unarmed"]["fight"], 0.0) > 0.0)
    print(f"ped_combat: {len(doc['models'])} models ({fighters} may fight an unarmed player), {len(brav)} bravery types, "
          f"{len(loadouts)} loadouts, {len(infos)} combat infos, {sum(len(v) for v in doc['clips'].values())} clips -> {OUT}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
