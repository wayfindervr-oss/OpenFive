"""ped_combat.py on synthetic fixtures (no install needed)."""

from __future__ import annotations

import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from gta5.hashes import joaat, meta_hash  # noqa: E402
from ped_combat import (BLOOD_GROUPS, bravery_types, models, name_table, named, parse_bloodfx,  # noqa: E402
                        parse_combat_infos, parse_loadouts, personalities)

BLOOD = """10.00
#  header
BLOODFX_TABLE_ALIVE_START
HEAD	062 081 081 065 081     105 105 105 295	105		108 105 202 		105 105 0   0   105 	    0	301 405	405 			900	950 965
SHIN_LEFT	0   070 070 075 070     101 101 101 295	101		108 101 201 		105 105 0   0   105 	    0	301 401	401 			900	950 960
BLOODFX_TABLE_ALIVE_END
BLOODFX_ENTRY_INFO_START
# ID PROB ...
105	1.0	1010 1010 1015 1015 0 0	50 0 0	0.7 0.8	20.0 10.0	4 2 0.25 0.6 0.01	0.6 1.8 1.2 1.8 0.8 1.8 1.2 1.8	-1.0 -1.0	0.3 0.01 0.5 0.5	blood_entry blood_armour blood_armour_heavy blood_stab_uw	0.5 1.0	NonFatalHeadshot ArmorBullet ArmorBullet
BLOODFX_ENTRY_INFO_END
BLOODFX_EXIT_INFO_START
201	0.5	1010 1010 1015 1015 1017 1017	50 0 0	0.0 0.05 10.0 20.0 1 1 0.05	1.25 1.5 0.2 0.8 0.7 1.5 0.3 0.8 0.7 1.5	-1.0 -1.0	0.3 0.01 0.5 0.5	blood_entry - - -	0.2 1.0	BulletLarge - -
105	0.2	1010 1010 1015 1015 1017 1017	50 0 0	0.0 0.05 10.0 20.0 1 1 0.05	1.25 1.5 0.2 0.8 0.7 1.5 0.3 0.8 0.7 1.5	-1.0 -1.0	0.3 0.01 0.5 0.5	- - - -	1.0 1.0	BulletLarge - -
BLOODFX_EXIT_INFO_END
"""


def test_bloodfx_tables_and_infos():
    b = parse_bloodfx(BLOOD)
    assert b["groups"] == BLOOD_GROUPS and len(BLOOD_GROUPS) == 25
    head = b["tables"]["ALIVE"]["HEAD"]
    assert len(head) == 25
    assert head[BLOOD_GROUPS.index("PUNCH_KICK")] == 62
    assert head[BLOOD_GROUPS.index("PISTOL_SMALL")] == 105
    assert head[BLOOD_GROUPS.index("RIFLE_SNIPER")] == 202
    e = b["entry"][105]
    assert e["fx"] == "blood_entry" and e["fx_armour"] == "blood_armour" and e["size_evo"] == 0.5
    assert e["damage"][0] == "NonFatalHeadshot"
    assert b["exit"][201]["fx"] == "blood_entry" and b["exit"][201]["fx_armour"] is None
    assert b["exit"][105]["fx"] is None


LOADOUTS = """<CPedInventoryLoadOutManager><LoadOuts>
<Item><Name>LOADOUT_X</Name><Items>
 <Item type="CLoadOutWeapon"><WeaponName>WEAPON_UNARMED</WeaponName><Ammo value="0"/><Flags/></Item>
 <Item type="CLoadOutRandom"><Items>
  <Item><Item type="CLoadOutWeapon"><WeaponName>WEAPON_UNARMED</WeaponName><Ammo value="0"/><Flags/></Item><Chance value="0.5"/></Item>
  <Item><Item type="CLoadOutWeapon"><WeaponName>WEAPON_KNIFE</WeaponName><Ammo value="0"/><Flags/></Item><Chance value="1.0"/></Item>
 </Items></Item>
 <Item type="CLoadOutWeapon"><WeaponName>WEAPON_PISTOL</WeaponName><Ammo value="100"/><Flags>InfiniteAmmo</Flags></Item>
</Items></Item></LoadOuts></CPedInventoryLoadOutManager>"""


def test_loadouts():
    lo = parse_loadouts(LOADOUTS)["LOADOUT_X"]
    assert lo[0]["weapon"] == "WEAPON_UNARMED"
    assert [c["chance"] for c in lo[1]["random"]] == [0.5, 1.0]
    assert lo[1]["random"][1]["items"][0]["weapon"] == "WEAPON_KNIFE"
    assert lo[2] == {"weapon": "WEAPON_PISTOL", "ammo": 100, "flags": ["InfiniteAmmo"]}


def test_combat_infos():
    ci = parse_combat_infos("""<CCombatInfoMgr><CombatInfos><Item type="CCombatInfo"><Name>GANG</Name>
<AttackRanges>CR_Medium</AttackRanges><WeaponAccuracy value="0.1"/></Item></CombatInfos></CCombatInfoMgr>""")
    assert ci["GANG"] == {"AttackRanges": "CR_Medium", "WeaponAccuracy": 0.1}


def _h(n: str) -> str:
    return f"0x{meta_hash(n):08X}"


def test_personalities_through_names_to_models():
    # a PSO tree as plain() gives it: hashed field names
    weights = lambda f, fl: {"_type": "0x1", _h("Action"): {_h("Weights"): {_h("Fight"): f, _h("Flee"): fl}}}  # noqa: E731
    raw = {_h("BraveryTypes"): [{_h("Name"): joaat("GANG"), _h("Flags"): 7, _h("TakedownProbability"): 0.75,
                                 _h("ThreatResponseUnarmed"): weights(1.0, 0.0), _h("ThreatResponseMelee"): weights(0.75, 0.25),
                                 _h("ThreatResponseArmed"): weights(1.0, 0.0),
                                 _h("FleeDuringCombat"): {_h("Enabled"): True, _h("ChancesWhenBuddyKilledWithScaryWeapon"): 0.5}}],
           _h("PedPersonalities"): [{_h("PersonalityName"): joaat("GANGSTA"), _h("Bravery"): joaat("GANG"),
                                     _h("DefaultWeaponLoadout"): joaat("LOADOUT_X"), _h("IsGang"): True,
                                     _h("AttackStrengthMin"): 1.0, _h("AttackStrengthMax"): 1.2}]}
    doc = named(raw, name_table())
    brav = bravery_types(doc)
    g = brav[joaat("GANG")]
    assert g["threat"]["melee"] == {"fight": 0.75, "flee": 0.25}
    assert g["flee_during_combat"] == {"enabled": True, "buddy_killed_scary": 0.5}
    pers = personalities(doc)
    m = models([{"Name": "G_M_Y_Test_01", "Personality": joaat("GANGSTA"), "CombatInfo": joaat("GANG"),
                 "DecisionMakerName": joaat("GANG")}], pers, brav, {joaat("LOADOUT_X"): "LOADOUT_X"},
               {joaat("GANG"): "GANG"})
    assert m["g_m_y_test_01"] == {"bravery": f"{joaat('GANG'):08X}", "loadout": "LOADOUT_X", "gang": True,
                                  "attack_strength": [1.0, 1.2], "combat_info": "GANG", "decision_maker": "GANG",
                                  "rel_group": ""}


def test_fp_hold_refs():
    from ped_combat import GUN_FP, fp_hold_refs

    shared = "weapons@first_person@aim_idle@generic@assault_rifle@shared@core"
    holds = {"WEAPON_PISTOL": {"dict": "fp@pistol@shared"}, "WEAPON_COMBATPISTOL": {"dict": "fp@pistol@shared"},
             "WEAPON_PISTOL50": {"dict": "fp@pistol@pistol_50"}, "WEAPON_SMG": {"dict": shared},
             "WEAPON_SNIPERRIFLE": {"dict": shared}, "WEAPON_ASSAULTRIFLE": {"dict": shared}}
    # each set is drawn for its first weapon; the shared rifle set for the assault rifle, whatever comes first
    assert fp_hold_refs(holds) == {"fp@pistol@shared": "WEAPON_PISTOL", "fp@pistol@pistol_50": "WEAPON_PISTOL50",
                                   shared: "WEAPON_ASSAULTRIFLE"}
    assert "WEAPON_SNIPERRIFLE" in GUN_FP and "WEAPON_KNIFE" not in GUN_FP
