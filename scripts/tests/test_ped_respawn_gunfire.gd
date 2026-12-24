extends SceneTree
## Ped respawn under gunfire (11-10; the user's 11-10 20:40 session: the same ped model spawning again and again at
## one place while shooting, 3-5 at a time, 70 peds in the log). Headless, with the island's population tiles:
## the Population (peds only, 14:00) around a standing viewer who turns slowly, at three scenario-rich places
## (Los Santos International's terminal front, Central Los Santos Medical, the Sandy Shores airfield). Each run:
##   settle   SETTLE_S, nobody shoots (the first fill; not counted)
##   quiet    QUIET_S, nobody shoots: the spawns of ordinary street life
##   gunfire  FIRE_S, a shot along the view every SHOT_S (PedReactions.shot, as CombatHits raises it)
##   after    AFTER_S, nobody shoots again: the street life comes back, the points that lost their peds stay empty
## and the spawns of each phase from PedPopulation.spawn_log: how many, at how many points, the most at one point,
## the most of one model, how many within GUNFIRE_R of the shooter, in view, or on top of another ped, and the most
## peds alive at once.
## Both modes run one after the other (PedPopulation.OLD_GUNFIRE_RESPAWN flipped): the old one must show the pile-up
## at two places or more (the test still stands for the bug), the new one none of it; the quiet phase must be the
## same street life in both (nothing held back before the first shot, spawn counts within QUIET_TOL of each other;
## the spawns wait on threaded loads, so the two runs are not frame-identical).
## Env: QC_RESPAWN_MODES=new | old | both (default both; "old" applies the new mode's checks to the old code: it
## fails, the "before" of the fix), QC_RESPAWN_PLACES=lsia,central_med,sandy_airfield, QC_RESPAWN_FIRE_S.
## Skips without gamedata/population tiles. Run (window-less, fixed step):
##   Godot --headless --fixed-fps 30 --path . --script res://scripts/tests/test_ped_respawn_gunfire.gd

const PLACES := {
	"lsia": Vector3(-1037.0, -2737.0, 20.0),
	"central_med": Vector3(340.0, -1396.0, 31.0),
	"sandy_airfield": Vector3(1740.0, 3270.0, 41.0),
}
const HOUR := 14.0
const SETTLE_S := 40.0
const QUIET_S := 60.0
const AFTER_S := 75.0
const SHOT_S := 0.5
const TURN_DEG_S := 6.0
const QUIET_TOL := 6
const DT := 1.0 / 30.0

var fails := 0
var fire_s := 90.0
## (loaded at run time: their compile chains reach the Game autoload)
var PedPop: GDScript
var PopDataS: GDScript
var Reactions: GDScript
var gunfire_r := 90.0
var driver_state := -1
var on_top_m := 0.6

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		print("ok   ", what)

func _init() -> void:
	_run.call_deferred()

func _run() -> void:
	PopDataS = load("res://scripts/population/pop_data.gd")
	PedPop = load("res://scripts/population/ped_population.gd")
	Reactions = load("res://scripts/combat/ped_reactions.gd")
	gunfire_r = PedPop.GUNFIRE_R
	driver_state = (load("res://scripts/population/ambient_ped.gd") as GDScript).DRIVER
	on_top_m = PedPop.ON_TOP_M
	if not PopDataS.exists() or not PopDataS.tiles_exist() or not Reactions.exists():
		print("skip  (no gamedata/population tiles or weapons/reactions.json)")
		quit(0)
		return
	if OS.has_environment("QC_RESPAWN_FIRE_S"):
		fire_s = float(OS.get_environment("QC_RESPAWN_FIRE_S"))
	var modes_s := OS.get_environment("QC_RESPAWN_MODES") if OS.has_environment("QC_RESPAWN_MODES") else "both"
	var places: Array = Array(OS.get_environment("QC_RESPAWN_PLACES").split(",", false)) if OS.has_environment("QC_RESPAWN_PLACES") \
		else PLACES.keys()
	Reactions.warm()
	var w0 := Time.get_ticks_msec()
	while not Reactions.ready() and Time.get_ticks_msec() - w0 < 30000:
		await process_frame
	check(Reactions.ready(), "the reactions are loaded")
	var res := {}   ## mode -> place -> stats
	for mode in (["old", "new"] if modes_s == "both" else [modes_s]):
		res[mode] = {}
		for pl in places:
			if not PLACES.has(pl):
				continue
			res[mode][pl] = await _place(str(pl), mode == "old")
	# the new mode's rules (applied to the old code with QC_RESPAWN_MODES=old: the "before")
	var judged: String = "new" if res.has("new") else "old"
	for pl in res[judged]:
		var f: Dictionary = res[judged][pl]["fire"]
		var q: Dictionary = res[judged][pl]["quiet"]
		check(int(f["scenario_near"]) == 0, "%s: no scenario ped spawns within the gunfire's reach (%d)" % [pl, f["scenario_near"]])
		check(int(f["wander_near"]) == 0, "%s: no wanderer spawns within the gunfire's reach (%d)" % [pl, f["wander_near"]])
		check(int(f["max_point"]) <= 1, "%s: no point refilled under gunfire (most at one point: %d)" % [pl, f["max_point"]])
		check(int(f["on_top"]) == 0, "%s: no ped spawned on top of another (%d)" % [pl, f["on_top"]])
		check(int(f["peak"]) <= int(q["peak"]) + 3, "%s: no more peds alive under gunfire than before it (%d, quiet %d)" % [
			pl, f["peak"], q["peak"]])
		check(int(res[judged][pl]["reactions"]) > 0, "%s: peds reacted to the shots (%d)" % [pl, res[judged][pl]["reactions"]])
		var a: Dictionary = res[judged][pl]["after"]
		check(int(a["max_point"]) <= 1 and int(a["on_top"]) == 0, "%s: after the gunfire no point filled twice, nobody on top of another (%d, %d)" % [
			pl, a["max_point"], a["on_top"]])
		if judged == "new":
			check(int(a["wander"]) > 0, "%s: the street life comes back after the gunfire (%d wanderers, %d scenario peds spawned)" % [
				pl, a["wander"], a["scenario"]])
			check(int(q["held"]["gunfire"]) == 0 and int(q["held"]["history"]) == 0,
				"%s: nothing held back by gunfire or the spawn history while nobody shoots (%s)" % [pl, q["held"]])
	if res.has("old") and res.has("new"):
		var piled := 0
		for pl in res["old"]:
			var fo: Dictionary = res["old"][pl]["fire"]
			if int(fo["max_point"]) >= 3 and int(fo["scenario_near"]) >= 8:
				piled += 1
			var qo: Dictionary = res["old"][pl]["quiet"]
			var qn: Dictionary = res["new"][pl]["quiet"]
			check(absi(int(qo["scenario"]) - int(qn["scenario"])) <= QUIET_TOL and absi(int(qo["wander"]) - int(qn["wander"])) <= QUIET_TOL \
				and absi(int(qo["peak"]) - int(qn["peak"])) <= QUIET_TOL,
				"%s: the quiet minute is the same street life (old %d scenario + %d wander spawns, peak %d; new %d + %d, peak %d)" % [
				pl, qo["scenario"], qo["wander"], qo["peak"], qn["scenario"], qn["wander"], qn["peak"]])
		check(piled >= mini(2, res["old"].size()), "the old code piles peds up under gunfire at two places or more (%d of %d)" % [piled, res["old"].size()])
	print("%d failure(s)" % fails)
	quit(1 if fails > 0 else 0)

## One phase's spawns out of the log's rows [i0, i1) (each row extended by the test: [.., cam distance, in view,
## nearest other ped]).
func _phase(rows: Array, peak: int, animals: int, held: Dictionary) -> Dictionary:
	var by_point := {}
	var by_model := {}
	var st := {"scenario": 0, "wander": 0, "scenario_near": 0, "wander_near": 0, "in_view": 0, "on_top": 0, "peak": peak,
		"animals": animals, "held": held}
	for r in rows:
		st[r[1]] += 1
		var near: bool = float(r[5]) < gunfire_r
		if near:
			st[str(r[1]) + "_near"] += 1
		if r[6]:
			st["in_view"] += 1
		if float(r[7]) < on_top_m:
			st["on_top"] += 1
		if r[1] == "scenario":
			var p: Vector3 = r[3]
			var k := "%s@%.1f,%.1f,%.1f" % [r[4], p.x, p.y, p.z]
			by_point[k] = by_point.get(k, []) + [r[2]]
			by_model[r[2]] = int(by_model.get(r[2], 0)) + 1
	var mp := 0
	var mk := ""
	for k in by_point:
		if (by_point[k] as Array).size() > mp:
			mp = (by_point[k] as Array).size()
			mk = k
	var mm := 0
	var mn := ""
	for k in by_model:
		if int(by_model[k]) > mm:
			mm = int(by_model[k])
			mn = k
	st["points"] = by_point.size()
	st["max_point"] = mp
	st["max_point_at"] = mk
	st["max_point_models"] = by_point.get(mk, [])
	st["max_model"] = mm
	st["max_model_name"] = mn
	return st

func _place(pl: String, old: bool) -> Dictionary:
	PedPop.set("OLD_GUNFIRE_RESPAWN", old)
	var g: Vector3 = PLACES[pl]
	var cam := Camera3D.new()
	root.add_child(cam)
	cam.current = true
	cam.global_position = PopDataS.gta(g.x, g.y, g.z + 1.6)
	var pop: Node = (load("res://scripts/population/population.gd") as GDScript).new()
	pop.camera = cam
	pop.hour_override = HOUR
	pop.enable_traffic = false
	pop.create_lamps = false
	root.add_child(pop)
	var w0 := Time.get_ticks_msec()
	while Time.get_ticks_msec() - w0 < 30000:
		await process_frame
		if pop.data != null and pop.area == "tiles" and pop.peds != null and pop.data.tiles_loaded.has(
				"t%d_%d" % [floori(g.x / 500.0), floori(g.y / 500.0)]):
			break
	var peds: Node = pop.peds
	peds.log_spawns = true
	var pr: Node = Reactions.of(root)
	pr.rng.seed = 7
	var r0: int = pr.stats["reactions"]
	var seen := 0
	var rows: Array = []
	var peak := 0
	var t := 0.0
	var shot_t := 0.0
	var phase_ends := [SETTLE_S, SETTLE_S + QUIET_S, SETTLE_S + QUIET_S + fire_s, SETTLE_S + QUIET_S + fire_s + AFTER_S]
	var held0 := {"gunfire": 0, "history": 0, "on_top": 0}
	var peak_animals := 0
	var out := {}
	var names := ["settle", "quiet", "fire", "after"]
	var ph := 0
	var row0 := 0
	while ph < 4:
		cam.rotation.y = deg_to_rad(TURN_DEG_S * t)
		if ph == 2:
			shot_t -= DT
			if shot_t <= 0.0:
				shot_t = SHOT_S
				var muzzle := cam.global_position + Vector3.DOWN * 0.3
				var fwd := -cam.global_basis.z
				pr.shot(muzzle, fwd, muzzle + fwd * 50.0, false)
		await process_frame
		t += DT
		if not is_instance_valid(pop.peds):
			continue
		if peds != pop.peds:
			peds = pop.peds   # (the population rebuilt its peds: a new log)
			peds.log_spawns = true
			seen = 0
		# the new spawns, with what the viewer saw of them
		while seen < peds.spawn_log.size():
			var r: Array = (peds.spawn_log[seen] as Array).duplicate()
			seen += 1
			var p: Vector3 = r[3]
			var nearest := INF
			for q in peds.peds:
				if is_instance_valid(q) and q.state != driver_state and q.get_instance_id() != int(r[5]):
					nearest = minf(nearest, q.global_position.distance_to(p))
			r.resize(5)
			r.append(p.distance_to(cam.global_position))
			r.append(peds._in_view(p))
			r.append(nearest)
			rows.append(r)
		# the people alive (the animals apart: AmbientAnimals' own birds and wildlife are not this test's subject)
		var alive := 0
		var animals := 0
		for q in peds.peds:
			if is_instance_valid(q) and q.state != driver_state:
				if str(q.model).begins_with("a_c_"):
					animals += 1
				else:
					alive += 1
		peak = maxi(peak, alive)
		peak_animals = maxi(peak_animals, animals)
		if t >= float(phase_ends[ph]):
			var h := {}
			for k in held0:
				h[k] = int(peds.held[k]) - int(held0[k])
			out[names[ph]] = _phase(rows.slice(row0), peak, peak_animals, h)
			row0 = rows.size()
			held0 = (peds.held as Dictionary).duplicate()
			peak = 0
			peak_animals = 0
			ph += 1
	out["reactions"] = int(pr.stats["reactions"]) - r0
	for n in ["quiet", "fire", "after"]:
		var s: Dictionary = out[n]
		print("     %-14s %s %-7s scenario %3d (%d points, most at one %d, most of one model %d %s; in reach %d), wander %3d (in reach %d), in view %d, on top %d, peak %d people + %d animals, held back %s" % [
			pl, "old" if old else "new", n, s["scenario"], s["points"], s["max_point"], s["max_model"], s["max_model_name"],
			s["scenario_near"], s["wander"], s["wander_near"], s["in_view"], s["on_top"], s["peak"], s["animals"], s["held"]])
		if int(s["max_point"]) > 1:
			print("       most at %s: %s" % [s["max_point_at"], s["max_point_models"]])
	print("       reactions %d, pool %d" % [out["reactions"], peds.spawned_total])
	# (the population freed before the next run: its worker tasks finish in _exit_tree)
	pop.set_process(false)
	pop.queue_free()
	cam.queue_free()
	for i in 10:
		await process_frame
	return out
