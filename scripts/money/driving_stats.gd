extends RefCounted
## Odd jobs round 1 (11-09): the distance stats the game's code keeps for the player as he drives
## (SPn_DIST_DRIVING_<CAR|BIKE|QUADBIKE|BICYCLE|HELI|PLANE|BOAT|SUBMARINE>, n = the current character). No script
## writes them: the game's stats code adds the distance the player's vehicle moves while he drives it, and the scripts
## read them (STAT_GET_FLOAT). Taxi_Procedural and the nine named taxi fares meter the ride with
## SPn_DIST_DRIVING_CAR (func 0x6244: the stat now minus the stat at the pick-up, struct +41 / +42; func 0x5940 /
## 0x5992: metres x 0.000621371 = miles, the fare): unkept, every fare was $0 and nothing was paid.
## completionpercentage_controller, social_controller and stock_controller read the others.
## Metres (INFERRED from taxi_procedural's miles conversion); the vehicle's 3D distance per frame, driver's seat only;
## a jump over TELEPORT_M in one frame (a script's SET_ENTITY_COORDS, a load) is not distance driven (INFERRED).
## QC_OLD_DRIVING_STATS=1: not kept (the stats read 0, as before).

const OLD := "QC_OLD_DRIVING_STATS"
const NativesWorld := preload("res://scripts/script_vm/natives/natives_world.gd")
const TELEPORT_M := 50.0
## vehicles.meta type (ScriptHost.vehicle_type) -> the stat's suffix
const KINDS := {"CAR": "CAR", "AMPHIBIOUS_AUTOMOBILE": "CAR", "SUBMARINECAR": "CAR", "BIKE": "BIKE",
	"QUADBIKE": "QUADBIKE", "AMPHIBIOUS_QUADBIKE": "QUADBIKE", "BICYCLE": "BICYCLE", "HELI": "HELI", "BLIMP": "HELI",
	"PLANE": "PLANE", "BOAT": "BOAT", "SUBMARINE": "SUBMARINE"}
const SP_OF := {"player_zero": 0, "player_one": 1, "player_two": 2}

static var _off := OS.get_environment(OLD) == "1"
static var _keys := {}   ## "sp|kind" -> the stat's hash

static func stat_key(sp: int, kind: String) -> int:
	var k := "%d|%s" % [sp, kind]
	if not _keys.has(k):
		_keys[k] = YscVm.wrap32(YscVm.joaat("SP%d_DIST_DRIVING_%s" % [sp, kind]))
	return int(_keys[k])

## Once a frame (ScriptHost._process): the player's vehicle's move since the last frame onto its stat.
static func tick(host) -> void:
	if _off or host == null or host.player == null:
		return
	var ph: int = host.player_handle()
	var veh: int = host.ped_vehicle(ph)
	var st: Dictionary = host.entity_state(ph)
	if veh == 0 or int(st.get("seat", -1)) != -1:
		host.set_meta("qc_drive_last", null)
		return
	var n: Node3D = host.entity(veh)
	if n == null:
		return
	var p := NativesWorld.gpos(n)
	var last = host.get_meta("qc_drive_last", null)
	host.set_meta("qc_drive_last", [veh, p])
	if not (last is Array) or int(last[0]) != veh:
		return
	var d: float = p.distance_to(last[1])
	if d <= 0.0001 or d > TELEPORT_M:
		return
	var kind: String = KINDS.get(str(host.vehicle_type(host.entity_model(veh))), "")
	if kind == "":
		return
	var key := stat_key(int(SP_OF.get(str(host.player_model), 0)), kind)
	host.stats[key] = float(host.stats.get(key, 0.0)) + d
