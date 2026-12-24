"""Synthetic tests for the environment data (converter/environment.py,
timecycle.py, drawable light attributes): timecycle interpolation, weather
cycle and transitions, timecycle modifiers, LOD-light decoding and CLightAttr
parsing. No game data needed."""

from __future__ import annotations

import math
import struct

import numpy as np
import pytest

import environment as env
import timecycle as tcy
from gta5.drawable import (LIGHT_ATTR_SIZE, LIGHT_SPOT, Bone, Drawable, Skeleton, light_local_position,
                           parse_light_attr)

# -- timecycle interpolation -------------------------------------------------

KEYS = [float(i) for i in range(13)]  # value = keyframe index


def test_keyframe_hours_and_linear_interpolation():
    # time.xml layout: 00 (held 4 h) 05 06 07 10 12 16 17 18 19 20 21 22, the
    # 22 h key blends into the 00 h key at 24 h (CodeWalker Timecycle.SetTime)
    assert tcy.SAMPLE_HOURS == [0, 5, 6, 7, 10, 12, 16, 17, 18, 19, 20, 21, 22]
    assert tcy.SAMPLE_DURATIONS[0] == 4 and sum(tcy.SAMPLE_DURATIONS[1:]) == 0
    assert tcy.sample(KEYS, 0.0) == 0.0
    assert tcy.sample(KEYS, 3.0) == 0.0                       # 00 h key held to 04 h
    assert tcy.sample(KEYS, 4.5) == pytest.approx(0.5)        # then 04 -> 05
    assert tcy.sample(KEYS, 5.0) == 1.0
    assert tcy.sample(KEYS, 11.0) == pytest.approx(4.5)       # half way 10 -> 12
    assert tcy.sample(KEYS, 12.0) == 5.0
    assert tcy.sample(KEYS, 14.0) == pytest.approx(5.5)       # half way 12 -> 16
    assert tcy.sample(KEYS, 20.5) == pytest.approx(10.5)
    assert tcy.sample(KEYS, 22.0) == 12.0
    assert tcy.sample(KEYS, 23.0) == pytest.approx(6.0)       # 22 h key half way back to the 00 h key


def test_day_wraps_at_midnight():
    vals = [1.0, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13]
    fr = env.sample_frame({"v": vals}, 24.0 + 2.5)
    assert fr["v"] == pytest.approx(tcy.sample(vals, 2.5))
    assert env.sample_frame({"v": vals}, -1.0)["v"] == pytest.approx(tcy.sample(vals, 23.0))
    # continuous across midnight (22 h key -> 00 h key)
    a = env.sample_frame({"v": vals}, 23.999)["v"]
    b = env.sample_frame({"v": vals}, 0.0)["v"]
    assert abs(a - b) < 1e-2


SYNTH_TIME = """<?xml version="1.0" encoding="UTF-8"?>
<time_data version="1.000000" mode="dynamic">
  <suninfo sun_roll="100" sun_yaw="0.0"/>
  <mooninfo moon_roll="-90" moon_wobble_freq="1" moon_wobble_amp="0.1" moon_wobble_offset="0.5"/>
  <sample name="a" hour="0" duration="2" uw_tc_mod="x"/>
  <sample name="b" hour="8" duration="0" uw_tc_mod="x"/>
  <sample name="c" hour="16" duration="0" uw_tc_mod="x"/>
  <region name="URBAN"/>
</time_data>"""


def test_time_xml():
    t = tcy.parse_time_xml(SYNTH_TIME)
    assert t["samples"] == [[0.0, 2.0], [8.0, 0.0], [16.0, 0.0]]
    assert t["sun"] == {"sun_roll": 100.0, "sun_yaw": 0.0}
    assert t["moon"]["moon_roll"] == -90.0 and t["moon"]["moon_wobble_offset"] == 0.5
    hrs = [h for h, _ in t["samples"]]
    dur = [d for _, d in t["samples"]]
    assert tcy.segment(1.0, hrs, dur) == (0, 1, 0.0)
    assert tcy.segment(5.0, hrs, dur) == (0, 1, 0.5)
    assert tcy.segment(20.0, hrs, dur) == (2, 0, 0.5)


def test_constant_and_short_rows():
    assert tcy.sample([7.0], 13.0) == 7.0
    assert tcy.sample([], 13.0) == 0.0


def test_weather_blend_of_frames():
    a = {"x": 0.0, "y": 10.0}
    b = {"x": 4.0, "y": 20.0}
    assert env.blend_frames(a, b, 0.0) == a
    assert env.blend_frames(a, b, 1.0) == b
    assert env.blend_frames(a, b, 0.25) == {"x": 1.0, "y": 12.5}


SYNTH_TC = """<timecycle_keyframe_data version="1.000000">
  <cycle name="TEST" regions="2">
    <region name="GLOBAL">
      <light_dir_mult> 0 0 5 10 32 54 46 46 22 10 5 0 0</light_dir_mult>
      <sky_hdr> 1 1 2 13 23 32 32 18 20 7 7 2 1</sky_hdr>
    </region>
    <region name="URBAN">
      <light_dir_mult> 1 1 1 1 1 1 1 1 1 1 1 1 1</light_dir_mult>
    </region>
  </cycle>
</timecycle_keyframe_data>"""


def test_timecycle_file_parse():
    r = tcy.parse(SYNTH_TC)
    assert set(r) == {"GLOBAL", "URBAN"}
    assert len(r["GLOBAL"]["light_dir_mult"]) == 13
    assert tcy.sample(r["GLOBAL"]["light_dir_mult"], 14.0) == pytest.approx(50.0)  # 54 -> 46 over 12..16


# -- weather.xml -------------------------------------------------------------

SYNTH_WEATHER = """<?xml version="1.0"?>
<CContentsOfWeatherXmlFile>
  <WeatherGpuFx>
    <Item>
      <Name>RAINSTORM_DROP</Name>
      <windInfluence value="0.5"/>
      <gravity value="-12.000000"/>
      <emitterSettingsName>common:/data/levels/gta5/weather/rainstorm_emitter_drop</emitterSettingsName>
    </Item>
  </WeatherGpuFx>
  <WeatherTypes>
    <Item>
      <Name>CLEAR</Name>
      <Sun value="0.8"/><Rain value="0.0"/><Snow value="0.0"/><Lightning value="false"/>
      <DropSettingName>-</DropSettingName>
<!--  <TimeCycleFilename platform="pc">COMMON:/DATA/TIMECYCLE/W_CLEAR_PC.XML</TimeCycleFilename> -->
      <TimeCycleFilename>COMMON:/DATA/TIMECYCLE/W_CLEAR.XML</TimeCycleFilename>
    </Item>
    <Item>
      <Name>RAIN</Name>
      <Rain value="1.0"/><Lightning value="true"/>
      <DropSettingName>RAINSTORM_DROP</DropSettingName>
      <TimeCycleFilename>COMMON:/DATA/TIMECYCLE/W_RAIN.XML</TimeCycleFilename>
    </Item>
    <Item>
      <Name>XMAS</Name>
      <Snow value="0.3"/>
      <TimeCycleFilename>COMMON:/DATA/TIMECYCLE/W_XMAS.XML</TimeCycleFilename>
    </Item>
  </WeatherTypes>
  <WeatherCycles>
    <Item><CycleName>CLEAR</CycleName><TimeMult value="3"/></Item>
    <Item><CycleName>RAIN</CycleName><TimeMult value="1"/></Item>
    <Item><CycleName>CLEAR</CycleName><TimeMult value="2"/></Item>
    <Item><CycleName>XMAS</CycleName><TimeMult value="2"/></Item>
  </WeatherCycles>
</CContentsOfWeatherXmlFile>"""


def test_weather_xml_types_and_cycle():
    w = env.parse_weather_xml(SYNTH_WEATHER)
    names = [t["name"] for t in w["types"]]
    assert names == ["CLEAR", "RAIN", "XMAS"]
    clear = w["types"][0]
    assert clear["params"]["Sun"] == 0.8 and clear["params"]["Lightning"] is False
    assert clear["timecycle"] == "w_clear.xml"  # commented-out PC variant ignored
    assert w["types"][1]["drop"] == "RAINSTORM_DROP" and w["types"][1]["params"]["Lightning"] is True
    assert w["cycle"] == [["CLEAR", 3.0], ["RAIN", 1.0], ["CLEAR", 2.0], ["XMAS", 2.0]]
    assert w["gpufx"]["RAINSTORM_DROP"]["gravity"] == -12.0


def test_cycle_probabilities_weight_time_mult():
    st = env.cycle_stats([["CLEAR", 3.0], ["RAIN", 1.0], ["CLEAR", 2.0], ["XMAS", 2.0]], unit_minutes=60)
    assert st["probability"] == {"CLEAR": 0.625, "RAIN": 0.125, "XMAS": 0.25}
    assert sum(st["probability"].values()) == pytest.approx(1.0)
    assert st["cycle_minutes"] == 8 * 60
    assert st["mean_stay_minutes"]["CLEAR"] == 150.0
    assert st["next"]["CLEAR"] == {"RAIN": 1, "XMAS": 1}


def test_weather_at_runs_the_cycle_with_transitions():
    cyc = [["CLEAR", 3.0], ["RAIN", 1.0], ["CLEAR", 2.0]]
    assert env.weather_at(cyc, 0, 60, 60) == ("CLEAR", "RAIN", 0.0)
    assert env.weather_at(cyc, 119, 60, 60) == ("CLEAR", "RAIN", 0.0)
    cur, nxt, f = env.weather_at(cyc, 150, 60, 60)   # last hour of the CLEAR entry blends into RAIN
    assert (cur, nxt) == ("CLEAR", "RAIN") and f == pytest.approx(0.5)
    cur, nxt, f = env.weather_at(cyc, 190, 60, 60)   # RAIN (1 unit) blends into CLEAR over its whole hour
    assert (cur, nxt) == ("RAIN", "CLEAR") and f == pytest.approx(10 / 60)
    # wraps: the cycle is 6 units long; CLEAR -> CLEAR (same type) never blends
    assert env.weather_at(cyc, 6 * 60 + 10, 60, 60) == ("CLEAR", "RAIN", 0.0)
    cur, nxt, f = env.weather_at(cyc, 5 * 60 + 30, 60, 60)
    assert (cur, nxt, f) == ("CLEAR", "CLEAR", 0.0)


def test_tc_modifiers():
    t = """<timecycle_modifier_data>
    <modifier name="lightning" numMods="2" userFlags="0">
      <light_dir_mult>16.000 1.000</light_dir_mult>
      <sky_hdr>255.000 0.000</sky_hdr>
    </modifier>
    <modifier name="other" numMods="1" userFlags="0"><sky_hdr>1 1</sky_hdr></modifier>
    </timecycle_modifier_data>"""
    m = env.parse_tc_modifiers(t, {"lightning"})
    assert list(m) == ["lightning"]
    assert m["lightning"]["light_dir_mult"] == [16.0, 1.0]


def test_attr_xml_settings():
    t = """<rage__ptxgpuDropEmitterSettings>
      <boxSize x="45.000000" y="35.000000" z="18.000000" />
      <lifeMinMax x="5.000000" y="8.000000" />
      <clampToGround value="false" />
    </rage__ptxgpuDropEmitterSettings>"""
    d = env.parse_attr_xml(t)
    assert d["boxSize"] == [45.0, 35.0, 18.0]
    assert d["lifeMinMax"] == [5.0, 8.0]
    assert d["clampToGround"] is False


# -- LOD lights --------------------------------------------------------------

def test_decode_lod_lights():
    pos = np.array([[100.0, 200.0, 30.0], [-5.0, 7.0, 1.0]])
    direction = np.array([[0.0, 0.0, -1.0], [0.0, 1.0, 0.0]])
    rgbi = [0xAAFFBF25, 0x55102030]
    time_state = [0x09F0003F, 0x04FFFFFF]  # street spot 20-06 h; point light all day
    out = env.decode_lod_lights(direction, [17.0, 5.0], [128.0, 8.0], time_state, [14, 0], [85, 255], [64, 0],
                                pos, rgbi, category=1)
    assert out.shape == (2, env.LIGHT_FLOATS)
    # GTA (x, y, z) -> Godot (x, z, -y)
    assert list(out[0, 0:3]) == [100.0, 30.0, -200.0]
    assert list(out[0, 3:6]) == [0.0, -1.0, -0.0]
    assert out[0, 6] == pytest.approx(1.0) and out[0, 7] == pytest.approx(0xBF / 255) and out[0, 8] == pytest.approx(0x25 / 255)
    assert out[0, 9] == pytest.approx(32.0)            # byte 170 x 48 / 255: prop_streetlight_01's intensity 32
    assert out[0, 12] == pytest.approx(14 * 180 / 255)  # cone inner, deg
    assert out[0, 10] == 17.0 and out[0, 11] == 128.0
    assert int(out[0, 15]) == 0xF0003F
    st = int(out[0, 16])
    assert st & env.STATE_STREETLIGHT and env.light_type(out[0, 16]) == LIGHT_SPOT and st >> 8 == 1
    assert env.light_type(out[1, 16]) == 1 and not (st := int(out[1, 16])) & env.STATE_STREETLIGHT
    # hours: street light on at 20..23 and 0..5, off at 6..19
    assert [h for h in range(24) if env.light_on(out[0, 15], h)] == [0, 1, 2, 3, 4, 5, 20, 21, 22, 23]
    assert all(env.light_on(out[1, 15], h) for h in range(24))
    assert env.light_on(out[0, 15], 20.99) and not env.light_on(out[0, 15], 19.99)


def test_hour_flags_survive_float32():
    # 24-bit hour masks are stored as float32 in lights.bin: exact
    for m in (0xFFFFFF, 0xF0003F, 0xE0007F, 0x800001):
        assert int(np.float32(m)) == m


# -- CLightAttr (drawable lights) --------------------------------------------

def _light_bytes(**kw) -> bytes:
    b = bytearray(LIGHT_ATTR_SIZE)
    struct.pack_into("<3f", b, 0x08, *kw.get("pos", (0.1, 0.2, 0.3)))
    struct.pack_into("<4B", b, 0x18, 255, 104, 0, 7)
    struct.pack_into("<fIHBB", b, 0x1C, 32.0, 0x580, 29567, LIGHT_SPOT, 3)
    struct.pack_into("<Iff", b, 0x28, 0xF0003F, 18.0, 96.0)
    struct.pack_into("<4f", b, 0x34, 0.0, 0.0, 1.0, -2.0)
    struct.pack_into("<B", b, 0x44, 9)
    struct.pack_into("<ff3BB", b, 0x4C, 0.5, 1.5, 10, 20, 30, 0xAB)
    struct.pack_into("<fff4B", b, 0x58, 0.25, 3.0, 2.0, 40, 50, 60, 70)
    struct.pack_into("<fff", b, 0x68, 0.1, 0.13, 0.3)
    struct.pack_into("<3f3fff3fI", b, 0x74, 0.0, -0.26, -0.97, 1.0, 0.0, 0.0, 10.0, 70.0, 0.5, 0.6, 0.7, 0xDEADBEEF)
    return bytes(b)


def test_light_attr_layout():
    la = parse_light_attr(_light_bytes())
    assert la.position == pytest.approx((0.1, 0.2, 0.3))
    assert la.colour == (255, 104, 0) and la.flashiness == 7
    assert la.intensity == 32.0 and la.flags == 0x580 and la.bone_id == 29567
    assert la.light_type == LIGHT_SPOT and la.group_id == 3
    assert la.time_flags == 0xF0003F and la.falloff == 18.0 and la.falloff_exponent == 96.0
    assert la.culling_plane == (0.0, 0.0, 1.0, -2.0) and la.shadow_blur == 9
    assert la.volume_intensity == 0.5 and la.volume_size_scale == 1.5
    assert la.volume_outer_colour == (10, 20, 30) and la.light_hash == 0xAB
    assert la.volume_outer_intensity == 0.25 and la.corona_size == 3.0 and la.volume_outer_exponent == 2.0
    assert (la.light_fade_distance, la.shadow_fade_distance, la.specular_fade_distance, la.volumetric_fade_distance) == (40, 50, 60, 70)
    assert la.corona_intensity == pytest.approx(0.13) and la.corona_z_bias == pytest.approx(0.3)
    assert la.direction == pytest.approx((0.0, -0.26, -0.97)) and la.tangent == (1.0, 0.0, 0.0)
    assert (la.cone_inner, la.cone_outer) == (10.0, 70.0)
    assert la.extent == pytest.approx((0.5, 0.6, 0.7)) and la.projected_texture == 0xDEADBEEF


def test_light_position_follows_its_bone():
    la = parse_light_attr(_light_bytes(pos=(0.0, 0.0, 0.5)))
    bones = [Bone("root", 0, 0, -1, 0, (0, 0, 0, 1), (0, 0, 0), (1, 1, 1)),
             Bone("lamp", 29567, 1, 0, 0, (0, 0, 0, 1), (0.0, 1.5, 7.0), (1, 1, 1))]
    d = Drawable("lamp_post", [], {}, (0, 0, 0, 0), (0, 0, 0, 0), (0, 0, 0), 1.0, (0, 0, 0), (1, 1, 1),
                 skeleton=Skeleton(bones))
    assert light_local_position(d, la) == pytest.approx([0.0, 1.5, 7.5])
    d.skeleton = None
    assert light_local_position(d, la) == pytest.approx([0.0, 0.0, 0.5])


def test_lod_light_scales_match_drawable_lights():
    # the quantised LOD-light fields map back onto the CLightAttr values they were made from
    la = parse_light_attr(_light_bytes())
    assert round(la.intensity / env.LOD_INTENSITY_SCALE) == 170
    assert round(la.cone_inner / env.LOD_ANGLE_SCALE) == 14
    assert math.isclose(env.LOD_ANGLE_SCALE * 255, 180.0)


def test_hd_light_match_by_world_position():
    # one LOD light (lights.bin row, Godot coordinates) over an entity whose drawable carries it as a CLightAttr
    la = parse_light_attr(_light_bytes(pos=(0.0, 0.0, 0.5)))
    ents = np.zeros(2, dtype=np.dtype([("archetype", "<u4"), ("pos", "<f4", (3,)), ("rot", "<f4", (4,)),
                                       ("scale_xy", "<f4"), ("scale_z", "<f4"), ("lod_dist", "<f4")]))
    ents[0] = (7, (100.0, 200.0, 10.0), (0, 0, 0, 1), 1.0, 1.0, 80.0)
    ents[1] = (8, (101.0, 200.0, 10.0), (0, 0, 0, 1), 1.0, 1.0, 60.0)   # no lights
    lights = {7: [(np.array(la.position, np.float64), np.array(la.direction), la)], 8: []}
    lod = np.zeros((2, env.LIGHT_FLOATS), np.float32)
    lod[0, :3] = (100.0, 10.5, -200.0)            # GTA (100, 200, 10.5)
    lod[0, 16] = float(2 << 2)                    # spot
    lod[1, :3] = (130.0, 10.5, -200.0)            # nothing there
    lod[1, 16] = float(2 << 2)
    out = env.match_hd_lights(lod, ents, lambda h: lights.get(h, []), log=lambda *_: None)
    assert out.shape == (2, env.HD_FLOATS)
    assert out[0, 0] == 1.0 and out[1, 0] == 0.0
    assert out[0, 1] == pytest.approx(3.0) and out[0, 2] == pytest.approx(0.13) and out[0, 3] == pytest.approx(0.3)
    assert int(out[0, 4]) == 0xF0003F and out[0, 13] == pytest.approx(80.0)
    # a point light at the same place is not the spot's match
    lod[0, 16] = float(1 << 2)
    assert env.match_hd_lights(lod, ents, lambda h: lights.get(h, []), log=lambda *_: None)[0, 0] == 0.0


def test_lensflare_xml():
    xml = """<?xml version="1.0" encoding="UTF-8"?>
<CLensFlareSettings>
  <arrFlareTypeFX>
    <Item>
      <arrFlareFX>
        <Item>
          <fDistFromLight value="-2.400000" />
          <fSize value="0.020000" />
          <fIntensityScale value="66.599998" />
          <fIntensityFade value="-431602080.000000" />
          <bAnimorphicBehavesLikeArtefact value="false" />
          <color value="0xFF0066FF" />
          <nTexture value="1" />
          <nSubGroup value="4" />
        </Item>
      </arrFlareFX>
    </Item>
  </arrFlareTypeFX>
  <fArtefactScaleFactor value="6.000000" />
</CLensFlareSettings>"""
    d = env.parse_lensflare_xml(xml)
    (e,) = d["elements"]
    assert e["fDistFromLight"] == pytest.approx(-2.4) and e["nSubGroup"] == 4.0 and e["nTexture"] == 1.0
    assert e["color"] == [1.0, 0.4, 0.0] and e["fIntensityFade"] == 0.0 and e["bAnimorphicBehavesLikeArtefact"] is False
    assert d["settings"] == {"fArtefactScaleFactor": 6.0}


# -- pack v3 vertex encoding (build_quest_pack) --------------------------------

def test_emissive_code_round_trip():
    import build_quest_pack as q
    for mult, night in ((1.0, False), (4.5, True), (127.0, False), (0.01, True)):
        code = q.emissive_code(mult, night)
        assert code <= -2.0
        h = float(np.float16(code))       # stored as a half float
        assert h == code
        c = -h - 1.0                      # the shaders' decode (gta_env_vertex)
        is_night = c >= 1023.5
        qv = c - (1024.0 if is_night else 0.0)
        assert is_night == night
        assert qv / 8.0 == pytest.approx(min(max(round(mult * 8), 1), 1023) / 8.0)


def test_classify_marks_emissive_shaders():
    import build_quest_pack as q
    kind, info = q.classify({"shader": "normal_spec_reflect_emissivenight", "textures": {"DiffuseSampler": "win"},
                             "params": {"emissiveMultiplier": [6.0, 0, 0, 0]}, "bucket": 0})
    assert kind == q.OPAQUE and info["emissive"] == 6.0 and info["night"] is True
    _kind, info = q.classify({"shader": "emissive", "textures": {"DiffuseSampler": "sign"}, "params": {}, "bucket": 0})
    assert info["emissive"] == 1.0 and info["night"] is False
    _kind, info = q.classify({"shader": "default", "textures": {"DiffuseSampler": "a"}, "params": {}, "bucket": 0})
    assert "emissive" not in info



def _glb_quad(shader: str, params: dict, colour_g: int):
    """A one-quad glTF document (+ binary) as gta5.export writes them."""
    pos = np.array([[0, 0, 0], [1, 0, 0], [1, 1, 0], [0, 1, 0]], np.float32)
    nrm = np.tile(np.array([0, 0, 1], np.float32), (4, 1))
    col = np.tile(np.array([200, colour_g, 0, 255], np.uint8), (4, 1))
    uv = np.zeros((4, 2), np.float32)
    idx = np.array([0, 1, 2, 0, 2, 3], np.uint32)
    blobs, views, accs = [], [], []
    off = 0
    for arr, ctype, typ in ((pos, 5126, "VEC3"), (nrm, 5126, "VEC3"), (col, 5121, "VEC4"), (uv, 5126, "VEC2"), (idx, 5125, "SCALAR")):
        b = arr.tobytes()
        views.append({"buffer": 0, "byteOffset": off, "byteLength": len(b)})
        accs.append({"bufferView": len(views) - 1, "componentType": ctype, "count": len(arr), "type": typ})
        blobs.append(b)
        off += len(b)
    doc = {"accessors": accs, "bufferViews": views,
           "materials": [{"extras": {"shader": shader, "textures": {"DiffuseSampler": "win"}, "params": params, "bucket": 0}}],
           "meshes": [{"name": "high", "primitives": [{"attributes": {"POSITION": 0, "NORMAL": 1, "COLOR_0": 2, "TEXCOORD_0": 3},
                                                       "indices": 4, "material": 0}]}]}
    return doc, b"".join(blobs)


class _Pages:
    def layer(self, arr, key):
        return "o512", 7


def test_merge_writes_pack_v3_vertex_data():
    import build_quest_pack as q
    q._GLB_CACHE["synthetic_window"] = _glb_quad("normal_spec_emissivenight", {"emissiveMultiplier": [2.0, 0, 0, 0]}, 128)
    q._GLB_CACHE["synthetic_wall"] = _glb_quad("default", {}, 51)
    xf = [1, 0, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0]
    surfs, _g = q.merge_unit(_Pages(), [("synthetic_window", "high", xf), ("synthetic_wall", "high", xf)], 1.5)
    acc = surfs[(q.OPAQUE, "o512")]
    (_p0, _n0, _c0, _uv0, ex0, lay0, _i0, _u0), (_p1, _n1, _c1, _uv1, ex1, lay1, _i1, _u1) = [p[:8] for p in acc.prims]
    # emissive night window: layer kept in x, emissive code in y
    assert float(lay0[0, 0]) == 7.0 and float(lay0[0, 1]) == q.emissive_code(2.0, True)
    # plain wall: y >= 0 (no emissive; pack v8: 0, z / w the detail map, none here),
    # artificial AO = vertex g x 254 / 255
    assert float(lay1[0, 0]) == 7.0 and float(lay1[0, 1]) >= 0.0 and float(lay1[0, 2]) == 0.0
    assert int(ex0[0, 3]) == round(128 * 254 / 255) and int(ex1[0, 3]) == round(51 * 254 / 255)
    assert int(ex0[:, 3].max()) <= 254   # 255 stays reserved for decals
    del q._GLB_CACHE["synthetic_window"], q._GLB_CACHE["synthetic_wall"]


def test_merge_rotates_normals_with_the_placement():
    """A quad facing +Z placed with a yaw: its merged normals face the way the
    placed quad does (the inverse transpose of the placement), for turned,
    scaled and mirrored placements alike (packs before MERGE_VERSION 9 turned
    them the other way)."""
    import build_quest_pack as q
    q._GLB_CACHE["synthetic_quad"] = _glb_quad("default", {}, 51)
    for yaw, scale, mirror in ((90.0, 1.0, 1.0), (30.0, 1.0, 1.0), (-115.0, 2.5, 1.0), (60.0, 1.0, -1.0)):
        c, s = np.cos(np.radians(yaw)), np.sin(np.radians(yaw))
        # Godot basis columns (x, y, z axes) of a yaw about +Y, scaled, optionally mirrored in x
        bx = np.array([c, 0.0, -s]) * scale * mirror
        by = np.array([0.0, 1.0, 0.0]) * scale
        bz = np.array([s, 0.0, c]) * scale
        xf = list(bx) + list(by) + list(bz) + [10.0, 0.0, -4.0]
        surfs, _g = q.merge_unit(_Pages(), [("synthetic_quad", "high", xf)], 1.0)
        p, n, _c, _uv, _ex, _lay, idx, _u = surfs[(q.OPAQUE, "o512")].prims[0][:8]
        want = np.array([s, 0.0, c])   # the placed quad faces +Z turned by the yaw
        assert np.allclose(n, want, atol=1e-5), (yaw, scale, mirror, n[0])
        # and the vertex normals agree with the faces' winding (Godot: clockwise front faces)
        t = np.asarray(idx).reshape(-1, 3)
        fn = np.cross(p[t[:, 2]] - p[t[:, 0]], p[t[:, 1]] - p[t[:, 0]])
        assert (np.einsum("ij,j->i", fn, want) > 0).all(), (yaw, scale, mirror)
    del q._GLB_CACHE["synthetic_quad"]


def test_interior_reflection_only_rule():
    import interiors
    assert not interiors.reflection_only(0x21180000)   # v_57_franklin_int (shell): bits 24 + 29
    assert interiors.reflection_only(0x20580000)       # mirror proxy: bits 22 + 29
    assert interiors.reflection_only(0x2580000)        # v_57_reflect: bit 25
    assert not interiors.reflection_only(0)



def test_time_archetypes_grouped_by_hour_mask():
    import build_quest_pack as q
    def node(i, hours, drop=False):
        return q.Node(id=i, level=0, lod_level=0, pos=np.zeros(3), arch=i, xf=[0] * 12, lod_dist=50.0, num_children=0,
                      hours=hours, drop=drop)
    nodes = [node(0, 0), node(1, 0xF0003F), node(2, 0xE0007F), node(3, 0xF0003F), node(4, 0xF0003F, drop=True)]
    g = q.group_timed(nodes, [0, 1, 2, 3, 4])
    assert g == {0xE0007F: [2], 0xF0003F: [1, 3]}   # always-drawn and dropped entities stay out


def test_popzone_urban_boxes():
    text = "zone\nPbox4, 119.43, -1158.02, 0.0, 199.43, -722.913, 1250.0, PBOX, 0\nVesBe3, -1264.37, -1556.8, 1.9625, -1160.64, -1425.4, 1251.96, Beach, 0\nend\n"
    assert env.parse_popzone_boxes(text, ("PBOX",)) == [[119.43, -1158.02, 199.43, -722.913]]
    assert env.parse_popzone_boxes(text, ()) == []
