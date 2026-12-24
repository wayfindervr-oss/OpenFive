"""Frame-rate round 2: which units the bake's pieces pass checks (synthetic manifest)."""
from __future__ import annotations

import re
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

import build_quest_pack as bq  # noqa: E402

GD = Path(__file__).resolve().parents[2] / "scripts" / "world" / "unit_pieces.gd"


def test_min_tris_matches_the_bake() -> None:
    m = re.search(r'MIN_TRIS := int\(_env\("QC_PIECE_MIN", (\d+)\)\)', GD.read_text(encoding="utf-8"))
    assert m and int(m.group(1)) == bq.PIECES_MIN_TRIS


def test_pieces_candidates(tmp_path: Path) -> None:
    big = 2 * bq.PIECES_MIN_TRIS
    units = {"c1": {"tris": big}, "c2": {"tris": big - 1}, "s5c": {"tris": big}, "s5d3": {"tris": big * 3},
             "s5t0": {"tris": big}, "s5e1": {"tris": big}, "w3": {"tris": big}, "@v_x:1": {"tris": big},
             "c9": {"tris": big}}
    for uid in units:
        if uid != "c9":   # no intermediate: not checked
            (tmp_path / f"{uid}.qmesh").write_bytes(b"QMSZ")
    assert bq.pieces_candidates(units, tmp_path) == ["c1", "s5c", "s5d3"]


def test_pieces_candidates_min_and_only(tmp_path: Path) -> None:
    units = {"s1c": {"tris": 9000}, "s2c": {"tris": 20000}, "s3d1": {"tris": 20000}}
    for uid in units:
        (tmp_path / f"{uid}.qmesh").write_bytes(b"QMSZ")
    assert bq.pieces_candidates(units, tmp_path, min_tris=4000) == ["s1c", "s2c", "s3d1"]
    assert bq.pieces_candidates(units, tmp_path, min_tris=4000, only={"s2c"}) == ["s2c"]


def test_piece_settings_env() -> None:
    assert bq.PieceSettings().env() == {}
    s = bq.PieceSettings(tps=2000, min_tris=4000, size=24.0)
    assert s.env() == {"QC_PIECE_TPS": "2000", "QC_PIECE_MIN": "4000", "QC_PIECE_SIZE": "24.0"}
    assert s.label() == "2000:4000:24.0:-"


def test_unit_pieces_reads_the_env_names() -> None:
    src = GD.read_text(encoding="utf-8")
    for k in bq.PieceSettings(1, 1, 1.0, 1).env():
        assert f'_env("{k}"' in src


def test_pieces_pass_runs_once(tmp_path: Path) -> None:
    (tmp_path / f"PIECES_V{bq.PIECES_VERSION}").write_text("1\n")
    assert bq.pieces_pass({"units": {"c1": {"tris": 10 ** 6}}}, tmp_path, tmp_path, 2, log=lambda *_: None) == 0
    empty = tmp_path / "e"
    empty.mkdir()
    assert bq.pieces_pass({"units": {}}, empty, empty, 2, log=lambda *_: None) == 0
    assert (empty / f"PIECES_V{bq.PIECES_VERSION}").is_file()
