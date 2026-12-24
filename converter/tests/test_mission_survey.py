"""Mission survey (gta5.ysc_mission_survey): classification, library baseline, features, ranking, markdown.

Everything here is synthetic: made-up script names, native hashes and models.
"""

from __future__ import annotations

from collections import Counter

from gta5.hashes import joaat
from gta5.ysc_asm import Asm
from gta5.ysc_mission_survey import (
    UNNAMED,
    Inputs,
    baseline,
    build,
    classify,
    estimate_rounds,
    markdown,
    mission_rounds,
    native_group,
    own,
    sweep_program,
)

# synthetic native hashes -> names
H_WAIT, H_CUT, H_HELI, H_STEALTH_Q, H_TIME, H_TASK, H_SECRET = 0x11, 0x22, 0x33, 0x44, 0x55, 0x66, 0x77
NAMES = {H_WAIT: "BUILTIN::WAIT", H_CUT: "CUTSCENE::REQUEST_CUTSCENE", H_HELI: "VEHICLE::SET_HELI_BLADES_FULL_SPEED",
         H_STEALTH_Q: "PED::GET_PED_STEALTH_MOVEMENT", H_TIME: "MISC::SET_TIME_SCALE", H_TASK: "TASK::TASK_COMBAT_PED"}
BOUND = {"WAIT", "REQUEST_CUTSCENE", "TASK_COMBAT_PED"}
HELI = joaat("testcopter")


def _script(sites: dict[int, int], strings: dict[str, int] | None = None) -> dict:
    return {"native_sites": {f"{h:016X}": k for h, k in sites.items()}, "strings": strings or {}}


def _inputs() -> Inputs:
    lib = {H_WAIT: 10, H_TASK: 2, H_STEALTH_Q: 1}  # the shared library: in every mission
    scripts = {
        "alpha1": _script({**lib, H_CUT: 2, H_SECRET: 4}, {"alpha_cut_1": 1, "alpha1_helper": 1}),
        "alpha1_helper": _script({H_TIME: 3}),
        "bravo1": _script({**lib, H_HELI: 1, H_TASK: 9}),
        "bravo_prep1": _script(dict(lib)),
        "nigel9": _script({H_WAIT: 1}),
        "re_testevent": _script({H_WAIT: 1, H_SECRET: 1}),
        "launcher_test": _script({H_WAIT: 1}),
        "flow_controller": _script({H_WAIT: 1}),
    }
    for n, r in scripts.items():
        r["name"] = n
    survey = {"scripts": scripts, "story": sorted(scripts)}
    flow = [{"index": 0, "script": "alpha1", "id": 1, "characters": ["Michael", "Trevor"], "hours": None},
            {"index": 1, "script": "bravo1", "id": 2, "characters": ["Franklin"], "hours": [7, 18]},
            {"index": 2, "script": "bravo_prep1", "id": 3, "characters": ["Franklin"], "hours": None}]
    sweep = {"bravo1": {"models": {f"{HELI:08X}": 12}, "direct": {}, "requests": {}},
             "alpha1": {"models": {}, "direct": {}, "requests": {"cutscene": {"alpha_cut_1": 1, "alpha_cut_2": 1}}}}
    return Inputs(survey=survey, flow=flow, names=NAMES, bound=BOUND, sweep=sweep,
                  model_kind={HELI: ("testcopter", "VEHICLE_TYPE_HELI")},
                  cutscenes={"alpha_cut_1", "alpha_cut_2"}, converted={"cutscene": {"alpha_cut_1"}},
                  story_order=["alpha1", "bravo_prep1", "bravo1"])


def test_classify_by_flow_and_name():
    assert classify("armenian9", True) == "main"
    assert classify("jewelry_prep9", True) == "heist_prep"
    assert classify("assassin_test", True) == "assassination"
    assert classify("me_test", True) == "family_event"
    assert classify("drf9", True) == "therapy"
    assert classify("nigel9", False) == "strangers_freaks"
    assert classify("re_anything", False) == "random_event"
    assert classify("taxi_test", False) == "activity"
    assert classify("launcher_nigel", False) is None
    assert classify("blip_controller", False) is None
    assert classify("golf_mp", False) is None


def test_unnamed_native_bound_by_hash_counts_as_implemented():
    """An unnamed hash the engine binds by hash (natives_pins INFERRED) is implemented, not missing."""
    inp = _inputs()
    inp.bound_hashes = {H_SECRET}
    a = {m["script"]: m for m in build(inp)["missions"]}["alpha1"]
    assert a["implemented"] == 4 and a["missing_unnamed"] == 0


def test_bound_hashes_reads_the_binding_layer():
    from gta5.ysc_mission_survey import bound_hashes

    hs = bound_hashes()
    assert 0x087611B922B50F13 in hs  # IS_DLC_PRESENT, INFERRED (missions round 11)
    assert 0x4CC1CF98851922CE in hs  # SET_INPUT_EXCLUSIVE, INFERRED (round 10)


def test_baseline_marks_library_counts():
    rows = [Counter({"lib": 1, "rare": 0}) for _ in range(9)] + [Counter({"lib": 5, "rare": 2})]
    base = baseline(rows, share=0.3)
    assert base["lib"] == 5  # 90th percentile of the ten counts
    assert "rare" not in base  # one script in ten: every use is that script's own
    assert own(Counter({"lib": 1, "rare": 2}), Counter({"lib": 1})) == Counter({"rare": 2})


def test_native_groups():
    assert native_group(None) == UNNAMED
    assert native_group("CUTSCENE::START_CUTSCENE") == "Cutscene runtime"
    assert native_group("VEHICLE::START_PLAYBACK_RECORDED_VEHICLE") == "Vehicle recordings"
    assert native_group("VEHICLE::SET_HELI_BLADES_FULL_SPEED") == "Vehicle (aircraft & boats)"
    assert native_group("PED::SET_PED_COMBAT_ATTRIBUTES") == "Ped combat & relationships"
    assert native_group("ZZZ::ODD") == "Zzz (other)"


def test_build_counts_features_and_ranking():
    doc = build(_inputs())
    by = {m["script"]: m for m in doc["missions"]}
    assert set(by) == {"alpha1", "bravo1", "bravo_prep1", "nigel9", "re_testevent"}
    a = by["alpha1"]
    assert a["category"] == "main" and a["story_order"] == 1
    assert a["helpers"] == ["alpha1_helper"]  # named by the mission, no fan-in, not content
    # own natives + the helper's: WAIT, TASK, STEALTH_Q, CUT, SECRET, TIME
    assert a["natives"] == 6 and a["implemented"] == 3 and a["missing_unnamed"] == 1
    assert a["cutscenes"] == ["alpha_cut_1", "alpha_cut_2"] and a["cutscenes_converted"] == ["alpha_cut_1"]
    assert "switching" in a["features"]  # two playable characters
    assert "slow_motion" in a["features"]  # SET_TIME_SCALE from the helper, above the library line
    assert "Mocap cutscenes" in a["blocked_by"]  # one cutscene not converted
    b = by["bravo1"]
    heli = b["features"]["helicopters"]
    assert heli["strong"] and heli["natives_unbound"] == ["SET_HELI_BLADES_FULL_SPEED"]
    assert "stealth" not in b["features"]  # the library's own query, at the library count
    assert b["models"]["vehicles"] == ["testcopter"]
    assert by["bravo_prep1"]["category"] == "heist_prep"
    feats = {f["feature"]: f for f in doc["ranking"]["features"]}
    assert feats["helicopters"]["not_ready"] == 1
    groups = {g["group"]: g for g in doc["ranking"]["native_groups"]}
    assert groups[UNNAMED]["distinct_missing"] == 1
    assert doc["ranking"]["distinct_unnamed_missing"] == 1
    est = estimate_rounds(doc)
    assert est["total"] == est["naming_rounds"] + est["binding_rounds"] + est["feature_rounds"] >= 1


def test_markdown_and_rounds():
    doc = build(_inputs())
    md = markdown(doc)
    assert "| 1 | `alpha1` (+ `alpha1_helper`) | M+T |" in md
    assert "## Work order: features" in md and "## Suggested mission rounds" in md
    assert "alpha_cut" not in md  # asset identifiers stay in the JSON
    rounds = mission_rounds(doc, per_round=2)
    assert rounds[0]["missions"] == ["alpha1", "bravo_prep1"] and rounds[1]["missions"] == ["bravo1"]
    assert "helicopters" in rounds[1]["new_features"]


def test_sweep_program_finds_requests_and_models():
    strings = b"cut_one\0"
    a = Asm()
    a.enter(0, 2)
    a.push(0).op("STRING").native(1, 0, 0)  # REQUEST_CUTSCENE("cut_one")
    a.push(HELI).native(1, 0, 1)  # REQUEST_MODEL(testcopter)
    a.push(HELI).op("DROP")  # a bare push (a table): counted, not direct
    a.leave(0, 0)
    prog = a.program(natives=[0xC0, 0xC1], strings=strings)
    r = sweep_program(prog, frozenset({HELI}), {0xC0: "cutscene", 0xC1: "model@"})
    assert r["requests"] == {"cutscene": {"cut_one": 1}}
    assert r["models"] == {f"{HELI:08X}": 2} and r["direct"] == {f"{HELI:08X}": 1}
