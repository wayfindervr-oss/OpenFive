"""explosion.ymt positional reader and explosionfx.dat table (gta5/explosions.py), synthetic rows."""

from gta5.explosions import FIELDS, parse_explosionfx, tags_from_values
from gta5.hashes import joaat

FX = """# header
#TYPE FX_NAME FX_2_NAME ...
EXP_VFXTAG_TEST\t\tfx_a\t\tfx_b\t-\tfx_lod\tair_a\t-\t-\tair_lod\t1.0\t1\t3\t4\t0.6\t0.8\t0.5\t1.0\t0.7\t1.0\t0.8\t1.0\t1.0\t0.5
EXP_VFXTAG_NOFIRE\tfx_c\t-\t-\t-\tair_c\t-\t-\t-\t0.3\t0
"""


def test_explosionfx_columns() -> None:
    d = parse_explosionfx(FX)
    t = d["EXP_VFXTAG_TEST"]
    assert t["fx"] == ["fx_a", "fx_b"] and t["fx_lod"] == "fx_lod" and t["air"] == ["air_a"] and t["air_lod"] == "air_lod"
    assert t["scale"] == 1.0 and t["scorch"] == 1
    assert t["fires"]["number"] == [3.0, 4.0] and t["fires"]["range"] == [0.6, 0.8] and t["fires"]["fuel_burn_rate"] == 0.5
    assert d["EXP_VFXTAG_NOFIRE"]["fx"] == ["fx_c"] and "fires" not in d["EXP_VFXTAG_NOFIRE"]


def test_positional_fields_checked_by_vfx_hash() -> None:
    good = ["EXP_TAG_TEST", 500.0, 75.0] + [0.0] * (FIELDS.index("vfxTagHashName") - 3) + [joaat("EXP_VFXTAG_TEST")]
    good += [0.0] * (len(FIELDS) - len(good)) + [False, False]   # PSO records carry extra trailing fields
    bad = list(good)
    bad[0] = "EXP_TAG_BAD"
    bad[FIELDS.index("vfxTagHashName")] = 12345
    out = tags_from_values([good, bad], ["EXP_VFXTAG_TEST"])
    assert list(out) == ["EXP_TAG_TEST"]
    assert out["EXP_TAG_TEST"]["damageAtCentre"] == 500.0 and out["EXP_TAG_TEST"]["vfxTagHashName"] == "EXP_VFXTAG_TEST"
