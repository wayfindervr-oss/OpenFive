"""gta5/wheel_fx.py: the wheelfx.dat / materials.dat / decals.dat readers on synthetic text (no game data)."""

from __future__ import annotations

import sys
from pathlib import Path

import pytest

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from gta5.wheel_fx import ROW_LEN, build, parse_materials_fx, parse_row, parse_tyre_decals, parse_wheelfx  # noqa: E402

# a made-up row in the file's layout: name, slip, pressure, 3 decal ids, tint, fric thresh, 3 fric fx, disp thresh,
# 3 disp fx + LOD, burn fric evo, burn temp evo, 3 burnout fx, light on, colour min / max, intensity, range, falloff
ROW_HARD = ("HARDSURF 2.0 6.0 -1.0 -1.0 100 101 102 9 8 7 1.0 10.0 fx_fric_a fx_fric_B fx_fric_c "
            "-1.0 -1.0 - - - - 3.0 9.0 10.0 40.0 fx_burn fx_burn - 0 0 0 0 0 0 0 0.0 0.0 0.0 0.0 0.0 0.0")
ROW_SOFT = ("SOFTSURF 1.0 4.0 0.5 5.0 103 103 102 200 190 180 0.5 8.0 fx_spin - - 1.0 9.0 fx_disp fx_disp_bike - "
            "fx_disp_lod -1.0 -1.0 -1.0 -1.0 - - - 1 1 2 3 4 5 6 0.5 1.0 2.0 3.0 1.0 2.0")

WHEELFX = f"""14.00
# a header comment
VEHFX_INFO_START
{ROW_HARD}
{ROW_SOFT}
VEHFX_INFO_END
# wet
VEHFX_INFO_WET_START
{ROW_HARD.replace("2.0 6.0", "1.5 5.0", 1)}
VEHFX_INFO_WET_END
"""

MATERIALS = """12.00
# MATERIAL FILTER FX_GROUP ...
DEFAULT\tNONE\tGENERIC\tDEFAULT\t-\t-\t1.0
ROADSTUFF\tHARD_TERRAIN\tHARDSURF\tDEFAULT\t-\t-\t1.0
SANDY\tLOOSE\tSOFTSURF\tSAND\t-\t-\t0.8
"""

DECALS = """# ID DIFFUSE NORMAL SPECULAR ROW COL IDA IDB ...
100\ttex_a\ttex_a_n\t-\t1 8\t0 0\t0.0 1.0 0.0 0.0 0.97\t0 0.0\t0.0\t1.0\t0 0 1 0 0
101\ttex_a\ttex_a_n\t-\t1 8\t6 6\t0.0 1.0 0.0 0.0 0.97\t1 0.02\t0.0\t1.5\t0 0 1 1 0
101\ttex_b\ttex_b_n\t-\t1 8\t5 5\t0.0 1.0 0.0 0.0 0.97\t1 0.02\t0.0\t9.0\t0 0 1 1 0
102\ttex_b\t-\t-\t1 8\t2 2\t0.0 1.25 510.0 0.0 0.97\t1 0.01\t0.0\t1.75\t0 0 1 1 0
555\ttex_c\t-\t-\t1 1\t0 0\t0.0 1.0 0.0 0.0 0.97\t0 0.0\t0.0\t1.0\t0 0 1 0 0
"""


def test_row_layout() -> None:
    assert ROW_LEN == 42
    r = parse_row(ROW_HARD.split())
    assert r["slip"] == [2.0, 6.0] and r["pressure"] == [-1.0, -1.0]
    assert r["decal"] == [100, 101, 102] and r["tint"] == [9, 8, 7]
    assert r["fric_thresh"] == [1.0, 10.0] and r["fric_fx"] == ["fx_fric_a", "fx_fric_b", "fx_fric_c"]
    assert r["disp_fx"] == ["", "", ""] and r["disp_fx_lod"] == ""
    assert r["burn_fric_evo"] == [3.0, 9.0] and r["burn_temp_evo"] == [10.0, 40.0]
    assert r["burnout_fx"] == ["fx_burn", "fx_burn", ""]
    s = parse_row(ROW_SOFT.split())
    assert s["light_on"] == 1 and s["light_col_min"] == [1, 2, 3] and s["light_col_max"] == [4, 5, 6]
    assert s["light_intensity"] == [0.5, 1.0] and s["light_range"] == [2.0, 3.0] and s["light_falloff"] == [1.0, 2.0]
    assert s["disp_fx_lod"] == "fx_disp_lod"


def test_short_row_refused() -> None:
    with pytest.raises(ValueError):
        parse_row(ROW_HARD.split()[:30])


def test_tables() -> None:
    t = parse_wheelfx(WHEELFX)
    assert set(t) == {"dry", "wet"}
    assert set(t["dry"]) == {"HARDSURF", "SOFTSURF"}
    assert t["wet"]["HARDSURF"]["slip"] == [1.5, 5.0]


def test_materials_fx_group() -> None:
    assert parse_materials_fx(MATERIALS) == ["GENERIC", "HARDSURF", "SOFTSURF"]


def test_decals_first_variant_and_wrap() -> None:
    d = parse_tyre_decals(DECALS, {100, 101, 102})
    assert set(d) == {100, 101, 102}
    assert d[101]["diffuse"] == "tex_a" and d[101]["cell"] == [6, 6] and d[101]["wrap_length"] == 1.5
    assert d[102]["normal"] == "" and d[102]["cols"] == 8 and d[102]["wrap_length"] == 1.75


def test_build() -> None:
    doc = build(WHEELFX, MATERIALS, DECALS, {"fx_fric_a", "fx_fric_b", "fx_burn", "fx_spin", "fx_disp"})
    assert set(doc["decals"]) == {"100", "101", "102"}   # (103 has no decals.dat row)
    assert doc["material_groups"][1] == "HARDSURF" and doc["material_names"][2] == "SANDY"
    assert doc["missing_effects"] == ["fx_disp_bike", "fx_disp_lod", "fx_fric_c"]
