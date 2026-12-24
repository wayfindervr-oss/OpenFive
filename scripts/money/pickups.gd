class_name GamePickups
extends Node3D
## The game's pickups (money round, 10-27): the pickups the engine makes (a dead ped's cash, PICKUP_MONEY_VARIABLE)
## and the ones the scripts make (CREATE_PICKUP: the shop clerk's bag, the ATM robber's and the security van's cash),
## as pickups.meta defines them (money_data.gd): the type's model (gamedata/props), its glow (GlowRed / Green / Blue,
## GlowIntensity, GlowRange: a small shadowless light), its collection radius (CollectionRadiusFirstPerson: VR is
## first person), on foot / in a car per its flags (CollectableOnFoot, CollectableInCar), its on-foot action's sound
## (ACTION_AUDIO_MONEY_VARIABLE -> HUD_CUSTOM_PICK_UP_MONEY_MASTER, the frontend's pick-up sound) and its reward
## (REWARD_MONEY_VARIABLE: the pickup's amount onto the character's cash, Wallet).
##
## One node in the scene (GamePickups.of(tree)); handles are their own range (scripts keep them in ints: they never
## meet an entity or a blip handle). INFERRED (the game's pickup code): the collection test (the radius about the
## player's head, horizontally, within PICK_HEIGHT_M vertically), the ground placement (a ray down from 1 m above),
## the light's energy per GlowIntensity, an engine-made pickup's removal past its GenerationRange.

const Data := preload("res://scripts/money/money_data.gd")
const GltfImported := preload("res://scripts/core/gltf_imported.gd")
const Wallet := preload("res://scripts/money/wallet.gd")
const PROPS_DIR := "res://gamedata/props"
const HANDLE_BASE := 1 << 21
## the head's height above a pickup it may collect (m, INFERRED: the game tests the ped's capsule)
const PICK_HEIGHT_M := 2.2
## GTA glow intensity -> OmniLight3D energy (INFERRED: to fit against the bar's pickups at night)
const GLOW_ENERGY := 1.0
## at most this many pickups light up (the nearest; the budget's lights)
const MAX_LIGHTS := 4

signal collected(handle: int, pickup_type: String, amount: int)

var pickups := {}          ## handle -> Dictionary {type, amount, node, light, script, collected, flags, at (Godot)}
var collected_handles := {}   ## handle -> true (HAS_PICKUP_BEEN_COLLECTED after the pickup is gone)
var player: Node3D
var camera: Camera3D
var _next := HANDLE_BASE
var _scenes := {}          ## model -> PackedScene-like Node (duplicated) or null
var _bbmin := {}           ## model -> bb_min z (GTA), from props/index.json
var _index_loaded := false
var total_collected := 0   ## (tests, captures)

static var _inst: WeakRef = null
static var OLD_WEAPON_PICKUPS := OS.get_environment("QC_OLD_WEAPON_PICKUPS") == "1"

## The pick-up control pressed this frame (the script host's controls: INPUT_PICKUP 38, INPUT_CONTEXT 51).
func _pickup_pressed() -> bool:
	var host := Wallet.host_of(get_tree())
	if host == null or not host.has_method("control_state"):
		return false
	return bool(host.call("control_state", 38, 1)) or bool(host.call("control_state", 51, 1))

## The pickups node of the running game (made under the current scene on first use).
static func of(tree: SceneTree) -> GamePickups:
	var p: GamePickups = _inst.get_ref() if _inst != null else null
	if p != null and is_instance_valid(p) and p.is_inside_tree():
		return p
	if tree == null or tree.root == null:
		return null
	var parent: Node = tree.current_scene if tree.current_scene != null else tree.root
	p = (load("res://scripts/money/pickups.gd") as GDScript).new()
	p.name = "Pickups"
	parent.add_child(p)
	_inst = weakref(p)
	return p

## Makes a pickup of `type_name` (pickups.meta name) at a Godot position with `amount` (the money reward). `script`:
## made by a script (stays until REMOVE_PICKUP), else by the engine (a dead ped's: gone past its GenerationRange).
## `ground`: placed on the ground below. Returns the handle (0 when the type is unknown).
func create(type_name: String, at: Vector3, amount: int, script := false, ground := true, model_override := "") -> int:
	var rec := Data.pickup(type_name)
	if rec.is_empty():
		return 0
	var h := _next
	_next += 1
	var model := model_override if model_override != "" else str(rec.get("model", ""))
	var n := Node3D.new()
	n.name = "Pickup_%s_%d" % [type_name, h]
	add_child(n)
	var pos := at
	if ground:
		pos = _ground(at)
	n.global_position = pos + Vector3(0, -_bb_min_z(model), 0)
	var vis := _model(model)
	if vis != null:
		n.add_child(vis)
	var glow: Array = rec.get("glow", [])
	var light: OmniLight3D = null
	if glow.size() >= 5 and float(glow[3]) > 0.0 and float(glow[4]) > 0.0:
		light = OmniLight3D.new()
		light.light_color = Color(float(glow[0]), float(glow[1]), float(glow[2]))
		light.light_energy = float(glow[3]) * GLOW_ENERGY
		light.omni_range = float(glow[4])
		light.shadow_enabled = false
		light.position = Vector3(0, 0.15, 0)
		light.visible = false
		n.add_child(light)
	pickups[h] = {"type": type_name, "amount": amount, "node": n, "light": light, "script": script,
		"flags": rec.get("flags", []), "radius": float(rec.get("radius_first_person", rec.get("radius", 1.0))),
		"range": float(rec.get("generation_range", 80.0))}
	return h

## A portable pickup (CREATE_PORTABLE_PICKUP: an object the player carries once he reaches it, the clerk's cash bag):
## `entity` its host handle, `node` its object. Carried within the type's radius once the script allows its
## collection (PREVENT_COLLECTION_OF_PORTABLE_PICKUP false); then attached to the player (IS_ENTITY_ATTACHED_TO_ENTITY)
## and hidden (InvisibleWhenCarried).
var portables := {}   ## entity handle -> {type, node, radius, flags, prevent, carried_by}

func add_portable(entity: int, node: Node3D, type_name: String) -> void:
	var rec := Data.pickup(type_name)
	portables[entity] = {"type": type_name, "node": node, "flags": rec.get("flags", []),
		"radius": float(rec.get("radius_first_person", rec.get("radius", 1.0))), "prevent": true, "carried_by": 0}

func set_portable_prevented(entity: int, prevent: bool) -> void:
	if portables.has(entity):
		portables[entity]["prevent"] = prevent

## The handle a portable is attached to (0: none).
func carried_by(entity: int) -> int:
	return int(portables.get(entity, {}).get("carried_by", 0))

func _carry(host_node: Node, player_handle: int, head: Vector3) -> void:
	for e in portables.keys():
		var p: Dictionary = portables[e]
		var n: Node3D = p["node"]
		if n == null or not is_instance_valid(n):
			portables.erase(e)
			continue
		if int(p["carried_by"]) != 0 or bool(p["prevent"]):
			continue
		var at := n.global_position
		var d := Vector2(head.x - at.x, head.z - at.z).length()
		if d <= float(p["radius"]) and head.y - at.y >= -0.5 and head.y - at.y <= PICK_HEIGHT_M:
			p["carried_by"] = player_handle
			if (p["flags"] as Array).has("InvisibleWhenCarried"):
				n.visible = false
			collected.emit(e, str(p["type"]), 0)

func exists(h: int) -> bool:
	return pickups.has(h)

func was_collected(h: int) -> bool:
	return collected_handles.has(h)

func remove(h: int) -> void:
	var p: Dictionary = pickups.get(h, {})
	if p.is_empty():
		return
	pickups.erase(h)
	var n: Node = p["node"]
	if is_instance_valid(n):
		n.queue_free()

## A pickup's Godot position (Vector3.INF when gone).
func position_of(h: int) -> Vector3:
	var p: Dictionary = pickups.get(h, {})
	if p.is_empty() or not is_instance_valid(p["node"]):
		return Vector3.INF
	return (p["node"] as Node3D).global_position

func node_of(h: int) -> Node3D:
	var p: Dictionary = pickups.get(h, {})
	return p["node"] if not p.is_empty() and is_instance_valid(p["node"]) else null

## Collects a pickup now (the player reached it): its reward, its sound, gone.
func collect(h: int, in_car := false) -> void:
	var p: Dictionary = pickups.get(h, {})
	if p.is_empty():
		return
	var t := str(p["type"])
	var amount := int(p["amount"])
	if Data.is_money(t) and amount != 0:
		Wallet.add(get_tree(), amount)
		total_collected += amount
	var snd := Data.pickup_sound(t, in_car)
	if snd != "" and is_inside_tree():
		GtaSoundVoice.play(Data.sound_graph(), snd, self, null, false, 0.0, 4.0, null, "SFX")
	if not OLD_WEAPON_PICKUPS:
		_give_weapon_rewards(t)
	collected_handles[h] = true
	remove(h)
	collected.emit(h, t, amount)

## Missions round 31: a weapon pickup's rewards (pickups.meta CPickupRewardWeapon: WeaponRef, Equip; CPickupRewardAmmo:
## Amount) go to the player as the game gives them: the jerry can (PICKUP_WEAPON_PETROLCAN) gives WEAPON_PETROLCAN with
## 4500 of AMMO_PETROLCAN, equipped (chinese2 waits for it: HAS_PED_GOT_WEAPON). The script host's give (the script
## weapons and the rig's, natives_cheats.give_weapon). QC_OLD_WEAPON_PICKUPS=1: money rewards only, as before.
func _give_weapon_rewards(t: String) -> void:
	var items := Data.reward_items(t)
	if items.is_empty():
		return
	var host := Wallet.host_of(get_tree())
	if host == null or not host.has_method("player_handle"):
		return
	var ammo := 0
	for it in items:
		ammo += int((it as Dictionary).get("amount", 0))
	for it in items:
		var wn := str((it as Dictionary).get("weapon", ""))
		if wn == "":
			continue
		var wh := YscVm.wrap32(YscVm.joaat(wn.to_lower()))
		preload("res://scripts/script_vm/natives/natives_cheats.gd").give_weapon(host, int(host.call("player_handle")), wh,
			ammo, bool((it as Dictionary).get("equip", false)))

func _process(_dt: float) -> void:
	if pickups.is_empty() and portables.is_empty():
		return
	_find_refs()
	var head := _head()
	if head == Vector3.INF:
		return
	if not portables.is_empty():
		var host := Wallet.host_of(get_tree())
		if host != null and host.has_method("player_handle"):
			_carry(host, int(host.call("player_handle")), head)
	var in_car := player != null and bool(player.get("seated"))
	var near: Array = []
	for h in pickups.keys():
		var p: Dictionary = pickups[h]
		var n: Node3D = p["node"]
		if not is_instance_valid(n):
			pickups.erase(h)
			continue
		var at := n.global_position
		var d := Vector2(head.x - at.x, head.z - at.z).length()
		if not bool(p["script"]) and d > float(p["range"]):
			remove(h)   # an engine-made pickup the player left behind (INFERRED: past its GenerationRange)
			continue
		var flags: Array = p["flags"]
		var can := flags.has("CollectableInCar") if in_car else flags.has("CollectableOnFoot")
		# (missions round 31: RequiresButtonPressToPickup, the jerry can: collected only as the pick-up control is
		# pressed in range, INPUT_PICKUP 38 or the context control 51 the rig gives; QC_OLD_WEAPON_PICKUPS=1: on touch)
		if can and not OLD_WEAPON_PICKUPS and flags.has("RequiresButtonPressToPickup") and not _pickup_pressed():
			can = false
		if can and d <= float(p["radius"]) and head.y - at.y >= -0.5 and head.y - at.y <= PICK_HEIGHT_M:
			collect(h, in_car)
			continue
		if p["light"] != null:
			near.append([d, p["light"]])
	near.sort_custom(func(a: Array, b: Array) -> bool: return float(a[0]) < float(b[0]))
	for i in near.size():
		(near[i][1] as Light3D).visible = i < MAX_LIGHTS

func _find_refs() -> void:
	if player == null or not is_instance_valid(player):
		var ps := get_tree().root.find_children("*", "Player", true, false) if is_inside_tree() else []
		player = ps[0] if not ps.is_empty() else null
	if camera == null or not is_instance_valid(camera):
		camera = get_viewport().get_camera_3d() if is_inside_tree() else null

## The player's head (the camera), else the player node 1.6 m up.
func _head() -> Vector3:
	if camera != null and is_instance_valid(camera) and camera.is_inside_tree():
		return camera.global_position
	if player != null and is_instance_valid(player) and player.is_inside_tree():
		return player.global_position + Vector3(0, 1.6, 0)
	return Vector3.INF

func _ground(at: Vector3) -> Vector3:
	if not is_inside_tree() or get_world_3d() == null:
		return at
	var q := PhysicsRayQueryParameters3D.create(at + Vector3(0, 1.0, 0), at + Vector3(0, -3.0, 0))
	q.collide_with_areas = false
	q.collision_mask = 1
	var hit := get_world_3d().direct_space_state.intersect_ray(q)
	return hit["position"] if not hit.is_empty() else at

func _bb_min_z(model: String) -> float:
	if not _index_loaded:
		_index_loaded = true
		var t := FileAccess.get_file_as_string(PROPS_DIR.path_join("index.json"))
		var d: Variant = JSON.parse_string(t) if t != "" else null
		if d is Dictionary:
			for k in d:
				var bb: Variant = (d[k] as Dictionary).get("bb_min")
				if bb is Array and (bb as Array).size() == 3:
					_bbmin[str(k)] = float(bb[2])
	return float(_bbmin.get(model, 0.0))

## The model's scene (the props' glb read as script_host does: GLTFDocument, the project file or the pack's path).
func _model(model: String) -> Node3D:
	if model == "":
		return null
	if not _scenes.has(model):
		var scene: Node = null
		var rp := PROPS_DIR.path_join(model + ".glb")
		if ResourceLoader.exists(rp):
			var ps: Variant = load(rp)
			if ps is PackedScene:
				scene = (ps as PackedScene).instantiate()
		if scene == null and FileAccess.file_exists(rp):
			var doc := GLTFDocument.new()
			var st := GLTFState.new()
			var gp := ProjectSettings.globalize_path(rp)
			if doc.append_from_file(rp if OS.has_feature("template") or not FileAccess.file_exists(gp) else gp, st) == OK:
				GltfImported.use_imported(st, rp)   # memory round 5: the imported textures, not the decoded RGBA8
				scene = doc.generate_scene(st)
		_scenes[model] = scene
	var s: Node = _scenes[model]
	return (s.duplicate() as Node3D) if s != null else null

func _exit_tree() -> void:
	for m in _scenes:
		var s: Node = _scenes[m]
		if s != null and is_instance_valid(s) and not s.is_inside_tree():
			s.free()
	_scenes.clear()
