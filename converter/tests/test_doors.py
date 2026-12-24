"""Doors round 10-27: doortuning parsing, door types, panels, tiles (synthetic data only)."""

from __future__ import annotations

import sys
from pathlib import Path

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

import doors as D  # noqa: E402

TUNING = """<?xml version="1.0" encoding="UTF-8"?>
<CDoorTuningFile>
  <NamedTuningArray>
    <Item>
      <Name>DefaultStandard</Name>
      <Tuning>
        <AutoOpenVolumeOffset x="0.000000" y="0.000000" z="0.000000" />
        <Flags>DelayDoorClosingForPlayer</Flags>
        <AutoOpenRate value="0.500000" />
        <ShouldLatchShut value="false" />
        <RotationLimitAngle value="0.000000" />
        <StdDoorRotDir>StdDoorOpenBothDir</StdDoorRotDir>
      </Tuning>
    </Item>
    <Item>
      <Name>QcGarageBox</Name>
      <Tuning>
        <AutoOpenVolumeOffset x="0.000000" y="-3.5.000000" z="-2.000000" />
        <Flags>AutoOpensForSPPlayerPedsOnly</Flags>
        <AutoOpenRate value="0.275000" />
        <UseAutoOpenTriggerBox value="true" />
        <CustomTriggerBox value="true" />
        <TriggerBoxMinMax>
          <min x="-2.0" y="-5.0" z="0.0" w="0.0" />
          <max x="2.0" y="15.5" z="3.0" w="0.0" />
        </TriggerBoxMinMax>
        <ShouldLatchShut value="true" />
        <RotationLimitAngle value="170.0" />
        <StdDoorRotDir>StdDoorOpenNegDir</StdDoorRotDir>
      </Tuning>
    </Item>
  </NamedTuningArray>
  <ModelToTuneMapping>
    <Item>
      <ModelName>qc_garage_x</ModelName>
      <TuningName>QcGarageBox</TuningName>
    </Item>
  </ModelToTuneMapping>
</CDoorTuningFile>
"""


def test_parse_tuning_lenient_numbers() -> None:
    named, models = D.parse_door_tuning(TUNING)
    assert set(named) == {"DefaultStandard", "QcGarageBox"}
    assert models == {"qc_garage_x": "QcGarageBox"}
    g = named["QcGarageBox"]
    assert g["volume_offset"] == [0.0, -3.5, -2.0]   # "-3.5.000000" read as strtod does
    assert g["flags"] == ["AutoOpensForSPPlayerPedsOnly"]
    assert g["use_box"] and g["custom_box"] and g["latch"]
    assert g["rot_limit"] == 170.0 and g["rot_dir"] == "StdDoorOpenNegDir"
    assert named["DefaultStandard"]["flags"] == ["DelayDoorClosingForPlayer"]


def test_tuning_to_godot_axes() -> None:
    named, _ = D.parse_door_tuning(TUNING)
    t = D.tuning_godot(named["QcGarageBox"])
    assert t["volume_offset"] == [0.0, -2.0, 3.5]
    mn, mx = t["box"]
    assert mn == [-2.0, 0.0, -15.5] and mx == [2.0, 3.0, 5.0]


def test_door_types() -> None:
    hinge = (np.array([0.0, -1.15, -0.05]), np.array([1.3, 1.15, 0.05]))
    centred = (np.array([-2.5, -1.9, -0.06]), np.array([2.5, 1.9, 0.06]))
    small_centred = (np.array([-0.8, 0.0, -0.05]), np.array([0.8, 2.3, 0.05]))
    offset = (np.array([6.6, 0.0, -0.1]), np.array([13.4, 4.3, 0.1]))
    assert D.door_type("v_ilev_qc_door", "", *hinge) == D.STANDARD
    assert D.door_type("v_ilev_qc_door", "DefaultSlidingHorizontal", *hinge) == D.SLIDE_H
    assert D.door_type("v_ilev_qc_door", "SlidingVerticalX", *hinge) == D.SLIDE_V
    assert D.door_type("prop_qc", "MichaelGarageCustomBox", *centred) == D.GARAGE
    assert D.door_type("prop_qc_garage", "", *centred) == D.GARAGE
    assert D.door_type("prop_qc_big", "", *centred) == D.GARAGE
    assert D.door_type("prop_qc_small", "", *small_centred) == D.SLIDE_H
    assert D.door_type("prop_qc_gate_r", "", *offset) == D.SLIDE_H
    assert D.door_type("prop_sec_barrier_qc", "", *hinge) == D.BARRIER
    assert D.door_type("prop_railway_barrier_01", "", *hinge) == D.RAIL
    assert D.door_type("prop_gate_prison_qc", "", *hinge) == D.SLIDE_H
    assert D.door_type("v_ilev_qc_liftdoor", "", *hinge) == D.SLIDE_H


def test_panel_along_z_and_far_edge() -> None:
    p = D.panel(D.STANDARD, [-0.03, -1.3, -1.31], [0.03, 1.3, 0.0])
    assert p["axis"] == "z" and p["far"] == -1.31 and p["length"] == 1.31
    assert p["y"] == [-1.3, 1.3]


def test_door_doc_defaults_by_type() -> None:
    named, models = D.parse_door_tuning(TUNING + "")
    named["DefaultGarage"] = D.parse_tuning_body("")
    doc = {"children": [{"shape": {"kind": "box", "size": [5.0, 3.8, 0.1], "xf": [1, 0, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0]}}]}
    dd = D.door_doc("prop_qc_garage", doc, named, models)
    assert dd["type"] == D.GARAGE and dd["tuning_name"] == "DefaultGarage" and not dd["tuned"]
    dd = D.door_doc("qc_garage_x", doc, named, models)
    assert dd["tuning_name"] == "QcGarageBox" and dd["tuned"]


def test_tile_roundtrip(tmp_path: Path) -> None:
    rows = np.arange(2 * D.ROW, dtype=np.float32).reshape(2, D.ROW)
    p = tmp_path / "0_0.bin"
    D.write_tile(p, rows)
    assert np.array_equal(D.read_tile(p), rows)


def test_placement_flags() -> None:
    class N:
        parent = -1
        yi = -1005
    assert D.placement_flags(N(), 40.0) == D.F_HIDEABLE | D.F_INTERIOR
    N.parent = 3
    N.yi = 2
    assert D.placement_flags(N(), 40.0) == 0


def test_floor_fill_skips_doors() -> None:
    import build_quest_pack as bqp
    assert bqp.fill_source({"flags": 0x20000})
    assert not bqp.fill_source({"flags": 0x4020000})
    assert not bqp.fill_source(None)
