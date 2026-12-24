"""money_data.py on synthetic data: pickups.meta parsing, the money pickups, the peds' money reward flag."""

from __future__ import annotations

import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

import money_data as md  # noqa: E402

META = """<?xml version="1.0" encoding="UTF-8"?>
<CPickupDataManager>
  <pickupData>
    <Item type="CPickupData">
      <Name>PICKUP_TEST_CASH</Name>
      <Model>prop_test_cash</Model>
      <GenerationRange value="80.000000" />
      <CollectionRadiusFirstPerson value="2.000000" />
      <CollectionRadius value="1.000000" />
      <GlowRed value="0.400000" />
      <GlowGreen value="0.596000" />
      <GlowBlue value="0.408000" />
      <GlowIntensity value="0.500000" />
      <GlowRange value="2.000000" />
      <PickupFlags>CollectableOnFoot DoesntCollideWithPeds</PickupFlags>
      <OnFootPickupActions>
        <Item>ACTION_GROUP_ONFOOT</Item>
        <Item>ACTION_AUDIO_TEST</Item>
      </OnFootPickupActions>
      <InCarPickupActions />
      <Rewards>
        <Item>REWARD_TEST_MONEY</Item>
      </Rewards>
    </Item>
    <Item type="CPickupData">
      <Name>PICKUP_TEST_HEALTH</Name>
      <Model>prop_test_health</Model>
      <Rewards>
        <Item>REWARD_TEST_HEALTH</Item>
      </Rewards>
    </Item>
  </pickupData>
  <actionData>
    <Item type="CPickupActionAudio">
      <Name>ACTION_AUDIO_TEST</Name>
      <AudioRef>TEST_PICK_UP_MASTER</AudioRef>
    </Item>
  </actionData>
  <rewardData>
    <Item type="CPickupRewardMoneyVariable">
      <Name>REWARD_TEST_MONEY</Name>
    </Item>
    <Item type="CPickupRewardHealthVariable">
      <Name>REWARD_TEST_HEALTH</Name>
    </Item>
  </rewardData>
</CPickupDataManager>
"""


def test_parse_pickups():
    doc = md.parse_pickups(META)
    p = doc["pickups"]["PICKUP_TEST_CASH"]
    assert p["model"] == "prop_test_cash"
    assert p["radius"] == 1.0 and p["radius_first_person"] == 2.0
    assert p["glow"] == [0.4, 0.596, 0.408, 0.5, 2.0]
    assert p["flags"] == ["CollectableOnFoot", "DoesntCollideWithPeds"]
    assert p["on_foot"] == ["ACTION_GROUP_ONFOOT", "ACTION_AUDIO_TEST"] and p["in_car"] == []
    assert doc["audio"]["ACTION_AUDIO_TEST"] == "TEST_PICK_UP_MASTER"
    assert doc["rewards"]["REWARD_TEST_MONEY"] == "CPickupRewardMoneyVariable"
    # a type without radii takes 1 m (both)
    h = doc["pickups"]["PICKUP_TEST_HEALTH"]
    assert h["radius"] == 1.0 and h["radius_first_person"] == 1.0


def test_money_pickups():
    doc = md.parse_pickups(META)
    assert md.money_pickups(doc) == ["PICKUP_TEST_CASH"]


def test_reward_models():
    pers = [{"PersonalityName": 1, "ShouldRewardMoneyOnDeath": True},
            {"PersonalityName": 2, "ShouldRewardMoneyOnDeath": False}]
    peds = [{"Name": "A_M_Y_Test_01", "Personality": 1}, {"Name": "A_C_Test", "Personality": 2},
            {"Name": "Unknown", "Personality": 9}]
    r = md.reward_models(peds, pers)
    assert r == {"a_m_y_test_01": True, "a_c_test": False}


WEAPON_META = """<?xml version="1.0" encoding="UTF-8"?>
<CPickupDataManager>
  <pickupData>
    <Item type="CPickupData">
      <Name>PICKUP_WEAPON_TESTCAN</Name>
      <Model>w_test_can</Model>
      <PickupFlags>CollectableOnFoot ManualPickUp RequiresButtonPressToPickup</PickupFlags>
      <Rewards>
        <Item>REWARD_WEAPON_TESTCAN</Item>
        <Item>REWARD_AMMO_TESTCAN</Item>
      </Rewards>
    </Item>
  </pickupData>
  <rewardData>
    <Item type="CPickupRewardWeapon">
      <Name>REWARD_WEAPON_TESTCAN</Name>
      <WeaponRef>WEAPON_TESTCAN</WeaponRef>
      <Equip value="true" />
    </Item>
    <Item type="CPickupRewardAmmo">
      <Name>REWARD_AMMO_TESTCAN</Name>
      <AmmoRef>AMMO_TESTCAN</AmmoRef>
      <Amount value="4500" />
    </Item>
  </rewardData>
</CPickupDataManager>
"""


def test_weapon_reward_items():
    """Missions round 31: a weapon reward names its weapon (and equip), an ammo reward its ammo and amount."""
    doc = md.parse_pickups(WEAPON_META)
    items = doc["reward_items"]
    assert items["REWARD_WEAPON_TESTCAN"] == {"type": "CPickupRewardWeapon", "weapon": "WEAPON_TESTCAN", "equip": True}
    assert items["REWARD_AMMO_TESTCAN"] == {"type": "CPickupRewardAmmo", "ammo": "AMMO_TESTCAN", "amount": 4500}
    assert doc["rewards"]["REWARD_WEAPON_TESTCAN"] == "CPickupRewardWeapon"
    assert "RequiresButtonPressToPickup" in doc["pickups"]["PICKUP_WEAPON_TESTCAN"]["flags"]
    assert md.money_pickups(doc) == []
