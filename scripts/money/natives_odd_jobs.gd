extends RefCounted
## Money round 2 (10-27): the natives the odd jobs need (hunting, taxi, towing, races, trafficking, bail bonds).
## Installed by natives_money.install; the unnamed hashes are aliased onto these names in natives_pins.INFERRED, each
## with its evidence there. Also attaches FreeRoamOddJobs (free roam's odd-job unlock state; nothing in story mode).

const NativesWorld := preload("res://scripts/script_vm/natives/natives_world.gd")

static func install(vm, host) -> void:
	# (player) -> BOOL: launcher_Hunting_Ambient 0x526 clears its "can trigger" flag when FALSE (beside
	# CAN_PLAYER_START_MISSION), taxi_procedural 0xEB5 returns early when FALSE. IS_PLAYER_CONTROL_ON is named on its
	# own hash; the script's own control state: IS_PLAYER_SCRIPT_CONTROL_ON (INFERRED), the host's player control.
	vm.register("IS_PLAYER_SCRIPT_CONTROL_ON", func(_v, _t, _a: Array) -> Variant:
		return 1 if bool(host.get("player_control")) else 0)
	# (entity, x1, y1, z1, x2, y2, z2, p7, p8, p9) -> BOOL: the entity's position inside the axis-aligned box the two
	# corners span (named, was unbound: always FALSE). taxi_procedural's fare zones (20 boxes over the island, corners
	# in either order: (-1902, -1280, 20) to (-373, -3533, -20)) found no zone, so every fare spawned at (0, 0, 0);
	# main 0xAAD76 (a car in the mod shop's area), the tow and race scripts ask it too. The corners are taken in either
	# order, and the heights only when p8 is TRUE (nativedb's "useZ"; the fare boxes span 20 to -20 m with p8 FALSE while
	# the city lies higher: INFERRED from those boxes); p7 (debug draw) and p9 are not used.
	vm.register("IS_ENTITY_IN_AREA", func(v, _t, a: Array) -> Variant:
		var n: Node3D = host.entity(int(v.as_int(a[0]))) if host.has_method("entity") else null
		if n == null:
			return 0
		var g := NativesWorld.to_gta(NativesWorld.gpos(n))
		var axes := 3 if a.size() > 8 and int(v.as_int(a[8])) != 0 else 2
		for i in axes:
			var c1: float = v.as_float(a[1 + i])
			var c2: float = v.as_float(a[4 + i])
			if float(g[i]) < minf(c1, c2) or float(g[i]) > maxf(c1, c2):
				return 0
		return 1)
	_install_round1(vm, host)
	if host is ScriptHost and not host.has_meta("free_roam_odd_jobs"):
		var foj: Node = (load("res://scripts/money/free_roam_odd_jobs.gd") as GDScript).call("attach", host)
		host.set_meta("free_roam_odd_jobs", foj)

# -- Odd jobs round 1 (11-09) ---------------------------------------------------------------------------------------
## The SP cash library's "reload the cache from the stats" gate (main 0x71AD5, called first by main's boot 0xD9468, which
## then writes the cache g62237[0..2] back to SP0/1/2_TOTAL_CASH, 0xAC140). 0x5F9F81C08516558E () -> BOOL guards it
## (and, behind further ROS / Social Club checks that stay FALSE, the Facebook posts and cheat_controller 0x3A2E).
## natives_cheats answers it FALSE everywhere: on a story save's load main's boot then wrote the cache's 0 over the
## loaded cash (t2_end: Trevor's $62,680 -> $0 at frame 47, before any job paid). In the game a loaded save keeps its
## money, so the stats read as loaded there (INFERRED: the gate is "the stats are loaded"). Story mode answers TRUE;
## free roam keeps FALSE (its cash is its own, FreeRoamOddJobs / the $50,000 start). QC_OLD_SAVE_CASH=1: FALSE always.
const STATS_LOADED := "0x5F9F81C08516558E"

## Metres along a recording's samples from its start to t seconds (the samples' straight segments; the last one cut at t).
## Each recording's running totals are kept on it (meta "qc_cum_dist").
static func recording_distance(r, t: float) -> float:
	if r == null or (r.rows as Array).size() < 2:
		return 0.0
	var cum: PackedFloat32Array
	if r.has_meta("qc_cum_dist"):
		cum = r.get_meta("qc_cum_dist")
	else:
		cum.resize(r.rows.size())
		cum[0] = 0.0
		for i in range(1, r.rows.size()):
			var a: Array = r.rows[i - 1]
			var b: Array = r.rows[i]
			cum[i] = cum[i - 1] + Vector3(a[1], a[2], a[3]).distance_to(Vector3(b[1], b[2], b[3]))
		r.set_meta("qc_cum_dist", cum)
	t = clampf(t, 0.0, float(r.duration))
	var j: int = (r.times as PackedFloat32Array).bsearch(t, true)
	if j <= 0:
		return 0.0
	if j >= r.rows.size():
		return cum[cum.size() - 1]
	var ta := float(r.rows[j - 1][0])
	var tb := float(r.rows[j][0])
	var f := 0.0 if tb - ta <= 1e-6 else (t - ta) / (tb - ta)
	return lerpf(cum[j - 1], cum[j], clampf(f, 0.0, 1.0))

static func _install_round1(vm, host) -> void:
	# (stat, out float*, p2) -> BOOL / (stat, float, save) -> BOOL: the float stats beside STAT_GET_INT / STAT_SET_INT
	# (natives_mission), on the same host.stats (named, were unbound: every float stat read 0 and writes were lost).
	# Taxi_Procedural reads SPn_DIST_DRIVING_CAR (DrivingStats) each frame of a ride; controller_taxi, the trafficking
	# and bail bond scripts write their best times / distances. A stat never written reads 0.0 (the out is written).
	vm.register("STAT_GET_FLOAT", func(v, t, a: Array) -> Variant:
		var k: int = v.as_int(a[0])
		v.store_ptr(t, a[1], v.f32(float(host.stats.get(k, 0.0))))
		return 1 if host.stats.has(k) else 0)
	vm.register("STAT_SET_FLOAT", func(v, _t, a: Array) -> Variant:
		host.stats[v.as_int(a[0])] = v.as_float(a[1])
		return 1)
	# (vehicle) -> float: how far along its recording a vehicle in playback is, metres along the recorded path from the
	# start to the playback's time (natives_pins INFERRED; the trafficking drop plane's drop points). 0 off playback.
	vm.register("GET_POSITION_IN_RECORDING", func(v, _t, a: Array) -> Variant:
		var pb: Dictionary = host.entity_state(v.as_int(a[0])).get("playback", {})
		var r = pb.get("data") if not pb.is_empty() else null
		return v.f32(recording_distance(r, float(pb.get("time", 0.0)) / 1000.0) if r != null else 0.0))
	if OS.get_environment("QC_OLD_SAVE_CASH") != "1":
		vm.register(STATS_LOADED, func(_v, _t, _a: Array) -> Variant:
			return 0 if bool(host.get("free_roam")) else 1)
