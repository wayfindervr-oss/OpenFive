"""weapon_impacts.py: the weaponfx.dat / decals.dat readers on synthetic text (no game data)."""

from __future__ import annotations

import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from weapon_impacts import parse_decals, parse_weaponfx, select  # noqa: E402

WEAPONFX = """9.00
# header
WEAPONFX_TABLE_START
VOID\t0 0 0 0 0\t0 0 0 0 0\t0 0 0\t0 0 0 0 0\t0 0 0 0 0
CAR_METAL\t0 1 1 1 1\t7 8 7 9 7\t8 8 8\t0 0 0 0 0\t0 0 8 8 0
CAR_GLASS\t0 1 1 1 1\t3 3 3 3 3\t3 3 3\t0 0 0 0 0\t0 0 3 3 0
WEAPONFX_TABLE_END
WEAPONFX_INFO_START
# ID DECAL ...
7\t100\t100\t0.1\t1.0\t20.0\t255 255 255 255\t0.10\t0.13\t0.0\t0.04\t-1.0\t-1.0\t0.0\t0\t-1\t1.0\tbul_x\t60.0\t0.6\t1.0
7\t100\t100\t0.1\t1.0\t20.0\t255 255 255 255\t0.11\t0.14\t0.0\t0.04\t-1.0\t-1.0\t0.0\t0\t-1\t1.0\tbul_x\t60.0\t0.6\t1.0
3\t200\t200\t0.0\t1.0\t50.0\t255 255 255 255\t0.4\t0.6\t0.0\t0.1\t-1.0\t-1.0\t0.0\t0\t-1\t1.0\t-\t60.0\t1.0\t1.0
WEAPONFX_INFO_END
"""

DECALS = """9.00
DECAL_DEF_START
# comment
100\t\tatlas_a\t\tatlas_a_n\t\t-\t\t4 8\t15 15\t0.0\t1.0\t128.0\t0.3\t0.7\t1\t0.02\t0.0\t0.0\t0\t0\t1\t0\t0
200\t\tatlas_g\t\tatlas_g_n\t\tatlas_g_s\t2 4\t0 0\t0.0\t1.0\t510.0\t0.9\t0.98\t0\t0.0\t0.0\t0.0\t0\t0\t1\t0\t0
DECAL_DEF_END
"""


def test_weaponfx_rows_and_infos() -> None:
    table, infos = parse_weaponfx(WEAPONFX)
    assert table["CAR_METAL"][5] == 7          # PISTOL_SMALL column
    assert len(table["CAR_METAL"]) == 23
    assert len(infos[7]) == 2                  # two variants
    assert infos[7][0]["decal"] == 100 and infos[7][0]["fx"] == "bul_x"
    assert abs(infos[7][1]["size_max"] - 0.14) < 1e-9
    assert infos[3][0]["fx"] == ""             # "-": no effect


def test_decals_and_select() -> None:
    table, infos = parse_weaponfx(WEAPONFX)
    dec = parse_decals(DECALS)
    assert dec[100][0]["diffuse"] == "atlas_a" and dec[100][0]["spec"] == ""
    assert (dec[100][0]["rows"], dec[100][0]["cols"], dec[100][0]["id_a"]) == (4, 8, 15)
    doc = select(table, infos, dec)
    assert set(doc["materials"]) == {"CAR_METAL", "CAR_GLASS"}
    assert set(doc["infos"]) == {"3", "7"}          # only the ids the data defines
    assert "100" in doc["decals"] and "200" in doc["decals"]


def test_map_glass_row_selected() -> None:
    """Glass round 11-03: weaponfx.dat's GLASS row (the map's glass) is exported beside the vehicle rows."""
    text = WEAPONFX.replace("WEAPONFX_TABLE_END", "GLASS\t0 1 1 1 1\t3 3 3 3 3\t3 3 3\t0 0 0 0 0\t0 0 3 3 0\nWEAPONFX_TABLE_END")
    table, infos = parse_weaponfx(text)
    doc = select(table, infos, parse_decals(DECALS))
    assert "GLASS" in doc["materials"] and doc["materials"]["GLASS"][5] == 3
