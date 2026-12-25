"""The game's tuning of its shot reactions, for ShotReact (scripts/physics/shot_tuning.gd), from the player's install.

    _tools\\py\\Scripts\\python.exe converter\\shot_tuning.py
        -> gamedata/weapons/shot_tuning.json

Read from ``update.rpf x64/data/tune/physicstasks.ymt`` (PSO, the ragdoll tasks' ``__Tunables``), the entry
``CTaskNMShot``: the impulse rules (``rules``), a few of the behaviour sets' parameters (LegShot, NeckShot, ArmShot,
BackShot) and, for the weapon sets, the parameters ShotReact uses (``sets``). A parameter a set does not carry is left
out: the engine then takes the normal set's. The file keeps only name hashes; the names come from CodeWalker's public
MetaNames. Which weapon group takes which set is ShotReact's.

Everything written is derived from the player's files (gitignored).
"""

from __future__ import annotations

import json
import sys
from pathlib import Path
from typing import Any

sys.path.insert(0, str(Path(__file__).resolve().parent))

from gta5.hashes import meta_hash  # noqa: E402
from gta5.paths import REPO_ROOT  # noqa: E402

OUT = REPO_ROOT / "gamedata" / "weapons"
TASKS_LOC = ("update/update.rpf", "x64/data/tune/physicstasks.ymt")

# our name -> (block or "", the game's field)
RULES = {
    "health_mult_min": ("Impulses", "MinHealthImpulseMult"),
    "health_mult_max": ("Impulses", "MaxHealthImpulseMult"),
    "kill_mult": ("Impulses", "DefaultKillShotImpulseMult"),
    "kill_mult_rapid": ("Impulses", "DefaultRapidFireKillShotImpulseMult"),
    "head_mult": ("Impulses", "HeadShotImpulseMultiplier"),
    "auto_first_mult": ("Impulses", "AutomaticInitialSnapMult"),
    "impulse_max": ("Impulses", "FinalShotImpulseClampMax"),
    "run_against": ("Impulses", "RunningAgainstBulletImpulseMult"),
    "run_with": ("Impulses", "RunningWithBulletImpulseMult"),
    "upper_arm_max": ("ArmShot", "UpperArmImpulseCap"),
    "lower_arm_max": ("ArmShot", "LowerArmNoTorseHitImpulseCap"),
    "clavicle_mult": ("ArmShot", "ClavicleImpulseScale"),
    "rapid_count": ("", "RapidHitCount"),
    "min_react_ms": ("", "MinimumShotReactionTimeAIMS"),
    "min_down_ms": ("", "MinimumDownedTime"),
    "last_stand_s": ("", "LastStandMaxTotalTime"),
    "no_reach_head": ("", "DisableReachForWoundOnHeadShot"),
}
# our name -> (behaviour set, message, parameter)
PART_RULES = {
    "leg_injury_s": ("LegShot", "configureShotInjuredLeg", "legInjuryTime"),
    "leg_injury": ("LegShot", "configureShotInjuredLeg", "legInjury"),
    "leg_limp_bend": ("LegShot", "configureShotInjuredLeg", "legLimpBend"),
    "reach_leg_s": ("LegShot", "shot", "timeBeforeReachForWound"),
    "reach_neck_s": ("NeckShot", "shot", "timeBeforeReachForWound"),
    "reach_arm": ("ArmShot", "shot", "reachForWound"),
    "back_snap": ("BackShot", "shotSnap", "snapMag"),
}
# our set -> the game's (the file holds the names' hashes)
SETS = {"normal": "Normal", "automatic": "Automatic", "smg": "AutomaticSMG", "mini": "Mini", "shotgun": "Shotgun", "sniper": "Sniper"}
# our name -> (message, parameter)
SET_PARAMS = {
    "steps": ("configureBalance", "maxSteps"),
    "give_up_h": ("configureBalance", "giveUpHeight"),
    "loose_fall": ("shot", "looseness4Fall"),
    "loose_stagger": ("shot", "looseness4Stagger"),
    "arms_loose": ("shot", "minArmsLooseness"),
    "weak0": ("shot", "initialWeaknessZeroDuration"),
    "weak_ramp": ("shot", "initialWeaknessRampDuration"),
    "reach_s": ("shot", "timeBeforeReachForWound"),
    "snap": ("shotSnap", "snapMag"),
    "unsnap": ("shotSnap", "unSnapRatio"),
    "unsnap_s": ("shotSnap", "unSnapInterval"),
    "spin": ("shotShockSpin", "shockSpinMax"),
    "per_shot": ("configureBullets", "impulseReductionPerShot"),
    "recover": ("configureBullets", "impulseRecovery"),
}
FIELDS = sorted({"Tunables", "Name", "Impulses", "ArmShot", "ParamSets", "WeaponSets", "Sets", "Messages", "Params", "Value"}
                | {f for _b, f in RULES.values()} | {s for s, _m, _p in PART_RULES.values()})


def tree(pso: Any, v: Any, names: dict[str, str]) -> Any:
    """Decoded PSO values as plain Python, the known field names put back (cutfile.plain leaves a map's values as they are)."""
    from gta5.meta import ArrayRef, StructValue

    if isinstance(v, StructValue):
        v = v.values
    if isinstance(v, dict):
        keys = {k: f"0x{k & 0xFFFFFFFF:08X}" if isinstance(k, int) else str(k) for k in v}   # (a map's keys are numbers)
        return {names.get(keys[k], keys[k]): tree(pso, x, names) for k, x in v.items()}
    if isinstance(v, ArrayRef):
        return [tree(pso, x, names) for x in pso.array(v)]
    if isinstance(v, (list, tuple)):
        return [tree(pso, x, names) for x in v]
    return float(f"{v:.6g}") if isinstance(v, float) else v


def _is(value: Any, name: str) -> bool:
    """A name as the file has it: the text, or its hash (a number or "0x........"; either case)."""
    s = str(value)
    if s.lower() == name.lower():
        return True
    h = {meta_hash(name), meta_hash(name.lower())}
    if isinstance(value, int):
        return (value & 0xFFFFFFFF) in h
    return s.lower().startswith("0x") and int(s, 16) in h


def param(tuning_set: dict | None, message: str, name: str) -> Any:
    """A set's parameter, or None: a message can come twice, the last one that carries it counts."""
    out = None
    for m in (tuning_set or {}).get("Messages") or []:
        if _is(m.get("Name"), message):
            for p in m.get("Params") or []:
                if _is(p.get("Name"), name):
                    out = p.get("Value")
    return out


def _get(d: dict, name: str) -> Any:
    return next((v for k, v in d.items() if _is(k, name)), None)


def shot_tuning(doc: dict) -> dict[str, Any]:
    """The named physicstasks tree -> {"rules": {...}, "sets": {set: {...}}}. A missing rule is an error: another build."""
    shot = next((t for t in doc.get("Tunables", []) if isinstance(t, dict) and _is(t.get("Name"), "CTaskNMShot")), None)
    if shot is None:
        raise ValueError("physicstasks.ymt: no CTaskNMShot entry")
    rules: dict[str, Any] = {}
    for ours, (block, fld) in RULES.items():
        rules[ours] = _get(_get(shot, block) or {} if block else shot, fld)
    parts = _get(shot, "ParamSets") or {}
    for ours, (which, msg, name) in PART_RULES.items():
        rules[ours] = param(_get(parts, which), msg, name)
    missing = [k for k, v in rules.items() if v is None]
    have = _get(_get(shot, "WeaponSets") or {}, "Sets") or {}
    sets: dict[str, dict[str, Any]] = {}
    for ours, game in SETS.items():
        s = _get(have, game)
        if s is None:
            missing.append(f"set {game}")
            continue
        vals = {k: param(s, m, p) for k, (m, p) in SET_PARAMS.items()}
        if param(s, "shot", "reachForWound") is False:
            vals["reach_s"] = -1.0
        if param(s, "shotShockSpin", "addShockSpin") is False:
            vals["spin"] = 0.0
        sets[ours] = {k: v for k, v in vals.items() if v is not None}
    if missing:
        raise ValueError("physicstasks.ymt: not found: " + ", ".join(missing))
    return {"rules": rules, "sets": sets}


def main() -> int:
    from gta5.assets import ArchiveCache
    from gta5.meta import Pso

    pso = Pso(ArchiveCache().read(TASKS_LOC))
    out = shot_tuning(tree(pso, pso.root(), {f"0x{meta_hash(n):08X}": n for n in FIELDS}))
    out["source"] = "update.rpf x64/data/tune/physicstasks.ymt CTaskNMShot"
    OUT.mkdir(parents=True, exist_ok=True)
    (OUT / "shot_tuning.json").write_text(json.dumps(out, indent=1))
    print(f"shot_tuning.json: {len(out['rules'])} rules, {len(out['sets'])} weapon sets")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
