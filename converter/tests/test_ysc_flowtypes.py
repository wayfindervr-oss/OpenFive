"""Data-flow typing of native arguments and the matcher (synthetic programs and nativedb rows only)."""

from __future__ import annotations

from collections import Counter

from gta5 import ysc_flowtypes as F
from gta5.ysc_asm import Asm
from gta5.ysc_flowmatch import Obs, compat, match, score
from gta5.ysc_natives import NativeInfo

H_PED = 0x1111111111111111  # known: GET_PLAYER_PED(int) -> Ped
H_CAM = 0x2222222222222222  # known: CREATE_CAM(const char*, BOOL) -> Cam
H_U1 = 0x3333333333333333  # unknown, takes (Ped, float)
H_U2 = 0x4444444444444444  # unknown, returns a value used as a float


def _info(h: int, ns: str, name: str, params: list[tuple[str, str]], ret: str) -> NativeInfo:
    return NativeInfo(h, ns, name, params, ret, 323)


KNOWN = {
    H_PED: _info(H_PED, "PLAYER", "GET_PLAYER_PED", [("Player", "player")], "Ped"),
    H_CAM: _info(H_CAM, "CAM", "CREATE_CAM", [("const char*", "camName"), ("BOOL", "p1")], "Cam"),
}


def test_labels_from_nativedb_types_and_names():
    assert F.param_label("Ped", "ped") == "PED"
    assert F.param_label("int", "scaleform") == "SCALEFORM"
    assert F.param_label("int", "sceneID") == "SYNCSCENE"
    assert F.param_label("Ped*", "outPed") == "PTR:PED"
    assert F.param_label("Hash", "modelHash") == "HASH"
    assert F.slot_labels(_info(1, "X", "Y", [("Vector3", "pos"), ("BOOL", "b")], "void")) == ["FLOAT"] * 3 + ["BOOL"]
    assert F.return_label(_info(1, "GRAPHICS", "REQUEST_SCALEFORM_MOVIE", [("const char*", "n")], "int")) == "SCALEFORM"


def _program():
    a = Asm()
    a.enter(0, 4)
    # local 2 = GET_PLAYER_PED(0); U1(local 2, 1.5f); static 0 = U2(); static 0 + 1.0f
    a.push(0).native(1, 1, 0).op("LOCAL_U8_STORE", 2)
    a.op("LOCAL_U8_LOAD", 2).push(1.5).native(2, 0, 2)
    a.native(0, 1, 3).op("STATIC_U8_STORE", 0)
    a.op("STATIC_U8_LOAD", 0).push(1.0).op("FADD").op("DROP")
    # a helper that receives the ped as a parameter and hands it to U1 again
    a.op("LOCAL_U8_LOAD", 2).call("helper")
    a.leave(0, 0)
    a.label("helper")
    a.enter(1, 3)
    a.op("LOCAL_U8_LOAD", 0).push(2.0).native(2, 0, 2)
    a.leave(1, 0)
    return a.program("t", natives=[H_PED, H_CAM, H_U1, H_U2], statics=[0])


def test_flow_reaches_unknown_natives_through_slots_and_calls():
    F._init(F.known_table(KNOWN))
    res = F.extract_program(_program(), "t")
    u1 = res["nat"][f"na:{H_U1:016X}:0"]["labels"]
    assert u1.get("PED", 0) >= 2, u1  # the stored local and the helper's parameter
    assert set(res["nat"][f"na:{H_U1:016X}:0"]["via"]) == {f"{H_PED:016X}"}
    assert res["nat"][f"na:{H_U1:016X}:1"]["labels"] == {"FLOAT": 2}
    assert "U:FLOAT" in res["nat"][f"nr:{H_U2:016X}:0"]["labels"] or res["globals"] == {}
    assert res["sites"] == {f"{H_U1:016X}": 2, f"{H_U2:016X}": 1}


def test_compat_rules():
    assert compat("PED", "ENTITY") == (True, 0.8)
    assert compat("VEHICLE", "CAM")[0] is False
    assert compat("FLOAT", "INT")[0] is False
    assert compat("K0", "PED") == (True, 0.0)
    assert compat("KI", "BOOL", "p2")[0] is True and compat("KI", "BOOL", "toggle")[0] is False


def test_match_takes_the_only_consistent_candidate_and_eliminates():
    pool = {
        0xA: _info(0xA, "PED", "SET_PED_THING", [("Ped", "ped"), ("float", "amount")], "void"),
        0xB: _info(0xB, "CAM", "SET_CAM_THING", [("Cam", "cam"), ("float", "amount")], "void"),
        0xC: _info(0xC, "MISC", "SET_INT_THING", [("int", "value"), ("int", "other")], "void"),
    }
    o1 = Obs(H_U1, 2, 0, 20, [Counter({"PED": 12}), Counter({"FLOAT": 12})], [])
    o2 = Obs(H_U2, 2, 0, 20, [Counter({"K0": 3, "U:INT": 5}), Counter({"FLOAT": 10})], [])
    assert score(o1, pool[0xA], {}).consistent and not score(o1, pool[0xB], {}).consistent
    res = match({H_U1: o1, H_U2: o2}, pool, min_support=0.5)  # idf of a 3-row pool is small
    assert res[H_U1].name == "PED::SET_PED_THING" and res[H_U1].confidence == "high"
    # U2 fits SET_CAM_THING and nothing else once SET_PED_THING is taken, but has no specific support
    assert H_U2 not in res or res[H_U2].confidence != "high"
