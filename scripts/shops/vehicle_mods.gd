class_name VehicleMods
extends RefCounted
## Los Santos Customs' parts on a vehicle (shops round 10-27): the game's mod kits (converter/vehicle_mods.py ->
## gamedata/vehicles/<model>/mods.json, parts mods/<part>.glb) applied to a GtaVehicle as the vehicle mod natives
## set them (natives_vehicle_mods.gd: SET_VEHICLE_MOD_KIT / SET_VEHICLE_MOD / REMOVE_VEHICLE_MOD / TOGGLE_VEHICLE_MOD /
## SET_VEHICLE_COLOURS / SET_VEHICLE_LIVERY, kept in the script host's entity state, which the game's own vehicle-setup
## save reads back: that is what keeps the player's car modded).
##
## * Visible parts (slots 0-10, 25-48): the part's model at its bone (static at the bone's rest pose; on the bonnet,
##   the boot and the doors it moves with them), painted by the vehicle's own materials (VehicleMaterials, the car's
##   colours); the kit's turnOffBones hidden (the stock pieces the part replaces), its linked parts added.
## * Stat mods (the carcols statMods modifier per level): engine 11, brakes 12, gearbox 13, suspension 15, armour 16
##   change the handling as below (INFERRED scales: the game applies them in code; see FORMATS "Shops round 10-27").
## * Horns 14: the modifier is the horn's sound (GtaAudio plays the stock horn: open).

const VEH_DIR := "res://gamedata/vehicles"
## INFERRED: the stat mods' effect at modifier 100 (the top level of each)
const ENGINE_K := 0.20      ## drive force x (1 + ENGINE_K x m / 100)
const BRAKES_K := 0.20      ## brake force x (1 + BRAKES_K x m / 100)
const GEARBOX_K := 0.50     ## shift times x (1 - GEARBOX_K x m / 100)
const ARMOUR_K := 0.80      ## collision damage x (1 - ARMOUR_K x m / 100)
const SUSPENSION_M := 0.01  ## the suspension modifier is in cm (4 / 8 / 12 / 15 lowering): metres per unit
const MOVING_BONES := ["bonnet", "boot", "door_dside_f", "door_pside_f", "door_dside_r", "door_pside_r"]
const META := "qc_mods"

static var _docs: Dictionary = {}
static var _palette: Dictionary = {}
static var _scenes: Dictionary = {}    ## glb path -> Node3D template

static func doc(model: String) -> Dictionary:
	var m := model.to_lower()
	if not _docs.has(m):
		var p := "%s/%s/mods.json" % [VEH_DIR, m]
		var d: Variant = JSON.parse_string(FileAccess.get_file_as_string(p)) if FileAccess.file_exists(p) else null
		_docs[m] = d if d is Dictionary else {}
	return _docs[m]

static func kit_count(model: String) -> int:
	return (doc(model).get("kits", []) as Array).size()

static func kit(model: String, k: int) -> Dictionary:
	var kits: Array = doc(model).get("kits", [])
	return kits[clampi(k, 0, kits.size() - 1)] if not kits.is_empty() else {}

## The choices in a slot: visible parts, else stat levels (GET_NUM_VEHICLE_MODS).
static func count(model: String, k: int, slot: int) -> int:
	var kd := kit(model, k)
	var parts: Array = (kd.get("mods", {}) as Dictionary).get(str(slot), [])
	if not parts.is_empty():
		return parts.size()
	return ((kd.get("stats", {}) as Dictionary).get(str(slot), []) as Array).size()

static func part(model: String, k: int, slot: int, index: int) -> Dictionary:
	var parts: Array = (kit(model, k).get("mods", {}) as Dictionary).get(str(slot), [])
	return parts[index] if index >= 0 and index < parts.size() else {}

static func stat(model: String, k: int, slot: int, index: int) -> Dictionary:
	var st: Array = (kit(model, k).get("stats", {}) as Dictionary).get(str(slot), [])
	return st[index] if index >= 0 and index < st.size() else {}

## GET_MOD_TEXT_LABEL: the part's menu label ("" for stat mods: the shop names those itself).
static func label(model: String, k: int, slot: int, index: int) -> String:
	return str(part(model, k, slot, index).get("label", ""))

static func palette() -> Dictionary:
	if _palette.is_empty():
		var p := VEH_DIR + "/palette.json"
		var d: Variant = JSON.parse_string(FileAccess.get_file_as_string(p)) if FileAccess.file_exists(p) else null
		_palette = d if d is Dictionary else {}
	return _palette

# -- on a vehicle ----------------------------------------------------------------------------------------------------

## The mod state of a vehicle node (also the host's entity state "mods" / "toggles" / "mod_kit").
static func state_of(car: Node) -> Dictionary:
	if not car.has_meta(META):
		car.set_meta(META, {"kit": 0, "mods": {}, "toggles": {}, "nodes": [], "hidden": [], "base": {}})
	return car.get_meta(META)

## Applies {slot: index} (and the toggles) to the vehicle: its parts, hidden stock pieces and the handling.
static func apply(car: Node, kit_i: int, mods: Dictionary, toggles: Dictionary = {}) -> void:
	var st := state_of(car)
	st["kit"] = kit_i
	st["mods"] = mods.duplicate()
	st["toggles"] = toggles.duplicate()
	var gv := car as GtaVehicle
	if gv == null or gv.model == null:
		return
	var model := gv.model
	for n in st["nodes"]:
		if is_instance_valid(n):
			(n as Node).queue_free()
	st["nodes"] = []
	for b in st["hidden"]:
		model.set_bone_shown(str(b), true)
	st["hidden"] = []
	var mname := model.model_name
	for slot in mods:
		var p := part(mname, kit_i, int(slot), int(mods[slot]))
		if p.is_empty():
			continue
		for b in p.get("turn_off", []):
			model.set_bone_shown(str(b), false)
			(st["hidden"] as Array).append(str(b))
		var ents: Array = [p] + (p.get("linked", []) as Array)
		for e in ents:
			var glb := str((e as Dictionary).get("glb", ""))
			if glb.is_empty():
				continue
			var mats: Dictionary = (e as Dictionary).get("materials", p.get("materials", {}))
			var node := _instance(mname, glb, mats, model, p.get("turn_off", []), str((e as Dictionary).get("bone", p.get("bone", "chassis"))))
			if node != null:
				(st["nodes"] as Array).append(node)
	_stats(gv, kit_i, mods)

static func _instance(mname: String, glb: String, mats: Dictionary, model: GtaVehicleModel, hidden: Array, bone: String) -> Node3D:
	var path := "%s/%s/%s" % [VEH_DIR, mname, glb]
	var tmpl: Node3D = _scenes.get(path)
	if tmpl == null:
		if not FileAccess.file_exists(path):
			return null
		var gd := GLTFDocument.new()
		var gs := GLTFState.new()
		if gd.append_from_file(path, gs) != OK:
			return null
		tmpl = gd.generate_scene(gs) as Node3D
		if tmpl == null:
			return null
		_scenes[path] = tmpl
	var inst := tmpl.duplicate() as Node3D
	var tex_dir := VEH_DIR.path_join(mname).path_join("tex")
	for mi in inst.find_children("*", "MeshInstance3D", true, false):
		var m := mi as MeshInstance3D
		for s in m.mesh.get_surface_count():
			var src := m.mesh.surface_get_material(s)
			var key := src.resource_name if src else ""
			if mats.has(key):
				if not model.materials.has(key):
					model.materials[key] = VehicleMaterials.build(mats[key], tex_dir, model.colours)
				m.set_surface_override_material(s, model.materials[key])
	var sk := model.skeleton
	var bi := model.bone_index(bone) if sk != null else -1
	if sk == null or bi < 0:
		model.add_child(inst)
		return inst
	if bone in MOVING_BONES and not hidden.has(bone):
		var ba := BoneAttachment3D.new()
		ba.bone_name = bone
		sk.add_child(ba)
		ba.add_child(inst)
		return ba
	inst.transform = sk.get_bone_global_rest(bi)
	sk.add_child(inst)
	return inst

## The stat mods on the handling (from the vehicle's own values, so a change of level never compounds).
static func _stats(car: GtaVehicle, kit_i: int, mods: Dictionary) -> void:
	var st := state_of(car)
	var hd := car.hd
	if hd == null:
		return
	var base: Dictionary = st["base"]
	if base.is_empty():
		hd.v = hd.v.duplicate()   # (the values are the model manifest's: shared by every car of the model)
		base.merge({"drive": hd.drive_accel, "brake": hd.brake_accel, "up": hd.shift_up_time, "down": hd.shift_down_time,
			"raise": hd.raise, "dmg": hd.f("fCollisionDamageMult", 1.0)})
	var mname := car.model.model_name
	var lvl := func(slot: int) -> float:
		var s := stat(mname, kit_i, slot, int(mods.get(slot, -1)))
		return float(s.get("modifier", 0)) if not s.is_empty() else 0.0
	hd.drive_accel = float(base["drive"]) * (1.0 + ENGINE_K * lvl.call(11) / 100.0)
	hd.brake_accel = float(base["brake"]) * (1.0 + BRAKES_K * lvl.call(12) / 100.0)
	var g: float = 1.0 - GEARBOX_K * lvl.call(13) / 100.0
	hd.shift_up_time = float(base["up"]) * g
	hd.shift_down_time = float(base["down"]) * g
	var lower: float = lvl.call(15) * SUSPENSION_M
	var d_raise: float = (float(base["raise"]) - lower) - hd.raise
	if absf(d_raise) > 1e-5:
		hd.raise += d_raise
		for w in car.wheels:
			if w.has("pos"):
				w["pos"] = (w["pos"] as Vector3) - Vector3(0.0, d_raise, 0.0)
	hd.v["fCollisionDamageMult"] = float(base["dmg"]) * (1.0 - ARMOUR_K * lvl.call(16) / 100.0)

## SET_VEHICLE_COLOURS: the carcols palette entries into the paint slots (primary, secondary), every material rebuilt.
static func set_colours(car: Node, primary: int, secondary: int) -> void:
	var gv := car as GtaVehicle
	if gv == null or gv.model == null:
		return
	var pal := palette()
	var model := gv.model
	if pal.has(str(primary)):
		model.colours["primary"] = pal[str(primary)]
	if pal.has(str(secondary)):
		model.colours["secondary"] = pal[str(secondary)]
	var tex_dir := VEH_DIR.path_join(model.model_name).path_join("tex")
	var descs: Dictionary = model.manifest.get("materials", {}).duplicate()
	for s in state_of(car).get("mods", {}):
		var p := part(model.model_name, int(state_of(car).get("kit", 0)), int(s), int(state_of(car)["mods"][s]))
		descs.merge(p.get("materials", {}))
	for key in model.materials:
		if not descs.has(key):
			continue
		var fresh := VehicleMaterials.build(descs[key], tex_dir, model.colours)
		var m: ShaderMaterial = model.materials[key]
		for u in fresh.shader.get_shader_uniform_list():
			m.set_shader_parameter(u["name"], fresh.get_shader_parameter(u["name"]))
	model.refresh_merged()
