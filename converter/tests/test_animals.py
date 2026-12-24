"""Animals round 10-27: the animal data readers (gta5.animals) on synthetic fixtures (no install needed)."""

from __future__ import annotations

import random
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from gta5.animals import (attack_results, body_capsule, cell_index, cell_of, is_aquatic, kind_of, land_types,  # noqa: E402
                          outfit_plan, parse_scenario_types, point_rows, reactions_for, species_of)
from gta5.peds import DrawableVariation, PedVariation  # noqa: E402
from gta5.population import ScenarioPoint  # noqa: E402

SETS = {"ANIMAL_DEER": [("A_C_Deer", 1.0)], "ANIMAL_SHARK": [("A_C_SharkTiger", 1.0)], "BUM": [("A_M_O_Tramp_01", 1.0)],
        "BIRDS_TELEGRAPH_POLE": [("A_C_Crow", 0.2), ("A_C_Pigeon", 0.6)]}

META = """<CScenarioInfoManager><Scenarios>
    <Item type="CScenarioPlayAnimsInfo">
      <Name>WORLD_DEER_GRAZING</Name>
      <Models ref="ANIMAL_DEER" />
      <SpawnProbability value="1.000000" />
      <SpawnInterval value="0" />
      <SpawnHistoryRange value="50.000000" />
      <MaxNoInRange value="4" />
      <Range value="100.000000" />
      <TimeTilPedLeaves value="8.000000" />
      <Flags>DontTimeoutUntilIdleFinishes ForceModel IgnoreScenarioPointHeading UseRoamTask</Flags>
      <Condition type="NULL" />
      <ConditionalAnimsGroup><Name>WORLD_DEER_GRAZING</Name><ConditionalAnims><Item>
        <Name>WORLD_DEER_GRAZING</Name>
        <NextIdleTime value="10.000000" />
        <BaseAnims><Item type="CConditionalClipSet"><ClipSet>AMB@WORLD_DEER_GRAZING@BASE</ClipSet></Item></BaseAnims>
        <Enters><Item type="CConditionalClipSet"><ClipSet>AMB@WORLD_DEER_GRAZING@INTRO</ClipSet></Item></Enters>
        <Exits><Item type="CConditionalClipSet"><ClipSet>AMB@WORLD_DEER_GRAZING@OUTRO</ClipSet></Item></Exits>
        <Variations><Item type="CConditionalClipSet"><ClipSet>AMB@WORLD_DEER_GRAZING@IDLE_A</ClipSet></Item></Variations>
      </Item></ConditionalAnims></ConditionalAnimsGroup>
    </Item>
    <Item type="CScenarioPlayAnimsInfo">
      <Name>PROP_BIRD_TELEGRAPH_POLE</Name>
      <Models ref="BIRDS_TELEGRAPH_POLE" />
      <SpawnProbability value="0.200000" />
      <MaxNoInRange value="0" />
      <Flags>DontSpawnInRain ForceModel InstanceCreationTiedToSpawnProbability</Flags>
      <Condition type="CScenarioConditionRaining">
        <Result>False</Result>
      </Condition>
      <ConditionalAnimsGroup><Name /><ConditionalAnims /></ConditionalAnimsGroup>
    </Item>
    <Item type="CScenarioPlayAnimsInfo">
      <Name>WORLD_SHARK_SWIM</Name>
      <Models ref="ANIMAL_SHARK" />
      <Flags>ForceModel UseRoamTask</Flags>
    </Item>
    <Item type="CScenarioPlayAnimsInfo">
      <Name>PROP_HUMAN_BUM_BIN</Name>
      <Models ref="BUM" />
      <Flags>ForceModel</Flags>
    </Item>
    <Item type="CScenarioWanderingInfo">
      <Name>WORLD_HUMAN_JOG</Name>
      <Models ref="NULL" />
      <Flags>ForceModel</Flags>
    </Item>
</Scenarios></CScenarioInfoManager>"""


def test_scenario_types() -> None:
    t = parse_scenario_types(META, SETS)
    assert set(t) == {"WORLD_DEER_GRAZING", "PROP_BIRD_TELEGRAPH_POLE", "WORLD_SHARK_SWIM"}  # not the bum, not NULL
    d = t["WORLD_DEER_GRAZING"]
    assert d.kind == "PlayAnimsInfo" and d.models == "ANIMAL_DEER"
    assert d.max_in_range == 4 and d.range == 100.0 and d.ttl == 8.0 and d.next_idle == 10.0
    assert "UseRoamTask" in d.flags
    assert d.base == ["AMB@WORLD_DEER_GRAZING@BASE"] and d.enters == ["AMB@WORLD_DEER_GRAZING@INTRO"]
    assert d.exits == ["AMB@WORLD_DEER_GRAZING@OUTRO"] and d.idles == ["AMB@WORLD_DEER_GRAZING@IDLE_A"]
    p = t["PROP_BIRD_TELEGRAPH_POLE"]
    assert p.probability == 0.2 and p.conditions == ["CScenarioConditionRaining=false"] and p.base == []
    land = land_types(t, SETS)
    assert set(land) == {"WORLD_DEER_GRAZING", "PROP_BIRD_TELEGRAPH_POLE"}   # the shark is the water round's
    assert is_aquatic("a_c_sharktiger") and is_aquatic("a_c_fish") and not is_aquatic("a_c_deer")


def _pt(typ: int, x: float, y: float, **kw) -> ScenarioPoint:
    d = dict(type=typ, pos=(x, y, 10.0), heading=1.5, model_set=0, time_start=0, time_end=0, probability=0,
             time_till_leaves=0, flags=0)
    d.update(kw)
    return ScenarioPoint(**d)


def test_point_rows_and_cells() -> None:
    names = {1: "WORLD_DEER_GRAZING", 2: "PROP_BIRD_TELEGRAPH_POLE", 3: "WORLD_HUMAN_SMOKING", 9: "Any", 8: "ANIMAL_DEER"}
    pts = [_pt(1, 10.0, 20.0, time_start=20, time_end=11),
           _pt(1, 450.0, -30.0, interior=77),               # an interior point: out
           _pt(1, 11.0, 21.0, required_imap=5),              # needs an IMAP: out
           _pt(1, 12.0, 22.0, available_mp_sp=2),            # online only: out
           _pt(2, -150.0, 330.0, model_set=9, probability=20),   # "Any": the type's own set
           _pt(1, 410.0, 15.0, model_set=8),
           _pt(3, 0.0, 0.0)]                                  # not an animal type
    type_names = ["PROP_BIRD_TELEGRAPH_POLE", "WORLD_DEER_GRAZING"]
    set_names = ["ANIMAL_DEER"]
    rows, skipped = point_rows(pts, type_names, set_names, lambda h: names.get(h, f"0x{h:08X}"))
    assert dict(skipped) == {"interior": 1, "required_imap": 1, "mp_only": 1}
    assert len(rows) == 3
    assert rows[0] == [1, 10.0, 20.0, 10.0, 1.5, 20, 11, 0, -1, 0, 0]
    assert rows[1][0] == 0 and rows[1][8] == -1 and rows[1][7] == 20
    assert rows[2][8] == 0
    keyed, idx = cell_index(rows, 200.0)
    assert cell_of(-150.0, 330.0) == (-1, 1)
    assert idx["-1,1"] == [0, 1] and idx["0,0"] == [1, 1] and idx["2,0"] == [2, 1]
    assert [r[1] for r in keyed] == [-150.0, 10.0, 410.0]


def test_attacks() -> None:
    results = {
        "AR_cougar_attack": {"ClipSet": "creatures@cougar@melee@streamed_core@", "Anim": "attack",
                             "DamageAndReaction": "DAR_cougar_attack", "ResultAttrs": "RA_IS_STANDARD_ATTACK RA_FORCE_DAMAGE"},
        "AR_cougar_finish": {"ClipSet": "creatures@cougar@melee@streamed_core@", "Anim": "ground_attack_0",
                             "DamageAndReaction": "DAR_cougar_finish", "ResultAttrs": "RA_IS_STANDARD_ATTACK"},
        "AR_cat_scratch": {"ClipSet": "creatures@cat@player_action@", "Anim": "action_a", "DamageAndReaction": "",
                           "ResultAttrs": "RA_IS_STANDARD_ATTACK"},
        "AR_hitby_takedown_front_cougar": {"ClipSet": "creatures@cougar@melee@streamed_core@", "Anim": "victim_takedown_from_front",
                                           "DamageAndReaction": "DAR_kill_self_neck", "ResultAttrs": "RA_IS_HIT_REACTION"},
        "AR_coyote_attack": {"ClipSet": "CREATURES@COYOTE@MELEE@STREAMED_CORE@", "Anim": "attack",
                             "DamageAndReaction": "DAR_coyote_bite", "ResultAttrs": "RA_IS_STANDARD_ATTACK"},
    }
    damages = {"DAR_cougar_attack": {"min": 50.0, "max": 50.0}, "DAR_cougar_finish": {"min": 500.0, "max": 500.0},
               "DAR_coyote_bite": {"min": 20.0, "max": 20.0}}
    a = attack_results(results, damages)
    assert set(a) == {"cougar", "coyote"}   # not the player's cat action
    assert a["cougar"]["result"] == "AR_cougar_attack" and a["cougar"]["damage"] == 50.0 and a["cougar"]["clip"] == "attack"
    assert a["coyote"]["dict"] == "creatures@coyote@melee@streamed_core@" and a["coyote"]["damage"] == 20.0
    assert species_of("creatures@deer@move") == "deer" and species_of("move_m@generic") == ""
    assert kind_of(["idle", "walk", "takeoff", "flapping"]) == "bird" and kind_of(["idle", "walk", "gallop"]) == "quadruped"


def test_outfit_plan() -> None:
    dv = lambda n_tex: DrawableVariation(0x10, 0, [(0, 255)] * n_tex)  # noqa: E731
    deer = PedVariation({0: [dv(3)], 3: [dv(1)], 8: [dv(1), dv(1)]})
    rng = random.Random(1)
    o0 = outfit_plan(deer, 0, rng)
    o1 = outfit_plan(deer, 1, rng)
    assert o0 is not None and o0[8] == (0, 0, 0) and o0[0] == (0, 0, 0)
    assert o1[8] == (1, 0, 0) and o1[0] == (0, 0, 1)   # the buck's antlers, the second coat
    plain = PedVariation({0: [dv(1)], 3: [dv(1)]})
    assert outfit_plan(plain, 0, rng) is None   # nothing to vary: the default variation


def test_body_capsule() -> None:
    bones = [("SKEL_ROOT", (0.0, 0.0, 1.0)), ("SKEL_Pelvis", (0.0, -0.5, 1.0)), ("SKEL_Head", (0.0, 0.8, 1.5)),
             ("SKEL_L_Foot", (0.1, 0.5, 0.0))]
    c = body_capsule(bones)
    assert c["a"] == "SKEL_Pelvis" and c["b"] == "SKEL_Head" and c["radius"] == 0.3 and c["height"] == 1.5
    assert body_capsule([("SKEL_ROOT", (0, 0, 0))]) == {}


def test_reactions_parent_chain() -> None:
    er = {"decision_makers": {"Rabbit": {"parent": "SmallAnimal", "responses": ["RABBIT_RESPONSE_FLEE"]},
                              "SmallAnimal": {"parent": "", "responses": ["FLEE_RESPONSE_SHOT_FIRED", "OTHER_ENCROACH"]}},
          "responses": {"RABBIT_RESPONSE_FLEE": {"event": "EVENT_ENCROACHING_PED", "decisions": [
                            {"task": "RESPONSE_TASK_SCENARIO_FLEE", "chance_player": 1.0, "flags": ["ValidOnFoot"]}]},
                        "FLEE_RESPONSE_SHOT_FIRED": {"event": "EVENT_SHOT_FIRED", "decisions": [
                            {"task": "RESPONSE_TASK_FLEE", "chance_player": 1.0, "flags": ["ValidOnFoot"]}]},
                        "OTHER_ENCROACH": {"event": "EVENT_ENCROACHING_PED", "decisions": [
                            {"task": "RESPONSE_TASK_COMBAT", "chance_player": 1.0, "flags": ["ValidOnFoot"]}]}}}
    r = reactions_for("Rabbit", er, ("EVENT_ENCROACHING_PED", "EVENT_SHOT_FIRED"))
    assert r["EVENT_ENCROACHING_PED"][0]["task"] == "RESPONSE_TASK_SCENARIO_FLEE"   # the child's response first
    assert r["EVENT_SHOT_FIRED"][0]["task"] == "RESPONSE_TASK_FLEE"                 # the parent's fills the rest
