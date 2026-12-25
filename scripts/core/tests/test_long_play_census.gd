extends SceneTree
## Headless checks of the long play's census (12-24) on made-up nodes: LeakTrace.tree_counts / growth / largest /
## connection_counts, and long_play's choice of a traffic car and the freeing of its own car.
## Run: Godot --headless --path . --script res://scripts/core/tests/test_long_play_census.gd

var fails := 0
var oks := 0

func check(cond: bool, what: String) -> void:
	if cond:
		oks += 1
		print("ok   ", what)
	else:
		fails += 1
		printerr("FAIL: ", what)

class Agent:
	extends RefCounted
	var car: GtaVehicle
	var driver: Node3D
	var took := false
	var parked := false

class Driver:
	extends RefCounted
	var vehicles: Array[GtaVehicle] = []

class Ticker:
	extends Node
	func _physics_process(_d: float) -> void:
		pass

func _initialize() -> void:
	_run.call_deferred()

func _car(at: Vector3) -> GtaVehicle:
	var c := GtaVehicle.new()
	c.kind = "car"
	c.freeze = true
	root.add_child(c)
	c.global_position = at
	return c

func _agent(at: Vector3, driven := false) -> Agent:
	var a := Agent.new()
	a.car = _car(at)
	if driven:
		a.driver = Node3D.new()
		a.car.add_child(a.driver)
	return a

func _run() -> void:
	var Play := load("res://scripts/capture/long_play.gd") as GDScript
	check(Play != null, "long_play loads")
	var top := Node.new()
	root.add_child(top)
	for i in 3:
		top.add_child(Node3D.new())
	var tk := Ticker.new()
	top.add_child(tk)
	tk.add_child(Timer.new())
	await process_frame
	var ticked := {}
	var a := LeakTrace.tree_counts(top, ticked)
	check(int(a.get("Node3D<-", 0)) == 3, "nodes with no script are counted by class and owner: %s" % a)
	check(int(a["+physics"]) == 1 and ticked.size() == 1, "the one node stepped every tick is counted: %s" % ticked)
	check(int(a["+voices"]) == 0, "no voices")
	for i in 5:
		top.add_child(Node3D.new())
	var b := LeakTrace.tree_counts(top)
	check(LeakTrace.growth(a, b) == "Node3D<- +5 (8)", "growth names what grew: %s" % LeakTrace.growth(a, b))
	check(LeakTrace.growth(b, b) == "none", "no growth: none")
	check(LeakTrace.largest(b, 1) == "Node3D<- 8", "largest: %s" % LeakTrace.largest(b, 1))
	var c0 := LeakTrace.connection_counts(self, [top])
	var cb := func() -> void: pass
	process_frame.connect(cb)
	var c1 := LeakTrace.connection_counts(self, [top])
	check(int(c1.get("tree.process_frame", 0)) == int(c0.get("tree.process_frame", 0)) + 1, "a listener on the tree is counted")
	process_frame.disconnect(cb)
	top.free()

	# the car to take: a driven one before a nearer empty one, none taken / parked / out of reach
	var near := _agent(Vector3(5, 0, 0))
	var far := _agent(Vector3(60, 0, 0), true)
	var off := _agent(Vector3(400, 0, 0), true)
	var parked := _agent(Vector3(2, 0, 0))
	parked.parked = true
	var took := _agent(Vector3(3, 0, 0), true)
	took.took = true
	var r: Array = Play.find_traffic_car([near, far, off, parked, took], Vector3.ZERO, 150.0)
	check(r[0] == far.car and r[1] == true, "the car with a driver is taken")
	r = Play.find_traffic_car([near, off, parked, took], Vector3.ZERO, 150.0)
	check(r[0] == near.car and r[1] == false, "without one in reach, the nearest that drives (the player goes beside it)")
	r = Play.find_traffic_car([off, parked, took], Vector3.ZERO, 150.0)
	check(r[0] == null, "a parked, a taken and a far car are not taken")

	# the capture's own car
	var d := Driver.new()
	d.vehicles.append(near.car)
	d.vehicles.append(far.car)
	Play.drop_car(d, near.car)
	check(d.vehicles.size() == 1 and near.car.is_queued_for_deletion(), "the capture's car leaves the driver's list and the world")
	Play.drop_car(d, null)
	check(d.vehicles.size() == 1, "nothing to drop: nothing happens")
	await process_frame
	print("%s: %d ok, %d failed" % ["PASS" if fails == 0 else "FAIL", oks, fails])
	quit(0 if fails == 0 else 1)
