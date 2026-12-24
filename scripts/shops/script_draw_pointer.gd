extends RefCounted
## Missions round 23: a VR hand's laser on the scripts' menus (the clothes store, LS Customs, the barber, Ammu-Nation:
## the menus the scripts draw every frame, ScriptDraw). VR-FORCED: the game's menus are moved with the pad's d-pad
## and accepted with A; on the headset the menu sits on a panel (ScriptDrawLayer), so a laser pointed at a row moves the
## menu's own highlight there one row at a time (the game's FRONTEND_UP / FRONTEND_DOWN, the inputs the script reads)
## and the trigger on the highlighted row is FRONTEND_ACCEPT. The script stays in charge: nothing is selected that the
## menu's own controls could not select, and the stick / A / B paths stay as they are (ScriptControls).

const FRONTEND_DOWN := 187
const FRONTEND_UP := 188
const FRONTEND_ACCEPT := 201

## The menu in a frame's commands: {"x": the highlighted row's left x, "hl": its y, "rows": every row's y in that
## column (sorted), "h": the row pitch} (normalised stage coordinates), {} when no row is highlighted. The highlighted
## row is the one drawn in dark text (the menus' selection bar is light, its text near black).
static func menu_of(cmds: Array) -> Dictionary:
	var hl := {}
	for c in cmds:
		if String(c.get("k", "")) != "text" or String(c.get("label", "")) == "":
			continue
		var col: Color = c.get("c", Color.WHITE)
		if col.r < 0.2 and col.g < 0.2 and col.b < 0.2 and col.a > 0.5:
			hl = c
			break
	if hl.is_empty():
		return {}
	var hp := ScriptDrawStage.aligned(float(hl["x"]), float(hl["y"]), hl.get("al", Vector2.ZERO))
	var ys: Array = []
	for c in cmds:
		if String(c.get("k", "")) != "text" or String(c.get("label", "")) == "":
			continue
		var p := ScriptDrawStage.aligned(float(c["x"]), float(c["y"]), c.get("al", Vector2.ZERO))
		if absf(p.x - hp.x) < 0.02 and not ys.any(func(y): return absf(float(y) - p.y) < 0.005):
			ys.append(p.y)
	ys.sort()
	var pitch := 1.0
	for i in range(1, ys.size()):
		pitch = minf(pitch, float(ys[i]) - float(ys[i - 1]))
	if ys.size() < 2:
		pitch = 0.035
	return {"x": hp.x, "hl": hp.y, "rows": ys, "h": pitch}

## The row a stage point (normalised) is on: its y, or -1.0 off the menu (the column from its left x to 0.25 right).
static func row_at(menu: Dictionary, p: Vector2) -> float:
	if menu.is_empty() or p.x < float(menu["x"]) - 0.02 or p.x > float(menu["x"]) + 0.25:
		return -1.0
	var h: float = menu["h"]
	for y in menu["rows"]:
		var mid := float(y) + h * 0.5
		if absf(p.y - mid) <= h * 0.5:
			return float(y)
	return -1.0

## The control that moves the highlight toward the pointed row: FRONTEND_DOWN / FRONTEND_UP, 0 when it is there
## (or nothing is pointed at).
static func step_toward(menu: Dictionary, row_y: float) -> int:
	if menu.is_empty() or row_y < 0.0:
		return 0
	var d := row_y - float(menu["hl"])
	if absf(d) < float(menu["h"]) * 0.5:
		return 0
	return FRONTEND_DOWN if d > 0.0 else FRONTEND_UP
