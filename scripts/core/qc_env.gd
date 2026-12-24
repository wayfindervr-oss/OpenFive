extends Node
## Main-thread round 2 (11-10): the `--qc-env=K=V,K2=V2` switches set before any other script of the game loads.
##
## The first autoload (project.godot lists it before Game). Its _init runs while the engine makes the autoloads, in
## order, each script loaded just before its node is made: so before game.gd is compiled, and with it before
## everything game.gd names (FileLogger, LaunchGuard, FrameProbe, ...) and everything the main scene loads. A class
## reads its QC_* switches into static vars when it loads; set later (Game._enter_tree, as until this round) the
## switches of every class loaded by then were not seen: round 1's "old" headset run kept the new code in FrameProbe,
## the file log, the radar and the air/sea builder. Android has no other way to pass environment variables.
##
## This script must not name any other class of the project (naming one would load it first). It reads the command
## line's user arguments and the arguments files as they are (the launch guard's own reading, strikes and filter stay
## in LaunchGuard; `--qc-env` is not a menu argument, the guard never removes it). Only QC_ names are set.
## Measurement only. Game._enter_tree still does its own pass (the same values; a test may set ARGS_OVERRIDE there).

const ARGS_FILES := [
	"user://questcity_args.txt",
	"/sdcard/Android/data/com.questcity.game/files/questcity_args.txt",
]
const EXTRA_ARGS := "/sdcard/Android/data/com.questcity.game/files/questcity_extra_args.txt"

## what was set: name -> value (Game prints it once the log is open; tests read it)
static var applied: Dictionary = {}
static var done := false

func _init() -> void:
	apply(raw_args())

## The user arguments and the arguments files' words (the first non-empty of user://, then /sdcard, as
## LaunchGuard.file_args; then the extra file).
static func raw_args() -> PackedStringArray:
	var out := PackedStringArray(OS.get_cmdline_user_args())
	for p in ARGS_FILES:
		if FileAccess.file_exists(p):
			var line := FileAccess.get_file_as_string(p).strip_edges()
			if not line.is_empty():
				out.append_array(line.split(" ", false))
				break
			if p == ARGS_FILES[0]:
				break
	if FileAccess.file_exists(EXTRA_ARGS):
		out.append_array(FileAccess.get_file_as_string(EXTRA_ARGS).strip_edges().split(" ", false))
	return out

## Perf integration (11-10): the engine's own switches from the arguments, so one APK runs with and without them.
## These are project settings the custom engine (qc18) reads after the autoloads are made (0018: at the first physics
## step; 0020: at the first skeleton update) or follows at run time (0019, 0021): set here, in the first autoload's
## _init, they are in before the first frame. Only the names below; anything else is refused with a line.
##   `--engine-set=inline=<n>,wake=<bytes>,binds=<0|1>`
##       inline: physics/3d/solver/qc_inline_group_max (patch 0018; 0 = stock, the shipped value 64)
##       wake:   rendering/driver/threads/qc_wake_bytes (patch 0019; 0 = stock, the shipped value 8192)
##       binds:  rendering/limits/skeleton/qc_skip_unchanged_binds (patch 0020; 0 = stock, the shipped value 1)
##   `--meta-dynres=0|1`: xr/openxr/qc_wrapper_render_region (patch 0021). 0 = the vendors plugin's dynamic resolution
##       (XR_META_recommended_layer_resolution: the runtime's recommended render region before every frame) is not
##       taken, so the frame is drawn at the player's render scale, or into the GPU governor's region when it runs;
##       1 or no argument = the plugin's behaviour as it is (the default: nothing set). The plugin reads its own
##       setting (xr/openxr/extensions/meta/dynamic_resolution) when its library loads, before any script, so that
##       one cannot be changed from here; with it false (an override.cfg) the plugin never sets a region and
##       `--meta-dynres=1` does not bring it back.
const ENGINE_KEYS := {
	"inline": ["physics/3d/solver/qc_inline_group_max", TYPE_INT, 0, 4096],
	"wake": ["rendering/driver/threads/qc_wake_bytes", TYPE_INT, 0, 1048576],
	"binds": ["rendering/limits/skeleton/qc_skip_unchanged_binds", TYPE_BOOL, 0, 1],
	# GPU and jet round (11-12), measurement: the renderer's GPU timestamps captured without the once-a-second profile
	# print (engine patch 0030; 1 fills the perf log's gpu_shadow_ms / gpu_main_ms on the headset; an engine without
	# the patch ignores it)
	"gputs": ["rendering/qc_capture_gpu_timestamps", TYPE_BOOL, 0, 1],
}
const DYNRES_SETTING := "xr/openxr/qc_wrapper_render_region"
const DYNRES_MARK := "xr/openxr/qc_wrapper_region_patch"
## what was set: setting -> value; and the words refused (Game prints both once the log is open)
static var engine_applied: Dictionary = {}
static var engine_refused: PackedStringArray = []

## Sets the engine switches of every `--engine-set=` / `--meta-dynres=` word in `args`; returns how many it set.
static func apply_engine(args: PackedStringArray) -> int:
	var n := 0
	for a in args:
		if a.begins_with("--engine-set="):
			for kv in a.trim_prefix("--engine-set=").split(",", false):
				var p := kv.split("=", true, 1)
				if p.size() != 2 or not ENGINE_KEYS.has(p[0]) or not p[1].is_valid_int():
					engine_refused.append(kv)
					continue
				var k: Array = ENGINE_KEYS[p[0]]
				var v := clampi(int(p[1]), int(k[2]), int(k[3]))
				var val: Variant = (v != 0) if int(k[1]) == TYPE_BOOL else v
				ProjectSettings.set_setting(String(k[0]), val)
				engine_applied[String(k[0])] = val
				n += 1
		elif a.begins_with("--meta-dynres="):
			var w := a.trim_prefix("--meta-dynres=")
			if w != "0" and w != "1":
				engine_refused.append(a)
			elif not ProjectSettings.has_setting(DYNRES_MARK):
				engine_refused.append(a + " (engine without patch 0021)")
			else:
				ProjectSettings.set_setting(DYNRES_SETTING, w == "1")
				engine_applied[DYNRES_SETTING] = (w == "1")
				n += 1
	return n

## Sets the QC_ switches of every `--qc-env=` word in `args`; returns how many it set.
static func apply(args: PackedStringArray) -> int:
	done = true
	apply_engine(args)
	var n := 0
	for a in args:
		if not a.begins_with("--qc-env="):
			continue
		for kv in a.trim_prefix("--qc-env=").split(",", false):
			var p := kv.split("=", true, 1)
			if p.size() == 2 and p[0].begins_with("QC_"):
				OS.set_environment(p[0], p[1])
				applied[p[0]] = p[1]
				n += 1
	return n
