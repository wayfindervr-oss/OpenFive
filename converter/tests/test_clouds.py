"""Synthetic tests for the cloud hat data (gta5/clouds.py): clouds.xml fragments,
cloudkeyframes.xml settings, the fragment bits and the keyframe interpolation.
No game data needed."""

from __future__ import annotations

import pytest

from gta5 import clouds as cl

CLOUDS_XML = """<?xml version="1.0" encoding="UTF-8"?>
<CloudHatManager>
  <mCloudHatFrags>
    <Item>
      <mPosition x="0.0" y="0.0" z="25.0" />
      <mRotation x="0.0" y="0.0" z="10.0" />
      <mScale x="1800.0" y="1700.0" z="1500.0" />
      <mName>Test A</mName>
      <mLayers>
        <Item>
          <mFilename>hat_a</mFilename>
          <mCostFactor value="0.1" />
          <mRotationScale value="0.2" />
          <mCamPositionScalerAdjust value="1.0" />
          <mTransitionInTimePercent value="0.3" />
          <mTransitionOutTimePercent value="0.4" />
          <mTransitionInDelayPercent value="0.5" />
          <mTransitionOutDelayPercent value="0.6" />
          <mHeightTigger value="500.0" />
          <mHeightFadeRange value="300.0" />
        </Item>
        <Item>
          <mFilename>hat_b</mFilename>
        </Item>
      </mLayers>
      <mEnabled value="true" />
      <mAngularVelocity x="0.0" y="0.0" z="0.0076" />
      <mAnimBlendWeights x="1.0" y="0.075" z="0.15" />
      <mUVVelocity content="vec2v_array">
        0.0	0.0
        0.0625	0.0
        -0.007	0.006
      </mUVVelocity>
      <mAnimMode content="char_array">
        0
        1
        1
      </mAnimMode>
      <mShowLayer>
        <Item value="true" />
        <Item value="false" />
        <Item value="true" />
      </mShowLayer>
    </Item>
    <Item>
      <mPosition x="0.0" y="0.0" z="0.0" />
      <mRotation x="0.0" y="0.0" z="0.0" />
      <mScale x="2000.0" y="2000.0" z="2000.0" />
      <mName>Test B</mName>
      <mEnabled value="false" />
    </Item>
  </mCloudHatFrags>
  <mDesiredTransitionTimeSec value="30.0" />
  <mCamPositionScaler x="1.0" y="1.0" z="0.725" />
  <mAltitudeScrollScaler value="0.0001" />
</CloudHatManager>
"""

KEYFRAMES_XML = """<?xml version="1.0" encoding="UTF-8"?>
<CloudSettingsMap>
  <KeyframeTimes content="float_array">
    0.0
    12.0
  </KeyframeTimes>
  <SettingsMap>
    <Item>
      <Name>LIGHTclouds</Name>
      <Settings>
        <CloudList>
          <mProbability content="int_array">
            3
            7
          </mProbability>
          <mBits bits="21" content="int_array">
            0x00000002
          </mBits>
        </CloudList>
        <CloudColor>
          <keyData>
            <numKeyEntries value="3" />
            <keyEntryData content="float_array">
              0.0	0.0	0.0	0.0	1.0
              12.0	1.0	0.5	0.25	1.0
              24.0	0.0	0.0	0.0	1.0
            </keyEntryData>
          </keyData>
        </CloudColor>
      </Settings>
    </Item>
  </SettingsMap>
</CloudSettingsMap>
"""


def test_clouds_xml_fragments_and_layers():
    d = cl.parse_clouds_xml(CLOUDS_XML)
    assert [f["name"] for f in d["frags"]] == ["Test A", "Test B"]
    a = d["frags"][0]
    assert a["position"] == [0.0, 0.0, 25.0] and a["rotation"] == [0.0, 0.0, 10.0]
    assert a["scale"] == [1800.0, 1700.0, 1500.0]
    assert [la["filename"] for la in a["layers"]] == ["hat_a", "hat_b"]
    la = a["layers"][0]
    assert la["rotation_scale"] == pytest.approx(0.2)
    assert la["transition_out_delay"] == pytest.approx(0.6)
    assert la["height_trigger"] == 500.0 and la["height_fade_range"] == 300.0
    assert a["layers"][1]["cam_position_scaler_adjust"] == 1.0   # default when absent
    assert a["uv_velocity"] == [[0.0, 0.0], [0.0625, 0.0], [-0.007, 0.006]]
    assert a["anim_mode"] == [0, 1, 1]
    assert a["show_layer"] == [True, False, True]
    assert a["angular_velocity"][2] == pytest.approx(0.0076)
    assert d["frags"][1]["enabled"] is False and d["frags"][1]["layers"] == []
    assert d["cam_position_scaler"] == [1.0, 1.0, 0.725]
    assert d["transition_sec"] == 30.0
    assert d["altitude_scroll_scaler"] == pytest.approx(0.0001)


def test_cloud_keyframes_settings_bits_and_keys():
    d = cl.parse_cloud_keyframes(KEYFRAMES_XML)
    assert d["keyframe_times"] == [0.0, 12.0]
    s = d["settings"]["LIGHTclouds"]
    assert s["bits"] == 2 and s["probability"] == [3, 7]
    assert cl.frags_of(s) == [1]
    rows = s["keys"]["CloudColor"]
    assert rows[1] == [12.0, 1.0, 0.5, 0.25, 1.0]
    assert cl.key_at(rows, 12.0) == pytest.approx([1.0, 0.5, 0.25, 1.0])
    assert cl.key_at(rows, 6.0) == pytest.approx([0.5, 0.25, 0.125, 1.0])
    assert cl.key_at(rows, 30.0) == pytest.approx([0.5, 0.25, 0.125, 1.0])   # wraps at 24 h
    assert cl.key_at([], 3.0) == [0.0, 0.0, 0.0, 0.0]
