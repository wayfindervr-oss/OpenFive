"""Audio metadata (.rel: dat4/10/15/16/22/54/149/150/151) reader.

Layout learned from CodeWalker's public ``RelFile.cs`` (read for behaviour,
nothing copied; see THIRD_PARTY.md), re-expressed as compact field specs and
checked against every item in the user's install: an item counts as parsed
only when its spec consumes exactly the item's bytes.

File (little-endian)::

    u32 type (4, 10, 15, 16, 22, 54, 149, 150, 151)
    u32 data_length, data[data_length]       (data starts with a u32 version-ish value)
    u32 nametable_length, u32 name_count, u32 name_offsets[name_count], names (NUL-terminated)
    u32 index_count, index[index_count]      12 bytes: u32 name_hash, u32 offset, u32 length
                                             (audioconfig.dat4: u32 2524, then
                                              u8 len, char[len], u32 offset, u32 length)
    u32 hash_table_count, u32 offsets[]      offsets of hashes inside data (for patching)
    u32 pack_table_count, u32 offsets[]      offsets of wave-container hashes

Item = ``data[offset : offset + length]``; its first byte is the type id.

* dat54 (sounds): u8 type, then a variable "sound header" whose fields are
  present per bit of its first u32 (each byte of that u32 equal to 0xAA means
  "none of these 8"), then the per-type body.
* dat10/15/16/22: u32 (type | nametable_offset << 8), u32 flags, body.
* dat149/150/151 (game objects): u32 (type | nametable_offset << 8), body.
* dat4 speech: 8 bytes (type 4: u32 head, u32 hash) or 12 (type 8: + container).

Units used by the sound graph (RAGE conventions, see FORMATS.md "Audio"):
volume in mB (1/100 dB), pitch in cents, times in ms, LPF/HPF in Hz,
pan in degrees.
"""

from __future__ import annotations

import struct
from dataclasses import dataclass, field
from typing import Any, Callable

from .hashes import joaat

# ---------------------------------------------------------------------------
# Spec mini-language
#
#   (name, "I")                 scalar (struct code: B b H h I i f)
#   (name, "3f")                tuple of scalars
#   (name, "s7")                .NET BinaryReader string (7-bit length prefix)
#   (name, "c32")               fixed 32-byte ASCII string
#   (name, "x3")                3 bytes skipped
#   (name, "[B]", "I")          count (u8) then that many scalars
#   (name, "[i]", spec)         count (i32) then that many records
#   (name, "*", spec, n)        exactly n records (no count)
#   (name, "align16", 12)       skip to the next multiple of 16 of (count * 12)
# ---------------------------------------------------------------------------

Spec = list[tuple]


class RelParseError(Exception):
    pass


class _R:
    __slots__ = ("d", "p", "end")

    def __init__(self, d: bytes, p: int, end: int) -> None:
        self.d, self.p, self.end = d, p, end

    def take(self, fmt: str) -> tuple:
        n = struct.calcsize("<" + fmt)
        if self.p + n > self.end:
            raise RelParseError(f"read past item end ({fmt} at {self.p})")
        v = struct.unpack_from("<" + fmt, self.d, self.p)
        self.p += n
        return v

    def one(self, fmt: str) -> Any:
        return self.take(fmt)[0]

    def string7(self) -> str:
        n = 0
        shift = 0
        while True:
            b = self.one("B")
            n |= (b & 0x7F) << shift
            shift += 7
            if not b & 0x80:
                break
        if self.p + n > self.end:
            raise RelParseError("string past item end")
        s = self.d[self.p : self.p + n].decode("latin-1")
        self.p += n
        return s


def _read_spec(r: _R, spec: Spec, out: dict) -> dict:
    for item in spec:
        name, kind = item[0], item[1]
        if kind.startswith("["):
            cnt = r.one(kind[1:-1])
            sub = item[2]
            if isinstance(sub, str):
                k = int(sub[:-1]) if len(sub) > 1 else 1
                vals = r.take(f"{cnt * k}{sub[-1]}") if cnt else ()
                out[name] = list(vals) if k == 1 else [tuple(vals[i : i + k]) for i in range(0, len(vals), k)]
            else:
                out[name] = [_read_spec(r, sub, {}) for _ in range(cnt)]
        elif kind == "*":
            out[name] = [_read_spec(r, item[2], {}) for _ in range(item[3])]
        elif kind == "s7":
            out[name] = r.string7()
        elif kind.startswith("c"):
            n = int(kind[1:])
            raw = r.take(f"{n}s")[0]
            out[name] = raw.split(b"\0", 1)[0].decode("latin-1")
        elif kind.startswith("x"):
            r.take(f"{int(kind[1:])}x")
        elif kind == "align16":
            ref = out[item[2]]
            used = len(ref) * item[3]
            pad = (16 - used % 16) % 16
            r.take(f"{pad}x") if pad else None
        elif kind[0].isdigit():
            out[name] = r.take(kind)
        else:
            out[name] = r.one(kind)
    return out


# ---------------------------------------------------------------------------
# dat54 sounds
# ---------------------------------------------------------------------------

# Sound header: bit -> (field, struct code). Bits are grouped by byte; a byte
# equal to 0xAA in the flags means none of its 8 fields are present.
SOUND_HEADER_FIELDS: tuple[tuple[str, str], ...] = (
    ("flags2", "I"), ("max_header_size", "H"), ("volume", "h"), ("volume_var", "H"),
    ("pitch", "h"), ("pitch_var", "H"), ("pan", "H"), ("pan_var", "H"),
    ("predelay", "h"), ("predelay_var", "H"), ("start_offset", "i"), ("start_offset_var", "i"),
    ("attack", "H"), ("release", "H"), ("doppler", "H"), ("category", "I"),
    ("lpf", "H"), ("lpf_var", "H"), ("hpf", "H"), ("hpf_var", "H"),
    ("volume_curve", "I"), ("volume_curve_scale", "h"), ("volume_curve_plateau", "B"), ("speaker_mask", "B"),
    ("effect_route", "B"), ("predelay_variable", "I"), ("start_offset_variable", "I"), ("small_reverb", "H"),
    ("medium_reverb", "H"), ("large_reverb", "H"), ("unk30", "H"), ("unk31", "H"),
)


def read_sound_header(r: _R) -> dict:
    flags = r.one("I")
    h: dict[str, Any] = {"flags": flags}
    for byte in range(4):
        if (flags >> (8 * byte)) & 0xFF == 0xAA:
            continue
        for bit in range(8 * byte, 8 * byte + 8):
            if flags & (1 << bit):
                name, fmt = SOUND_HEADER_FIELDS[bit]
                h[name] = r.one(fmt)
    return h


CHILDREN = ("children", "[B]", "I")

DAT54: dict[int, tuple[str, Spec]] = {
    1: ("LoopingSound", [("loop_count", "h"), ("loop_count_var", "h"), ("loop_point", "h"), ("child", "I"), ("loop_count_variable", "I")]),
    2: ("EnvelopeSound", [
        ("attack", "H"), ("attack_var", "H"), ("decay", "H"), ("decay_var", "H"), ("sustain", "B"), ("sustain_var", "B"),
        ("hold", "i"), ("hold_var", "H"), ("release", "i"), ("release_var", "i"), ("attack_curve", "I"),
        ("decay_curve", "I"), ("release_curve", "I"), ("attack_variable", "I"), ("decay_variable", "I"),
        ("sustain_variable", "I"), ("hold_variable", "I"), ("release_variable", "I"), ("child", "I"),
        ("mode", "i"), ("output_variable", "I"), ("output_min", "f"), ("output_max", "f")]),
    3: ("TwinLoopSound", [
        ("min_swap", "H"), ("max_swap", "H"), ("min_xfade", "H"), ("max_xfade", "H"), ("xfade_curve", "I"),
        ("min_swap_variable", "I"), ("max_swap_variable", "I"), ("min_xfade_variable", "I"),
        ("max_xfade_variable", "I"), CHILDREN]),
    4: ("SpeechSound", [("last_variation", "i"), ("dynamic_field", "I"), ("voice", "I"), ("context", "s7")]),
    5: ("OnStopSound", [("child", "I"), ("stop_sound", "I"), ("finished_sound", "I")]),
    6: ("WrapperSound", [("child", "I"), ("last_play_time", "i"), ("fallback", "I"), ("min_repeat", "h"),
                         ("variables", "[B]", [("name", "I"), ("value", "B")])]),
    7: ("SequentialSound", [CHILDREN]),
    8: ("StreamingSound", [("duration", "i"), CHILDREN]),
    9: ("RetriggeredOverlappedSound", [
        ("loop_count", "h"), ("loop_count_var", "H"), ("delay", "H"), ("delay_var", "H"),
        ("loop_count_variable", "I"), ("delay_variable", "I"), ("start_sound", "I"),
        ("retrigger_sound", "I"), ("stop_sound", "I")]),
    10: ("CrossfadeSound", [
        ("near", "I"), ("far", "I"), ("mode", "B"), ("min_dist", "f"), ("max_dist", "f"), ("hysteresis", "i"),
        ("curve", "I"), ("dist_variable", "I"), ("min_dist_variable", "I"), ("max_dist_variable", "I"),
        ("hysteresis_variable", "I"), ("xfade_variable", "I")]),
    11: ("CollapsingStereoSound", [
        ("left", "I"), ("right", "I"), ("min_dist", "f"), ("max_dist", "f"), ("min_dist_variable", "I"),
        ("max_dist_variable", "I"), ("xfade_override_variable", "I"), ("fe_left_pan_variable", "I"),
        ("fe_right_pan_variable", "I"), ("pan_damping", "f"), ("pan_damping_variable", "I"), ("mode", "B")]),
    12: ("SimpleSound", [("container", "I"), ("wave", "I"), ("wave_slot", "B")]),
    13: ("MultitrackSound", [CHILDREN]),
    14: ("RandomizedSound", [("history_index", "B"), ("history", "[B]", "B"),
                             ("variations", "[B]", [("sound", "I"), ("weight", "f")])]),
    15: ("EnvironmentSound", [("channel", "B")]),
    16: ("DynamicEntitySound", [("entities", "[B]", "I")]),
    17: ("SequentialOverlapSound", [("delay", "H"), ("delay_variable", "I"), ("direction", "I"), CHILDREN]),
    18: ("ModularSynthSound", [
        ("synth", "I"), ("preset", "I"), ("time_limit", "f"), ("virtualisation", "i"), ("track_count", "i"),
        ("environment_sounds", "4I"),
        ("exposed", "[i]", [("variable", "I"), ("parameter", "I"), ("value", "f")])]),
    19: ("GranularSound", [
        ("wave_slot", "i"),
        ("files", "*", [("container", "I"), ("wave", "I")], 6),
        ("channels", "*", [("output_buffer", "B"), ("clock_index", "B"), ("stretch_min_pitch", "B"),
                           ("stretch_max_pitch", "B"), ("max_loop_proportion", "f")], 6),
        ("loop_rand_rate", "f"), ("loop_rand_pitch", "f"), ("channel_volumes", "6h"), ("parent", "I"),
        ("clock", "[B]", "2f")]),
    20: ("DirectionalSound", [("child", "I"), ("inner_angle", "f"), ("outer_angle", "f"), ("rear_atten", "f"),
                              ("yaw", "f"), ("pitch", "f")]),
    21: ("KineticSound", [("child", "I"), ("mass", "f"), ("yaw", "f"), ("pitch", "f")]),
    22: ("SwitchSound", [("variable", "I"), CHILDREN]),
    23: ("VariableCurveSound", [("child", "I"), ("input", "I"), ("output", "I"), ("curve", "I")]),
    24: ("VariablePrintValueSound", [("variable", "I"), ("value", "s7")]),
    25: ("VariableBlockSound", [("child", "I"),
                                ("variables", "[B]", [("name", "I"), ("value", "f"), ("variance", "f"), ("type", "B")])]),
    26: ("IfSound", [("true_sound", "I"), ("false_sound", "I"), ("variable", "I"), ("condition", "B"),
                     ("value", "f"), ("rhs", "I")]),
    27: ("MathOperationSound", [("child", "I"), ("ops", "[B]", [
        ("op", "B"), ("imm1", "f"), ("param1", "I"), ("imm2", "f"), ("param2", "I"), ("imm3", "f"),
        ("param3", "I"), ("output", "I")])]),
    28: ("ParameterTransformSound", [("child", "I"), ("transforms", "[i]", [
        ("input", "I"), ("in_min", "f"), ("in_max", "f"), ("outputs", "[i]", [
            ("smooth_rate", "f"), ("type", "i"), ("output", "I"), ("out_min", "f"), ("out_max", "f"),
            ("points", "[i]", "2f")])])]),
    29: ("FluctuatorSound", [("child", "I"), ("fluctuators", "[i]", [
        ("mode", "B"), ("destination", "B"), ("output", "I"), ("inc_rate", "f"), ("dec_rate", "f"),
        ("band1_min", "f"), ("band1_max", "f"), ("band2_min", "f"), ("band2_max", "f"),
        ("intra_flip", "f"), ("inter_flip", "f"), ("min_switch", "f"), ("max_switch", "f"), ("initial", "f")])]),
    30: ("AutomationSound", [("fallback", "I"), ("rate", "f"), ("rate_var", "f"), ("rate_variable", "I"),
                             ("note_map", "I"), ("container", "I"), ("wave", "I"),
                             ("outputs", "[i]", [("channel", "i"), ("variable", "I")])]),
    31: ("ExternalStreamSound", [CHILDREN]),  # + 2 or 4 env sound hashes, see _dat54_tail
    32: ("SoundSet", [("sounds", "[i]", [("script_name", "I"), ("sound", "I")])]),
    33: ("AutomationNoteMapSound", [("ranges", "[B]", [("first", "B"), ("last", "B"), ("mode", "B"), ("sound", "I")])]),
    34: ("SoundSetList", [("sets", "[I]", "I")]),
    35: ("SoundHashList", [("unk", "H"), ("sounds", "[I]", "I")]),
}


def sound_children(item: "RelItem") -> list[int]:
    """Every sound hash this dat54 sound references (0 entries dropped)."""
    f = item.fields
    out: list[int] = []
    for k in ("child", "stop_sound", "finished_sound", "fallback", "start_sound", "retrigger_sound",
              "near", "far", "left", "right", "true_sound", "false_sound", "parent", "note_map"):
        v = f.get(k)
        if v:
            out.append(v)
    out += [c for c in f.get("children", []) if c]
    out += [v["sound"] for v in f.get("variations", []) if v["sound"]]
    out += [v["sound"] for v in f.get("sounds", []) if isinstance(v, dict) and v["sound"]]
    out += [v["sound"] for v in f.get("ranges", []) if v["sound"]]
    out += [c for c in f.get("environment_sounds", ()) if c]
    out += [c for c in f.get("env_sounds", ()) if c]
    return out


# ---------------------------------------------------------------------------
# dat16 curves, dat22 categories, dat15 mixer, dat10 synth, dat4
# ---------------------------------------------------------------------------

MINMAX = [("min_input", "f"), ("max_input", "f")]
DAT16: dict[int, tuple[str, Spec]] = {
    1: ("ConstantCurve", MINMAX + [("value", "f")]),
    2: ("LinearCurve", MINMAX + [("left", "2f"), ("right", "2f")]),
    3: ("LinearDbCurve", MINMAX + [("left", "2f"), ("right", "2f")]),
    4: ("PiecewiseLinearCurve", MINMAX + [("points", "[I]", "2f")]),
    5: ("EqualPowerCurve", MINMAX + [("flip", "i")]),
    6: ("ValueTableCurve", MINMAX + [("values", "[i]", "f")]),
    7: ("ExponentialCurve", MINMAX + [("flip", "i"), ("exponent", "f")]),
    8: ("DecayingExponentialCurve", MINMAX + [("hscale", "f")]),
    9: ("DecayingSquaredExponentialCurve", MINMAX + [("hscale", "f")]),
    10: ("SineCurve", MINMAX + [("start_phase", "f"), ("end_phase", "f"), ("frequency", "f"),
                                ("vscale", "f"), ("voffset", "f")]),
    12: ("OneOverXSquaredCurve", MINMAX + [("hscale", "f")]),
    13: ("DefaultDistanceAttenuationCurve", MINMAX),
    15: ("DistanceAttenuationValueTableCurve", MINMAX + [("values", "[i]", "f")]),
}

DAT22: dict[int, tuple[str, Spec]] = {
    0: ("Category", [
        ("parent_overrides", "h"), ("volume", "h"), ("pitch", "h"), ("lpf", "h"), ("lpf_distance_curve", "I"),
        ("hpf", "h"), ("hpf_distance_curve", "I"), ("distance_rolloff_scale", "h"), ("plateau_rolloff_scale", "h"),
        ("occlusion_damping", "h"), ("env_filter_damping", "h"), ("source_reverb_damping", "h"),
        ("distance_reverb_damping", "h"), ("interior_reverb_damping", "h"), ("env_loudness", "h"),
        ("underwater_wet", "h"), ("stoned_wet", "h"), ("timer", "B"), ("subcategories", "[B]", "I")]),
}

DAT15: dict[int, tuple[str, Spec]] = {
    0: ("Patch", [("fade_in", "h"), ("fade_out", "h"), ("predelay", "f"), ("duration", "f"),
                  ("apply_curve", "I"), ("apply_variable", "I"), ("apply_smooth_rate", "f"),
                  ("categories", "[B]", [("category", "I"), ("volume", "h"), ("volume_invert", "B"),
                                         ("lpf", "h"), ("hpf", "h"), ("pitch", "h"), ("frequency", "f"),
                                         ("pitch_invert", "B"), ("rolloff", "f")])]),
    1: ("SceneState", [("items", "[B]", [("a", "I"), ("b", "I")])]),
    2: ("Scene", [("on_stop_scene", "I"), ("patches", "[B]", [("patch", "I"), ("group", "I")])]),
    3: ("Group", [("references", "I"), ("fade_time", "f"), ("map", "I")]),
    4: ("GroupList", [("groups", "[B]", "I")]),
    5: ("DynamicMixModuleSettings", [("fade_in", "H"), ("fade_out", "H"), ("apply_variable", "I"),
                                     ("duration", "I"), ("module_settings", "I")]),
    6: ("SceneVariableModuleSettings", [("scene_variable", "I"), ("curve", "I"), ("input", "B"),
                                        ("scale_min", "f"), ("scale_max", "f")]),
    7: ("SceneTransitionModuleSettings", [("input", "B"), ("threshold", "f"), ("transition", "I")]),
    8: ("VehicleCollisionModuleSettings", [("input", "B"), ("transition", "I")]),
    9: ("GroupMap", [("items", "[H]", [("category", "I"), ("map_to", "I")])]),
}

DAT10: dict[int, tuple[str, Spec]] = {
    1: ("SynthPreset", [("variables", "[B]", [("name", "I"), ("value1", "f"), ("value2", "f")])]),
    3: ("Synth", [("buffers", "i"), ("registers", "i"), ("outputs", "i"), ("output_indices", "4B"),
                  ("bytecode", "[i]", "B"), ("state_blocks", "i"), ("runtime_cost", "i")]),  # fixed below
}

DAT4_CONFIG: dict[int, tuple[str, Spec]] = {
    0: ("Int", [("value", "i")]),
    1: ("UnsignedInt", [("value", "I")]),
    2: ("Float", [("value", "f")]),
    3: ("String", [("value", "c64")]),
    5: ("Vector3", [("pad", "x8"), ("value", "3f"), ("pad2", "x4")]),
    8: ("WaveSlot", [("load_type", "i"), ("max_header_size", "I"), ("size", "I"), ("static_bank", "I"),
                     ("max_metadata_size", "I"), ("max_data_size", "I")]),
    9: ("WaveSlotsList", [("slots", "[i]", "I")]),
}

# ---------------------------------------------------------------------------
# dat151 game objects (subset needed for playback; the rest are reported)
# ---------------------------------------------------------------------------

V3P = "4f"  # vector3 + padding float
DAT151: dict[int, tuple[str, Spec]] = {
    3: ("CarAudioSettings", [
        ("flags", "I"), ("engine", "I"), ("granular_engine", "I"), ("horn_sounds", "I"), ("door_open", "I"),
        ("door_close", "I"), ("boot_open", "I"), ("boot_close", "I"), ("roll_sound", "I"),
        ("brake_squeak_factor", "f"), ("suspension_up", "I"), ("suspension_down", "I"),
        ("min_susp_comp", "f"), ("max_susp_comp", "f"), ("vehicle_collisions", "I"), ("car_make", "I"),
        ("car_model", "I"), ("car_category", "I"), ("scanner_settings", "I"), ("jump_land", "I"),
        ("damaged_jump_land", "I"), ("jump_land_min", "I"), ("jump_land_max", "I"), ("volume_category", "B"),
        ("gps_type", "B"), ("radio_type", "B"), ("radio_genre", "B"), ("indicator_on", "I"),
        ("indicator_off", "I"), ("handbrake", "I"), ("gps_voice", "B"), ("ambient_radio_vol", "b"),
        ("radio_leakage", "B"), ("pad", "x1"), ("parking_tone", "I"), ("roof_stuck", "I"),
        ("passby_front", "I"), ("passby_back", "I"), ("fire_audio", "I"), ("startup_revs", "I"),
        ("wind_noise", "I"), ("passby_front_side", "I"), ("passby_back_side", "I"),
        ("max_rolloff_player", "f"), ("max_rolloff_npc", "f"), ("convertible_roof", "I"),
        ("offroad_rumble_vol", "i"), ("siren_sounds", "I"), ("alt_granular_engines", "I"),
        ("alt_granular_prob", "f"), ("stop_start_prob", "I"), ("npc_road_noise", "I"),
        ("npc_road_noise_highway", "I"), ("forklift", "I"), ("turret", "I"), ("clatter_type", "i"),
        ("digger", "I"), ("tow_truck", "I"), ("engine_type", "i"), ("electric_engine", "I"),
        ("openness", "f"), ("reverse_warning", "I"), ("random_damage", "i"), ("wind_cloth", "I"),
        ("shutdown_sound", "I"), ("clatter_sensitivity", "f"), ("clatter_boost", "i"),
        ("chassis_stress_sensitivity", "f"), ("chassis_stress_boost", "i")]),
    4: ("VehicleEngineAudioSettings", [(n, "i" if n.endswith(("_volume", "_pitch", "_comp", "_atten", "_boost")) else "I") for n in (
        "master_volume", "max_cone_atten", "fx_comp", "npc_fx_comp", "low_engine_loop", "high_engine_loop",
        "low_exhaust_loop", "high_exhaust_loop", "revs_off_loop", "min_pitch", "max_pitch",
        "idle_engine_loop", "idle_exhaust_loop", "idle_min_pitch", "idle_max_pitch", "induction_loop",
        "induction_min_pitch", "induction_max_pitch", "turbo_whine", "turbo_min_pitch", "turbo_max_pitch",
        "dump_valve", "dump_valve_prob", "turbo_spinup_speed", "gear_trans_loop", "gear_trans_min_pitch",
        "gear_trans_max_pitch", "gt_throttle_volume", "ignition", "engine_shutdown", "cooling_fan",
        "exhaust_pops", "start_loop", "master_turbo_volume", "master_transmission_volume",
        "engine_startup", "engine_synth_def", "engine_synth_preset", "exhaust_synth_def",
        "exhaust_synth_preset", "engine_submix", "exhaust_submix", "upgraded_transmission_boost",
        "upgraded_gear_change_int", "upgraded_gear_change_ext", "upgraded_engine_boost",
        "upgraded_engine_synth_def", "upgraded_engine_synth_preset", "upgraded_exhaust_boost",
        "upgraded_exhaust_synth_def", "upgraded_exhaust_synth_preset", "upgraded_dump_valve",
        "upgraded_turbo_boost", "upgraded_gear_trans_loop", "upgraded_turbo_whine",
        "upgraded_induction_loop", "upgraded_exhaust_pops")]),
    6: ("StaticEmitter", [
        ("flags", "I"), ("child", "I"), ("radio_station", "I"), ("position", "3f"), ("min_dist", "f"),
        ("max_dist", "f"), ("emitted_volume", "i"), ("lpf", "H"), ("hpf", "H"), ("rolloff", "H"), ("pad", "x2"),
        ("interior", "I"), ("room", "I"), ("radio_station_for_score", "I"), ("max_leakage", "f"),
        ("min_leakage_dist", "H"), ("max_leakage_dist", "H"), ("alarm", "I"), ("on_break", "I"),
        ("max_path_depth", "B"), ("small_reverb", "B"), ("medium_reverb", "B"), ("large_reverb", "B"),
        ("min_time", "H"), ("max_time", "H"), ("broken_health", "f"), ("undamaged_health", "f")]),
    7: ("EntityEmitter", [
        ("flags", "I"), ("sound", "I"), ("max_dist", "f"), ("business_hours_prob", "f"), ("evening_prob", "f"),
        ("night_prob", "f"), ("cone_inner", "f"), ("cone_outer", "f"), ("cone_max_atten", "f"),
        ("stop_after_loud", "I"), ("max_path_depth", "B"), ("pad", "x3"), ("broken_health", "f")]),
    24: ("RadioStationList", [("stations", "[I]", "I")]),
    25: ("RadioStationSettings", [
        ("flags", "I"), ("wheel_position", "I"), ("next_station_ptr", "I"), ("genre", "B"),
        ("ambient_radio_vol", "b"), ("name", "c32"), ("pad", "x2"), ("track_lists", "[I]", "I")]),
    26: ("RadioStationTrackList", [
        ("flags", "I"), ("category", "B"), ("pad0", "x8"), ("history_count", "B"), ("pad1", "x4"),
        ("history", "10I"), ("total_tracks", "I"), ("next_ptr", "H"),
        ("tracks", "[I]", [("context", "I"), ("sound", "I")])]),
    27: ("RadioTrackCategoryData", [("items", "[i]", [("track", "i"), ("predelay", "i")])]),
    32: ("StaticEmitterList", [("emitters", "[I]", "I")]),
    37: ("AmbientZone", [
        ("flags", "I"), ("shape", "B"), ("pad0", "x3"), ("pad1", "x4"),
        ("act_centre", V3P), ("act_size", V3P), ("act_post_rot_offset", V3P), ("act_size_scale", V3P),
        ("act_rotation", "H"), ("pad2", "x14"),
        ("pos_centre", V3P), ("pos_size", V3P), ("pos_post_rot_offset", V3P), ("pos_size_scale", V3P),
        ("pos_rotation", "H"), ("pad3", "x14"),
        ("built_up_factor", "f"), ("min_ped_density", "f"), ("max_ped_density", "f"), ("ped_density_tod", "I"),
        ("ped_density_scalar", "f"), ("max_wind", "f"), ("min_wind", "f"), ("wind_elevation_sounds", "I"),
        ("environment_rule", "I"), ("audio_scene", "I"), ("underwater_creak", "f"), ("ped_walla", "I"),
        ("randomised_radio", "I"), ("num_rules_to_play", "B"), ("water_calc", "B"),
        ("num_rules", "B"), ("pad4", "x1")]),  # rules + dir ambiences: _dat151_tail
    38: ("AmbientRule", [
        ("flags", "I"), ("pad0", "x8"), ("position", V3P), ("child", "I"), ("category", "I"),
        ("last_play_time", "I"), ("dynamic_bank", "i"), ("dynamic_slot_type", "I"), ("weight", "f"),
        ("min_dist", "f"), ("max_dist", "f"), ("min_time", "H"), ("max_time", "H"), ("min_repeat", "H"),
        ("min_repeat_var", "H"), ("spawn_height", "B"), ("explicit_spawn", "B"), ("max_local", "B"),
        ("max_global", "B"), ("blockability", "B"), ("max_path_depth", "B"),
        ("conditions", "[H]", [("name", "I"), ("value", "f"), ("type", "B"), ("bank_loading", "B"), ("pad", "x2")]),
        ("pad1", "align16", "conditions", 12)]),
    39: ("AmbientZoneList", [("zones", "[I]", "I")]),
    40: ("AmbientSlotMap", [("slots", "[i]", [("wave_slot", "I"), ("bank", "I"), ("priority", "i")])]),
    41: ("AmbientBankMap", [("banks", "[i]", [("audio_bank", "I"), ("bank", "I")])]),
    44: ("InteriorSettings", [("flags", "I"), ("walla", "I"), ("reflections", "I"), ("rooms", "[I]", "I")]),
    45: ("InteriorWeaponMetrics", [("wetness", "f"), ("visibility", "f"), ("lpf", "I"), ("predelay", "I"), ("hold", "f")]),
    46: ("InteriorRoom", [
        ("flags", "I"), ("room_name", "I"), ("ambient_zone", "I"), ("interior_type", "B"), ("pad0", "x3"),
        ("reverb_small", "f"), ("reverb_medium", "f"), ("reverb_large", "f"), ("room_tone", "I"),
        ("rain_type", "B"), ("pad1", "x3"), ("exterior_audibility", "f"), ("occlusion_damping", "f"),
        ("non_marked_portal_occlusion", "f"), ("portal_occlusion_dist", "f"), ("portal_fade_dist", "f"),
        ("weapon_metrics", "I"), ("walla", "I")]),
    55: ("WeatherTypeAudioReference", [("types", "[I]", [("weather_type", "I"), ("settings", "I")])]),
    88: ("GranularEngineAudioSettings", [("flags", "I"), ("master_volume", "i"), ("engine_accel", "I"),
        ("exhaust_accel", "I")] + [(n, "i") for n in (
            "engine_vol_pre", "exhaust_vol_pre", "accel_vol_pre", "decel_vol_pre", "idle_vol_pre",
            "engine_revs_vol_pre", "exhaust_revs_vol_pre", "engine_throttle_vol_pre", "exhaust_throttle_vol_pre",
            "engine_vol_post", "exhaust_vol_post", "engine_max_cone_atten", "exhaust_max_cone_atten",
            "engine_revs_vol_post", "exhaust_revs_vol_post", "engine_throttle_vol_post",
            "exhaust_throttle_vol_post")] + [
        ("gear_wobble_length", "I"), ("gear_wobble_length_var", "f"), ("gear_wobble_speed", "f"),
        ("gear_wobble_speed_var", "f"), ("gear_wobble_pitch", "f"), ("gear_wobble_pitch_var", "f"),
        ("gear_wobble_volume", "f"), ("gear_wobble_volume_var", "f"), ("engine_clutch_atten_post", "i"),
        ("exhaust_clutch_atten_post", "i"), ("engine_synth_def", "I"), ("engine_synth_preset", "I"),
        ("exhaust_synth_def", "I"), ("exhaust_synth_preset", "I"), ("npc_engine_accel", "I"),
        ("npc_exhaust_accel", "I"), ("rev_limiter_pop", "I"), ("min_rpm_override", "I"),
        ("max_rpm_override", "I"), ("engine_submix", "I"), ("exhaust_submix", "I"),
        ("exhaust_proximity_vol_post", "i"), ("rev_limiter_grains_play", "I"), ("rev_limiter_grains_skip", "I"),
        ("synchronised_synth", "I"), ("upgraded_engine_boost", "i"), ("upgraded_engine_synth_def", "I"),
        ("upgraded_engine_synth_preset", "I"), ("upgraded_exhaust_boost", "i"),
        ("upgraded_exhaust_synth_def", "I"), ("upgraded_exhaust_synth_preset", "I"),
        ("damage_synth_list", "I"), ("upgraded_rev_limiter_pop", "I"), ("engine_idle_vol_post", "i"),
        ("exhaust_idle_vol_post", "i"), ("startup_revs_boost_engine", "i"), ("startup_revs_boost_exhaust", "i")]),
    90: ("ShoreLinePoolAudioSettings", [("flags", "I"), ("box", "4f"), ("rotation", "f"), ("lap_min", "i"),
         ("lap_max", "i"), ("splash_min", "i"), ("splash_max", "i"), ("quads", "4i"), ("smallest_dist", "f"),
         ("points", "[H]", [("pad", "x0")])]),  # replaced in _dat151_tail
    91: ("ShoreLineLakeAudioSettings", [("flags", "I"), ("box", "4f"), ("rotation", "f"), ("next", "I"),
         ("lake_size", "B")]),  # + points in tail
    92: ("ShoreLineRiverAudioSettings", [("flags", "I"), ("box", "4f"), ("rotation", "f"), ("next", "I"),
         ("river_type", "B"), ("pad", "x3"), ("default_height", "f"), ("points", "[I]", "3f")]),
    93: ("ShoreLineOceanAudioSettings", [("flags", "I"), ("box", "4f"), ("rotation", "f"), ("ocean_type", "I"),
         ("next", "I"), ("wave_start_dist", "f"), ("wave_start_height", "f"), ("wave_breaks_dist", "f"),
         ("wave_breaks_height", "f"), ("wave_end_dist", "f"), ("wave_end_height", "f"), ("recede_height", "f"),
         ("points", "[I]", "2f")]),
    94: ("ShoreLineList", [("shorelines", "[I]", "I")]),
    95: ("RadioTrackSettings", [("sound", "I"), ("category", "i"), ("history_sound", "I"), ("start_offset", "f")]),
    98: ("RadioDJSpeechAction", [("flags", "I"), ("constrain", "B"), ("pad0", "x3"), ("num_timing", "i"),
         ("timing1", "I"), ("timing2", "I"), ("delay", "f"), ("station", "I"), ("category", "B"), ("pad1", "x3")]),
    104: ("ForceRadioTrackAction", [("flags", "I"), ("constrain", "B"), ("pad0", "x3"), ("num_timing", "i"),
          ("timing1", "I"), ("timing2", "I"), ("delay", "f"), ("station", "I"), ("next_index", "i"),
          ("track_lists_count", "B"), ("pad1", "x3")]),  # + hashes in tail
    114: ("RadioTrackTextIDs", [("events", "[I]", [("offset_ms", "I"), ("text_id", "I")])]),
}


def _blob(name: str, fmt: str) -> tuple:
    """A run of fields read as one tuple (struct format, '<' implied)."""
    return (name, fmt if fmt[0].isdigit() else "1" + fmt)


_ACTION = [("flags", "I"), ("constrain", "B"), ("pad0", "x3"), ("num_timing", "i"), ("timing1", "I"),
           ("timing2", "I"), ("delay", "f")]

DAT151.update({
    2: ("TrailerAudioSettings", [_blob("v", "IB3x3Iififiif")]),
    5: ("CollisionMaterialSettings", [("flags", "I"), _blob("impacts", "16I"),
        _blob("v", "B3x2fH2x6fB3xIffI4B25If4Ifi4If5IBB2x4If7IiIiIi")]),
    11: ("TriggeredSpeechContext", [("flags", "I"), _blob("times", "5i3I"), ("primary", "I"),
         ("backups", "[i]", [("context", "I"), ("weight", "f")])]),
    12: ("SpeechContext", [("flags", "I"), ("context", "I"), _blob("v", "iiBB2xIIBB"),
         ("gestures", "2B")]),  # + optional gestures/padding: _dat151_tail
    13: ("SpeechContextVirtual", [("flags", "I"), ("context", "I"), _blob("v", "iiBB2xIIB"),
         ("num_fake", "B")]),  # + gestures, resolving fn, items: _dat151_tail
    14: ("SpeechParams", [("flags", "I"), _blob("v", "iIBB2xii")]),
    15: ("SpeechContextList", [("contexts", "[i]", "I")]),
    18: ("ShoeAudioSettings", [_blob("sounds", "13I"), _blob("v", "2fif3I")]),
    42: ("EnvironmentRule", [("flags", "I"), _blob("reverb", "4f"), _blob("echo", "3fiIf")]),
    47: ("DoorAudioSettings", [("sounds", "I"), ("tuning", "I"), ("max_occlusion", "f")]),
    50: ("ItemAudioSettings", [("fallback", "I"), ("weapons", "[I]", [("category", "I"), ("weapon", "I")])]),
    53: ("TrainAudioSettings", [_blob("v", "38I")]),  # + 0..2 floats: _dat151_tail
    54: ("WeatherAudioSettings", [_blob("v", "5f3I"), ("wind_sounds", "[i]", "I")]),
    56: ("BicycleAudioSettings", [_blob("v", "4I2f2I2f8I")]),
    59: ("StemMix", [("stem_volumes", "8h")]),
    62: ("InteractiveMusicMood", [("flags", "I"), ("fade_in", "H"), ("fade_out", "H"), ("duck_vol", "f"),
         ("stem_mixes", "[I]", [("stem_mix", "I"), ("on_trigger", "I"), ("min_dur", "f"), ("max_dur", "f"),
                                ("fade", "f"), ("constrain", "B"), ("num_timing", "B"), ("pad", "x2"),
                                ("bar", "I"), ("beat", "I")])]),
    63: ("StartTrackAction", _ACTION + [("song", "I"), ("mood", "I"), ("volume_offset", "f"), ("fade_in", "i"),
         ("fade_out", "i"), ("start_offset_scalar", "f"), ("last_song", "i"),
         ("alt_songs", "[I]", [("song", "I"), ("valid_area", "B"), ("pad", "x3")])]),
    64: ("StopTrackAction", _ACTION + [("fade", "i")]),
    65: ("SetMoodAction", [_blob("v", "IIIIIf"), ("mood", "I"), ("volume_offset", "f"), ("fade_in", "i"), ("fade_out", "i")]),
    66: ("MusicEvent", [("actions", "[I]", "I")]),
    67: ("StartOneShotAction", _ACTION + [("sound", "I"), ("predelay", "i"), ("fade_in", "i"), ("fade_out", "i"),
         ("sync_marker", "B"), ("pad1", "x3")]),
    68: ("StopOneShotAction", [("flags", "I"), ("constrain", "B"), ("pad0", "x3"), _blob("v", "iIIi")]),
    69: ("BeatConstraint", [("valid_sixteenths", "H")]),
    70: ("BarConstraint", [("pattern_length", "i"), ("valid_bar", "i")]),
    71: ("DirectionalAmbience", [("flags", "I"), ("sounds", "4I"), ("smoothing", "f"), _blob("curves", "8I"),
         ("instance_volume_scale", "f"), _blob("curves2", "3I"), ("max_dist_out_to_sea", "f")]),
    77: ("AudioRoadInfo", [("road", "I"), ("tyre_bump_distance", "f")]),
    78: ("MicrophoneSettingsReference", [("mics", "[I]", [("camera", "I"), ("mic", "I")])]),
    83: ("AnimalFootstepReference", [("items", "[I]", [("animal", "I"), ("footsteps", "I")])]),
    99: ("SilenceConstraint", [("min_duration", "f")]),
    100: ("ReflectionsSettings", [("flags", "I"), _blob("v", "4f3IfifI6fI")]),
    101: ("AlarmSettings", [_blob("v", "5I8x3f4x")]),
    102: ("FadeOutRadioAction", _ACTION + [("fade", "f")]),
    103: ("FadeInRadioAction", _ACTION + [("fade", "f")]),
    107: ("PortalSettings", [("max_occlusion", "f")]),
    108: ("ElectricEngineAudioSettings", [_blob("v", "2I3iI4iI3i2I")]),
    109: ("PlayerBreathingSettings", [_blob("v", "18i")]),
    115: ("RandomisedRadioEmitterSettings", [("flags", "I"), ("vehicle_bias", "f"), ("static_emitter", "I"),
          _blob("v", "4f2II2f6I2f2I")]),
    117: ("DoorAudioSettingsLink", [("door", "I")]),
    118: ("SportsCarRevsSettings", [_blob("v", "iifiiff4Bffiiffiifif")]),
    119: ("FoliageSettings", [("sounds", "3I")]),
    30: ("PedVoiceGroups", [("type", "B"), ("bits", "B"), ("priority", "B"), ("ringtones", "I"),
         ("primary", "[B]", [("voice", "I"), ("refs", "I"), ("tab", "I")]),
         ("mini", "[B]", [("voice", "I"), ("refs", "I"), ("tab", "I")]),
         ("gang", "[B]", [("voice", "I"), ("refs", "I"), ("tab", "I")]),
         ("backup_count", "B")]),  # + backups: _dat151_tail
    52: ("ModelAudioCollisionSettings", [("flags", "I"), _blob("sounds", "8I"), ("min_swing", "f"), ("max_swing", "f"),
         _blob("sounds2", "4I"), ("weight", "B"), ("materials_count", "B"), ("pad", "x2")]),  # + _dat151_tail
})


def _dat151_tail(type_id: int, r: _R, f: dict) -> None:
    if type_id in (12,):
        f["extra"] = bytes(r.take(f"{r.end - r.p}s")[0]) if r.end - r.p <= 4 else None
        if f["extra"] is None:
            raise RelParseError("unexpected SpeechContext tail")
    elif type_id == 13:
        if f["num_fake"] > 0:
            f["gestures"] = r.take("4B")
        f["resolving_fn"] = r.one("B")
        n = r.one("B")
        f["items"] = list(r.take(f"{n}I")) if n else []
    elif type_id == 53:
        left = (r.end - r.p) // 4
        f["shockwave"] = list(r.take(f"{min(left, 2)}f")) if left else []
    elif type_id == 30:
        n = f.pop("backup_count")
        f["backups"] = list(r.take(f"{n}I")) if n and r.end - r.p >= 4 * n else []
    elif type_id == 52:
        n = f["materials_count"]
        if n == 0:
            f["material"] = r.one("I")
        else:
            f["materials"] = [r.take("2I") for _ in range(n)]
        c = r.one("I") if r.end - r.p >= 4 else 0  # older DLC items stop here
        f["frag_components"] = list(r.take(f"{c}I")) if c else []
    _dat151_tail_core(type_id, r, f)


def _dat151_tail_core(type_id: int, r: _R, f: dict) -> None:
    if type_id == 3:  # CarAudioSettings: optional trailing fields by build
        left = r.end - r.p
        if left >= 4:
            f["rain_sound"] = r.one("I")
        if left == 36:
            f.update(_read_spec(r, [("revs_inc_smooth", "H"), ("revs_dec_smooth", "H"), ("gear_smooth", "H"),
                                    ("gear_smooth_time", "H"), ("convertible_roof_interior", "I"),
                                    ("rain_sound_interior", "I"), ("cabin_tone", "I"),
                                    ("interior_engine_openness", "f"), ("jump_land_interior", "I"),
                                    ("damaged_jump_land_interior", "I")], {}))
    elif type_id == 88 and r.end - r.p == 8:
        f["rev_limiter_apply_type"] = r.one("i")
        f["rev_limiter_volume_cut"] = r.one("f")
    elif type_id == 37:
        n = f.pop("num_rules")
        f["rules"] = list(r.take(f"{n}I")) if n else []
        n = r.one("B")
        r.take("3x")
        f["dir_ambiences"] = [_read_spec(r, [("name", "I"), ("volume", "f")], {}) for _ in range(n)]
    elif type_id == 90:
        n = len(f.pop("points"))
        r.take("2x")
        f["points"] = list(r.take(f"{2 * n}f")) if n else []
    elif type_id == 91:
        n = r.one("B")
        r.take("2x")
        f["points"] = list(r.take(f"{2 * n}f")) if n else []
    elif type_id == 104:
        n = f["track_lists_count"]
        f["track_lists"] = list(r.take(f"{n}I")) if n else []


def _dat54_tail(type_id: int, r: _R, f: dict) -> None:
    if type_id == 31:
        n = 2 if f["children"] else 4
        f["env_sounds"] = list(r.take(f"{n}I"))


def _dat10_synth(r: _R, f: dict) -> None:
    f.update(_read_spec(r, [("buffers", "i"), ("registers", "i"), ("outputs", "i"), ("output_indices", "4B")], {}))
    n = r.one("i")
    f["state_blocks"] = r.one("i")
    f["runtime_cost"] = r.one("i")
    f["bytecode"] = bytes(r.take(f"{n}s")[0])
    f["constants"] = list(r.take(f"{r.one('i')}f"))
    f["variables"] = [_read_spec(r, [("name", "I"), ("value", "f")], {}) for _ in range(r.one("i"))]


# ---------------------------------------------------------------------------
# Container
# ---------------------------------------------------------------------------

REL_TYPES = (4, 10, 15, 16, 22, 54, 149, 150, 151)


@dataclass
class RelItem:
    hash: int
    offset: int
    length: int
    type_id: int
    type_name: str
    fields: dict = field(default_factory=dict)
    header: dict | None = None  # dat54 sound header
    parsed: bool = False  # spec consumed exactly the item
    error: str | None = None
    name: str | None = None


@dataclass
class RelFile:
    rel_type: int
    version: int
    names: list[str]
    items: list[RelItem]
    hash_table: list[int]
    pack_table: list[int]
    data: bytes
    by_hash: dict[int, RelItem] = field(default_factory=dict)

    def get(self, name_or_hash: str | int) -> RelItem | None:
        h = joaat(name_or_hash) if isinstance(name_or_hash, str) else name_or_hash
        return self.by_hash.get(h)

    def of_type(self, type_name: str) -> list[RelItem]:
        return [i for i in self.items if i.type_name == type_name]


def _tables(rel_type: int) -> dict[int, tuple[str, Spec]]:
    return {54: DAT54, 16: DAT16, 22: DAT22, 15: DAT15, 10: DAT10, 149: DAT151, 150: DAT151, 151: DAT151}.get(rel_type, {})


def parse_item(rel_type: int, data: bytes, off: int, length: int, is_config: bool = False) -> RelItem:
    end = off + length
    tid = data[off]
    it = RelItem(0, off, length, tid, f"type{tid}")
    r = _R(data, off, end)
    try:
        if rel_type == 54:
            name, spec = DAT54.get(tid, (f"Sound{tid}", None))
            it.type_name = name
            r.p += 1
            it.header = read_sound_header(r)
            if spec is None:
                raise RelParseError("unknown sound type")
            _read_spec(r, spec, it.fields)
            _dat54_tail(tid, r, it.fields)
        elif rel_type == 4:
            if is_config:
                name, spec = DAT4_CONFIG.get(tid, (f"Config{tid}", None))
                it.type_name = name
                r.take("I")
                fl = r.one("I")
                if fl != 0xAAAAAAAA:
                    it.fields["flags"] = fl
                if spec is None:
                    raise RelParseError("config type not implemented")
                _read_spec(r, spec, it.fields)
            else:
                # Speech items are opaque blobs; the hash/pack tables point
                # into them (voice -> wave container), resolved in parse_rel.
                it.type_name = "Speech"
                it.fields["raw"] = bytes(data[off:end])
                r.p = end
        elif rel_type in (10, 15, 16, 22):
            tbl = _tables(rel_type)
            name, spec = tbl.get(tid, (f"type{tid}", None))
            it.type_name = name
            r.take("I")
            it.fields["flags"] = r.one("I")
            if spec is None:
                raise RelParseError("type not implemented")
            if rel_type == 10 and tid == 3:
                _dat10_synth(r, it.fields)
            else:
                _read_spec(r, spec, it.fields)
        elif rel_type in (149, 150, 151):
            name, spec = DAT151.get(tid, (f"GameObject{tid}", None))
            it.type_name = name
            r.take("I")
            if spec is None:
                raise RelParseError("type not implemented")
            _read_spec(r, spec, it.fields)
            _dat151_tail(tid, r, it.fields)
        if r.p != end:
            left = data[r.p : end]
            # game objects are padded with zeros to a 16-byte item length
            if not (rel_type in (149, 150, 151) and len(left) < 16 and length % 16 == 0 and not any(left)):
                raise RelParseError(f"{end - r.p} bytes left over")
        it.parsed = True
    except (RelParseError, struct.error, UnicodeDecodeError) as ex:
        it.error = str(ex)
    return it


def parse_rel(data: bytes, parse_items: bool = True) -> RelFile:
    p = 0

    def u32() -> int:
        nonlocal p
        v = struct.unpack_from("<I", data, p)[0]
        p += 4
        return v

    rel_type = u32()
    if rel_type not in REL_TYPES:
        raise RelParseError(f"unknown rel type {rel_type}")
    dlen = u32()
    block = data[p : p + dlen]
    p += dlen
    nt_len = u32()
    nt_count = u32()
    names: list[str] = []
    if nt_count:
        offs = struct.unpack_from(f"<{nt_count}I", data, p)
        p += 4 * nt_count
        for _o in offs:  # strings follow back to back
            e = data.index(b"\0", p)
            names.append(data[p:e].decode("latin-1"))
            p = e + 1
    count = u32()
    index: list[tuple[int, int, int, str | None]] = []
    is_config = rel_type == 4 and nt_len == 4 and count > 0
    if count:
        if is_config:
            u32()  # 2524
            for _ in range(count):
                n = data[p]
                s = data[p + 1 : p + 1 + n].rstrip(b"\0").decode("latin-1")
                p += 1 + n
                o, ln = struct.unpack_from("<II", data, p)
                p += 8
                index.append((joaat(s), o, ln, s))
        else:
            for _ in range(count):
                h, o, ln = struct.unpack_from("<III", data, p)
                p += 12
                index.append((h, o, ln, None))
    htc = u32()
    hto = list(struct.unpack_from(f"<{htc}I", data, p)) if htc else []
    p += 4 * htc
    ptc = u32()
    pto = list(struct.unpack_from(f"<{ptc}I", data, p)) if ptc else []
    p += 4 * ptc
    if p != len(data):
        raise RelParseError(f"{len(data) - p} trailing bytes")
    version = struct.unpack_from("<I", block, 0)[0] if len(block) >= 4 else 0
    items: list[RelItem] = []
    for h, o, ln, s in index:
        if o + ln > len(block):
            raise RelParseError("item out of range")
        if parse_items:
            it = parse_item(rel_type, block, o, ln, is_config)
        else:
            it = RelItem(h, o, ln, block[o], f"type{block[o]}")
        it.hash = h
        it.name = s
        items.append(it)
    # table offsets are file-relative (the data block starts at file offset 8)
    hashes = [struct.unpack_from("<I", data, o)[0] for o in hto]
    packs = [struct.unpack_from("<I", data, o)[0] for o in pto]
    rf = RelFile(rel_type, version, names, items, hashes, packs, block)
    rf.by_hash = {i.hash: i for i in items}
    if rel_type == 4 and not is_config and items:
        # attach table references to the speech item that contains them
        starts = sorted((i.offset, i) for i in items)
        import bisect

        keys = [s for s, _ in starts]
        for kind, offs, vals in (("hash_refs", hto, hashes), ("containers", pto, packs)):
            for fo, v in zip(offs, vals):
                o = fo - 8
                k = bisect.bisect_right(keys, o) - 1
                if k >= 0:
                    it = starts[k][1]
                    if o < it.offset + it.length:
                        it.fields.setdefault(kind, []).append(v)
    return rf


def sound_tree(rels: "dict[int, RelItem]", root: int, max_depth: int = 64) -> list[tuple[int, RelItem | None]]:
    """Depth-first list of (depth, item) under ``root`` (None for unresolved hashes)."""
    out: list[tuple[int, RelItem | None]] = []
    seen: set[int] = set()

    def walk(h: int, d: int) -> None:
        it = rels.get(h)
        out.append((d, it))
        if it is None or h in seen or d >= max_depth:
            return
        seen.add(h)
        for c in sound_children(it):
            walk(c, d + 1)

    walk(root, 0)
    return out
