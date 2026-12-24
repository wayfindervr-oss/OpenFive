"""weapons.meta reader (gta5/weapons.py) on a synthetic CWeaponInfoBlob."""

from gta5.weapons import parse_weapons_meta, weapon

BLOB = """<?xml version="1.0" encoding="UTF-8"?>
<CWeaponInfoBlob>
  <SlotNavigateOrder>
    <Item>
      <WeaponSlots>
        <Item><OrderNumber value="30" /><Entry>SLOT_B</Entry></Item>
        <Item><OrderNumber value="10" /><Entry>SLOT_A</Entry></Item>
      </WeaponSlots>
    </Item>
    <Item>
      <WeaponSlots>
        <Item><OrderNumber value="5" /><Entry>SLOT_B</Entry></Item>
      </WeaponSlots>
    </Item>
  </SlotNavigateOrder>
  <Infos>
    <Item>
      <Infos>
        <Item type="CAmmoInfo">
          <Name>AMMO_TEST</Name>
          <AmmoMax value="250" />
        </Item>
        <Item type="CWeaponInfo">
          <Name>WEAPON_TEST</Name>
          <Model>W_PI_TEST</Model>
          <Slot>SLOT_A</Slot>
          <WheelSlot>WHEEL_PISTOL</WheelSlot>
          <Group>GROUP_PISTOL</Group>
          <AmmoInfo ref="AMMO_TEST" />
          <ClipSize value="12" />
          <HumanNameHash>WT_TEST</HumanNameHash>
          <HudDamage value="26" />
        </Item>
      </Infos>
    </Item>
  </Infos>
</CWeaponInfoBlob>
"""


def test_navigate_order_and_wheel_fields() -> None:
    m = parse_weapons_meta(BLOB)
    assert m.navigate_order == [[(10.0, "SLOT_A"), (30.0, "SLOT_B")], [(5.0, "SLOT_B")]]
    rec = weapon(m.infos["WEAPON_TEST"], m.ammo, {})
    assert rec["wheel_slot"] == "WHEEL_PISTOL"
    assert rec["human_name"] == "WT_TEST"
    assert rec["clip_size"] == 12 and rec["ammo_max"] == 250
    assert rec["hud"]["HudDamage"] == 26.0
