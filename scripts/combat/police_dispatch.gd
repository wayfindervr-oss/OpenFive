class_name PoliceDispatch
extends Node3D
## Police dispatch (combat e2) for the player's wanted level, from dispatch.meta (gamedata/weapons/wanted.json):
##   who          WantedResponses[level] DT_PoliceAutomobile / DT_SwatAutomobile: NumPedsToSpawn officers, in
##                the service's DispatchVehicleSets (POLICE_CAR: police3 + S_M_Y_Cop_01; SWAT_JEEP: fbi2 +
##                S_M_Y_Swat_01; the sets' unconditional item -- zone types (countryside sheriffs, army base) are
##                not resolved yet); OFFICERS_PER_CAR to a car (INFERRED); helicopters, boats, road blocks: not yet
##   when         a unit every LawSpawnDelayMin..Max (the MEDIUM column: INFERRED choice) while the response has
##                fewer officers out than it asks for
##   where        on a road lane SPAWN_MIN_M..DispatchOrderDistances OnFootOrderDistance from the player (200 m),
##                out of view when possible; the car drives the lane network (shortest route by length) to the
##                lane nearest the player's last seen position at PURSUIT_K x the lane speed (INFERRED), on rails
##                like far traffic
##   officers     get out STOP_M from the target (or at the route's end): the game's ped models (converter/
##                police_peds.py, the population's ped format and LODs, loaded through AmbientPed), each with the
##                officer's weapon (OFFICER_WEAPON, the game's model in the right hand); while the player is seen
##                they close to ENGAGE_M and fire at the weapon's TimeBetweenShots x OFFICER_FIRE_K, hitting with
##                OFFICER_ACCURACY (INFERRED); unseen they search around the last seen position. They are
##                "qc_police" (Wanted sees through their eyes) and shootable.
##   leaving      wanted cleared or a unit DESPAWN_M away out of view: removed.
## Player damage: PlayerHealth.
## Round 2:
##   zones        the player's popzone box (wanted.json "zones": the smallest box holding the point, as the population
##                exporter picks one) gives its zonebind lawResponseType -> the vehicle sets' ZoneType item (0 the
##                set's plain item, 1 VEHICLE_RESPONSE_COUNTRYSIDE: SHERIFF + S_M_Y_Sheriff_01, 2 _ARMY_BASE) and
##                lawResponseTime -> the LawSpawnDelay column (SLOW / MEDIUM / FAST); a zone item whose vehicle is
##                not exported falls back to the plain item (logged once)
##   sirens       SirenLights on every unit: lights on throughout, the wail while driving, the yelp in the last
##                FAST_M (INFERRED), silent once arrived (INFERRED)
##   pathing      officers move along the population's walk network (the ped paths and navmesh footpaths:
##                PopData.walk_*), A* from the node nearest them to the node nearest the target, straight once the
##                target is in sight within DIRECT_M; running while they move, aiming only once in place

const OFFICERS_PER_CAR := 2       ## INFERRED
const SPAWN_MIN_M := 110.0         ## INFERRED: beyond the traffic's own spawn ring
const STOP_M := 22.0               ## INFERRED: where the car stops short of the target
const ENGAGE_M := 18.0             ## FITTED: the bar row combat2_police_2star's nearest officer holds 17.9..18.7 m
const FAST_M := 60.0               ## INFERRED: the siren switches to the yelp this close
const DIRECT_M := 25.0             ## officers leave the walk network for a straight line within this, in sight
const REPATH_S := 1.5
const PURSUIT_K := 1.4             ## INFERRED: a responding car's speed over the lane's
const OFFICER_FIRE_K := 3.0        ## INFERRED: officers fire slower than the weapon allows
const OFFICER_ACCURACY := 0.2      ## INFERRED: share of an officer's shots that hit the player
const OFFICER_WEAPON := "WEAPON_PISTOL"
const DESPAWN_M := 260.0
const PED_DIR := "../weapons/peds"  ## relative to AmbientPed.ROOT

class Unit:
	var car: GtaVehicle
	var lanes: Array = []      ## route (lane ids)
	var li := 0                ## current lane in the route
	var s := 0.0               ## distance along it
	var v := 0.0
	var ride_h := 0.5
	var arrived := false
	var officers: Array = []   ## [AmbientPed]
	var ped_model := ""
	var count := 2
	var sirens: SirenLights
	var heli := false          ## a helicopter (combat round 10-27): flies, its crew fires from the doors
	var ang := 0.0             ## its orbit angle about the target
	var crew: Array = []       ## [{weapon, fire_t, side}] the shooters aboard (unseen)
	var rotor := 0.0
	# police arrival round 11-04 (PoliceArrival)
	var phys := false          ## off the rails: driven by the vehicle physics
	var halt := false          ## shot / engine dead: brakes to a stop where it is
	var stuck_t := 0.0
	var rest_t := 0.0
	var riders: Array = []     ## [AmbientPed] seated in the car (seat i = index), until they get out
	var exit_t := 0.0          ## since it stopped (the exits' stagger)
	# police round 2 (11-05: PoliceApproach)
	var path: Dictionary = {}  ## the route as one polyline (+ the leg off the lanes); {} with QC_OLD_POLICE_RAILS=1
	var d := 0.0               ## arc length along it
	var leg := 0               ## 0 not planned yet, 1 planned (in the path), -1 none (the route's end is the stop)
	var leg_t := 0.0           ## the next try at planning it
	var hb_side := 0           ## a handbrake-turn stop: -1 / +1 the side swung to (0: a straight stop)
	var hb_t := -1.0           ## time into the swing (-1: not begun)
	var hb_yaw0 := 0.0
	var tyres: PoliceTyres
	var v_prev := 0.0          ## (the riders' heavy_brake: the car's deceleration)
	var decel := 0.0
	var gun_t := 0.0           ## the next look at whether its officers' gun is still in (_gun_ahead)

var player: Node3D
var wanted: Wanted
var health: PlayerHealth
var units: Array = []
var rng := RandomNumberGenerator.new()
var _spawn_t := 0.0
var _peds_doc: Dictionary = {}
var _pool: Dictionary = {}       ## model -> [AmbientPed] released officers
var stats := {"units": 0, "officers": 0, "shots": 0, "hits": 0}

func _ready() -> void:
	rng.randomize()
	var p := "res://gamedata/weapons/police_peds.json"
	if FileAccess.file_exists(p):
		var d: Variant = JSON.parse_string(FileAccess.get_file_as_string(p))
		if d is Dictionary:
			_peds_doc = d

func _data() -> PopData:
	var pop := get_tree().root.find_child("Peds", true, false)
	return (pop as PedPopulation).data if pop is PedPopulation else null

static func _list(v: Variant) -> Array:
	return v if v is Array else ([v] if v != null and not (v is String and v == "") else [])

## The services of the level's response we run: [{type, peds, set}] (automobile kinds only).
func response(level: int) -> Array:
	var wr: Variant = Wanted.dispatch("WantedResponses")
	if not (wr is Array) or level <= 0 or level >= (wr as Array).size():
		return []
	var out: Array = []
	for svc in _list((wr as Array)[level]):
		if not (svc is Dictionary):
			continue
		var t := str(svc.get("DispatchType", ""))
		if t in ["DT_PoliceAutomobile", "DT_SwatAutomobile", "DT_PoliceHelicopter", "DT_SwatHelicopter"]:
			var sets := _list((svc.get("DispatchVehicleSets", {}) as Dictionary).get("Dispatch") if svc.get("DispatchVehicleSets") is Dictionary else null)
			out.append({"type": t, "peds": int(svc.get("NumPedsToSpawn", 0)), "set": str(sets[0]) if not sets.is_empty() else ""})
	return out

## The vehicle set's item for a zone type (0: the unconditional item; 1 / 2: the item with that ZoneType, which
## replaces it there): [vehicle model, ped model] (lower case); [] when the zone's item has no models (the army
## base helicopters) or there is none.
func vehicle_set(name: String, zone_type := 0) -> Array:
	var vs: Variant = (Wanted.dispatch("VehicleSets") as Dictionary).get(name) if Wanted.dispatch("VehicleSets") is Dictionary else null
	var want: String = ZONE_TYPES[clampi(zone_type, 0, 2)]
	if want != "":
		for cs in _list(vs):
			if cs is Dictionary and str(cs.get("ZoneType", "")) == want:
				var pick := _models(cs)
				if pick.is_empty():
					return []
				if FileAccess.file_exists("res://gamedata/vehicles/%s/vehicle.json" % pick[0]) and _peds_doc.has(pick[1]):
					return pick
				if not _warned.has(pick[0]):
					_warned[pick[0]] = true
					push_warning("police: %s / %s (%s) not exported (vehicle.json %s, officer in police_peds.json %s): the plain item instead (converter/police_peds.py)" % [pick[0], pick[1], want, FileAccess.file_exists("res://gamedata/vehicles/%s/vehicle.json" % pick[0]), _peds_doc.has(pick[1])])
				break
	for cs in _list(vs):
		if cs is Dictionary and not (cs as Dictionary).has("ZoneType"):
			var pick := _models(cs)
			if not pick.is_empty():
				return pick
	return []

static func _models(cs: Dictionary) -> Array:
	var vm: Variant = cs.get("VehicleModels", {})
	var pm: Variant = cs.get("PedModels", {})
	var veh := _list((vm as Dictionary).get("Vehicle") if vm is Dictionary else vm)
	var peds := _list((pm as Dictionary).get("Ped") if pm is Dictionary else pm)
	if veh.is_empty() or peds.is_empty():
		return []
	return [str(veh[0]).to_lower(), str(peds[0]).to_lower()]

## The zone at a Godot world point: [lawResponseType, lawResponseTime] of the smallest popzone box holding it
## (wanted.json "zones": [id, x0, y0, x1, y1, type, time] in GTA x / y), [0, 1] outside them all.
static func zone_at(p: Vector3) -> Array:
	# test hook: --police-zone=<type>[,<time>] (the countryside has no exported road lanes yet, so its sheriffs are
	# checked at Legion with --police-zone=1)
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--police-zone="):
			var v := a.trim_prefix("--police-zone=").split(",")
			return [int(v[0]), int(v[1]) if v.size() > 1 else 1]
	var x := p.x
	var y := -p.z
	var best: Array = []
	var area := INF
	for z in Wanted.data().get("zones", []):
		if x >= float(z[1]) and x <= float(z[3]) and y >= float(z[2]) and y <= float(z[4]):
			var a := (float(z[3]) - float(z[1])) * (float(z[4]) - float(z[2]))
			if a < area:
				area = a
				best = z
	return [int(best[5]), int(best[6])] if not best.is_empty() else [0, 1]

const ZONE_TYPES := ["", "VEHICLE_RESPONSE_COUNTRYSIDE", "VEHICLE_RESPONSE_ARMY_BASE"]
const LAW_TIMES := ["SLOW", "MEDIUM", "FAST"]
var _warned := {}

func _delay() -> float:
	var mn: Variant = Wanted.dispatch("LawSpawnDelayMin")
	var mx: Variant = Wanted.dispatch("LawSpawnDelayMax")
	var col: String = LAW_TIMES[clampi(int(zone_at(player.global_position)[1]), 0, 2)] if player != null else "MEDIUM"
	var a := float((mn as Dictionary).get(col, 10.0)) if mn is Dictionary else 10.0
	var b := float((mx as Dictionary).get(col, 20.0)) if mx is Dictionary else 20.0
	return rng.randf_range(a, b)

func _process(delta: float) -> void:
	if wanted == null or player == null:
		return
	if not _late_guns.is_empty():
		_late_step()
	if wanted.level == 0:
		if not units.is_empty():
			for u in units.duplicate():
				_remove(u)
		_spawn_t = 0.0
		return
	_spawn_t -= delta
	if _spawn_t <= 0.0:
		_spawn_t = _delay()
		_dispatch_more()
	_engine_t -= delta
	if _engine_t <= 0.0 and not PoliceApproach.OLD_ENGINE:
		_engine_t = 0.25
		_unit_engines()
	for u in units.duplicate():
		# a car the player got into is handed over (if VehicleDriver did not already): never driven or freed by us
		if u.car != null and is_instance_valid(u.car) and u.car.rider:
			player_took(u.car)
		if u.heli:
			if u.car == null or not is_instance_valid(u.car):
				units.erase(u)
				continue
			_fly(u, delta)
		elif not u.arrived and u.car != null:
			_drive(u, delta)
		elif u.arrived and u.car != null and is_instance_valid(u.car):
			_parked(u, delta)
		for o in u.officers.duplicate():
			_officer(u, o, delta)
		var at := _unit_pos(u)
		if at.distance_to(player.global_position) > DESPAWN_M and not _in_view(at):
			_remove(u)

## Police round 2: the unit cars' engines. They are not the traffic's children, so GtaAudio's traffic layer never
## gave them one: they drove up silent but for the siren. The nearest unit car with its engine on within
## ENGINE_RANGE_M gets the NPC engine and its GtaVehicleSfx (road noise), as the traffic's near cars (its banks
## prepared on a worker first: EngineAudio.prepare_model); ENGINE_MAX at once (the traffic's Quest budget, 2 within
## 35 m, is the traffic's own). QC_OLD_POLICE_ENGINE=1: none.
const ENGINE_RANGE_M := 60.0   ## INFERRED: (the traffic's 35 m) a unit's car pulls up nearer the player's ear
const ENGINE_MAX := 1
var _engine_t := 0.0
var _audio: GtaAudio
var _engine_dbg := 0
const EngineGranular := preload("res://scripts/audio/engine_granular.gd")

func _unit_engines() -> void:
	if _audio == null or not is_instance_valid(_audio):
		var sc := get_tree().current_scene
		_audio = sc.get_node_or_null("Audio") as GtaAudio if sc != null else null
		if _audio == null:
			for n in get_tree().root.find_children("*", "GtaAudio", true, false):
				_audio = n as GtaAudio
				break
	var audio := _audio
	if audio == null:
		if PoliceArrival.DBG and not has_meta("eng_none"):
			set_meta("eng_none", true)
			print("[police] engines: no GtaAudio in the scene")
		return
	var engines: Dictionary = audio.get("_engines")
	if engines == null or engines.is_empty():
		return
	var lp := audio.listener.global_position if audio.listener != null else player.global_position
	var near: Array = []
	for u in units:
		if u.heli or u.car == null or not is_instance_valid(u.car):
			continue
		var d: float = u.car.global_position.distance_to(lp)
		if PoliceArrival.DBG and d < ENGINE_RANGE_M and not u.has_meta("eng_dbg"):
			u.set_meta("eng_dbg", true)
			print("[police] engine? %s %.1f m running %s banks %s" % [u.car.name, d, u.car.engine_running(), engines.has(u.car.model_name)])
		if d < ENGINE_RANGE_M and u.car.engine_running() and engines.has(u.car.model_name):
			near.append([d, u.car])
	near.sort_custom(func(a: Array, b: Array) -> bool: return a[0] < b[0])
	_engine_dbg += 1
	if PoliceArrival.DBG and _engine_dbg % 16 == 0:
		var nd := INF
		for u in units:
			if not u.heli and u.car != null and is_instance_valid(u.car):
				nd = minf(nd, u.car.global_position.distance_to(lp))
		print("[police] engines: %d banks, nearest unit car %.1f m, %d in range" % [engines.size(), nd, near.size()])
	var keep := {}
	for i in mini(near.size(), ENGINE_MAX):
		keep[near[i][1]] = true
	for u in units:
		if u.heli or u.car == null or not is_instance_valid(u.car):
			continue
		var e: Node = u.car.get_node_or_null("EngineAudio")
		if keep.has(u.car) and e == null:
			if EngineGranular.prepare_model(engines, u.car.model_name):
				GtaAudio.attach_engine_to(u.car, u.car.model_name, true, engines)
				stats["engines"] = int(stats.get("engines", 0)) + 1
		elif not keep.has(u.car) and e != null and bool(e.get("npc")):
			e.name = "EngineAudioOld"
			e.queue_free()
			var fx: Node = u.car.get_node_or_null("VehicleSfx")
			if fx != null:
				fx.name = "VehicleSfxOld"
				fx.queue_free()

## Where a unit is (its car, or its first officer once the player has taken the car).
func _unit_pos(u: Unit) -> Vector3:
	if u.car != null and is_instance_valid(u.car):
		return u.car.global_position
	for o in u.officers:
		if is_instance_valid(o):
			return (o as Node3D).global_position
	return player.global_position

## The player takes a unit's car (VehicleDriver.controller_of -> player_took, the contract of
## TrafficPopulation.player_took): the unit stops driving and placing it, lets it go from its bookkeeping (the car is
## never freed by _remove at despawn), and the officers riding in it are put out at its doors (the unit's officers
## ride unseen until they unload: the ejection is their unload). The car gets its physics back. False for a car
## that is not one of ours.
func player_took(car: GtaVehicle) -> bool:
	for u in units:
		if u.car != car:
			continue
		if not u.arrived:
			u.arrived = true
			u.v = 0.0
			_unload(u, true)
		else:
			_unload(u, true)   # (riders still seated: put out at once)
		if u.sirens != null:
			u.sirens.wailing = false
		u.car = null
		car.controller = null
		car.freeze = false
		car.set_physics_process(true)
		car.process_mode = Node.PROCESS_MODE_INHERIT
		car.throttle = 0.0
		car.brake = 0.0
		car.steer = 0.0
		car.hold_still = false
		car.handbrake = false
		taken = taken.filter(func(c: Variant) -> bool: return is_instance_valid(c))   # (12-24: VehicleUpkeep frees them)
		taken.append(car)
		return true
	return false

## Cars the player took from the units (kept out of every unit for good).
var taken: Array = []

## Stability round 7 (the 10-19 headset session's multi-second freezes while the player shot it out in Legion
## Square): a unit's car was built on the main thread at its spawn (the glTF parse the first time, the materials every
## time: 650 ms on the desktop proxy for the first police car, 50-120 ms for each further one) and its officers'
## outfit templates too (a glTF parse each). Now the car's template and parts (scene copy + materials) are made by
## GtaVehicleModel's workers and the officers' outfits by a worker here, and the unit spawns once they are in.
var _veh_parts := {}       ## vehicle model -> parts (GtaVehicleModel.take_parts), taken by the next unit's car
var _off_tasks := {}       ## officer outfit dir -> WorkerThreadPool task
var _off_out := {}         ## dir -> template (worker result)
var _off_tex := {}         ## dir -> [texture paths loading]
var _off_mutex := Mutex.new()
var _gun_asked := {}       ## officers' gun model -> msec its worker read was asked for
const GUN_WAIT_MS := 8000  ## after this long the unit spawns without it (parsed as the officers are armed, as before)
static var OLD_POLICE_GUN := OS.get_environment("QC_OLD_POLICE_GUN") == "1"

func _unit_ready(veh_model: String, ped_model: String) -> bool:
	var ok := OLD_POLICE_GUN or _gun_ready(ped_model)
	if not _veh_parts.has(veh_model):
		GtaVehicleModel.request_template(veh_model)
		if GtaVehicleModel.template_ready(veh_model):
			GtaVehicleModel.request_parts(veh_model)
			var parts := GtaVehicleModel.take_parts(veh_model)
			if parts.is_empty():
				ok = false   # the parts job runs
			else:
				_veh_parts[veh_model] = parts   # ({"failed": true}: built on the main thread as before)
		else:
			ok = false
	var info: Dictionary = _peds_doc.get(ped_model, {})
	for of in info.get("outfits", []):
		var dir := "../weapons/" + str(of)
		if not AmbientPed.has_template(dir):
			ok = _officer_ready(dir, ped_model) and ok
	return ok

## (12-23) The officers' gun, as their car and outfits: read on the weapons' worker before the unit spawns. The warm-up's
## 46 weapon models push the pistol read at start out of HeldWeapon's 16-template cache, and the first officer armed
## parsed it in the frame (223-278 ms on the headset, in every shoot-out). QC_OLD_POLICE_GUN=1: as before.
func _gun_ready(ped_model: String) -> bool:
	var rel := _gun_rel(ped_model)
	if rel == "":
		return true
	if HeldWeapon.models_ready([rel]):
		_gun_asked.erase(rel)
		return true
	var now := Time.get_ticks_msec()
	if not _gun_asked.has(rel):
		_gun_asked[rel] = now
		HeldWeapon.preload_models([rel])
	return now - int(_gun_asked[rel]) >= GUN_WAIT_MS

## The model file of the officers' gun ("": none exported).
func _gun_rel(ped_model: String) -> String:
	# (a generator of its own: the dispatch's sequence stays as it is)
	var gun := WeaponData.get_info(PedCombat.equip_gun(ped_model, RandomNumberGenerator.new(), OFFICER_WEAPON))
	if not gun.has("glb"):
		gun = WeaponData.get_info(OFFICER_WEAPON)
	return str(gun.get("glb", ""))

## (12-24) The gun was in when the unit spawned, and the cache may drop it on the unit's way: looked at again (and read
## again) from GUN_AHEAD_M before its officers are made at SEAT_M. QC_OLD_GUN_ARM=1: not.
const GUN_AHEAD_M := 60.0
const GUN_AHEAD_S := 0.25
func _gun_ahead(u: Unit, delta: float) -> void:
	u.gun_t -= delta
	if u.gun_t > 0.0 or HeldWeapon.OLD_GUN_ARM:
		return
	u.gun_t = GUN_AHEAD_S
	if not (_pool.get(u.ped_model, []) as Array).is_empty():
		return   # (released officers with their guns)
	var rel := _gun_rel(u.ped_model)
	if rel != "":
		HeldWeapon.gun_wait(rel)   # (asks for it when it is not in; in: counted as used now)

func _officer_ready(dir: String, model: String) -> bool:
	if not _off_tasks.has(dir):
		_off_tasks[dir] = LoaderWatch.add_task(func() -> void:
			var t := AmbientPed.build_template(dir, model)
			_off_mutex.lock()
			_off_out[dir] = t
			_off_mutex.unlock(), false, "officer outfit " + dir)
		return false
	var task: int = _off_tasks[dir]
	if task >= 0:
		if not WorkerThreadPool.is_task_completed(task):
			return false
		FrameProbe.wait_task(task, "police_dispatch")
		_off_tasks[dir] = -1
	_off_mutex.lock()
	var t: Dictionary = _off_out.get(dir, {})
	_off_mutex.unlock()
	if t.is_empty():
		_off_tasks.erase(dir)
		_off_out.erase(dir)
		AmbientPed.commit_template(dir, {})   # unreadable: setup() fails at once instead of parsing again
		return true
	# its textures as threaded requests (as PedPopulation's preloader), then the template is committed
	if not _off_tex.has(dir):
		var paths: Array = []
		var tex_dir: String = str(t.get("base", "")).path_join("tex")
		for k2 in (t["man"] as Dictionary).get("materials", {}):
			var desc: Dictionary = t["man"]["materials"][k2]
			for k in ["diffuse", "normal", "spec"]:
				if desc.has(k):
					var p := tex_dir.path_join(desc[k])
					if ResourceLoader.exists(p) and not paths.has(p) and not PedMaterials._textures.has(p):
						LoaderWatch.request(p)
						paths.append(p)
		_off_tex[dir] = paths
	var left: Array = []
	for p in _off_tex[dir]:
		var st := LoaderWatch.poll(p)
		if st == ResourceLoader.THREAD_LOAD_IN_PROGRESS:
			left.append(p)
		elif st == ResourceLoader.THREAD_LOAD_LOADED:
			PedMaterials._textures[p] = LoaderWatch.got(p) as Texture2D
	_off_tex[dir] = left
	if not left.is_empty():
		return false
	if not FrameProbe.claim_heavy():
		return false   # one heavy build per frame across the systems
	AmbientPed.warm_textures(t)
	AmbientPed.commit_template(dir, t)
	_off_tex.erase(dir)
	_off_tasks.erase(dir)
	_off_mutex.lock()
	_off_out.erase(dir)
	_off_mutex.unlock()
	return true

func _exit_tree() -> void:
	for dir in _off_tasks:
		if int(_off_tasks[dir]) >= 0:
			FrameProbe.wait_task(int(_off_tasks[dir]), "police_dispatch")
	for dir in _off_out:
		var t: Dictionary = _off_out[dir]
		if not t.is_empty() and t.get("scene") is Node:
			(t["scene"] as Node).free()
	_off_out.clear()
	for m in _veh_parts:
		var r: Variant = (_veh_parts[m] as Dictionary).get("root")
		if r is Node:
			(r as Node).free()
	_veh_parts.clear()

## Spawns one unit of the first service still short of its officer count.
func _dispatch_more() -> void:
	for svc in response(wanted.level):
		var out := 0
		for u in units:
			if u.get_meta("svc", "") == svc["type"]:
				out += u.officers.size() if u.arrived and u.riders.is_empty() else u.count
		if out >= int(svc["peds"]):
			continue
		var vs := vehicle_set(str(svc["set"]), int(zone_at(player.global_position)[0]))
		if vs.is_empty():
			continue
		if not _unit_ready(str(vs[0]), str(vs[1])):
			_spawn_t = minf(_spawn_t, 0.25)   # its car / officers still being prepared: soon again
			return
		var u: Unit
		if str(svc["type"]) in HELI_TYPES:
			u = _spawn_heli(str(vs[0]), str(vs[1]), mini(HELI_CREW, int(svc["peds"]) - out), str(svc["type"]))
		else:
			u = _spawn_unit(str(vs[0]), str(vs[1]), mini(OFFICERS_PER_CAR, int(svc["peds"]) - out))
		if u != null:
			u.set_meta("svc", svc["type"])
		return

## dispatch.meta DispatchOrderDistances for a service: OnFootOrderDistance, or MinInVehicleOrderDistance while the
## player is in a vehicle (combat round 10-27: before, the on-foot 200 m always: a unit sent at a player driving at
## 30 m/s appeared a few seconds ahead of the car).
func order_distance(svc: String) -> float:
	var seated := player != null and bool(player.get("seated"))
	for it in _list(Wanted.dispatch("DispatchOrderDistances")):
		if it is Dictionary and str(it.get("DispatchType", "")) == svc:
			var key := "MinInVehicleOrderDistance" if seated else "OnFootOrderDistance"
			if seated and not (it as Dictionary).has(key):
				key = "InVehicleOrderDistance"
			return float(it.get(key, it.get("OnFootOrderDistance", 200.0)))
	return 350.0 if seated else 200.0

# -- helicopters (combat round 10-27) ---------------------------------------------------------------------------------
## dispatch.meta WantedResponses: DT_PoliceHelicopter (3 peds, from 3 stars) and DT_SwatHelicopter (5, from 4 stars),
## both from the POLICE_HELI_1 set (polmav + S_M_Y_Swat_01; none on the army base). Before, only the automobile
## services ran: no helicopter at any level. A helicopter spawns out of view at the service's order distance,
## HELI_SPAWN_UP_M up, flies to the last seen position at HELI_SPEED and circles it HELI_ALT_M above at HELI_ORBIT_M,
## its right side towards it; its crew (unseen, as the units' riders) fire from the doors with their loadout's gun
## (LOADOUT_SWAT: the carbine) and their combat info's accuracy and rate while they see the player within
## HELI_RANGE_M. It is in "qc_police": Wanted sees through it. Shot down (engine dead), it falls with physics and its
## crew stops. The spotlight at night, rappelling: not yet.
const HELI_TYPES := ["DT_PoliceHelicopter", "DT_SwatHelicopter"]
const HELI_CREW := 3            ## INFERRED: polmav's four seats less the pilot
const HELI_ALT_M := 30.0        ## INFERRED
const HELI_ORBIT_M := 35.0      ## INFERRED
const HELI_SPEED := 25.0        ## INFERRED: m/s on the way in
const HELI_ORBIT_SPEED := 9.0   ## INFERRED: m/s around the target
const HELI_SPAWN_UP_M := 60.0   ## INFERRED
const HELI_MIN_GROUND_M := 18.0 ## INFERRED: never lower over the ground below
const HELI_RANGE_M := 110.0     ## INFERRED
const HELI_DOOR := Vector3(1.2, -0.4, 0.3)   ## INFERRED: the side door's offset in the airframe (x: right)

func _spawn_heli(veh_model: String, ped_model: String, count: int, svc: String) -> Unit:
	if count <= 0:
		return null
	var order := order_distance(svc)
	var from := Vector3.ZERO
	var ok := false
	for _try in 16:
		var a := rng.randf() * TAU
		from = wanted.last_seen + Vector3(cos(a) * order, HELI_SPAWN_UP_M, sin(a) * order)
		if not _in_view(from) or _try >= 12:
			ok = true
			break
	if not ok:
		return null
	var car := GtaVehicle.new()
	car.name = "PoliceHeli_%s_%d" % [veh_model, stats["units"]]
	get_tree().current_scene.add_child(car)
	var parts: Dictionary = _veh_parts.get(veh_model, {})
	_veh_parts.erase(veh_model)
	if not car.spawn(veh_model, {} if parts.has("failed") else parts):
		car.queue_free()
		return null
	car.wait_for_ground = false
	car.freeze_mode = RigidBody3D.FREEZE_MODE_KINEMATIC
	car.freeze = true
	car.set_physics_process(false)
	car.set_process(false)
	car.engine_on = true
	car.rotor_spin = 1.0
	car.gear_down = false
	car.lights = true
	car.controller = self
	car.add_to_group("qc_police")
	var to := wanted.last_seen - from
	car.global_transform = Transform3D(Basis(Vector3.UP, atan2(-to.x, -to.z)), from)
	var u := Unit.new()
	u.car = car
	u.heli = true
	u.arrived = true   # (no road route, no unload)
	u.ped_model = ped_model
	u.count = count
	u.ang = atan2(from.z - wanted.last_seen.z, from.x - wanted.last_seen.x)
	for i in count - 1:   # the pilot flies; the others shoot
		u.crew.append({"weapon": PedCombat.equip_gun(ped_model, rng, OFFICER_WEAPON), "fire_t": rng.randf_range(1.0, 3.0),
			"side": 1.0 if i % 2 == 0 else -1.0})
	units.append(u)
	stats["units"] += 1
	stats["helis"] = int(stats.get("helis", 0)) + 1
	return u

func _fly(u: Unit, delta: float) -> void:
	var car := u.car
	if not car.engine_alive():
		# shot down: physics takes it (it falls); the unit lets it go
		car.remove_from_group("qc_police")
		car.controller = null
		car.freeze = false
		car.set_physics_process(true)
		car.set_process(true)
		units.erase(u)
		return
	var tgt := wanted.last_seen
	var here := car.global_position
	var flat := Vector2(here.x - tgt.x, here.z - tgt.z)
	var goal: Vector3
	var speed := HELI_SPEED
	if flat.length() > HELI_ORBIT_M * 1.6:
		goal = Vector3(tgt.x, tgt.y + HELI_ALT_M, tgt.z)
		u.ang = atan2(here.z - tgt.z, here.x - tgt.x)
	else:
		u.ang = fmod(u.ang + HELI_ORBIT_SPEED / HELI_ORBIT_M * delta, TAU)
		goal = tgt + Vector3(cos(u.ang) * HELI_ORBIT_M, HELI_ALT_M, sin(u.ang) * HELI_ORBIT_M)
		speed = HELI_ORBIT_SPEED * 1.5
	# not into the hills: at least HELI_MIN_GROUND_M over the ground below the goal
	var q := PhysicsRayQueryParameters3D.create(goal + Vector3.UP * 200.0, goal + Vector3.DOWN * 300.0)
	q.exclude = [car.get_rid()]
	var hit := get_world_3d().direct_space_state.intersect_ray(q)
	if not hit.is_empty():
		goal.y = maxf(goal.y, (hit["position"] as Vector3).y + HELI_MIN_GROUND_M)
	var step := goal - here
	var move := step.limit_length(speed * delta)
	var pos := here + move
	# the right side (the shooters' door) towards the target while circling; the nose along the way in
	var look := (tgt - pos) if flat.length() <= HELI_ORBIT_M * 1.6 else step
	look.y = 0.0
	var yaw := car.rotation.y
	if look.length() > 0.5:
		var want_yaw := atan2(-look.x, -look.z) + (PI * 0.5 if flat.length() <= HELI_ORBIT_M * 1.6 else 0.0)
		yaw = lerp_angle(yaw, want_yaw, clampf(delta * 1.2, 0.0, 1.0))
	var pitch := -clampf(move.length() / maxf(delta, 1e-4) * 0.006, 0.0, 0.21)   # (nose down with speed, as AmbientAirSea)
	car.global_transform = Transform3D(Basis(Vector3.UP, yaw) * Basis(Vector3.RIGHT, pitch), pos)
	u.rotor = fposmod(u.rotor + delta * TAU * 5.0, TAU)
	car.model.set_rotors(u.rotor, 1.0)
	if wanted.seen and not _arresting():
		for c in u.crew:
			_heli_fire(u, c, delta)

func _heli_fire(u: Unit, c: Dictionary, delta: float, door_local := Vector3.INF, range_m := HELI_RANGE_M) -> void:
	c["fire_t"] = float(c["fire_t"]) - delta
	if float(c["fire_t"]) > 0.0:
		return
	var info := WeaponData.get_info(str(c["weapon"]))
	var ci := PedCombat.combat_info(u.ped_model)
	var rate := maxf(float(ci.get("WeaponShootRateModifier", 1.0)), 0.1)
	c["fire_t"] = float(info.get("time_between_shots", 0.4)) / rate * OFFICER_FIRE_K * rng.randf_range(0.8, 1.6)
	if door_local == Vector3.INF:
		door_local = Vector3(HELI_DOOR.x * float(c["side"]), HELI_DOOR.y, HELI_DOOR.z)
	var door := u.car.global_transform * door_local
	var aim := player.global_position + Vector3.UP * AIM_AT_M
	if door.distance_to(aim) > range_m:
		return
	var q := PhysicsRayQueryParameters3D.create(door, aim)
	q.exclude = [u.car.get_rid()]
	var blk := WorldGlass.ray(get_world_3d().direct_space_state, q)
	var clear: bool = blk.is_empty() or blk["collider"] == player
	if clear:
		_glass_on_way(info, blk, door, aim)
	stats["shots"] += 1
	var fx: Dictionary = info.get("fx", {})
	if str(fx.get("FlashFx", "")) != "":
		HeldWeapon.start_fx(self, str(fx["FlashFx"]), Transform3D(CombatHits._basis_y((aim - door).normalized()), door))
	WeaponAudio.play_fire(self, info, door)
	if PedReactions.exists():
		PedReactions.of(self).shot(door, (aim - door).normalized(), aim, false, null, u.car)
	if clear and rng.randf() < float(ci.get("WeaponAccuracy", OFFICER_ACCURACY)) and health != null:
		stats["hits"] += 1
		health.damage(CombatHits.damage_at(info, door.distance_to(aim)), door)
	elif not clear:
		WeaponAudio.play_impact(self, info, blk["position"])
	else:
		WeaponAudio.npc_miss(self, info, door, aim)

## Drive-bys on the way in (combat round 10-27): a unit whose officers' combat info has BF_CanDoDrivebys
## (combatbehaviour.meta: SWAT and ARMY; not COP) fires from the front passenger seat while driving, when that seat's
## drive-by info (driveby.json, the car's layout) allows the officer's gun (DRIVEBY_STANDARD_FRONT_RIGHT: the one- and
## two-handed groups, so the carbine), at a player it sees within DRIVEBY_RANGE_M (INFERRED); from the seat's window
## (DRIVEBY_WINDOW: INFERRED offset). The rider is unseen, as all riders.
const DRIVEBY_RANGE_M := 60.0
const DRIVEBY_WINDOW := Vector3(0.95, 0.75, 0.0)
const DriveBy := preload("res://scripts/combat/drive_by.gd")

func _driveby(u: Unit, delta: float) -> void:
	if not u.has_meta("db_checked"):
		u.set_meta("db_checked", true)
		var flags := str(PedCombat.combat_info(u.ped_model).get("BehaviourFlags", ""))
		# the loadout's guns, the equipped one first: the first the seat allows (NOOSE: the carbine is two-handed, a
		# front seat takes one-handed guns only, so their pistol)
		var guns: Array = []
		var eq: Array = []
		PedCombat._items_rng((PedCombat.doc().get("loadouts", {}) as Dictionary).get(str(PedCombat.model_info(u.ped_model).get("loadout", "")), []), guns, rng, eq)
		var w := DriveBy.pick(DriveBy.seat_info(u.car.model_name, 1), eq + guns)
		if "BF_CanDoDrivebys" in flags and u.count >= 2 and w != "" and WeaponData.get_info(w).has("glb"):
			u.crew.append({"weapon": w, "fire_t": rng.randf_range(1.0, 2.0), "side": 1.0})
	if u.crew.is_empty() or not wanted.seen or _arresting():
		return
	for c in u.crew:
		_heli_fire(u, c, delta, DRIVEBY_WINDOW, DRIVEBY_RANGE_M)

func _in_view(p: Vector3) -> bool:
	var cam := get_viewport().get_camera_3d()
	if cam == null:
		return false
	return (p - cam.global_position).normalized().dot(-cam.global_basis.z) > 0.3

func _spawn_unit(veh_model: String, ped_model: String, count: int) -> Unit:
	var data := _data()
	if data == null:
		return null
	var target := wanted.last_seen
	var order := order_distance("DT_PoliceAutomobile")
	var cand := data.lanes_near(player.global_position, order)
	var start := -1
	for _try in 40:
		if cand.is_empty():
			break
		var l: int = cand[rng.randi() % cand.size()]
		var mid := data.lane_a[l].lerp(data.lane_b[l], 0.5)
		var d := mid.distance_to(player.global_position)
		if d < SPAWN_MIN_M or (_in_view(mid) and _try < 30):
			continue
		if not PoliceArrival.OLD_ARRIVE and _unit_car_near(mid, UNIT_GAP_M) != null and _try < 36:
			continue   # (not on top of another unit: two cars on one route drove inside each other)
		start = l
		break
	if start < 0:
		return null
	var goal := _nearest_lane(data, target)
	var goal_t := 1.0
	if not PoliceApproach.OLD_REACH:
		# police round 2: the lane point nearest the target (not the nearest lane end), out to REACH_M (the pier's
		# entrance is 159 m from every lane end: before, no unit was sent at all)
		var g := _goal_lane(data, target)
		goal = int(g[0])
		goal_t = float(g[1])
	var route := _route(data, start, goal)
	if route.is_empty():
		stats["no_route"] = int(stats.get("no_route", 0)) + 1
		return null
	var car := GtaVehicle.new()
	car.name = "Police_%s_%d" % [veh_model, stats["units"]]
	get_tree().current_scene.add_child(car)
	var parts: Dictionary = _veh_parts.get(veh_model, {})
	_veh_parts.erase(veh_model)
	if not car.spawn(veh_model, {} if parts.has("failed") else parts):
		car.queue_free()
		return null
	car.wait_for_ground = false
	car.freeze_mode = RigidBody3D.FREEZE_MODE_KINEMATIC
	car.freeze = true
	car.set_physics_process(false)
	car.lights = true
	car.controller = self   # VehicleDriver hands the car over with player_took()
	var u := Unit.new()
	u.car = car
	u.lanes = route
	u.ped_model = ped_model
	u.count = count
	u.ride_h = _ride_height(car)
	if not PoliceApproach.OLD_RAILS and not PoliceArrival.OLD_ARRIVE:
		u.path = PoliceApproach.route_path(data.lane_a, data.lane_b, route, goal_t)
		if PoliceApproach.OLD_CLOSE:
			u.leg = -1
		# (test hook QC_POLICE_HB=1 / 0: every unit / none stops with the handbrake turn)
		var hb_hook := OS.get_environment("QC_POLICE_HB")
		if not PoliceApproach.OLD_SKID and (hb_hook == "1" or (hb_hook != "0" and rng.randf() < PoliceApproach.HB_CHANCE)):
			u.hb_side = 1 if rng.randf() < 0.5 else -1
	var t0 := Time.get_ticks_usec()
	u.sirens = SirenLights.fit(car, veh_model)
	FrameProbe.add("police.unit.sirens", Time.get_ticks_usec() - t0)
	if u.sirens != null:
		t0 = Time.get_ticks_usec()
		u.sirens.wailing = true
		FrameProbe.add("police.unit.wail", Time.get_ticks_usec() - t0)
	t0 = Time.get_ticks_usec()
	for seat in mini(count, 2):
		PoliceArrival.want(PoliceArrival.plan(car, seat))   # (the seat / exit clips: in before it arrives)
	FrameProbe.add("police.unit.plan", Time.get_ticks_usec() - t0)
	units.append(u)
	stats["units"] += 1
	if u.path.is_empty():
		_place(u)
	else:
		_place_path(u)
	return u

static func _ride_height(car: GtaVehicle) -> float:
	var lowest := INF
	for w in car.wheels:
		lowest = minf(lowest, float(w["pos"].y) + car.hd.lower + 1.0 / (car.hd.susp_force * maxf(car.wheels.size(), 1)) - float(w["radius"]))
	return -lowest if is_finite(lowest) else 0.5

func _nearest_lane(data: PopData, p: Vector3) -> int:
	var best := -1
	var bd := INF
	for l in data.lanes_near(p, 80.0):
		var d := data.lane_b[l].distance_to(p)
		if d < bd:
			bd = d
			best = l
	return best

## Police round 2: the lane whose nearest point is nearest `p`, searched out to PoliceApproach.REACH_M (nearest
## ring first): [lane, share along it]; [-1, 1] none.
func _goal_lane(data: PopData, p: Vector3) -> Array:
	for r in PoliceApproach.REACH_M:
		var g := PoliceApproach.goal_lane(data.lane_a, data.lane_b, data.lanes_near(p, float(r)), p)
		if int(g[0]) >= 0:
			return [g[0], g[1]]
	return [-1, 1.0]

## Shortest route (by length) from lane `a` to lane `b` over the lane graph (Dijkstra on lanes: a lane's end node
## leads to the lanes out of it). [] when unreachable or too far.
func _route(data: PopData, a: int, b: int) -> Array:
	if a < 0 or b < 0:
		return []
	var dist := {a: 0.0}
	var prev := {}
	var open := [a]
	var expanded := 0
	while not open.is_empty() and expanded < 6000:
		var bi := 0
		for i in open.size():
			if float(dist[open[i]]) < float(dist[open[bi]]):
				bi = i
		var l: int = open[bi]
		open.remove_at(bi)
		expanded += 1
		if l == b:
			var out := [b]
			while prev.has(out[0]):
				out.push_front(prev[out[0]])
			return out
		for n in data.lanes_out[data.lane_to[l]]:
			var nd := float(dist[l]) + data.lane_length(int(n))
			if not dist.has(n) or nd < float(dist[n]):
				dist[n] = nd
				prev[n] = l
				if not open.has(n):
					open.append(n)
	return []

func _drive(u: Unit, delta: float) -> void:
	if PoliceArrival.OLD_ARRIVE:
		_drive_old(u, delta)
		return
	var data := _data()
	if data == null:
		return
	if u.car.last_shot_ms > 0 or not u.car.engine_alive():
		u.halt = true   # (combat round 4: shot or dead: it stops and the officers get out; now it brakes to that stop)
	var here := u.car.global_position
	var to_player := here.distance_to(player.global_position)
	if u.riders.is_empty() and to_player < PoliceArrival.SEAT_M + GUN_AHEAD_M:
		_gun_ahead(u, delta)
	if to_player < PoliceArrival.SEAT_M and u.riders.is_empty():
		_seat_riders(u)
	_riders_brace(u, delta)
	var on_path := not u.path.is_empty()
	if on_path and u.leg == 0:
		_plan_leg(u, data, delta)
	elif on_path and u.leg == 2:
		_replan_leg(u, data, delta)
	if not u.phys:
		var close := to_player < PoliceArrival.APPROACH_M or here.distance_to(wanted.last_seen) < PoliceArrival.APPROACH_M or u.halt
		if on_path:
			# (police round 2: its stop within APPROACH_M along the route, wherever the player is: the pier's lane end)
			close = close or PoliceApproach.length(u.path) - u.d < PoliceArrival.APPROACH_M
		if close and _ground_below(u.car):
			_to_physics(u)
		elif u.halt:
			_drive_old(u, delta)   # (no collision under it to brake on: the old stop)
			return
		else:
			_drive_rails(u, delta, data)
			return
	_drive_phys(u, delta, data)

## Another unit's car within `r` of `p` (null: none).
func _unit_car_near(p: Vector3, r: float, except: Unit = null) -> GtaVehicle:
	for o in units:
		if o != except and not o.heli and o.car != null and is_instance_valid(o.car) and o.car.global_position.distance_to(p) < r:
			return o.car
	return null

## The nearest other unit car ahead of `u`'s (within a narrow cone, FOLLOW_M): [distance, its speed]; [INF, 0] none.
func _unit_ahead(u: Unit) -> Array:
	var best := INF
	var bv := 0.0
	var fwd := -u.car.global_basis.z
	for o in units:
		if o == u or o.heli or o.car == null or not is_instance_valid(o.car):
			continue
		var to: Vector3 = o.car.global_position - u.car.global_position
		to.y = 0.0
		var dd := to.length()
		# (on top of each other: the later unit gives way, as if the earlier one were just ahead)
		var stacked := dd < 6.0 and units.find(o) < units.find(u)
		if dd < FOLLOW_M and dd < best and (to.dot(fwd) > dd * 0.8 or stacked):
			best = dd
			bv = o.car.speed if o.phys else o.v
	return [best, bv]

const UNIT_GAP_M := 30.0   ## a unit spawns no nearer another unit's car than this
const FOLLOW_M := 25.0     ## a unit car this close behind another follows it
const FOLLOW_GAP_M := 8.0  ## and keeps this gap (centre to centre; INFERRED)

## On the lane network, placed (far from the player): as before the round, but behind another unit it follows at a gap
## instead of driving through it.
func _drive_rails(u: Unit, delta: float, data: PopData) -> void:
	if not u.path.is_empty():
		_drive_path(u, delta, data)
		return
	var l: int = u.lanes[u.li]
	var cruise := data.lane_speed(l) * PURSUIT_K
	var ahead := _unit_ahead(u)
	if float(ahead[0]) < FOLLOW_M:
		cruise = minf(cruise, maxf(float(ahead[1]), 0.0) * clampf((float(ahead[0]) - FOLLOW_GAP_M) / (FOLLOW_M - FOLLOW_GAP_M) + 0.5, 0.0, 1.2))
	u.v = move_toward(u.v, cruise, (4.0 if cruise > u.v else 8.0) * delta)
	u.s += u.v * delta
	while u.s > data.lane_length(l) and u.li < u.lanes.size() - 1:
		u.s -= data.lane_length(l)
		u.li += 1
		l = u.lanes[u.li]
	var p0 := u.car.global_position
	_place(u)
	if PoliceArrival.DBG and p0.distance_to(u.car.global_position) > 2.0:
		print("[police] rails jump %s %.1f m: li %d/%d lane %d s %.1f len %.1f v %.1f from %s to %s" % [u.car.name, p0.distance_to(u.car.global_position), u.li, u.lanes.size(), l, u.s, data.lane_length(l), u.v, p0, u.car.global_position])
	_driveby(u, delta)
	if u.sirens != null:
		u.sirens.fast = u.car.global_position.distance_to(wanted.last_seen) < FAST_M
	if u.li == u.lanes.size() - 1 and u.s >= data.lane_length(l) - 1.0:
		_arrive(u)   # (the route's end, far from the player: nothing to see brake)

## Police round 2: on the rails along the route's polyline (PoliceApproach.route_path: the junctions' lane offsets
## joined, no jump), its heading smoothed over the corner; behind another unit it follows at a gap.
func _drive_path(u: Unit, delta: float, data: PopData) -> void:
	var seg := PoliceApproach.segment(u.path, u.d)
	var l: int = (u.path["lane"] as PackedInt32Array)[seg]
	var cruise := data.lane_speed(l) * PURSUIT_K if l >= 0 else PoliceApproach.LEG_SPEED
	var ahead := _unit_ahead(u)
	if float(ahead[0]) < FOLLOW_M:
		cruise = minf(cruise, maxf(float(ahead[1]), 0.0) * clampf((float(ahead[0]) - FOLLOW_GAP_M) / (FOLLOW_M - FOLLOW_GAP_M) + 0.5, 0.0, 1.2))
	u.v = move_toward(u.v, cruise, (4.0 if cruise > u.v else 8.0) * delta)
	var total := PoliceApproach.length(u.path)
	u.d = minf(u.d + u.v * delta, total)
	var p0 := u.car.global_position
	_place_path(u)
	var jump := p0.distance_to(u.car.global_position) - u.v * delta
	stats["rail_jump_max"] = maxf(float(stats.get("rail_jump_max", 0.0)), snappedf(jump, 0.01))
	if PoliceArrival.DBG and jump > 1.0:
		print("[police] rails jump %s %.1f m at d %.1f" % [u.car.name, jump, u.d])
	_driveby(u, delta)
	if u.sirens != null:
		u.sirens.fast = u.car.global_position.distance_to(wanted.last_seen) < FAST_M
	if u.d >= total - 1.0:
		if u.leg == 0:
			_plan_leg(u, data, delta, true)
			if u.leg >= 1:
				return
		_arrive(u)   # (the route's end, far from the player: nothing to see brake)

func _place_path(u: Unit) -> void:
	var p := PoliceApproach.point(u.path, u.d)
	var h := PoliceApproach.heading(u.path, u.d)
	u.car.global_transform = Transform3D(Basis(Vector3.UP, atan2(-h.x, -h.z)), p + Vector3.UP * u.ride_h)
	u.car.speed = u.v
	var m := u.car.model
	for i in u.car.wheels.size():
		var w: Dictionary = u.car.wheels[i]
		w["spin"] = fposmod(float(w.get("spin", 0.0)) + u.v * get_process_delta_time() / float(w["radius"]), TAU)
		if i < m.wheel_spin.size():
			m.wheel_spin[i].basis = Basis(Vector3.RIGHT, -float(w["spin"]))

## Police round 2: the leg off the lane network from the route's end towards the last seen position
## (PoliceApproach.plan_leg), planned once the route's end is within LEG_PLAN_M and its collision is in (retried
## every 0.5 s; `force` at the route's end: planned now or none).
func _plan_leg(u: Unit, data: PopData, delta: float, force := false) -> void:
	if PoliceApproach.length(u.path) - u.d > PoliceApproach.LEG_PLAN_M and not force:
		return
	u.leg_t -= delta
	if u.leg_t > 0.0 and not force:
		return
	u.leg_t = 0.5
	# (from LEG_BACK_M before the route's end: the turn off the lane has room, not a right angle at its end)
	var total := PoliceApproach.length(u.path)
	var back := clampf(total - u.d - 2.0, 0.0, PoliceApproach.LEG_BACK_M)
	var from := PoliceApproach.point(u.path, total - back)
	var space := get_world_3d().direct_space_state
	var ex: Array[RID] = [u.car.get_rid()]
	if player is CollisionObject3D:
		ex.append((player as CollisionObject3D).get_rid())
	for o in units:
		if o != u and o.car != null and is_instance_valid(o.car):
			ex.append(o.car.get_rid())   # (another unit's car: it follows that one, not stopped by it)
	# the map's collision there, else (not streamed in: the route's end far from the player) the surface grid, the leg
	# checked again with the collision once the car is near (_replan_leg)
	var grid := is_nan(PoliceApproach._ground(space, from, ex))
	if grid and is_nan(PoliceApproach.surface_y(from)):
		u.set_meta("leg_tries", int(u.get_meta("leg_tries", 0)) + 1)
		if force or int(u.get_meta("leg_tries", 0)) > 6:
			u.leg = -1
			stats["legs_none"] = int(stats.get("legs_none", 0)) + 1
		return   # (its surface tile still loading on a worker)
	var target := wanted.last_seen
	var walk: Array = []
	var straight := PoliceApproach.clear_run(space, from, target, ex, grid)
	if float(straight[0]) < Vector3(target.x - from.x, 0, target.z - from.z).length() - PoliceApproach.CLOSE_M - 0.5:
		walk = _walk_route(data, from, target)
	var leg := PoliceApproach.plan_leg(space, from, target, walk, ex, grid)
	if grid and not force and int(u.get_meta("leg_tries", 0)) < 2:
		# (the grid's tiles along the way load on workers: once more before it is taken)
		u.set_meta("leg_tries", int(u.get_meta("leg_tries", 0)) + 1)
		return
	if leg.size() < 2:
		u.leg = -1
		stats["legs_none"] = int(stats.get("legs_none", 0)) + 1
		return
	u.path = PoliceApproach.with_leg(PoliceApproach.cut(u.path, total - back), leg)
	u.leg = 2 if grid else 1
	if grid:
		stats["legs_grid"] = int(stats.get("legs_grid", 0)) + 1
	var e := leg[leg.size() - 1]
	stats["legs"] = int(stats.get("legs", 0)) + 1
	stats["leg_m"] = snappedf(PoliceApproach.length(u.path) - float((u.path["cum"] as PackedFloat32Array)[int(u.path["leg_from"])]), 0.1)
	stats["leg_end_to_target"] = snappedf(Vector3(target.x - e.x, 0, target.z - e.z).length(), 0.1)
	stats["route_end_to_target"] = snappedf(Vector3(target.x - from.x, 0, target.z - from.z).length(), 0.1)
	if PoliceArrival.DBG:
		print("[police] leg %s from %s: %d points, %.1f m, ends %.1f m from the target (walk %d, grid %s; %s)" % [u.car.name, from, leg.size(), float(stats["leg_m"]), float(stats["leg_end_to_target"]), walk.size(), grid, PoliceApproach.why])

## Police round 2: a leg planned on the surface grid (the collision not streamed in where it starts) is planned
## again with the collision once the car is on its way to it and the collision under the way ahead is in: from
## REPLAN_AHEAD_M ahead of the car on, the path is the checked leg (u.leg 1).
const REPLAN_AHEAD_M := 6.0

func _replan_leg(u: Unit, data: PopData, delta: float) -> void:
	u.leg_t -= delta
	if u.leg_t > 0.0:
		return
	u.leg_t = 0.5
	var cum: PackedFloat32Array = u.path["cum"]
	if u.d < cum[int(u.path["leg_from"])] - 40.0:
		return
	var space := get_world_3d().direct_space_state
	var ex: Array[RID] = [u.car.get_rid()]
	if player is CollisionObject3D:
		ex.append((player as CollisionObject3D).get_rid())
	for o in units:
		if o != u and o.car != null and is_instance_valid(o.car):
			ex.append(o.car.get_rid())
	var cut := u.d + REPLAN_AHEAD_M
	var from := PoliceApproach.point(u.path, cut)
	if is_nan(PoliceApproach._ground(space, from, ex)) or is_nan(PoliceApproach._ground(space, PoliceApproach.point(u.path, cut + 10.0), ex)):
		return   # (not in yet)
	var target := wanted.last_seen
	var walk: Array = []
	var straight := PoliceApproach.clear_run(space, from, target, ex)
	if float(straight[0]) < Vector3(target.x - from.x, 0, target.z - from.z).length() - PoliceApproach.CLOSE_M - 0.5:
		walk = _walk_route(data, from, target)
	var leg := PoliceApproach.plan_leg(space, from, target, walk, ex)
	var seg := PoliceApproach.segment(u.path, cut)
	var pts: PackedVector3Array = (u.path["pts"] as PackedVector3Array).slice(0, seg + 1)
	var lane: PackedInt32Array = (u.path["lane"] as PackedInt32Array).slice(0, seg + 1)
	pts.append(from)
	var lf := int(u.path["leg_from"])
	var base := {"pts": pts, "cum": PoliceApproach.cumulate(pts), "lane": lane}
	u.path = PoliceApproach.with_leg(base, leg)
	u.path["leg_from"] = mini(lf, pts.size() - 1)
	u.leg = 1
	stats["legs_replanned"] = int(stats.get("legs_replanned", 0)) + 1
	var e := leg[leg.size() - 1] if not leg.is_empty() else from
	stats["leg_end_to_target"] = snappedf(Vector3(target.x - e.x, 0, target.z - e.z).length(), 0.1)
	if PoliceArrival.DBG:
		print("[police] leg replanned %s from %s: %d points, ends %.1f m from the target (walk %d; %s)" % [u.car.name, from, leg.size(), float(stats["leg_end_to_target"]), walk.size(), PoliceApproach.why])

## Police round 2: the seated officers brace under a hard brake (their seat's heavy_brake clip: veh@std@ds@base /
## veh@std@ps@base), then sit again (QC_OLD_POLICE_HEAVY_BRAKE=1: they stay in the sit clip).
func _riders_brace(u: Unit, delta: float) -> void:
	var v := u.car.speed if u.phys else u.v
	if delta > 0.0:
		u.decel = lerpf(u.decel, (u.v_prev - v) / delta, clampf(delta * 8.0, 0.0, 1.0))
	u.v_prev = v
	if PoliceArrival.OLD_HEAVY_BRAKE or u.riders.is_empty():
		return
	for o in u.riders:
		if not is_instance_valid(o) or not (o.get_meta("vexit", {}) as Dictionary).is_empty():
			continue
		var left := float(o.get_meta("brace_left", 0.0))
		# (under the physics the brake pedal too: a bump or a ramp's crest reads as a deceleration for a moment)
		var braking := not u.phys or u.car.brake >= 0.3 or u.car.handbrake
		if left <= 0.0 and float(o.get_meta("brace_cool", 0.0)) <= 0.0 and u.decel > PoliceArrival.HEAVY_BRAKE_DECEL \
				and v > PoliceArrival.HEAVY_BRAKE_V and braking and o.player.has_animation("qc_vexit/heavy_brake"):
			o.clip = "qc_vexit/heavy_brake"
			o.player.play(o.clip, PoliceArrival.BRACE_BLEND)
			left = o.player.get_animation(o.clip).length
			o.set_meta("brace_back", false)
			stats["heavy_brake"] = int(stats.get("heavy_brake", 0)) + 1
		if left > 0.0:
			o.advance(delta)
			left -= delta
			if left <= PoliceArrival.BRACE_BLEND and not bool(o.get_meta("brace_back", false)):
				o.set_meta("brace_back", true)
				o.clip = "qc_vexit/sit"
				o.player.play(o.clip, PoliceArrival.BRACE_BLEND)
			o.set_meta("brace_left", left)
			o.set_meta("brace_cool", 1.0)
		else:
			o.set_meta("brace_cool", maxf(float(o.get_meta("brace_cool", 0.0)) - delta, 0.0))

## The collision floor under the car (the streamed map's): the physics can carry it.
func _ground_below(car: GtaVehicle) -> bool:
	var p := car.global_position
	var q := PhysicsRayQueryParameters3D.create(p + Vector3.UP * 2.0, p + Vector3.DOWN * 4.0)
	q.exclude = [car.get_rid()]
	var hit := get_world_3d().direct_space_state.intersect_ray(q)
	return not hit.is_empty() and not (hit["collider"] is GtaVehicle)

## Off the rails: a free body at its rail speed (TrafficKnock.wake, as the traffic's near cars).
func _to_physics(u: Unit) -> void:
	if PoliceArrival.DBG:
		print("[police] to physics %s at %s v %.2f (player %.1f m)" % [u.car.name, u.car.global_position, u.v, u.car.global_position.distance_to(player.global_position)])
	u.phys = true
	TrafficKnock.wake(u.car, -u.car.global_basis.z * u.v, false)
	u.car.engine_on = true
	u.car.hold_still = false
	u.car.handbrake = false
	u.stuck_t = 0.0
	stats["to_physics"] = int(stats.get("to_physics", 0)) + 1
	if not PoliceApproach.OLD_SKID and u.tyres == null:
		u.tyres = PoliceTyres.fit(u.car)

## Lane `l`'s length still ahead of the car on its route from (li, s).
func _route_left(u: Unit, data: PopData) -> float:
	var rem := data.lane_length(int(u.lanes[u.li])) - u.s
	for i in range(u.li + 1, u.lanes.size()):
		rem += data.lane_length(int(u.lanes[i]))
	return maxf(rem, 0.0)

## The route's point `ahead` m on from (li, s).
func _route_point(u: Unit, data: PopData, ahead: float) -> Vector3:
	var li := u.li
	var s := u.s + ahead
	while li < u.lanes.size() - 1 and s > data.lane_length(int(u.lanes[li])):
		s -= data.lane_length(int(u.lanes[li]))
		li += 1
	var l: int = u.lanes[li]
	var a := data.lane_a[l]
	var b := data.lane_b[l]
	if s > data.lane_length(l):
		return b + (b - a).normalized() * (s - data.lane_length(l))
	return a.lerp(b, clampf(s / maxf(data.lane_length(l), 0.01), 0.0, 1.0))

## The physics approach (PoliceArrival): pure pursuit along the route (TrafficPopulation._drive_physics' steering),
## the target speed the pursuit speed capped by the stop it brakes for; stopped there it holds on the handbrake and
## its officers get out.
func _drive_phys(u: Unit, delta: float, data: PopData) -> void:
	var car := u.car
	var v := car.speed
	if PoliceArrival.DBG and int(stats.get("dbg_phys", 0)) < 40:
		stats["dbg_phys"] = int(stats.get("dbg_phys", 0)) + 1
		print("[police] phys %s pos %s lv %s speed %.2f freeze %s" % [car.name, car.global_position, car.linear_velocity, v, car.freeze])
	u.v = maxf(v, 0.0)
	var on_path := not u.path.is_empty()
	# along the route: the car's projection on its lane
	var p := car.global_position
	var cruise := 0.0
	var route_left := 0.0
	if on_path:
		u.d = maxf(u.d, PoliceApproach.project(u.path, p, PoliceApproach.segment(u.path, u.d)))
		var lane_of: int = (u.path["lane"] as PackedInt32Array)[PoliceApproach.segment(u.path, u.d)]
		cruise = data.lane_speed(lane_of) * PURSUIT_K if lane_of >= 0 else PoliceApproach.LEG_SPEED
		route_left = PoliceApproach.length(u.path) - u.d
	else:
		for _k in 4:
			var l0: int = u.lanes[u.li]
			var a := data.lane_a[l0]
			var ab := data.lane_b[l0] - a
			var t := (p - a).dot(ab) / maxf(ab.length_squared(), 0.001)
			u.s = clampf(t, 0.0, 1.0) * ab.length()
			if t > 1.0 and u.li < u.lanes.size() - 1:
				u.li += 1
			else:
				break
		cruise = data.lane_speed(int(u.lanes[u.li])) * PURSUIT_K
		route_left = _route_left(u, data)
	var d_target := p.distance_to(wanted.last_seen)
	# (police round 2: it pulls up CLOSE_M from the target, at the end of its leg off the lanes)
	var stop_m := STOP_M if PoliceApproach.OLD_CLOSE or not on_path else PoliceApproach.CLOSE_M
	var d_stop := minf(route_left, maxf(d_target - stop_m, 0.0))
	if u.halt:
		d_stop = 0.0
	# behind another unit's car: it stops behind it
	var ahead := _unit_ahead(u)
	var behind_unit := float(ahead[0]) < FOLLOW_M
	if behind_unit:
		d_stop = minf(d_stop, maxf(float(ahead[0]) - FOLLOW_GAP_M, 0.0))
	var decel := PoliceArrival.ARRIVE_DECEL
	var vt := PoliceArrival.approach_speed(cruise, d_stop, decel)
	if on_path and not PoliceApproach.OLD_CLOSE:
		vt = minf(vt, _corner_speed(u, cruise, decel))
	# steering: the route point a look-ahead on
	var look := maxf(6.0, v * 0.6)
	if on_path and u.leg >= 1 and u.d > float((u.path["cum"] as PackedFloat32Array)[int(u.path["leg_from"])]) - 8.0:
		look = maxf(3.5, v * 0.4)   # (into and along the leg: a tighter line, not cutting into the kerb's bollards)
	var aim := PoliceApproach.point(u.path, u.d + look) if on_path else _route_point(u, data, look)
	var local := car.global_transform.affine_inverse() * aim
	var alpha := atan2(local.x, -local.z)
	var wb := 2.7
	if car.wheels.size() >= 2:
		wb = absf(float(car.wheels[0]["pos"].z) - float(car.wheels[-1]["pos"].z))
	var steer := atan(2.0 * wb * sin(alpha) / look) / maxf(car.hd.steer_tyre_k(maxf(v, 0.0)), 0.2) if car.hd != null else 0.0
	car.steer = clampf(steer / maxf(car.hd.steer_lock if car.hd != null else 0.7, 0.01), -1.0, 1.0)
	var pd := PoliceArrival.pedals(vt, v)
	car.throttle = pd.x
	car.brake = pd.y
	car.handbrake = false
	if car.gear < 0:
		car.brake = 0.0
		car.throttle = 0.0
	var swung := _handbrake_turn(u, v, d_stop, behind_unit, delta)
	_driveby(u, delta)
	if u.sirens != null:
		u.sirens.fast = d_target < FAST_M
	# held short of its stop (a car ahead, a wall): it arrives where it is
	if absf(v) < 0.3 and vt > 1.0:
		u.stuck_t += delta
	else:
		u.stuck_t = 0.0
	if PoliceArrival.DBG and Engine.get_process_frames() % 6 == 0:
		print("[police] drive %s d %.1f/%.1f v %.2f vt %.2f d_stop %.1f target %.1f leg %d hb %d/%.2f steer %.2f brake %.2f" % [car.name, u.d, PoliceApproach.length(u.path) if on_path else 0.0, v, vt, d_stop, d_target, u.leg, u.hb_side, u.hb_t, car.steer, car.brake])
	if (vt <= 0.05 and absf(v) < PoliceArrival.STOPPED_V) or u.stuck_t > PoliceArrival.STUCK_S or (swung and absf(v) < PoliceArrival.STOPPED_V):
		_arrive(u)

## Police round 2: the speed the car may have to make the turns ahead (60 deg or more) and to leave the lane for
## the leg (over the kerb) at CORNER_V.
func _corner_speed(u: Unit, cruise: float, decel: float) -> float:
	var pts: PackedVector3Array = u.path["pts"]
	var cum: PackedFloat32Array = u.path["cum"]
	var vt := cruise
	var i := PoliceApproach.segment(u.path, u.d) + 1
	var lf := int(u.path.get("leg_from", -1))
	while i < pts.size() - 1 and cum[i] - u.d < 45.0:
		# (and off the lane, over the kerb, at it whatever the turn)
		if PoliceApproach.turn_at(u.path, i) >= 60.0 or i == lf:
			vt = minf(vt, PoliceApproach.speed_to(cruise, cum[i] - u.d, decel, PoliceApproach.CORNER_V))
		i += 1
	return vt

## Police round 2: the handbrake-turn stop (PoliceApproach.hb_controls) of a unit that stops so (hb_side), begun
## where its brake would begin (from HB_MIN_V up, the side free HB_ROOM); true once it has swung (it then stops on
## the footbrake and arrives where it comes to rest). Overrides the pedals and the wheel set before it.
func _handbrake_turn(u: Unit, v: float, d_stop: float, behind_unit: bool, delta: float) -> bool:
	if u.hb_side == 0 or u.halt or PoliceApproach.OLD_SKID:
		return false
	var car := u.car
	if u.hb_t < 0.0:
		# (begun where the footbrake would begin: the swing stops harder, the brake after it takes the car on to its stop)
		var brake_d := v * v / (2.0 * minf(PoliceApproach.HB_DECEL, PoliceArrival.ARRIVE_DECEL))
		if v > PoliceApproach.HB_MIN_V and d_stop < brake_d + 1.0 and d_stop > 4.0 and not behind_unit:
			# the nose swung towards the target's side (else the side drawn at spawn)
			var lt := car.global_transform.affine_inverse() * wanted.last_seen
			var side := (1 if lt.x > 0.0 else -1) if absf(lt.x) > 2.0 else u.hb_side
			if _side_free(u, side):
				u.hb_side = side
				u.hb_t = 0.0
				u.hb_yaw0 = car.global_rotation.y
				stats["hb_turns"] = int(stats.get("hb_turns", 0)) + 1
			else:
				u.hb_side = 0   # (no room: a straight stop)
				return false
		elif v <= PoliceApproach.HB_MIN_V and d_stop < 4.0:
			u.hb_side = 0
			return false
		else:
			return false
	u.hb_t += delta
	var yawed := rad_to_deg(angle_difference(u.hb_yaw0, car.global_rotation.y))
	var c := PoliceApproach.hb_controls(u.hb_t, yawed, v, u.hb_side)
	car.steer = float(c[0])
	car.brake = float(c[1])
	car.handbrake = bool(c[2])
	car.throttle = 0.0
	if bool(c[3]):
		# (swung: the footbrake as hard as the stop point still left needs, on to it sideways)
		car.brake = PoliceApproach.after_swing_brake(v, d_stop)
	if bool(c[3]) and not u.has_meta("hb_done"):
		u.set_meta("hb_done", true)
		stats["hb_yaw"] = snappedf(yawed, 0.1)
	return bool(c[3])

## The side the car's tail swings out to (opposite `side`) and the side it turns to are free of the world.
func _side_free(u: Unit, side: int) -> bool:
	var car := u.car
	var space := get_world_3d().direct_space_state
	var box := BoxShape3D.new()
	box.size = PoliceApproach.CAR_HALF * 2.0
	var ex: Array[RID] = [car.get_rid()]
	if player is CollisionObject3D:
		ex.append((player as CollisionObject3D).get_rid())
	for s in [side, -side]:
		var q := PhysicsShapeQueryParameters3D.new()
		q.shape = box
		q.collision_mask = 1
		q.exclude = ex
		q.transform = Transform3D(car.global_basis, car.global_position + Vector3.UP * PoliceApproach.CAR_LIFT)
		q.motion = car.global_basis.x * float(s) * PoliceApproach.HB_ROOM
		var r := space.cast_motion(q)
		if r.size() >= 2 and float(r[0]) < 1.0:
			return false
	return true

## Stopped: the handbrake on, held (no creeping, no gear change), the siren's wail off, the officers out.
func _arrive(u: Unit) -> void:
	u.arrived = true
	u.v = 0.0
	if u.phys:
		u.car.throttle = 0.0
		u.car.brake = 0.0
		u.car.steer = 0.0
		u.car.handbrake = true
		u.car.hold_still = true
	if u.sirens != null:
		u.sirens.wailing = false
	stats["arrivals"] = int(stats.get("arrivals", 0)) + 1
	_unload(u)

## An arrived unit's car: the riders' exits staggered; at rest with its crew out it is frozen again where it stands
## (no physics cost; woken by a contact: wake_car).
func _parked(u: Unit, delta: float) -> void:
	u.exit_t += delta
	if not u.riders.is_empty():
		_exits(u)
	_watch_parked(u, delta)
	if not u.phys or u.car.freeze:
		return
	if u.riders.is_empty() and u.car.linear_velocity.length() < 0.2 and u.car.global_basis.y.y > 0.9:
		u.rest_t += delta
		if u.rest_t > PoliceArrival.REST_FREEZE_S:
			var xf := u.car.global_transform
			u.car.freeze_mode = RigidBody3D.FREEZE_MODE_KINEMATIC
			u.car.freeze = true
			u.car.set_physics_process(false)
			if not OLD_REFREEZE:
				# the 11-08 playtest: the frozen body was put back, the next physics step, where it last left the rails (the
				# kinematic body's last target, set while it rode them: 51 m back in the repro): its transform set again
				# now, so the kinematic body's target is where it stands
				PhysicsServer3D.body_set_state(u.car.get_rid(), PhysicsServer3D.BODY_STATE_TRANSFORM, xf)
				u.car.global_transform = xf
			u.set_meta("watch_at", xf)   # (the watch's rest spot: where it froze, not its first look 0.5 s later)
	else:
		u.rest_t = 0.0

## The 11-07 playtest (02:12-02:16): a unit's car vanished about a second after its officers were out, the officers
## left standing, the wanted level on (not _remove: that hides the officers too). The game leaves the car parked with
## its lights on. Not reproduced without the game data (the 11-07 restore), so: a parked unit car is watched. Every
## WATCH_S it checks the car is still in the tree, shown, its model shown with a body LOD drawn, and near where it came
## to rest; whatever is off is logged once ("[police] parked car ...") with the car's state, and put right (shown
## again, its LOD re-picked, put back where it stopped). QC_DBG=1: the state every WATCH_S. QC_OLD_POLICE_WATCH=1: off.
## 11-08 (it logged nothing on build 9c8a4a6c): the cause was the freeze at rest itself. The physics step after it put
## the frozen kinematic body back where the car had last left its rails (40-51 m back in the real-data repro,
## scripts/capture/police_park_watch.gd: no script on the stack, seen at the start of the physics pass), and the watch
## took its first look 0.5 s later, after the jump, as the rest spot. Now the freeze sets the car's transform again (the
## body's target where it stands; QC_OLD_POLICE_REFREEZE=1: not), the rest spot is taken at the freeze, and a move while
## frozen is checked every frame.
const WATCH_S := 0.5
static var OLD_WATCH := OS.get_environment("QC_OLD_POLICE_WATCH") == "1"
## (the 11-08 refreeze fix: QC_OLD_POLICE_REFREEZE=1 freezes the parked car without setting its transform again)
static var OLD_REFREEZE := OS.get_environment("QC_OLD_POLICE_REFREEZE") == "1"
func _watch_parked(u: Unit, delta: float) -> void:
	if OLD_WATCH or u.car == null:
		return
	# moved while frozen: every frame (the 11-08 jump came the step after the freeze, before the first 0.5 s look,
	# which then took the spot it had jumped to as its rest)
	if is_instance_valid(u.car) and u.car.freeze and u.has_meta("watch_at"):
		var at0: Transform3D = u.get_meta("watch_at")
		var dd := u.car.global_position.distance_to(at0.origin)
		if dd > 2.0:
			push_warning("[police] parked car %s: moved %.1f m while frozen (to %s, rest %s): put back" % [u.car.name, dd,
				u.car.global_position, at0.origin])
			PhysicsServer3D.body_set_state(u.car.get_rid(), PhysicsServer3D.BODY_STATE_TRANSFORM, at0)
			u.car.global_transform = at0
	var w := float(u.get_meta("watch_t", 0.0)) - delta
	if w > 0.0:
		u.set_meta("watch_t", w)
		return
	u.set_meta("watch_t", WATCH_S)
	var car := u.car
	if not is_instance_valid(car) or not car.is_inside_tree():
		if not u.has_meta("watch_gone"):
			u.set_meta("watch_gone", true)
			push_warning("[police] parked car of a unit gone (freed or out of the tree) with %d officers out" % u.officers.size())
		return
	if not u.has_meta("watch_at") and car.freeze:
		u.set_meta("watch_at", car.global_transform)
	var issues := PackedStringArray()
	if not car.visible:
		issues.append("hidden")
		car.visible = true
	var m := car.model
	if m == null or not is_instance_valid(m):
		issues.append("no model")
	else:
		if not m.visible:
			issues.append("model hidden")
			m.visible = true
		var drawn := false
		for k in m.body:
			drawn = drawn or (m.body[k] as MeshInstance3D).visible
		if not drawn:
			issues.append("no body LOD drawn (lod %s)" % m.lod)
			m.set_lod(m.lod)

	if not issues.is_empty() and not u.has_meta("watch_logged"):
		u.set_meta("watch_logged", true)
		push_warning("[police] parked car %s: %s (freeze %s, physics %s, process %s)" % [car.name, ", ".join(issues), car.freeze,
			car.is_physics_processing(), car.process_mode])
	elif OS.get_environment("QC_DBG") == "1":
		print("[police] parked %s at %s visible %s lod %s freeze %s" % [car.name, car.global_position, car.visible,
			m.lod if m != null else "-", car.freeze])

## GtaVehicle.other_mass hook: a contact with a frozen unit car (the player rams it): a free body again.
func wake_car(car: Object) -> void:
	for u in units:
		if u.car == car and u.arrived and u.phys and u.car.freeze and not u.heli:
			u.car.freeze = false
			u.car.set_physics_process(true)
			u.rest_t = 0.0
			return

func _drive_old(u: Unit, delta: float) -> void:
	var data := _data()
	if data == null:
		return
	if u.car.last_shot_ms > 0 or not u.car.engine_alive():
		# combat round 4: the unit's car shot (VehicleHits) or dead: it stops and the officers get out
		u.arrived = true
		u.v = 0.0
		if u.sirens != null:
			u.sirens.wailing = false
		_unload(u)
		return
	var l: int = u.lanes[u.li]
	u.v = move_toward(u.v, data.lane_speed(l) * PURSUIT_K, 4.0 * delta)
	u.s += u.v * delta
	while u.s > data.lane_length(l) and u.li < u.lanes.size() - 1:
		u.s -= data.lane_length(l)
		u.li += 1
		l = u.lanes[u.li]
	_place(u)
	_driveby(u, delta)
	if u.sirens != null:
		u.sirens.fast = u.car.global_position.distance_to(wanted.last_seen) < FAST_M
	var near := u.car.global_position.distance_to(wanted.last_seen) < STOP_M
	if near or (u.li == u.lanes.size() - 1 and u.s >= data.lane_length(l) - 1.0):
		u.arrived = true
		u.v = 0.0
		if u.sirens != null:
			u.sirens.wailing = false
		_unload(u)

func _place(u: Unit) -> void:
	var data := _data()
	var l: int = u.lanes[u.li]
	var a := data.lane_a[l]
	var b := data.lane_b[l]
	var t := clampf(u.s / maxf(data.lane_length(l), 0.01), 0.0, 1.0)
	var p := a.lerp(b, t)
	var d := (b - a).normalized()
	var yaw := atan2(-d.x, -d.z)
	u.car.global_transform = Transform3D(Basis(Vector3.UP, yaw), p + Vector3.UP * u.ride_h)
	u.car.speed = u.v
	var m := u.car.model
	for i in u.car.wheels.size():
		var w: Dictionary = u.car.wheels[i]
		w["spin"] = fposmod(float(w.get("spin", 0.0)) + u.v * get_process_delta_time() / float(w["radius"]), TAU)
		if i < m.wheel_spin.size():
			m.wheel_spin[i].basis = Basis(Vector3.RIGHT, -float(w["spin"]))

# -- officers -------------------------------------------------------------------------------------------------------

## The officers out of the stopped car: seated ones get out with their seat's exit clips (_exits, staggered); with
## `instant` (the player took the car), QC_OLD_POLICE_EXIT=1 or no clips, put down beside it at once as before.
func _unload(u: Unit, instant := false) -> void:
	u.exit_t = 0.0
	if not instant and not PoliceArrival.OLD_EXIT:
		if u.riders.is_empty():
			_seat_riders(u)
		if not u.riders.is_empty():
			_exits(u)
			return
	var side := u.car.global_basis.x
	var placed := 0
	for i in u.count:
		var o: AmbientPed = u.riders[i] if i < u.riders.size() and is_instance_valid(u.riders[i]) else null
		if o != null and (o.get_meta("vexit", {}) as Dictionary).get("done", false):
			continue   # (already out on foot)
		if o != null:
			_unseat(o)
		elif not u.riders.is_empty() and i < u.riders.size():
			continue   # (that rider is already out)
		else:
			o = _acquire(u.ped_model)
		if o == null:
			continue
		var at := u.car.global_position + side * (1.4 if i % 2 == 0 else -1.4) + Vector3.DOWN * u.ride_h
		if not PoliceArrival.OLD_PATH:
			at = _free_spot(u, at, i % 2 == 0)
		o.global_position = at
		o.rotation.y = u.car.rotation.y
		_active(o)
		if not u.officers.has(o):
			u.officers.append(o)
			stats["officers"] += 1
		placed += 1
	u.riders.clear()

## A spot beside the car free of the world (not inside a wall): `at`, else the other side, else further out.
func _free_spot(u: Unit, at: Vector3, left: bool) -> Vector3:
	var space := get_world_3d().direct_space_state
	var ex: Array[RID] = [u.car.get_rid()]
	var side := u.car.global_basis.x * (1.0 if left else -1.0)
	for c in [at, at - side * 2.8, at + side * 1.0, at - side * 3.8]:
		if not PoliceArrival.blocked_at(space, c, ex):
			return c
	return at

## The officers sit in their seats (seat 0 the driver, 1 the front passenger): the seat's sit clip, children of the
## car (they ride with it), not yet seen by the wanted level or shootable.
func _seat_riders(u: Unit) -> void:
	if PoliceArrival.OLD_EXIT or u.car == null or u.car.model == null:
		return
	var seats := mini(u.count, 2)
	for i in seats:
		var p := PoliceArrival.plan(u.car, i)
		var sit := PoliceArrival.clip(str(p.get("sit", "")), "sit") if not p.is_empty() else null
		if sit == null:
			u.riders.clear()
			return   # (no seat clips for this car: they get out at once, as before)
	for i in seats:
		var o := _acquire(u.ped_model, false)
		if o == null:
			continue
		var p := PoliceArrival.plan(u.car, i)
		var lib := AnimationLibrary.new()
		lib.add_animation("sit", PoliceArrival.clip(str(p["sit"]), "sit"))
		for c in ["get_out", "get_out_to_run"]:
			var a := PoliceArrival.clip(str(p["exit"]), c)
			if a != null:
				lib.add_animation(c, a)
		# police round 2: the brace under a hard brake (the seat's own base dictionary), and for the driver the shuffle
		# across (its exit dictionary's shuffle_seat: driver's seat -> passenger's) and the passenger door's exits
		var hb := PoliceArrival.clip(str(p["sit"]), "heavy_brake")
		if hb != null and not PoliceArrival.OLD_HEAVY_BRAKE:
			lib.add_animation("heavy_brake", hb)
		if i == 0 and not PoliceArrival.OLD_SHUFFLE:
			var p1 := PoliceArrival.plan(u.car, 1)
			var sh := PoliceArrival.clip(str(p["exit"]), "shuffle_seat")
			if sh != null and not p1.is_empty():
				lib.add_animation("shuffle_seat", sh)
				for c in ["get_out", "get_out_to_run"]:
					var a := PoliceArrival.clip(str(p1["exit"]), c)
					if a != null:
						lib.add_animation("ps_" + c, a)
		if o.player.has_animation_library("qc_vexit"):
			o.player.remove_animation_library("qc_vexit")
		o.player.add_animation_library("qc_vexit", lib)
		o.reparent(u.car, false)
		o.transform = PoliceArrival.seated_local(u.car, p, o.root_height)
		o.clip = "qc_vexit/sit"
		o.player.play("qc_vexit/sit", 0.0)
		o.advance(0.0)
		o.set_meta("seat", i)
		o.set_meta("vexit", {})
		u.riders.append(o)
	stats["seated"] = int(stats.get("seated", 0)) + u.riders.size()

## The riders' exits: each starts its clip when its turn comes (the driver at the stop, the passenger up to
## EXIT_STAGGER_S after), is placed by the clip's mover, swings its door open; done, it is an officer on foot.
func _exits(u: Unit) -> void:
	var all_out := true
	for i in u.riders.size():
		var o: AmbientPed = u.riders[i]
		if o == null or not is_instance_valid(o):
			continue
		var st: Dictionary = o.get_meta("vexit", {})
		if st.get("done", false):
			continue
		all_out = false
		if st.is_empty():
			var start := 0.0 if i == 0 else float(o.get_meta("stagger", -1.0))
			if start < 0.0:
				start = rng.randf_range(0.1, PoliceArrival.EXIT_STAGGER_S)
				o.set_meta("stagger", start)
			if u.exit_t >= start:
				_exit_start(u, o)
			else:
				o.anim_accum += get_process_delta_time()
		else:
			_exit_step(u, o, st)
	if all_out:
		u.riders.clear()

func _exit_start(u: Unit, o: AmbientPed) -> void:
	var p := PoliceArrival.plan(u.car, int(o.get_meta("seat", 0)))
	var target := player.global_position if wanted.seen else wanted.last_seen
	var run_on := o.global_position.distance_to(target) > ENGAGE_M + PoliceArrival.RUN_ON_M
	var name := "get_out_to_run" if run_on and o.player.has_animation("qc_vexit/get_out_to_run") else "get_out"
	if not o.player.has_animation("qc_vexit/" + name):
		_unseat(o)
		o.set_meta("vexit", {"done": true})
		_active(o)
		u.officers.append(o)
		stats["officers"] += 1
		return
	var a := o.player.get_animation("qc_vexit/" + name)
	var seated := o.global_transform
	var door := str(p.get("door", ""))
	var then := ""
	var then_door := ""
	if int(o.get_meta("seat", 0)) == 0 and not PoliceArrival.OLD_SHUFFLE and o.player.has_animation("qc_vexit/shuffle_seat"):
		# police round 2: its door's way out shut (a wall, a car beside it): across to the passenger's seat
		# (shuffle_seat) and out of that door with the passenger's exit (once the passenger is on its way out)
		if not o.has_meta("shuffle"):
			o.set_meta("shuffle", _shuffle_needed(u, o, seated, a))
		if bool(o.get_meta("shuffle")):
			var pas: AmbientPed = u.riders[1] if u.riders.size() > 1 and is_instance_valid(u.riders[1]) else null
			if pas != null and not (pas.get_meta("vexit", {}) as Dictionary).get("done", false) \
					and u.exit_t - float(pas.get_meta("exit_at", INF)) < PoliceArrival.SHUFFLE_AFTER_S:
				o.anim_accum += get_process_delta_time()
				return   # (its seat not clear yet)
			then = "ps_" + name if o.player.has_animation("qc_vexit/ps_" + name) else "ps_get_out"
			then_door = str(PoliceArrival.plan(u.car, 1).get("door", ""))
			name = "shuffle_seat"
			a = o.player.get_animation("qc_vexit/shuffle_seat")
			door = ""
			stats["shuffles"] = int(stats.get("shuffles", 0)) + 1
	o.set_meta("exit_at", u.exit_t)
	_unseat(o)
	o.global_transform = seated
	var st := {"name": name, "anchor_l": u.car.global_transform.affine_inverse() * PoliceArrival.anchor(seated, a),
		"door": door, "len": a.length, "then": then, "then_door": then_door}
	o.clip = "qc_vexit/" + name
	o.player.play(o.clip, 0.1)
	o.player.seek(0.0, true)
	o.anim_accum = 0.0
	o.set_meta("vexit", st)
	_active(o)
	stats["exits_" + name] = int(stats.get("exits_" + name, 0)) + 1

func _exit_step(u: Unit, o: AmbientPed, st: Dictionary) -> void:
	var dt := get_process_delta_time()
	o.advance(dt)
	var t := o.player.current_animation_position if o.player.current_animation == o.clip else float(st["len"])
	var a := o.player.get_animation(o.clip) if o.player.has_animation(o.clip) else null
	# the clip's frame rides with the car (it may still settle on its springs)
	var anchor := u.car.global_transform * (st["anchor_l"] as Transform3D)
	if a != null:
		o.global_transform = anchor * PoliceArrival.mover(a, t)
	var f := t / maxf(float(st["len"]), 1e-3)
	if str(st["door"]) != "" and u.car.model != null:
		# (opened with the clip, left open: never swung back while the clip ends)
		var key := "qc_door_" + str(st["door"])
		var amt := maxf(PoliceArrival.door_amount(f), float(u.car.get_meta(key, 0.0)))
		u.car.set_meta(key, amt)
		u.car.model.set_door(str(st["door"]), amt)
	if (t >= float(st["len"]) - 0.05 or o.player.current_animation != o.clip) and str(st.get("then", "")) != "":
		# (the shuffle done: on the passenger's seat, out of its door, anchored where the shuffle left it)
		var nm := str(st["then"])
		var a2 := o.player.get_animation("qc_vexit/" + nm)
		var at := u.car.global_transform * (st["anchor_l"] as Transform3D) * PoliceArrival.mover(a, float(st["len"]))
		st = {"name": nm.trim_prefix("ps_"), "anchor_l": u.car.global_transform.affine_inverse() * PoliceArrival.anchor(at, a2),
			"door": str(st.get("then_door", "")), "len": a2.length, "then": "", "then_door": ""}
		o.clip = "qc_vexit/" + nm
		o.player.play(o.clip, 0.05)
		o.player.seek(0.0, true)
		o.set_meta("vexit", st)
		stats["exits_" + nm] = int(stats.get("exits_" + nm, 0)) + 1
		return
	if t >= float(st["len"]) - 0.05 or o.player.current_animation != o.clip:
		# out: standing (level), on the ground, an officer on foot running or aiming from here
		var yaw := o.global_rotation.y
		o.global_transform = Transform3D(Basis(Vector3.UP, yaw), o.global_position)
		_ground(o)
		st["done"] = true
		o.set_meta("vexit", st)
		o.set_meta("pstate", "run")
		o.set_meta("pstate_t", 0.0)
		o.set_meta("move_v", 0.0)
		o.play("loco", "", "run" if str(st["name"]) == "get_out_to_run" else "idle", NORMAL_BLEND)
		u.officers.append(o)
		stats["officers"] += 1

## Police round 2: the driver should shuffle across (PoliceArrival.shuffle_wanted: its own way out shut, the passenger
## door's open).
func _shuffle_needed(u: Unit, o: AmbientPed, seated: Transform3D, a: Animation) -> bool:
	var ex: Array[RID] = [u.car.get_rid()]
	if player is CollisionObject3D:
		ex.append((player as CollisionObject3D).get_rid())
	for r in u.riders:
		if is_instance_valid(r) and (r as AmbientPed).body != null:
			ex.append((r as AmbientPed).body.get_rid())
	var r := PoliceArrival.shuffle_wanted(get_world_3d().direct_space_state, seated, a,
		o.player.get_animation("qc_vexit/shuffle_seat") if o.player.has_animation("qc_vexit/shuffle_seat") else null,
		o.player.get_animation("qc_vexit/ps_get_out") if o.player.has_animation("qc_vexit/ps_get_out") else null, ex)
	if int(r) != 0:
		stats["door_blocked"] = int(stats.get("door_blocked", 0)) + 1
	return int(r) == 1

## Off the car (a scene child again), its world transform kept.
func _unseat(o: AmbientPed) -> void:
	if o.get_parent() != get_tree().current_scene:
		o.reparent(get_tree().current_scene, true)

## In the wanted level's eyes and shootable (an officer out of the car).
func _active(o: AmbientPed) -> void:
	o.add_to_group("qc_police")
	o.add_to_group("qc_shootable_peds")

func _acquire(model: String, active := true) -> AmbientPed:
	var pool: Array = _pool.get(model, [])
	var o: AmbientPed
	if not pool.is_empty():
		o = pool.pop_back()
		o.visible = true
		o.process_mode = Node.PROCESS_MODE_INHERIT
	else:
		var info: Dictionary = _peds_doc.get(model, {})
		var outfits: Array = info.get("outfits", [])
		if outfits.is_empty():
			return null
		o = AmbientPed.new()
		o.name = "Officer_%s_%d" % [model, stats["officers"]]
		get_tree().current_scene.add_child(o)
		var dir := "../weapons/" + str(outfits[rng.randi() % outfits.size()])
		if not o.setup(model, dir, bool(info.get("female", false)), ""):
			o.queue_free()
			return null
		_arm(o, PedCombat.equip_gun(model, rng, OFFICER_WEAPON))
	o.set_meta("qc_health", CombatHits.PED_HEALTH)
	o.set_meta("qc_dead", false)
	o.set_meta("fire_t", rng.randf_range(0.5, 1.5))
	for k in ["pstate", "pstate_t", "move_v", "stop_v", "route", "route_t", "route_to", "vexit", "seat", "stagger", "det_side", "det_t"]:
		if o.has_meta(k):
			o.remove_meta(k)
	if active:
		o.add_to_group("qc_police")
		o.add_to_group("qc_shootable_peds")
	o.state = PedReactions.REACT   # nobody else drives it
	o.set_lod(0)
	o.play("loco", "", "idle", 0.2)
	return o

## The officer's weapon in the right hand (PH_R_Hand), the weapon model's Gun_GripR on the bone (INFERRED
## orientation: the weapon model's axes as the hand bone's). Combat round 10-27: the weapon its model's loadout
## equips (loadouts.meta through the ped personality: LOADOUT_COP the pistol, LOADOUT_SWAT and LOADOUT_ARMY the
## carbine rifle, their EquipThisWeapon item; PedCombat.equip_gun); before, every officer carried OFFICER_WEAPON, the
## NOOSE teams of 4 stars included.
func _arm(o: AmbientPed, weapon := OFFICER_WEAPON) -> void:
	var info := WeaponData.get_info(weapon)
	if not info.has("glb"):
		weapon = OFFICER_WEAPON
		info = WeaponData.get_info(weapon)
	o.set_meta("weapon", weapon)
	if not info.has("glb") or o.skeleton == null or o.skeleton.find_bone("PH_R_Hand") < 0:
		return
	if HeldWeapon.gun_wait(str(info["glb"])):
		# (12-24) dropped from the cache since the unit spawned: in its hand once it is read (_late_step)
		_late_guns.append([o, info, Time.get_ticks_msec() + HeldWeapon.GUN_LATE_MS])
		o.set_meta("gun_wait", true)
		return
	_attach_gun(o, info)

var _late_guns: Array = []   ## [officer, its weapon's info, msec it is parsed at the latest]

func _late_step() -> void:
	for i in range(_late_guns.size() - 1, -1, -1):
		var e: Array = _late_guns[i]
		if is_instance_valid(e[0]):
			if HeldWeapon.gun_wait(str(e[1]["glb"])) and Time.get_ticks_msec() < int(e[2]):
				continue
			(e[0] as Node).remove_meta("gun_wait")
			_attach_gun(e[0], e[1])
		_late_guns.remove_at(i)

func _attach_gun(o: AmbientPed, info: Dictionary) -> void:
	var m := HeldWeapon.load_glb(info["glb"])
	if m == null:
		return
	var ba := BoneAttachment3D.new()
	ba.bone_name = "PH_R_Hand"
	o.skeleton.add_child(ba)
	# the model's axes in the bone's frame (WeaponGrip.model_in_ph: combat round 4, a quarter turn about the barrel)
	m.basis = WeaponGrip.model_in_ph_for(info)
	m.position = -(m.basis * (WeaponData.bone(info, "Gun_GripR").get("pos", Vector3.ZERO) as Vector3))
	ba.add_child(m)
	o.set_meta("gun", m)

func _officer(u: Unit, o: AmbientPed, delta: float) -> void:
	if not is_instance_valid(o) or o.get_meta("qc_dead", false):
		u.officers.erase(o)
		return
	if ShotTuning.on:
		if RagdollPool.holds(o):
			return   # (hit; its body is a ragdoll's until it is steady again)
		if PedCombat.exists() and PedCombat.of(self).is_writhing(o):
			o.advance(delta)   # (round 3: down for good, PedCombat has him; before he sprang up into his aim and fired on)
			return
		if Time.get_ticks_msec() < int(o.get_meta("shot_until_ms", 0)):
			o.advance(delta)   # (hit from afar: PedReactions.shot_clip)
			return
	var target := player.global_position if wanted.seen else wanted.last_seen
	var to := target - o.global_position
	to.y = 0.0
	var d := to.length()
	# one star and no firearm in the player's hand: the officers come to arrest (DeathFlow: BUSTED within
	# ARREST_M), aiming, not firing (INFERRED: the game's arrest is code)
	var arrest := _arresting()
	var want_d := (DeathFlow.ARREST_M * 0.6 if arrest else ENGAGE_M) if wanted.seen else 2.0
	# combat round 5 (the 10-18 playtest: "cops still looked weird in their stances when going from running to
	# shooting"): the range test flipped between run and aim every frame at the edge (both clips blending at once:
	# a half-run sliding in an aiming stance). Now three states with hysteresis and a dwell:
	#   run     beyond the engage range: the movement clip set's run (move_m@generic), along the route
	#   strafe  in range but the target drifts out to RESUME_M past it: the aim on the upper body over the walk
	#           (CombatClips.layered: the game's strafing split), still firing, closing at the walk's speed
	#   aim     in range: the pistol aim / fire clips, standing; it stays at least MIN_AIM_S
	# the speed eases off over STOP_S into a stop (no sliding in the aim pose); blends NORMAL_BLEND (INFERRED: the
	# game's normal blend duration).
	var st := str(o.get_meta("pstate", "run"))
	var st_t := float(o.get_meta("pstate_t", 0.0)) + delta
	var next := st
	if d > want_d + RESUME_M and (st == "run" or st_t >= MIN_AIM_S):
		next = "run"
	elif d > want_d:
		# drifting out of range: a standing officer keeps aiming its dwell first, then walks after the target aiming
		next = "run" if st == "run" else ("aim" if st == "aim" and st_t < MIN_AIM_S else "strafe")
	else:
		# back in range: the strafe walks on until it is a metre inside (no stop-start at the edge)
		next = "aim" if st != "strafe" or d <= want_d - 1.0 else "strafe"
	if not wanted.seen and next != "run":
		next = "aim"
	if next != st:
		o.set_meta("pstate", next)
		st_t = 0.0
		# the speed it had eases off into the stand (from the run or the strafe's walk)
		o.set_meta("stop_v", float(o.get_meta("move_v", 0.0)) if next == "aim" else 0.0)
	o.set_meta("pstate_t", st_t)
	st = next
	if d > 0.1 and st != "run":
		o.rotation.y = lerp_angle(o.rotation.y, atan2(-to.x, -to.z), clampf(delta * 6.0, 0.0, 1.0))
	var pitch := _aim_pitch(o, target)
	var v := 0.0
	if st == "run":
		# along the walk network (a waypoint), straight when in sight within DIRECT_M; running, not aiming
		var goal := _waypoint(o, target, d, delta)
		var tg := goal - o.global_position
		tg.y = 0.0
		if tg.length() > 0.1:
			var want := tg.normalized()
			if not PoliceArrival.OLD_PATH:
				want = _steer(u, o, want, delta)
			o.rotation.y = lerp_angle(o.rotation.y, atan2(-want.x, -want.z), clampf(delta * 8.0, 0.0, 1.0))
		# (12-25: badly hurt, or shot in the leg, he limps as everybody does)
		var hurt := ShotTuning.on and PedCombat.exists() and PedCombat.injured_move(o, true)
		var speed := PedCombat.injured_speed(true) if hurt else o.speed_of("loco:%s/run" % o.movement_dict)
		if not hurt:
			o.play("loco", "", "run", NORMAL_BLEND)
		v = speed if speed > 1.0 else 3.5
	elif st == "strafe":
		if not _firing(o) and not _play_upper(o, "aim", pitch, "walk", NORMAL_BLEND):
			o.play("loco", "", "walk", NORMAL_BLEND)
		v = maxf(o.walk_speed, 1.0)
		if wanted.seen and not arrest:
			_fire(o, delta, true)
	else:
		# aiming: the game's pistol clips (weapons@pistol@ aim_med_loop; fire_med per shot, then back to the aim) on
		# the upper body over the stand (they key the arms, spine and head only: alone they left the legs in the
		# run's last stride, the "flamingo" stance of the 10-18 video)
		if not wanted.seen:
			o.play("loco", "", "idle", NORMAL_BLEND)
		elif not _firing(o) and not _play_upper(o, "aim", pitch, "idle", NORMAL_BLEND):
			o.play("loco", "", "idle", NORMAL_BLEND)
		# the run's speed eases to a stop over STOP_S (the legs blend out of the run meanwhile)
		var sv := float(o.get_meta("stop_v", 0.0))
		v = sv * clampf(1.0 - st_t / STOP_S, 0.0, 1.0)
		if wanted.seen and not arrest and st_t >= STOP_S:
			_fire(o, delta)
	o.set_meta("move_v", v)
	if v > 0.01:
		var mv := -o.global_basis.z * v * delta
		mv.y = 0.0
		if PoliceArrival.OLD_PATH:
			o.global_position += mv
		else:
			# swept against the world: slides along a wall instead of passing through it (police arrival round 11-04)
			o.global_position = PoliceArrival.slide(get_world_3d().direct_space_state, o.global_position, mv, _excl(u, o))
		_ground(o)
	# animation: officers are few and near; every frame within 25 m, else at 10 Hz
	o.anim_accum += delta
	var far := o.global_position.distance_to(player.global_position) > 25.0
	if not far or o.anim_accum >= 0.1:
		o.advance(o.anim_accum)
		o.anim_accum = 0.0
	o.set_lod(0 if not far else (1 if o.global_position.distance_to(player.global_position) < 50.0 else 2))

## What an officer's capsule sweeps pass through: its own capsule, its unit's car (it gets out against its flank),
## the player (the officers stop at their range of it anyway).
func _excl(u: Unit, o: AmbientPed) -> Array[RID]:
	var ex: Array[RID] = []
	if o.body != null:
		ex.append(o.body.get_rid())
	if u.car != null and is_instance_valid(u.car):
		ex.append(u.car.get_rid())
	if player is CollisionObject3D:
		ex.append((player as CollisionObject3D).get_rid())
	return ex

## The heading an officer runs on towards flat `want` (PoliceArrival): away from officers closer than SEP_M, and
## around what shuts the way ahead (the first open heading either side, that side kept DETOUR_HOLD_S).
func _steer(u: Unit, o: AmbientPed, want: Vector3, delta: float) -> Vector3:
	var others: Array = []
	for u2 in units:
		for o2 in u2.officers:
			if o2 != o and is_instance_valid(o2) and (o2 as Node3D).global_position.distance_squared_to(o.global_position) < 4.0:
				others.append((o2 as Node3D).global_position)
	var w := want + PoliceArrival.separation(o.global_position, others) * 1.5
	w.y = 0.0
	w = w.normalized() if w.length_squared() > 1e-4 else want
	var det_t := float(o.get_meta("det_t", 0.0)) - delta
	var side := int(o.get_meta("det_side", 0)) if det_t > 0.0 else 0
	var r := PoliceArrival.heading(get_world_3d().direct_space_state, o.global_position, w, _excl(u, o), side)
	if int(r[1]) != 0:
		o.set_meta("det_side", int(r[1]))
		det_t = PoliceArrival.DETOUR_HOLD_S
		stats["detours"] = int(stats.get("detours", 0)) + 1
		if PoliceArrival.DBG and int(stats["detours"]) % 25 == 1:
			var q := PoliceArrival._params(o.global_position + w * 0.6, Vector3.ZERO, _excl(u, o))
			var hit := get_world_3d().direct_space_state.get_rest_info(q)
			var c: Object = instance_from_id(int(hit["collider_id"])) if not hit.is_empty() else null
			print("[police] detour %s at %s: ahead %s at %s" % [o.name, o.global_position, (c as Node).get_path() if c is Node else str(hit.get("rid", "?")), hit.get("point", "-")])
	o.set_meta("det_t", det_t)
	var h: Vector3 = r[0]
	return h if h != Vector3.ZERO else w

const RESUME_M := 4.0       ## INFERRED: how far past the engage range the target gets before the officer runs again
const MIN_AIM_S := 1.2      ## INFERRED: an officer aims at least this long before running on
const STOP_S := 0.25        ## the run's speed eases to a stop over this (the blend)
const NORMAL_BLEND := 0.25  ## INFERRED: the game's normal blend duration (s) between locomotion and the weapon clips

## The officer's weapon clip ("aim" / "fire") on the upper body over the movement clip set's `lower` ("idle",
## "walk"), pitched towards `pitch` (CombatClips.play_upper, in the weapon's own set: officer_clips).
## `restart`: from its start (each shot). False when a clip is missing.
func _play_upper(o: AmbientPed, kind: String, pitch: float, lower: String, blend: float, restart := false) -> bool:
	return CombatClips.play_upper(o, kind, pitch, lower, blend, restart, officer_clips(str(o.get_meta("weapon", OFFICER_WEAPON))))

## The aim / fire clip set of a weapon an officer or a ped holds (combat round 10-27): the rifle set for the rifles,
## MGs and shotguns, the pistol set otherwise (weaponanimations.meta Default: the pistol group's weapons@pistol@...,
## the two-handed guns' weapons@rifle@...; exported: weapons@pistol@ and weapons@rifle@hi@).
static func officer_clips(weapon: String) -> String:
	var g := str(WeaponData.get_info(weapon).get("group", ""))
	if g in ["GROUP_RIFLE", "GROUP_MG", "GROUP_SHOTGUN", "GROUP_SNIPER"] and CombatClips.has_clip("weapons@rifle@hi@", "aim_med_loop"):
		return "weapons@rifle@hi@"
	return "weapons@pistol@"

## A shot's fire clip still playing.
func _firing(o: AmbientPed) -> bool:
	return Time.get_ticks_msec() < int(o.get_meta("fire_until", 0))

## The point an officer heads for: the target when it is in sight within DIRECT_M or there is no walk network,
## else the next node of an A* route over the walk network (replanned every REPATH_S or when the target moves).
func _waypoint(o: AmbientPed, target: Vector3, d: float, delta: float) -> Vector3:
	var data := _data()
	if data == null or data.walk_pos.is_empty():
		return target
	if d < DIRECT_M and _clear(o, target):
		o.set_meta("route", [])
		return target
	var route: Array = o.get_meta("route", [])
	var t := float(o.get_meta("route_t", 0.0)) - delta
	var aim: Vector3 = o.get_meta("route_to", Vector3.INF)
	if route.is_empty() or t <= 0.0 or aim.distance_to(target) > 4.0:
		route = _walk_route(data, o.global_position, target)
		t = REPATH_S
		o.set_meta("route_to", target)
	o.set_meta("route_t", t)
	while not route.is_empty():
		var p: Vector3 = route[0]
		if Vector2(p.x - o.global_position.x, p.z - o.global_position.z).length() > 1.5:
			break
		route.pop_front()
	o.set_meta("route", route)
	return route[0] if not route.is_empty() else target

func _clear(o: AmbientPed, target: Vector3) -> bool:
	var q := PhysicsRayQueryParameters3D.create(o.global_position + Vector3.UP * 0.6, target + Vector3.UP * 0.6)
	q.exclude = [o.body.get_rid()] if o.body != null else []
	# (seen through glass: WorldGlass, sight)
	var hit := WorldGlass.ray(get_world_3d().direct_space_state, q, true)
	return hit.is_empty() or hit["collider"] == player

## Glass round 11-03: an officer's shot that reached the player through glass: the panes' bullet effects and damage
## (a breakable pane is shot out, as the game's officers shoot out a shop window to reach the player).
func _glass_on_way(info: Dictionary, blk: Dictionary, from: Vector3, to: Vector3) -> void:
	var g: Array = WorldGlass.last_passed   # (of the ray just cast: `blk`)
	if g.is_empty():
		return
	WorldGlass.impact_fx(self, info, g)
	WorldGlass.damage_passed(g, CombatHits.damage_at(info, from.distance_to(to)), (to - from).normalized())

static func _nearest_walk(data: PopData, p: Vector3) -> int:
	var best := -1
	var bd := INF
	for i in data.walk_near(p, 30.0):
		var dd := data.walk_pos[i].distance_to(p)
		if dd < bd:
			bd = dd
			best = i
	return best

## A* over the walk graph between the nodes nearest a and b: the node positions, then b; [] when there is none.
static func _walk_route(data: PopData, a: Vector3, b: Vector3) -> Array:
	var s := _nearest_walk(data, a)
	var g := _nearest_walk(data, b)
	if s < 0 or g < 0:
		return []
	var cost := {s: 0.0}
	var prev := {}
	var open := {s: data.walk_pos[s].distance_to(data.walk_pos[g])}
	var n := 0
	while not open.is_empty() and n < 3000:
		n += 1
		var cur := -1
		var cf := INF
		for k in open:
			if float(open[k]) < cf:
				cf = float(open[k])
				cur = int(k)
		open.erase(cur)
		if cur == g:
			var out: Array = [b]
			var k2 := g
			while k2 != s:
				out.push_front(data.walk_pos[k2])
				k2 = int(prev[k2])
			return out
		for m in data.walk_adj[cur]:
			var nc := float(cost[cur]) + data.walk_pos[cur].distance_to(data.walk_pos[int(m)])
			if not cost.has(m) or nc < float(cost[m]):
				cost[m] = nc
				prev[m] = cur
				open[m] = nc + data.walk_pos[int(m)].distance_to(data.walk_pos[g])
	return []

func _arresting() -> bool:
	if wanted == null or wanted.level != 1:
		return false
	var pw := player.get_node_or_null("Weapons") if player != null else null
	var d: Variant = pw.get("death") if pw != null else null
	return d != null and (d as DeathFlow).unarmed_for_arrest()

func _ground(o: AmbientPed) -> void:
	var q := PhysicsRayQueryParameters3D.create(o.global_position + Vector3.UP * 1.5, o.global_position + Vector3.DOWN * 3.0)
	q.exclude = [o.body.get_rid()] if o.body != null else []
	var hit := get_world_3d().direct_space_state.intersect_ray(q)
	if not hit.is_empty():
		o.global_position.y = (hit["position"] as Vector3).y

## The point officers aim at above the player's feet (INFERRED: the chest of a 1.75 m ped); the shoulder their aim
## pitch is taken from (INFERRED: S_M_Y_Cop_01's shoulder height in the aim clip).
const AIM_AT_M := 1.2
const SHOULDER_M := 1.45

## The pitch from an officer's shoulder to the target's chest (radians, up +): the aim / fire clips are mixed with the
## game's high / low ones to it (CombatClips.play_pitched). Before, the officers held the level aim_med_loop at any
## height difference: on a slope, a step or a VR player crouching, the gun pointed past the player.
func _aim_pitch(o: AmbientPed, target: Vector3) -> float:
	return aim_pitch_to(o, target)

static func aim_pitch_to(o: Node3D, target: Vector3) -> float:
	var from := o.global_position + Vector3.UP * SHOULDER_M
	var to := target + Vector3.UP * AIM_AT_M
	var flat := Vector2(to.x - from.x, to.z - from.z).length()
	return atan2(to.y - from.y, maxf(flat, 0.3))

func _fire(o: AmbientPed, delta: float, moving := false) -> void:
	var t := float(o.get_meta("fire_t", 1.0)) - delta
	var info := WeaponData.get_info(str(o.get_meta("weapon", OFFICER_WEAPON)))
	if t > 0.0 or o.has_meta("gun_wait"):   # (12-24: no shot before its gun is in its hand)
		o.set_meta("fire_t", t)
		return
	# combat round 10-27: the officer's combat info (combatbehaviour.meta COP / SWAT / ARMY: WeaponShootRateModifier,
	# WeaponAccuracy) as PedCombat's armed peds use theirs; before, OFFICER_ACCURACY and one rate for everyone
	var ci := PedCombat.combat_info(o.model)
	var rate := maxf(float(ci.get("WeaponShootRateModifier", 1.0)), 0.1)
	o.set_meta("fire_t", float(info.get("time_between_shots", 0.4)) / rate * OFFICER_FIRE_K * rng.randf_range(0.8, 1.6))
	var gun: Node3D = o.get_meta("gun", null)
	# the flash and the shot leave the weapon's Gun_Muzzle (was the model's origin: the flash burst in the hand)
	var mz: Vector3 = WeaponData.bone(info, "Gun_Muzzle").get("pos", Vector3.ZERO)
	var muzzle := (gun.global_transform * mz if gun != null else o.global_position + Vector3.UP * 1.3)
	var aim := player.global_position + Vector3.UP * AIM_AT_M
	stats["shots"] += 1
	# the fire clip on the upper body over the stand; strafing, the shot leaves the held aim (a 0.33 s fire clip over
	# the walk would restart the walk's stride every shot)
	if not moving and not _play_upper(o, "fire", _aim_pitch(o, player.global_position), "idle", 0.05, true):
		CombatClips.play_pitched(o, officer_clips(str(o.get_meta("weapon", OFFICER_WEAPON))), "fire_med", "fire_high", "fire_low", _aim_pitch(o, player.global_position), 0.05, true)
	var fx: Dictionary = info.get("fx", {})
	if str(fx.get("FlashFx", "")) != "":
		var at := WeaponData.fx_xform(gun.global_transform, info, "Gun_Muzzle") if gun != null and is_instance_valid(gun) 			else Transform3D(CombatHits._basis_y((aim - muzzle).normalized()), muzzle)
		HeldWeapon.start_fx(self, str(fx["FlashFx"]), at)
	WeaponAudio.play_fire(self, info, muzzle)
	if PedReactions.exists():
		PedReactions.of(self).shot(muzzle, (aim - muzzle).normalized(), aim, false, o, o)
	if rng.randf() < float(ci.get("WeaponAccuracy", OFFICER_ACCURACY)) and health != null:
		# the shot reaches the player when nothing else is in the way (the player's own body counts as reached)
		var q := PhysicsRayQueryParameters3D.create(muzzle, aim)
		q.exclude = [o.body.get_rid()] if o.body != null else []
		# glass round 11-03: on through shoot-through glass, a pane shot out on the way (WorldGlass)
		var blk := WorldGlass.ray(get_world_3d().direct_space_state, q)
		_glass_on_way(info, blk, muzzle, aim)
		if blk.is_empty() or blk["collider"] == player:
			stats["hits"] += 1
			health.damage(CombatHits.damage_at(info, muzzle.distance_to(aim)), muzzle)
		else:
			WeaponAudio.play_impact(self, info, blk["position"])
			if OS.get_environment("QC_DBG") == "1":
				print("[police] blocked by ", (blk["collider"] as Node).get_path() if blk["collider"] is Node else blk["collider"], " at ", blk["position"], " muzzle ", muzzle, " aim ", aim)
	else:
		WeaponAudio.npc_miss(self, info, muzzle, aim)

func _remove(u: Unit) -> void:
	if OS.get_environment("QC_DBG") == "1":
		print("[police] remove %s at %s (player %s, level %d, arrived %s, lane %d/%d)" % [u.car.name if u.car != null and is_instance_valid(u.car) else "?", _unit_pos(u), player.global_position, wanted.level, u.arrived, u.li, u.lanes.size()])
	var crew: Array = u.officers.duplicate()
	for r in u.riders:
		if not crew.has(r):
			crew.append(r)
	for o in crew:
		if is_instance_valid(o) and o.get_parent() != get_tree().current_scene:
			o.reparent(get_tree().current_scene, true)   # (seated: not freed with the car)
		if is_instance_valid(o) and not o.get_meta("qc_dead", false):
			o.remove_from_group("qc_police")
			o.remove_from_group("qc_shootable_peds")
			o.visible = false
			o.process_mode = Node.PROCESS_MODE_DISABLED
			if ShotTuning.on:
				RagdollPool.forget(o)
				if PedCombat.exists():
					PedCombat.of(self).fighters.erase(o)   # (he bled to death in the pool, or on his next beat)
				for k: String in ["qc_prone", "qc_leg_shot", "shot_until_ms"]:
					if o.has_meta(k):
						o.remove_meta(k)
			if not _pool.has(o.model):
				_pool[o.model] = []
			_pool[o.model].append(o)
	if u.car != null and is_instance_valid(u.car) and not u.car.rider and not taken.has(u.car):
		u.car.queue_free()
	units.erase(u)
