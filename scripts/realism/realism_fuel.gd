class_name RealismFuel
extends RefCounted
## Realism: Fuel, an OPTIONAL MODE (not in GTA V; user-approved 2026-10-20; FORMATS.md "Optional modes (not
## 1:1)"). Off by default (the pause menu's Display page row "Realism: Fuel", QuestPrefs.PREF_REALISM_FUEL,
## `--realism-fuel`); excluded from fidelity critic runs. Off = no behaviour change: nothing drains, the
## vehicle's fuel fields stay at their neutral values and the dashboard shows what it always did.
##
## On:
##  * tank: the vehicle's own handling fPetrolTankVolume (litres; 65 for most cars). 0 (bicycles, electric
##    carts, trailers, trains) = no fuel. Cars, bikes and quads only (boats and aircraft: never tracked).
##  * a vehicle gets its level the first time the player gets in (traffic and parked cars: a random level,
##    LEVEL_RANGE); the vehicle keeps it from then on (the player's own vehicles keep their level for as long
##    as the vehicle exists).
##  * use (L/s) while the engine runs: tank x (throttle x rpm / FULL_LOAD_S + 1 / IDLE_S), rpm the dial's
##    0.2..1 (INFERRED: a full tank lasts FULL_LOAD_S of flat-out driving, IDLE_S of idling).
##  * near empty (under SPUTTER_FRAC of the tank) the engine misfires: short cuts of the drive (fuel_feed 0)
##    with the engine sound dipping (EngineGranular.volume_db), more often as the tank empties; at 0 the
##    engine stops (GtaVehicle.fuel_empty: engine_running() false, the engine's own shutdown sound, no drive:
##    the car coasts) and cannot restart until refuelled.
##  * the dashboard's fuel needle shows the level, its petrol lamp lights under LOW_FRAC (vehicle_dials.gd).
##  * refuelling at the map's pumps: RealismPumps (realism_pumps.gd).

const SPUTTER_FRAC := 0.02        ## INFERRED: misfires below 2 % of the tank (~30 s flat out)
const LOW_FRAC := 0.12            ## INFERRED: the petrol warning lamp below 12 %
const FULL_LOAD_S := 10.0 * 60.0  ## a full tank empties in 10 min flat out (throttle 1, rpm 1); user 10-22: 2.5x the first 25 min
const IDLE_S := 3.2 * 3600.0      ## a full tank empties in 3.2 h idling (user 10-22: 2.5x the first 8 h)
const LEVEL_RANGE := Vector2(0.15, 0.9)   ## INFERRED: traffic / parked cars' starting level (fraction)
const MISFIRE_S := Vector2(0.12, 0.35)    ## INFERRED: a misfire's length
const MISFIRE_DB := -14.0         ## the engine sound during a misfire
const KINDS := ["car", "bike"]

static var enabled := false
static var _rng := RandomNumberGenerator.new()

## The mode from launch arguments (`--realism-fuel`).
static func init_from_args(args: PackedStringArray) -> void:
	set_enabled("--realism-fuel" in args)

## Turns the mode on / off (the pause row's live hook). Off restores every vehicle (fed, not empty, the
## engine sound back) so the default game is exactly as before.
static func set_enabled(on: bool) -> void:
	if on == enabled:
		return
	enabled = on
	print("[realism] fuel %s" % ("on" if on else "off"))
	if on:
		return
	var tree := Engine.get_main_loop() as SceneTree
	if tree == null:
		return
	for n in tree.get_nodes_in_group(GtaVehicle.GROUP):
		if n is GtaVehicle:
			restore(n as GtaVehicle)

static func restore(v: GtaVehicle) -> void:
	v.fuel_feed = 1.0
	v.fuel_empty = false
	_set_engine_dip(v, 0.0)
	v.set_meta("qc_fuel_mis", 0.0)

## The vehicle's tank (litres) from its handling data; 0 = no fuel for this vehicle.
static func tank_of(v: GtaVehicle) -> float:
	if v == null or v.model == null or not (v.kind in KINDS):
		return 0.0
	if str(v.model.manifest.get("type", "")) == "VEHICLE_TYPE_BICYCLE":
		return 0.0
	return maxf(v.hd_values_f("fPetrolTankVolume", 0.0), 0.0)

## Gives a vehicle its tank and level if it has none yet: `level` (fraction) or a random one.
static func ensure(v: GtaVehicle, level := -1.0) -> void:
	if v.fuel_tank >= 0.0:
		return
	v.fuel_tank = tank_of(v)
	if v.fuel_tank <= 0.0:
		v.fuel_litres = 0.0
		return
	if level < 0.0:
		_rng.seed = hash(v.get_instance_id())
		level = _rng.randf_range(LEVEL_RANGE.x, LEVEL_RANGE.y)
	v.fuel_litres = v.fuel_tank * clampf(level, 0.0, 1.0)

static func tracked(v: GtaVehicle) -> bool:
	return enabled and v != null and v.fuel_tank > 0.0

## Level 0..1 (-1: not tracked).
static func fraction(v: GtaVehicle) -> float:
	if not tracked(v):
		return -1.0
	return clampf(v.fuel_litres / v.fuel_tank, 0.0, 1.0)

## What the dashboard's fuel needle shows: the level when tracked, else `default` (the dials' rest value).
static func dial_fuel(v: GtaVehicle, default: float) -> float:
	var f := fraction(v)
	return f if f >= 0.0 else default

static func low(v: GtaVehicle) -> bool:
	var f := fraction(v)
	return f >= 0.0 and f < LOW_FRAC

## Litres per second at this throttle and rpm (0.2 idle .. 1).
static func use_rate(tank: float, throttle: float, rpm: float) -> float:
	return tank * (clampf(throttle, 0.0, 1.0) * clampf(rpm, 0.0, 1.0) / FULL_LOAD_S + 1.0 / IDLE_S)

## One step of the vehicle the player drives (VehicleDriver): use, misfires, the engine stopping.
static func tick(v: GtaVehicle, dt: float) -> void:
	if not enabled or v == null:
		return
	ensure(v)
	if v.fuel_tank <= 0.0:
		return
	if v.fuel_litres <= 0.0:
		_starve(v)
		return
	if not v.engine_running():
		_misfire(v, 0.0, false)
		return
	var thr := v.throttle if v.gear >= 0 else v.brake
	var rpm := clampf(maxf(v.rev_frac, 0.2), 0.2, 1.0)
	v.fuel_litres = maxf(v.fuel_litres - use_rate(v.fuel_tank, thr, rpm) * dt, 0.0)
	if v.fuel_litres <= 0.0:
		_starve(v)
		return
	var f := v.fuel_litres / v.fuel_tank
	_misfire(v, dt, f < SPUTTER_FRAC)

## Adds fuel (litres); returns what went in. A refuelled empty tank lets the engine start again.
static func add_fuel(v: GtaVehicle, litres: float) -> float:
	ensure(v)
	if v.fuel_tank <= 0.0:
		return 0.0
	var put := clampf(litres, 0.0, v.fuel_tank - v.fuel_litres)
	v.fuel_litres += put
	if v.fuel_litres > 0.0 and v.fuel_empty:
		v.fuel_empty = false
		v.fuel_feed = 1.0
		_set_engine_dip(v, 0.0)
		print("[realism] %s refuelled: the engine can start" % v.model_name)
	return put

static func _starve(v: GtaVehicle) -> void:
	v.fuel_litres = 0.0
	if not v.fuel_empty:
		v.fuel_empty = true
		v.engine_on = false
		_set_engine_dip(v, 0.0)
		print("[realism] %s out of fuel: the engine stops" % v.model_name)
	v.fuel_feed = 0.0

## Misfires near empty: a misfire cuts the drive and dips the engine sound for MISFIRE_S; the chance per second
## grows from 0 at SPUTTER_FRAC to 4 at empty (INFERRED).
static func _misfire(v: GtaVehicle, dt: float, sputter: bool) -> void:
	var left := float(v.get_meta("qc_fuel_mis", 0.0))
	if left > 0.0:
		left -= dt
		if left <= 0.0 or not sputter:
			left = 0.0
			v.fuel_feed = 1.0
			_set_engine_dip(v, 0.0)
		v.set_meta("qc_fuel_mis", left)
		return
	if not sputter:
		if v.fuel_feed != 1.0:
			v.fuel_feed = 1.0
			_set_engine_dip(v, 0.0)
		return
	var f := v.fuel_litres / v.fuel_tank
	var per_s := 4.0 * (1.0 - f / SPUTTER_FRAC)
	if randf() < per_s * dt:
		v.fuel_feed = 0.0
		_set_engine_dip(v, MISFIRE_DB)
		v.set_meta("qc_fuel_mis", randf_range(MISFIRE_S.x, MISFIRE_S.y))

## The engine sound's level offset (EngineGranular.volume_db, the engine's own mix control), applied as a delta
## so whatever else set it is kept.
static func _set_engine_dip(v: GtaVehicle, db: float) -> void:
	var was := float(v.get_meta("qc_fuel_db", 0.0))
	if is_equal_approx(was, db):
		return
	for c in v.get_children():
		if "volume_db" in c and "running" in c and c.has_method("update_state"):
			c.set("volume_db", float(c.get("volume_db")) - was + db)
	v.set_meta("qc_fuel_db", db)
