"""Request data flow (gta5.ysc_requests.analyse) on synthetic programs: made-up native hashes and model numbers.

franklin0 asks for its models through a getter (``REQUEST_MODEL(get_model(6))``, the getter a ``SWITCH`` on its
parameter returning one hash per case) and through locals (``m = get_model(19); REQUEST_MODEL(m)``); the release
lists missed every one of them (prop_rail_boxcar5_d, the boxcar of the chase).
"""

from __future__ import annotations

from gta5.ysc_asm import Asm
from gta5.ysc_requests import analyse

H_REQ, H_LOADED = 0x101, 0x102
NAMES = {H_REQ: "STREAMING::REQUEST_MODEL", H_LOADED: "STREAMING::HAS_MODEL_LOADED"}
BOXCAR, HANDLE, BIKE, DEFAULT_M, DIRECT, STORED = 0x0C80116BC, 0x6C38110F, 0xF9300CC5, 0x1111, 0x2222, 0x3333


class Resolver:
    def name(self, h: int) -> str | None:
        return NAMES.get(h)


def _program():
    a = Asm()
    # main: the four ways a model reaches REQUEST_MODEL
    a.enter(0, 4)
    a.push(1).call("get_model").native(1, 0, 0)        # REQUEST_MODEL(get_model(1)): case 1 only
    a.push(2).call("get_model").op("LOCAL_U8_STORE", 2)  # m = get_model(2)
    a.op("LOCAL_U8_LOAD", 2).native(1, 0, 0)            # REQUEST_MODEL(m)
    a.push(DIRECT).native(1, 0, 0)                      # REQUEST_MODEL(const), as before
    a.push(STORED).op("LOCAL_U8_STORE", 3)
    a.op("LOCAL_U8_LOAD", 3).native(1, 1, 1).op("DROP")  # HAS_MODEL_LOADED(local holding a constant)
    a.push(9).call("get_model").native(1, 0, 0)        # no case 9: the default's answer
    a.leave(0, 0)
    # get_model(i): SWITCH i
    a.label("get_model")
    a.enter(1, 3)
    a.op("LOCAL_U8_LOAD", 0)
    a.op("SWITCH", [(0, "c0"), (1, "c1"), (2, "c2")])
    a.jump("J", "dflt")
    a.label("c0")
    a.push(BIKE).leave(1, 1)
    a.label("c1")
    a.push(BOXCAR).leave(1, 1)
    a.label("c2")
    a.push(HANDLE).leave(1, 1)
    a.label("dflt")
    a.push(DEFAULT_M).leave(1, 1)
    return a.program(natives=[H_REQ, H_LOADED])


def test_getter_switch_case_local_and_constant():
    r = analyse(_program(), Resolver())
    req = set(r["models"]["REQUEST_MODEL"])
    assert BOXCAR & 0xFFFFFFFF in req and HANDLE in req and DIRECT in req and DEFAULT_M in req
    assert BIKE not in req  # case 0 is never asked for
    assert set(r["models"]["HAS_MODEL_LOADED"]) == {STORED}


def test_getter_with_unknown_argument_answers_every_case():
    a = Asm()
    a.enter(1, 3)
    a.op("LOCAL_U8_LOAD", 0).call("get").native(1, 0, 0)  # REQUEST_MODEL(get(param)): no caller pushes a constant
    a.leave(1, 0)
    a.label("get")
    a.enter(1, 3)
    a.op("LOCAL_U8_LOAD", 0)
    a.op("SWITCH", [(0, "a"), (1, "b")])
    a.jump("J", "d")
    a.label("a")
    a.push(BIKE).leave(1, 1)
    a.label("b")
    a.push(BOXCAR).leave(1, 1)
    a.label("d")
    a.push(0).leave(1, 1)
    r = analyse(a.program(natives=[H_REQ]), Resolver())
    assert {BIKE, BOXCAR & 0xFFFFFFFF} <= set(r["models"]["REQUEST_MODEL"])
