extends SceneTree
## No peds after ten minutes (12-24, the headset's long day: the pedestrians at Legion Square 26 -> 21 -> 0, then none
## anywhere for the rest of the session): under memory pressure PedPopulation.trim_pool drops idle outfits, and a
## dropped outfit was built again only once a session (_asked), so the second drop was for good.
##   rules   (no game data) the trim's choice of outfits at pressure 0 / 1 / 2, the return of a dropped outfit;
##   rounds  (the island's population tiles; skipped without them) the Population, peds only, around a viewer who goes
##           Legion Square -> Paleto Bay -> Sandy Shores -> Legion ... as scripts/capture/long_play.gd does: STAND_S
##           standing (the people counted in its last COUNT_S), then, but at Sandy, FIRE_S of shooting (PedReactions.shot:
##           the peds flee and the spawns wait GUNFIRE_S, longer than the outfits' 20 idle seconds) and AFTER_S; at memory
##           pressure 1 (the headset's state from the fourth minute on), the last round at 2; 12:00. The idle clock
##           (_dir_used, real milliseconds) is put forward by the simulated time, as the run is faster than life.
##           The old way (OLD_ASK_ONCE) must lose its people: the test still stands for the bug.
## Env: QC_OUTFIT_MODES=new | old | both (default both), QC_OUTFIT_ROUNDS (default 4).
## Run: Godot --headless --fixed-fps 30 --path . --script res://scripts/tests/test_ped_outfit_return.gd

const PLACES := [["legion", Vector3(195.0, -934.0, 30.7)], ["paleto", Vector3(-324.1, 6078.1, 31.3)],
	["sandy", Vector3(1699.0, 3750.3, 34.0)]]
const HOUR := 12.0
const STAND_S := 30.0
const COUNT_S := 10.0
const FIRE_S := 25.0
const AFTER_S := 25.0
const SHOT_S := 0.5
const DT := 1.0 / 30.0

var fails := 0
## (loaded at run time: their compile chains reach the Game autoload)
var PedPop: GDScript
var PopDataS: GDScript
var Amb: GDScript
var Mem: GDScript

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		print("FAIL: ", what)
	else:
		print("ok   ", what)

func _init() -> void:
	_run.call_deferred()

func _run() -> void:
	PopDataS = load("res://scripts/population/pop_data.gd")
	PedPop = load("res://scripts/population/ped_population.gd")
	Amb = load("res://scripts/population/ambient_ped.gd")
	Mem = load("res://scripts/core/mem_budget.gd")
	_rules()
	if PopDataS.exists() and PopDataS.tiles_exist():
		await _rounds()
	else:
		print("skip  the rounds (no gamedata/population tiles)")
	print("%d failure(s)" % fails)
	quit(1 if fails > 0 else 0)

# -- the rules --------------------------------------------------------------------------------------------------------

func _here(i: int) -> String:
	return "qc_test/here_%d" % i

## A PedPopulation whose slot draws from `n_here` outfits, all built and pooled empty, as are `n_away` others; all
## idle for 25 s, the first the longest.
func _made(n_here: int, n_away: int) -> Node:
	var pop: Node = PedPop.new()
	var d: RefCounted = PopDataS.new()
	var models := []
	var peds := {}
	for i in n_here:
		models.append("m%d" % i)
		peds["m%d" % i] = {"outfits": [{"dir": _here(i)}]}
	for i in n_away:
		peds["a%d" % i] = {"outfits": [{"dir": "qc_test/away_%d" % i}]}
	d.schedule_name = "T"
	d.pop = {"peds": peds, "ped_groups": {"g": models}, "schedules": {"T": [{"peds": [["g", 100.0]]}]}}
	pop.data = d
	var now := Time.get_ticks_msec()
	for m in peds:
		var dir: String = peds[m]["outfits"][0]["dir"]
		Amb._templates[dir] = {"scene": Node3D.new()}
		pop._pool[dir] = []
		pop._dir_used[dir] = now - 25000 - 10 * (200 - int(str(m).substr(1)))
	return pop

func _left(prefix: String) -> int:
	var n := 0
	for k in Amb._templates:
		if str(k).begins_with("qc_test/" + prefix):
			n += 1
	return n

func _drop(pop: Node) -> void:
	for k in Amb._templates.keys():
		if str(k).begins_with("qc_test/"):
			Amb.evict_template(k)
	pop.free()

func _trimmed(n_here: int, n_away: int, pressure: int) -> Array:
	var pop := _made(n_here, n_away)
	pop.trim_pool(pressure)
	for i in n_here + n_away + 1:
		pop._free_step()
	var r := [_left("here"), _left("away"), Amb.has_template(_here(0)), Amb.has_template(_here(n_here - 1))]
	_drop(pop)
	return r

func _rules() -> void:
	var keep: int = PedPop.SLOT_KEEP_HARD
	PedPop.set("OLD_ASK_ONCE", false)
	var r := _trimmed(20, 6, 1)
	check(r[0] == 20 and r[1] == 0, "pressure 1: the slot's outfits stay (%d of 20), the others go (%d of 6 left)" % [r[0], r[1]])
	r = _trimmed(20, 6, 2)
	check(r[0] == keep and r[1] == 0 and not r[2] and r[3], "pressure 2: the %d last used of the slot's outfits stay (%d), the others go (%d left)" % [keep, r[0], r[1]])
	r = _trimmed(8, 6, 2)
	check(r[0] == 8 and r[1] == 0, "pressure 2: a slot of 8 outfits keeps them (%d)" % r[0])
	r = _trimmed(20, 6, 0)
	check(r[0] == 20 and r[1] == 6, "no pressure, a small pool: nothing goes (%d, %d)" % [r[0], r[1]])
	PedPop.set("OLD_ASK_ONCE", true)
	r = _trimmed(20, 6, 1)
	check(r[0] == 0 and r[1] == 0, "QC_OLD_PED_ASK_ONCE: every idle outfit goes (%d, %d left)" % [r[0], r[1]])
	# an outfit built and never made into a ped
	for old in [true, false]:
		PedPop.set("OLD_ASK_ONCE", old)
		var pop := _made(4, 1)
		pop._pool.erase("qc_test/away_0")
		pop._built["qc_test/away_0"] = true
		pop.trim_pool(1)
		for i in 3:
			pop._free_step()
		check(Amb.has_template("qc_test/away_0") == old, "%s: an idle outfit never made into a ped %s" % [
			"old" if old else "new", "is held for good" if old else "goes under pressure"])
		_drop(pop)
	# asked for again after a drop (the worker is not needed: a preload "running" is ended by hand)
	for old in [true, false]:
		PedPop.set("OLD_ASK_ONCE", old)
		var pop := _made(3, 0)
		pop.preload_done = true
		var asks := []
		for round_i in 3:
			Amb.evict_template(_here(0))
			var spec: Array = pop._choose_outfit([["m0", 1.0]])
			var wanted: bool = pop._want_more.has(_here(0))
			pop._pre_stop = true   # (the worker ends at its first outfit)
			var before: int = pop.outfits_asked
			pop._preload_more()
			asks.append(int(pop.outfits_asked) - before)
			if int(pop._pre_task) >= 0:
				WorkerThreadPool.wait_for_task_completion(pop._pre_task)
				pop._pre_task = -1
			pop.preload_done = true
			Amb._templates[_here(0)] = {"scene": Node3D.new()}
			if not spec.is_empty() or not wanted:
				asks.append("not wanted")
		check(asks == ([1, 0, 0] if old else [1, 1, 1]), "%s: an outfit dropped three times is built again %s" % ["old" if old else "new", asks])
		_drop(pop)
	# at the hard line no more is asked for than is kept
	PedPop.set("OLD_ASK_ONCE", false)
	for p in [1, 2]:
		Mem.pressure = p
		var pop := _made(keep + 2, 0)
		Amb.evict_template(_here(0))
		for i in 60:
			pop._choose_outfit(pop._pass_choices(pop.data.slot(HOUR)))
		check(pop._want_more.has(_here(0)) == (p == 1), "pressure %d: with %d of the slot's outfits built, the missing one is %s" % [
			p, keep + 1, "asked for" if p == 1 else "not asked for"])
		_drop(pop)
		# none built: as many as are kept are asked for, no more
		pop = _made(keep + 8, 0)
		for i in keep + 8:
			Amb.evict_template(_here(i))
		for i in 200:
			pop._choose_outfit(pop._pass_choices(pop.data.slot(HOUR)))
		check(pop._want_more.size() == (keep + 8 if p == 1 else keep), "pressure %d: none of the slot's %d outfits built, %d asked for" % [
			p, keep + 8, pop._want_more.size()])
		_drop(pop)
	Mem.pressure = 0

# -- the rounds -------------------------------------------------------------------------------------------------------

func _rounds() -> void:
	var modes_s := OS.get_environment("QC_OUTFIT_MODES") if OS.has_environment("QC_OUTFIT_MODES") else "both"
	var n := int(OS.get_environment("QC_OUTFIT_ROUNDS")) if OS.has_environment("QC_OUTFIT_ROUNDS") else 4
	var pr_s: GDScript = load("res://scripts/combat/ped_reactions.gd")
	if not pr_s.exists():
		print("skip  the rounds (no weapons/reactions.json)")
		return
	pr_s.warm()
	var w0 := Time.get_ticks_msec()
	while not pr_s.ready() and Time.get_ticks_msec() - w0 < 30000:
		await process_frame
	Engine.print_error_messages = false   # (headless desktop: the pack's textures are not imported here, an error each)
	for mode in (["old", "new"] if modes_s == "both" else [modes_s]):
		var res := await _day(mode == "old", n)
		var last: Dictionary = res[res.size() - 1]
		if mode == "old":
			var gone := 0
			for pl in last:
				gone += 1 if float(last[pl]["people"]) < 1.0 else 0
			check(gone >= 2, "old: the people are gone in the last round at %d of %d places (%s)" % [gone, last.size(), last])
			continue
		for pl in last:
			var first: float = res[0][pl]["people"]
			for i in range(1, res.size()):
				var x: Dictionary = res[i][pl]
				check(float(x["people"]) >= first * 0.6 and float(x["people"]) >= 3.0, "%s, round %d, pressure %d: %.1f people (round 1: %.1f), %d outfits built" % [
					pl, i + 1, x["pressure"], x["people"], first, x["outfits"]])
			check(bool(last[pl]["driver"]), "%s: a driver is found in the last round" % pl)

func _day(old: bool, n: int) -> Array:
	PedPop.set("OLD_ASK_ONCE", old)
	Mem.pressure = 0
	var pr: Node = (load("res://scripts/combat/ped_reactions.gd") as GDScript).of(root)
	var cam := Camera3D.new()
	root.add_child(cam)
	cam.current = true
	var pop: Node = (load("res://scripts/population/population.gd") as GDScript).new()
	pop.camera = cam
	pop.hour_override = HOUR
	pop.enable_traffic = false
	pop.create_lamps = false
	root.add_child(pop)
	var out: Array = []
	for round_i in n:
		var row := {}
		for pl in PLACES:
			var g: Vector3 = pl[1]
			cam.global_position = PopDataS.gta(g.x, g.y, g.z + 1.6)
			var w0 := Time.get_ticks_msec()
			while Time.get_ticks_msec() - w0 < 60000:
				await process_frame
				if pop.data != null and pop.area == "tiles" and pop.peds != null and pop.peds.preload_done \
						and pop.data.tiles_loaded.has("t%d_%d" % [floori(g.x / 500.0), floori(g.y / 500.0)]):
					break
			# (pressure 1 from the first round's Paleto on, as on the headset; 2 in the last round)
			Mem.pressure = 0 if out.is_empty() and pl[0] == "legion" else (2 if round_i == n - 1 else 1)
			var t := 0.0
			var people := 0.0
			var rows := 0
			var asked0: int = pop.peds.outfits_asked
			var shot_t := 0.0
			var stay := STAND_S + (FIRE_S + AFTER_S if pl[0] != "sandy" else 0.0)
			while t < stay:
				if t >= STAND_S and t < STAND_S + FIRE_S and t >= shot_t:
					shot_t = t + SHOT_S
					var fwd := -cam.global_basis.z
					pr.shot(cam.global_position, fwd, cam.global_position + fwd * 50.0, false)
				cam.rotation.y = deg_to_rad(6.0 * t)
				var tf := Time.get_ticks_msec()
				await process_frame
				# a frame is a thirtieth of a second here: the workers get theirs too, up to a point
				if Time.get_ticks_msec() - tf < 5:
					OS.delay_msec(5 - (Time.get_ticks_msec() - tf))
				t += DT
				var ahead := int(DT * 1000.0) - (Time.get_ticks_msec() - tf)
				if ahead > 0:
					for d in pop.peds._dir_used:
						pop.peds._dir_used[d] = int(pop.peds._dir_used[d]) - ahead
				if t >= STAND_S - COUNT_S and t < STAND_S:
					rows += 1
					for q in pop.peds.peds:
						if is_instance_valid(q) and q.state != Amb.DRIVER and not str(q.model).begins_with("a_c_"):
							people += 1.0
			var drv: Node = null
			for i in 90:
				drv = pop.peds.acquire_driver()
				if drv != null:
					pop.peds.release_driver(drv)
					break
				await process_frame
				OS.delay_msec(8)
			row[pl[0]] = {"people": snappedf(people / maxi(rows, 1), 0.1), "outfits": Amb._templates.size(), "pressure": Mem.pressure,
				"asked": int(pop.peds.outfits_asked) - asked0, "driver": drv != null}
			print("     %s round %d %-7s %s" % ["old" if old else "new", round_i + 1, pl[0], row[pl[0]]])
		out.append(row)
	Mem.pressure = 0
	pop.set_process(false)
	pop.queue_free()
	cam.queue_free()
	for i in 10:
		await process_frame
	for k in Amb._templates.keys():
		Amb.evict_template(k)
	return out
