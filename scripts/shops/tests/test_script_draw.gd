extends SceneTree
## The scripts' immediate-mode drawing (shops round 10-27; ScriptDraw, ScriptDrawStage) on a stand-in VM and host (no
## game data): DRAW_RECT / DRAW_SPRITE and a display-text command (the SET_TEXT_* state, the "text" UI call natives_ui
## makes of BEGIN / END_TEXT_COMMAND_DISPLAY_TEXT) are collected per script frame; a frame without draws draws nothing;
## the text state resets after each text command; the stage lays the frame out in 1280 x 720.
## Run: Godot --headless --path . --script res://scripts/shops/tests/test_script_draw.gd

var fails := 0

func check(ok: bool, what: String) -> void:
	print(("PASS  " if ok else "FAIL  ") + what)
	if not ok:
		fails += 1

const VM_SRC := """extends RefCounted
var natives := {}
var frame := 0
func register(n: String, fn: Callable) -> void:
	natives[n] = fn
func as_int(x) -> int:
	return int(x)
func as_float(x) -> float:
	return float(x)
func read_string(_t, x) -> String:
	return str(x)
func f32(x) -> float:
	return float(x)
func call_n(n: String, args: Array) -> Variant:
	return natives[n].call(self, null, args)
"""

const HOST_SRC := """extends Node
signal ui_called(kind: String, data: Dictionary)
var vm
var conversation = null
"""

func _initialize() -> void:
	var vs := GDScript.new()
	vs.source_code = VM_SRC
	vs.reload()
	var hs := GDScript.new()
	hs.source_code = HOST_SRC
	hs.reload()
	var vm: RefCounted = vs.new()
	var host: Node = Node.new()
	host.set_script(hs)
	host.set("vm", vm)
	root.add_child(host)
	ScriptDraw.install(vm, host)
	var sd := ScriptDraw.of(host)
	check(sd != null, "installed on the host")
	vm.frame = 10
	vm.call_n("DRAW_RECT", [0.5, 0.5, 0.2, 0.1, 0, 0, 0, 180, 0])
	vm.call_n("DRAW_SPRITE", ["CommonMenu", "shop_tick_icon", 0.3, 0.2, 0.02, 0.035, 0.0, 255, 255, 255, 255, 0, 0])
	vm.call_n("SET_TEXT_SCALE", [0.0, 0.35])
	vm.call_n("SET_TEXT_COLOUR", [255, 255, 255, 255])
	vm.call_n("SET_TEXT_JUSTIFICATION", [2])
	vm.call_n("SET_TEXT_WRAP", [0.0, 0.42])
	host.ui_called.emit("text", {"kind": "text", "label": "STRING", "parts": ["$350"], "args": [0.1, 0.3, 0]})
	host.ui_called.emit("text", {"kind": "text", "label": "STRING", "parts": ["PISTOL"], "args": [0.1, 0.33, 0]})
	var cur: Array = sd.current(10)
	check(cur.size() == 4, "one frame's commands: rect, sprite, two texts (%d)" % cur.size())
	if cur.size() == 4:
		check(cur[0]["k"] == "rect" and (cur[0]["c"] as Color).a8 == 180, "DRAW_RECT: centre, size, colour")
		check(cur[1]["k"] == "sprite" and cur[1]["dict"] == "commonmenu" and cur[1]["tex"] == "shop_tick_icon", "DRAW_SPRITE: dictionary and texture (lower case)")
		check(int(cur[2]["just"]) == 2 and absf(float(cur[2]["scale"]) - 0.35) < 1e-6 and (cur[2]["wrap"] as Array)[1] == 0.42, "text: the SET_TEXT_* state taken")
		check(int(cur[3]["just"]) == 1 and absf(float(cur[3]["scale"]) - 1.0) < 1e-6, "text: the state reset after each text command")
	vm.frame = 12
	check(sd.current(12).is_empty(), "a frame in which no script drew draws nothing")
	vm.call_n("DRAW_RECT", [0.1, 0.1, 0.1, 0.1, 255, 0, 0, 255, 0])
	check(sd.current(12).size() == 1, "the next frame's own commands only")
	vm.call_n("SET_SCRIPT_GFX_ALIGN", [76, 84])
	check(sd.align == Vector2(-1, -1), "SET_SCRIPT_GFX_ALIGN 'L' 'T'")
	check(ScriptDrawStage.aligned(0.1, 0.1, Vector2(-1, -1)).is_equal_approx(Vector2(0.1 + ScriptDraw.ALIGN_SAFE, 0.1 + ScriptDraw.ALIGN_SAFE)), "left / top aligned: shifted by the safe zone's margin (none at the default size)")
	var wh := ScriptDraw.texture_size("nodict_qc", "none")
	check(wh == Vector2(256, 256), "GET_TEXTURE_RESOLUTION of an unknown texture: 256 x 256")
	# the stage draws the frame (no crash without fonts / textures; headless)
	var stage := ScriptDrawStage.new()
	stage.host = host
	stage.cmds = sd.current(12)
	root.add_child(stage)
	stage.queue_redraw()
	await process_frame
	check(true, "the stage drew the frame")
	print("script draw: %d failure(s)" % fails)
	quit(1 if fails > 0 else 0)
