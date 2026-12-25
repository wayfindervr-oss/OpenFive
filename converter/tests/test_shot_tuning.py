"""shot_tuning.py on a synthetic tree: names as text or hashes, the last message wins, what a set lacks stays out."""

from __future__ import annotations

import sys
from pathlib import Path

import pytest

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

import shot_tuning as st  # noqa: E402
from gta5.hashes import meta_hash  # noqa: E402


def _msg(name: str, **params) -> dict:
    return {"Name": name, "Params": [{"Name": k, "Value": v} for k, v in params.items()]}


def _doc() -> dict:
    parts = {"LegShot": [_msg("configureShotInjuredLeg", legInjuryTime=9.0, legInjury=0.9, legLimpBend=0.8),
                         _msg("shot", timeBeforeReachForWound=0.3)],
             "NeckShot": [_msg("shot", timeBeforeReachForWound=0.4)], "ArmShot": [_msg("shot", reachForWound=False)],
             "BackShot": [_msg("shotSnap", snapMag=7.0)]}
    sets = {f"0x{meta_hash(n.lower()):08X}": {"Messages": [_msg("configureBalance", maxSteps=i), _msg("configureBalance", giveUpHeight=0.5)]}
            for i, n in enumerate(st.SETS.values())}
    sets[f"0x{meta_hash('shotgun'):08X}"]["Messages"] += [
        _msg("shot", reachForWound=False, timeBeforeReachForWound=3.0), _msg("shotShockSpin", addShockSpin=False, shockSpinMax=77.0),
        _msg("shotSnap", snapMag=1.0), _msg("shotSnap", snapMag=2.0)]
    shot: dict = {"Name": "CTaskNMShot", "ParamSets": {k: {"Messages": v} for k, v in parts.items()}, "WeaponSets": {"Sets": sets}}
    for i, (block, field) in enumerate(st.RULES.values()):
        (shot.setdefault(block, {}) if block else shot)[field] = i + 1
    return {"Tunables": [{"Name": "CTaskOther"}, shot]}


def test_rules_and_sets():
    out = st.shot_tuning(_doc())
    assert out["rules"]["health_mult_min"] == 1 and out["rules"]["leg_injury_s"] == 9.0
    assert out["rules"]["reach_arm"] is False and out["rules"]["back_snap"] == 7.0
    assert set(out["sets"]) == set(st.SETS)
    assert out["sets"]["smg"] == {"steps": 2, "give_up_h": 0.5}   # (nothing made up for what is not there)


def test_switched_off_and_last_message():
    s = st.shot_tuning(_doc())["sets"]["shotgun"]
    assert s["reach_s"] == -1.0 and s["spin"] == 0.0 and s["snap"] == 2.0


def test_a_missing_rule_is_an_error():
    d = _doc()
    del d["Tunables"][1]["RapidHitCount"]
    with pytest.raises(ValueError, match="rapid_count"):
        st.shot_tuning(d)


def test_a_map_keyed_by_numbers():
    assert st.tree(None, {meta_hash("name"): [1.00000001, "x"]}, {f"0x{meta_hash('name'):08X}": "Name"}) == {"Name": [1.0, "x"]}
