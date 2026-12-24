"""Phantom sounds round: the StaticEmitter alarm field and its patch into an exported ambient.json (synthetic data only)."""

from types import SimpleNamespace

from gta5 import audio_ambient as A
from gta5 import audio_rel as R


def test_static_emitter_layout_has_alarm():
    names = [n for n, _ in R.DAT151[6][1]]
    assert names.index("alarm") > names.index("max_leakage_dist")


def test_emitter_alarms_and_patch():
    objs = {
        1: SimpleNamespace(hash=0x11, type_name="StaticEmitter", parsed=True, fields={"alarm": 0xABCD1234}),
        2: SimpleNamespace(hash=0x22, type_name="StaticEmitter", parsed=True, fields={"alarm": 0}),
        3: SimpleNamespace(hash=0x33, type_name="AmbientZone", parsed=True, fields={}),
    }
    al = A.emitter_alarms(SimpleNamespace(objects=objs))
    assert al == {"00000011": "abcd1234", "00000022": "00000000"}
    data = {"emitters": [{"hash": "00000011"}, {"hash": "00000022"}, {"hash": "00000099"}]}
    assert A.add_alarms(data, al) == 1
    assert [e["alarm"] for e in data["emitters"]] == ["abcd1234", "00000000", "00000000"]


def test_zone_initially_enabled_tristate():
    # flags as the install has them: 0xAA800424 (pair 1 = 1) and 0xAA800420 (pair 1 = 0, the mission zones)
    on, off = 0xAA800424, 0xAA800420
    assert (on >> 2) & 3 == 1 and (off >> 2) & 3 == 0
