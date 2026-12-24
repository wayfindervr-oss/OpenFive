"""The story set (synthetic survey rows): startup's own boot requests stay in even when MP-named."""

from gta5.hashes import joaat
from gta5.ysc_survey import story_set


def _row(name: str, strings: list[str] = (), hashes: list[str] = ()) -> dict:
    return {"name": name, "strings": {s: 1 for s in strings},
            "script_hash_refs": {f"{joaat(h):08X}": 1 for h in hashes}}


def test_boot_registration_blocks_kept_but_not_followed() -> None:
    rows = {
        "startup": _row("startup", ["main"], ["mp_registration", "tunables_registration"]),
        "main": _row("main", ["flow_controller", "freemode"]),
        "flow_controller": _row("flow_controller"),
        "mp_registration": _row("mp_registration", ["freemode", "am_hold_up"]),
        "tunables_registration": _row("tunables_registration"),
        "freemode": _row("freemode"),
        "am_hold_up": _row("am_hold_up"),
    }
    assert story_set(rows) == ["flow_controller", "main", "mp_registration", "startup", "tunables_registration"]


def test_story_shop_scripts_followed() -> None:
    """Headset round 11-02: gunclub_shop is the story's Ammu-Nation script (shop_controller launches it in story mode):
    named like an MP family it was cut, the headset pack had no gunclub_shop and shop_controller held the doors locked."""
    rows = {
        "startup": _row("startup", ["main"]),
        "main": _row("main", ["shop_controller"]),
        "shop_controller": _row("shop_controller", ["gunclub_shop", "clothes_shop_sp", "clothes_shop_mp", "am_mp_shop"]),
        "gunclub_shop": _row("gunclub_shop"),
        "clothes_shop_sp": _row("clothes_shop_sp"),
        "clothes_shop_mp": _row("clothes_shop_mp"),
        "am_mp_shop": _row("am_mp_shop"),
    }
    assert story_set(rows) == ["clothes_shop_sp", "gunclub_shop", "main", "shop_controller", "startup"]
