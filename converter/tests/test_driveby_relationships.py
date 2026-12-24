"""Combat round 10-27: relationships.dat (ped_combat.parse_relationships) and the vehicle layouts' drive-by data
(driveby_data.parse) on synthetic fixtures (no install needed)."""

from __future__ import annotations

import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from driveby_data import _num, parse  # noqa: E402
from ped_combat import models, parse_relationships  # noqa: E402
from gta5.hashes import joaat  # noqa: E402

REL = """#	Acquaintance options:
#	- Hate
PLAYER
CIVMALE
GANG_A
GANG_B

#
PLAYER
	Like PLAYER
CIVMALE
#   Respect CIVMALE
GANG_A
	Like GANG_A DOG
	Hate PLAYER
GANG_B
	Respect GANG_B
	Dislike GANG_A
"""


def test_relationships() -> None:
    r = parse_relationships(REL)
    assert r["groups"][:4] == ["PLAYER", "CIVMALE", "GANG_A", "GANG_B"]
    rel = r["relations"]
    assert rel["PLAYER"] == {"PLAYER": "Like"}
    assert "CIVMALE" not in rel or rel["CIVMALE"] == {}     # the commented-out Respect is not read
    assert rel["GANG_A"] == {"GANG_A": "Like", "DOG": "Like", "PLAYER": "Hate"}
    assert rel["GANG_B"] == {"GANG_B": "Respect", "GANG_A": "Dislike"}


def test_models_rel_group() -> None:
    peds = [{"Name": "A_M_Test_01", "Personality": 7, "RelationshipGroup": joaat("GANG_A")}]
    pers = {7: {"bravery": 1, "loadout": 0, "gang": True, "attack_strength": [1.0, 1.0]}}
    out = models(peds, pers, {1: {}}, {}, {}, {joaat("GANG_A"): "GANG_A"})
    assert out["a_m_test_01"]["rel_group"] == "GANG_A"


LAYOUTS = """<?xml version="1.0"?>
<CVehicleMetadataMgr>
  <DrivebyWeaponGroups>
    <Item type="CDrivebyWeaponGroup">
      <Name>DB_ONE</Name>
      <WeaponGroupNames><Item>GROUP_PISTOL</Item></WeaponGroupNames>
      <WeaponTypeNames><Item>WEAPON_MICROSMG</Item></WeaponTypeNames>
    </Item>
  </DrivebyWeaponGroups>
  <VehicleDriveByAnimInfos>
    <Item type="CVehicleDriveByAnimInfo">
      <Name>ANIM_ONE_DS</Name>
      <WeaponGroup ref="DB_ONE" />
      <DriveByClipSet>drive_by@std_ds</DriveByClipSet>
      <FirstPersonDriveByClipSet>driveby@first_person@driver@1h</FirstPersonDriveByClipSet>
      <AltFirstPersonDriveByClipSets>
        <Item><Weapons><Item>WEAPON_MICROSMG</Item></Weapons><ClipSet>driveby@first_person@driver@smg</ClipSet></Item>
      </AltFirstPersonDriveByClipSets>
      <Network>STD_CAR_DRIVEBY</Network>
    </Item>
  </VehicleDriveByAnimInfos>
  <VehicleDriveByInfos>
    <Item type="CVehicleDriveByInfo">
      <Name>DB_FRONT_LEFT</Name>
      <FirstPersonMinAimSweepHeadingAngleDegs value="-180.000000" />
      <FirstPersonMaxAimSweepHeadingAngleDegs value="17.5.000000" />
      <DriveByAnimInfos><Item ref="ANIM_ONE_DS" /></DriveByAnimInfos>
      <DriveByFlags>UseMountedProjectileTask LeftHandedProjctiles</DriveByFlags>
    </Item>
  </VehicleDriveByInfos>
  <VehicleSeatAnimInfos>
    <Item type="CVehicleSeatAnimInfo">
      <Name>SEAT_ANIM_DS</Name>
      <DriveByInfo ref="DB_FRONT_LEFT" />
    </Item>
    <Item type="CVehicleSeatAnimInfo">
      <Name>SEAT_ANIM_BUS</Name>
      <DriveByInfo ref="NULL" />
    </Item>
  </VehicleSeatAnimInfos>
  <VehicleLayoutInfos>
    <Item type="CVehicleLayoutInfo">
      <Name>LAYOUT_TEST</Name>
      <Seats>
        <Item><SeatInfo ref="SEAT_STD_FRONT_LEFT" /><SeatAnimInfo ref="SEAT_ANIM_DS" /></Item>
        <Item><SeatInfo ref="SEAT_X" /><SeatAnimInfo ref="SEAT_ANIM_BUS" /></Item>
      </Seats>
    </Item>
  </VehicleLayoutInfos>
</CVehicleMetadataMgr>
"""


def test_driveby_parse() -> None:
    d = parse(LAYOUTS)
    assert d["weapon_groups"]["DB_ONE"] == {"groups": ["GROUP_PISTOL"], "weapons": ["WEAPON_MICROSMG"]}
    ai = d["anim_infos"]["ANIM_ONE_DS"]
    assert ai["group"] == "DB_ONE" and ai["fp_clip_set"] == "driveby@first_person@driver@1h"
    assert ai["fp_alt"] == [{"weapons": ["WEAPON_MICROSMG"], "clip_set": "driveby@first_person@driver@smg"}]
    info = d["infos"]["DB_FRONT_LEFT"]
    assert info["FirstPersonMinAimSweepHeadingAngleDegs"] == -180.0
    assert info["FirstPersonMaxAimSweepHeadingAngleDegs"] == 17.5      # the game's atof on "17.5.000000"
    assert info["anim_infos"] == ["ANIM_ONE_DS"] and "LeftHandedProjctiles" in info["flags"]
    assert d["layouts"]["LAYOUT_TEST"] == ["DB_FRONT_LEFT", ""]       # a NULL drive-by info: none


def test_num() -> None:
    assert _num("-190.000000") == -190.0 and _num("17.5.000000") == 17.5 and _num("x") == 0.0
