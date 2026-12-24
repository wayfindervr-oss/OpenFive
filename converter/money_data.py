"""Money round (10-27): the game's pickups and dead peds' cash -> ``gamedata/weapons/money.json``.

    _tools\\py\\Scripts\\python.exe converter\\money_data.py [--no-props] [--no-sounds]

Read from the player's install (nothing here is committed):

* ``update.rpf common/data/pickups.meta`` (CPickupDataManager, plain XML): every ``CPickupData`` (Name, Model,
  GenerationRange, RegenerationTime, CollectionRadius / CollectionRadiusFirstPerson, Glow*, PickupFlags,
  OnFootPickupActions / InCarPickupActions, Rewards), the ``CPickupActionAudio`` items (Name -> AudioRef: the
  HUD_CUSTOM_PICK_UP_*_MASTER sounds) and the reward item types (``CPickupRewardMoneyVariable`` ...).
  PICKUP_MONEY_VARIABLE (a dead ped's cash, ``prop_cash_pile_01``) is a pickup like any other.
* ``update.rpf x64/data/metadata/pedpersonality.ymt`` + ``x64/data/peds.ymt`` (PSO, field names as ped_combat.py):
  each ped model's personality's ``ShouldRewardMoneyOnDeath`` (70 of 96 personalities; the animals, prisoners and
  the Altruist cult do not). How much a ped carries is the game's code, not data (INFERRED in the runtime).
* the money pickups' models (``prop_cash_pile_01``, the wallet, bags, cases) -> ``gamedata/props`` (export_mission's
  prop export: the story pack's props), and the pick-up sounds (dat54 graph subset, as audio_weapons) ->
  ``money.json["sounds"]`` with their waves in ``gamedata/weapons/audio`` (the weapons pack's waves table).
"""

from __future__ import annotations

import argparse
import json
import sys
import xml.etree.ElementTree as ET
from pathlib import Path
from typing import Any

sys.path.insert(0, str(Path(__file__).resolve().parent))

from gta5.paths import REPO_ROOT  # noqa: E402

OUT = REPO_ROOT / "gamedata" / "weapons"
PICKUPS_LOC = ("update/update.rpf", "common/data/pickups.meta")
PERSONALITY_LOC = ("update/update.rpf", "x64/data/metadata/pedpersonality.ymt")
PEDS_LOC = ("update/update.rpf", "x64/data/peds.ymt")


def _f(el: ET.Element | None, name: str, default: float = 0.0) -> float:
    c = el.find(name) if el is not None else None
    if c is None:
        return default
    v = c.get("value")
    try:
        return float(v) if v is not None else float((c.text or "").strip() or default)
    except ValueError:
        return default


def _items(el: ET.Element | None) -> list[str]:
    return [(i.text or "").strip() for i in (el if el is not None else []) if (i.text or "").strip()]


def parse_pickups(text: str) -> dict[str, Any]:
    """pickups.meta -> {"pickups": {name: {...}}, "audio": {action: sound}, "rewards": {name: type}}."""
    root = ET.fromstring(text)
    pickups: dict[str, dict] = {}
    for it in root.iter("Item"):
        if it.get("type") != "CPickupData":
            continue
        name = (it.findtext("Name") or "").strip()
        if not name:
            continue
        pickups[name] = {
            "model": (it.findtext("Model") or "").strip().lower(),
            "generation_range": _f(it, "GenerationRange"),
            "regeneration_time": _f(it, "RegenerationTime"),
            "radius": _f(it, "CollectionRadius", 1.0),
            "radius_first_person": _f(it, "CollectionRadiusFirstPerson", _f(it, "CollectionRadius", 1.0)),
            "scale": _f(it, "Scale", 1.0),
            "glow": [_f(it, "GlowRed"), _f(it, "GlowGreen"), _f(it, "GlowBlue"), _f(it, "GlowIntensity"),
                     _f(it, "GlowRange")],
            "flags": (it.findtext("PickupFlags") or "").split(),
            "on_foot": _items(it.find("OnFootPickupActions")),
            "in_car": _items(it.find("InCarPickupActions")),
            "rewards": _items(it.find("Rewards")),
        }
    audio: dict[str, str] = {}
    rewards: dict[str, str] = {}
    reward_items: dict[str, dict] = {}
    for it in root.iter("Item"):
        t = it.get("type") or ""
        n = (it.findtext("Name") or "").strip()
        if t == "CPickupActionAudio" and n:
            audio[n] = (it.findtext("AudioRef") or "").strip()
        elif t.startswith("CPickupReward") and n:
            rewards[n] = t
            # (missions round 31: what a weapon / ammo reward gives, for weapon pickups: WeaponRef + Equip, AmmoRef +
            # Amount, e.g. REWARD_WEAPON_PETROLCAN -> WEAPON_PETROLCAN, REWARD_AMMO_PETROLCAN -> AMMO_PETROLCAN 4500)
            item: dict[str, Any] = {"type": t}
            if it.findtext("WeaponRef"):
                item["weapon"] = (it.findtext("WeaponRef") or "").strip()
                eq = it.find("Equip")
                item["equip"] = eq is not None and (eq.get("value") or "").strip().lower() == "true"
            if it.findtext("AmmoRef"):
                item["ammo"] = (it.findtext("AmmoRef") or "").strip()
                item["amount"] = int(_f(it, "Amount", 0.0))
            reward_items[n] = item
    return {"pickups": pickups, "audio": audio, "rewards": rewards, "reward_items": reward_items}


def money_pickups(doc: dict[str, Any]) -> list[str]:
    """The pickups whose reward is the variable money reward (the dead peds' cash, the robbery bags and cases)."""
    money = {n for n, t in doc["rewards"].items() if "Money" in t}
    return sorted(n for n, p in doc["pickups"].items() if any(r in money for r in p["rewards"]))


def reward_models(peds: list[dict], personalities: list[dict]) -> dict[str, bool]:
    """ped model (lower) -> its personality's ShouldRewardMoneyOnDeath."""
    pers = {int(p.get("PersonalityName", 0) or 0): bool(p.get("ShouldRewardMoneyOnDeath", False)) for p in personalities}
    out: dict[str, bool] = {}
    for it in peds:
        n = it.get("Name")
        k = int(it.get("Personality", 0) or 0)
        if isinstance(n, str) and n and k in pers:
            out[n.lower()] = pers[k]
    return out


def export_sounds(names: list[str], log=print) -> dict:
    """The dat54 graphs of the named sounds (and their waves into the weapons pack's audio folder)."""
    from gta5.audio_ambient import _sound_subset
    from gta5.audio_export import Exporter
    from gta5.audio_index import load_game_audio
    from gta5.hashes import joaat

    ex = Exporter(out=OUT / "audio")
    (OUT / "audio").mkdir(parents=True, exist_ok=True)
    g = load_game_audio(ex.idx, ex.reader)
    roots: dict[str, str] = {}
    for n in names:
        h = joaat(n.lower())
        if h in g.sounds:
            roots[n] = f"{h:08x}"
        else:
            log(f"  sound {n}: not in the game's sounds")
    graph = _sound_subset(g, {int(v, 16) for v in roots.values()}, ex)
    for v in graph.values():
        if v and v.get("file"):
            v["file"] = "../weapons/audio/" + v["file"]
    ex.close()
    return {"names": roots, "graph": {f"{k:08x}" if isinstance(k, int) else k: v for k, v in graph.items()}}


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--no-props", action="store_true")
    ap.add_argument("--no-sounds", action="store_true")
    ap.add_argument("--rewards-only", action="store_true",
                    help="only add the rewards' weapon / ammo (reward_items) to the existing money.json")
    args = ap.parse_args()
    from gta5.assets import ArchiveCache
    from gta5.cutfile import plain
    from gta5.meta import Pso
    import ped_combat as pc

    ac = ArchiveCache()
    doc = parse_pickups(ac.read(PICKUPS_LOC).decode("utf-8", "replace"))
    if args.rewards_only and (OUT / "money.json").is_file():
        cur = json.loads((OUT / "money.json").read_text())
        cur["reward_items"] = doc["reward_items"]
        (OUT / "money.json").write_text(json.dumps(cur, indent=1))
        print(f"money.json: reward_items {len(doc['reward_items'])}")
        return 0
    nt = pc.name_table()
    pp = Pso(ac.read(PERSONALITY_LOC))
    pdoc = pc.named(plain(pp, pp.root()), nt)
    pso = Pso(ac.read(PEDS_LOC))
    peds = pc.named(plain(pso, pso.root()), nt).get("InitDatas", [])
    rewards = reward_models(peds, pdoc.get("PedPersonalities", []))
    money = money_pickups(doc)
    out = {"pickups": doc["pickups"], "audio": doc["audio"], "rewards": doc["rewards"], "reward_items": doc["reward_items"], "money_pickups": money,
           # only the models that do NOT reward money are listed (the default for an unknown model is the game's
           # default personality's: true)
           "no_money_models": sorted(m for m, v in rewards.items() if not v),
           "source": "update.rpf common/data/pickups.meta; x64/data/metadata/pedpersonality.ymt "
                     "(ShouldRewardMoneyOnDeath) via x64/data/peds.ymt"}
    if not args.no_sounds:
        snd = sorted({doc["audio"].get(a, "") for n in money for a in doc["pickups"][n]["on_foot"] + doc["pickups"][n]["in_car"]} - {""})
        out["sounds"] = export_sounds(snd)
    if not args.no_props:
        from export_mission import export_props
        models = sorted({doc["pickups"][n]["model"] for n in money} - {""})
        out["props"] = {k: ("error" not in v) for k, v in export_props(models).items()}
    OUT.mkdir(parents=True, exist_ok=True)
    (OUT / "money.json").write_text(json.dumps(out, indent=1))
    print(f"money.json: {len(doc['pickups'])} pickups ({len(money)} money), {len(out['no_money_models'])} models "
          f"without a money reward, sounds {len((out.get('sounds') or {}).get('names', {}))}, "
          f"props {sum(1 for v in (out.get('props') or {}).values() if v)}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
