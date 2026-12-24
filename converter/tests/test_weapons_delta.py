"""The revolver round's weapon delta helpers on synthetic data: the DLC shop_weapon.meta reader, the listing's meta
pattern (DLC weapon files named after the weapon), the reload clips' DLC clip-set chain and the audio delta's names."""

from __future__ import annotations

import sys
from pathlib import Path
from types import SimpleNamespace

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from gta5.audio_weapons import delta_names  # noqa: E402
from weapons import ReloadClips, parse_shop_weapon_meta  # noqa: E402
from weapons_listing import META_RE  # noqa: E402

SHOP = """<?xml version="1.0" encoding="UTF-8"?>
<WeaponShopItemArray>
  <weaponShopItems>
    <Item>
      <lockHash>CU_WEP_TEST</lockHash>
      <cost value="1234" />
      <textLabel>WT_TEST</textLabel>
      <ammoCost value="7" />
      <nameHash>WEAPON_TEST</nameHash>
      <weaponComponents>
        <Item>
          <componentName>COMPONENT_TEST_VARMOD</componentName>
          <cost value = "500"/>
        </Item>
      </weaponComponents>
    </Item>
    <Item>
      <cost value="99" />
      <nameHash>WEAPON_OTHER</nameHash>
    </Item>
  </weaponShopItems>
  <nameHash>NONE</nameHash>
</WeaponShopItemArray>"""


def test_shop_weapon_meta() -> None:
    d = parse_shop_weapon_meta(SHOP)
    assert d["WEAPON_TEST"] == {"price": 1234, "ammo_price": 7, "lock": "CU_WEP_TEST", "label": "WT_TEST",
                                "components": {"COMPONENT_TEST_VARMOD": 500}}
    assert d["WEAPON_OTHER"]["price"] == 99 and d["WEAPON_OTHER"]["ammo_price"] == 0 and d["WEAPON_OTHER"]["lock"] == ""


def test_listing_meta_names() -> None:
    for p in ["dlc.rpf/common/data/ai/weaponrevolver.meta", "update.rpf/common/data/ai/weapons.meta",
              "x/common/data/ai/weaponcomponents.meta", "x/common/data/ai/weaponanimations.meta",
              "x/common/data/shop_weapon.meta", "x/common/data/weaponarchetypes.meta", "x/common/data/ai/loadouts.meta"]:
        assert META_RE.search(p), p
    for p in ["x/common/data/ai/vehicles.meta", "x/common/data/ai/pedweapons.ymt"]:
        assert not META_RE.search(p), p


def _rc(clipsets: dict, ycd: dict) -> ReloadClips:
    rc = ReloadClips.__new__(ReloadClips)
    rc.clipsets, rc.ycd = clipsets, ycd
    return rc


def test_dlc_clip_set_chain() -> None:
    # a set in clip_sets.ymt reads its dictionary, then its fallbacks'
    cs = {1: SimpleNamespace(dictionary=10, fallback=2), 2: SimpleNamespace(dictionary=20, fallback=0)}
    ycd = {10: ("a.rpf", "d10.ycd"), 20: ("a.rpf", "d20.ycd"), 30: ("dlc.rpf", "d30.ycd")}
    assert list(_rc(cs, ycd)._dicts_of(1)) == [("a.rpf", "d10.ycd"), ("a.rpf", "d20.ycd")]
    # a DLC set (not in clip_sets.ymt) reads the dictionary of its own name
    assert list(_rc(cs, ycd)._dicts_of(30)) == [("dlc.rpf", "d30.ycd")]
    assert list(_rc(cs, ycd)._dicts_of(0)) == []


def test_sets_merge() -> None:
    import xml.etree.ElementTree as ET

    rc = ReloadClips.__new__(ReloadClips)
    rc.sets = {}
    base = """<CWeaponAnimationsSets><WeaponAnimationsSets>
      <Item key="FirstPerson"><Fallback>Default</Fallback><WeaponAnimations>
        <Item key="WEAPON_PISTOL"><WeaponClipSetHash>a</WeaponClipSetHash></Item></WeaponAnimations></Item>
      </WeaponAnimationsSets></CWeaponAnimationsSets>"""
    dlc = """<CWeaponAnimationsSets><WeaponAnimationsSets>
      <Item key="FirstPerson"><WeaponAnimations>
        <Item key="WEAPON_REVOLVER"><WeaponClipSetHash>b</WeaponClipSetHash></Item></WeaponAnimations></Item>
      </WeaponAnimationsSets></CWeaponAnimationsSets>"""
    rc._merge_sets(ET.fromstring(base))
    rc._merge_sets(ET.fromstring(dlc))
    fb, w = rc.sets["FirstPerson"]
    assert fb == "Default" and w["WEAPON_PISTOL"]["WeaponClipSetHash"] == "a" and w["WEAPON_REVOLVER"]["WeaponClipSetHash"] == "b"


def test_audio_delta_names() -> None:
    n = delta_names(Path("build/weapons_revolver"))
    assert n == {"audio": "weapon_audio_delta_revolver.json", "sounds": "weapon_sounds_delta_revolver.json",
                 "waves": "waves_delta_revolver.json"}
