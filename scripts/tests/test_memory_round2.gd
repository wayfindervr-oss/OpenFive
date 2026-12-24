extends SceneTree
## Memory round 2 (10-31): the native heap and the orphans.
##  * GfxPlayer / Avm1.teardown: a deleted player's AS objects, display objects and native VM are freed (their reference
##    cycles outlived the node: every script movie loaded and released stayed for the session). Synthetic (a VM with the
##    cycles the movies make) and, with gamedata/ui, real movies loaded and freed: no objects left per load.
##  * GtaAudioBank hot files: a file read again soon after its eviction is kept for the full idle time (the churn under
##    pressure 2), the byte cap still evicts it, QC_AUDIO_HOT=0 restores the old eviction.
## Run: Godot --headless --path . --script res://scripts/tests/test_memory_round2.gd

var fails := 0
var _vms_left := 0

func check(ok: bool, what: String) -> void:
	if not ok:
		fails += 1
	print("[test_memory_round2] %s %s" % ["ok  " if ok else "FAIL", what])

func _init() -> void:
	_run.call_deferred()

func _objects() -> int:
	return int(Performance.get_monitor(Performance.OBJECT_COUNT))

func _frames(n: int) -> void:
	for i in n:
		await process_frame

func _run() -> void:
	# (--script runs: a class first compiled in the failed autoload pass keeps null statics)
	if GtaAudioBank._lock == null:
		GtaAudioBank._lock = Mutex.new()
	GfxPlayer.teardown_on = true
	var vp := SubViewport.new()
	vp.size = Vector2i(320, 240)
	vp.disable_3d = true
	root.add_child(vp)
	await _frames(2)

	# -- synthetic: the cycles a movie's code makes, in a player's VM
	var p := GfxPlayer.new()
	vp.add_child(p)
	var vm := p.vm
	var cls := AsFunction.new(vm.function_proto)
	cls.fname = "Cls"
	var proto := AsObject.new(vm.object_proto)
	proto.props["constructor"] = cls        # prototype.constructor <-> the class
	cls.props["prototype"] = proto
	var inst := AsObject.new(proto)
	inst.constructed_by = cls
	var closure := AsFunction.new(vm.function_proto)
	closure.scope = [inst]                  # a method's captured scope holding the object that holds it
	inst.props["onEnterFrame"] = closure
	var arr := AsArray.new(vm.array_proto, [inst, cls])
	inst.props["list"] = arr
	vm.global.props["Cls"] = cls
	vm.global.props["inst"] = inst          # (reachable from the VM, as a movie's objects are: _global / _level0)
	var sprite := GfxSprite.new()
	var child := GfxSprite.new()
	child.parent = sprite                   # parent <-> child
	sprite.children = [child]
	var clip := AsClip.new(vm.movieclip_proto)
	clip.target = child                     # a clip <-> its display object
	child.as_obj = clip
	p.levels[0] = sprite
	var refs: Array = [weakref(cls), weakref(proto), weakref(inst), weakref(closure), weakref(arr), weakref(sprite),
		weakref(child), weakref(clip), weakref(vm), weakref(vm.global)]
	var native_vm: Variant = vm.get("_native")
	if native_vm != null:
		refs.append(weakref(native_vm))
	cls = null
	proto = null
	inst = null
	closure = null
	arr = null
	sprite = null
	child = null
	clip = null
	vm = null
	native_vm = null
	p.queue_free()
	await _frames(3)
	var alive := refs.filter(func(w: WeakRef) -> bool: return w.get_ref() != null).size()
	check(alive == 0, "a deleted player frees its AS objects, display objects and VM (%d of %d still alive)" % [alive, refs.size()])

	# switched off (QC_GFX_TEARDOWN=0), the same graph outlives the player (the leak this round fixes)
	GfxPlayer.teardown_on = false
	var p2 := GfxPlayer.new()
	vp.add_child(p2)
	var c2 := AsFunction.new(p2.vm.function_proto)
	var pr2 := AsObject.new(p2.vm.object_proto)
	pr2.props["constructor"] = c2
	c2.props["prototype"] = pr2
	var w2: WeakRef = weakref(c2)
	c2 = null
	pr2 = null
	p2.queue_free()
	await _frames(3)
	check(w2.get_ref() != null, "without the teardown a prototype / constructor pair outlives its player (the old leak)")
	if ClassDB.class_has_method("Avm1Native", "mem_stats"):
		_vms_left = int((ClassDB.class_call_static("Avm1Native", "mem_stats") as Dictionary)["vms"])
	if w2.get_ref() != null:
		(w2.get_ref() as AsFunction).props.clear()   # (let this test's own leak go)
	GfxPlayer.teardown_on = true

	# -- real movies (gamedata/ui): load and free, nothing left per load after the first
	if GfxLibrary.has_movie("instructional_buttons"):
		for m in ["instructional_buttons", "shop_menu", "midsized_message"]:
			var counts: Array = []
			for c in 4:
				var q := GfxPlayer.new()
				vp.add_child(q)
				q.load_movie(m)
				await _frames(5)
				q.queue_free()
				await _frames(3)
				counts.append(_objects())
			check(int(counts[3]) - int(counts[1]) <= 0, "%s: loaded and freed 4 times, objects after loads 2-4 %s" % [m, counts])
		if ClassDB.class_has_method("Avm1Native", "mem_stats"):
			var ms: Dictionary = ClassDB.class_call_static("Avm1Native", "mem_stats")
			check(int(ms["vms"]) == _vms_left and int(ms["blocks"]) == 0,
				"no native AVM1 VM or decoded block left beyond the switched-off case's (%s)" % ms)
	else:
		print("[test_memory_round2] skip the movie cases: no gamedata/ui")

	# -- an at-rest dashboard (VehicleDials' shared render) lets its movie go once drawn; a live one keeps it
	if GfxLibrary.has_movie("dashboard"):
		var got := {}
		for c in [["at rest", true, true], ["live", false, true], ["switched off", true, false]]:
			VehicleDials.RELEASE_AT_REST = c[2]
			var d := VehicleDials.new()
			vp.add_child(d)
			d._setup("VDT_BANSHEE", Vector2i(512, 256))
			d.at_rest = c[1]
			d.update_car(0.0, 0.0, VehicleDials.REST_FUEL, VehicleDials.REST_TEMP, 0)
			await _frames(12)
			got[c[0]] = d.player == null
			d.queue_free()
		VehicleDials.RELEASE_AT_REST = true
		check(got["at rest"] and not got["live"] and not got["switched off"],
			"dials: the at-rest movie freed once drawn, the live one and QC_DIALS_KEEP_MOVIE=1 keep theirs (%s)" % got)
	# -- the audio cache's hot files
	GtaAudioBank.hot_on = true
	var f := "test/memory_round2_hot.wav"
	GtaAudioBank._lock.lock()
	GtaAudioBank._streams[f] = AudioStreamWAV.new()
	GtaAudioBank._used[f] = Time.get_ticks_msec() - 100000
	GtaAudioBank._sizes[f] = 1024
	GtaAudioBank._lock.unlock()
	GtaAudioBank.trim_lru(15000, GtaAudioBank.CAP_BYTES)
	check(not GtaAudioBank._streams.has(f) and GtaAudioBank._evicted.has(f), "idle past 15 s: evicted, the eviction noted")
	# (a re-read: _load's bookkeeping, as stream() / prefetch() after the eviction; the file itself does not exist here)
	var r0 := GtaAudioBank.refetched
	GtaAudioBank._lock.lock()
	GtaAudioBank._evicted.erase(f)
	GtaAudioBank._hot[f] = Time.get_ticks_msec()
	GtaAudioBank.refetched += 1
	GtaAudioBank._streams[f] = AudioStreamWAV.new()
	GtaAudioBank._used[f] = Time.get_ticks_msec() - 100000
	GtaAudioBank._sizes[f] = 1024
	GtaAudioBank._lock.unlock()
	GtaAudioBank.trim_lru(15000, GtaAudioBank.CAP_BYTES)
	check(GtaAudioBank._streams.has(f), "read again after its eviction: hot, kept past the 15 s idle")
	GtaAudioBank.trim_lru(15000, 0)
	check(not GtaAudioBank._streams.has(f), "the byte cap still evicts a hot file")
	GtaAudioBank._lock.lock()
	GtaAudioBank._streams[f] = AudioStreamWAV.new()
	GtaAudioBank._used[f] = Time.get_ticks_msec() - 100000
	GtaAudioBank._sizes[f] = 1024
	GtaAudioBank._hot[f] = Time.get_ticks_msec()
	GtaAudioBank._lock.unlock()
	GtaAudioBank.hot_on = false
	GtaAudioBank.trim_lru(15000, GtaAudioBank.CAP_BYTES)
	check(not GtaAudioBank._streams.has(f), "QC_AUDIO_HOT=0: evicted at the short idle as before")
	GtaAudioBank.hot_on = true
	# _load's own path: a missing file is not counted (nothing read)
	GtaAudioBank._evicted[f] = Time.get_ticks_msec()
	GtaAudioBank._load(f)
	check(GtaAudioBank.refetched == r0 + 1, "a missing file read after its eviction is not counted as a re-read")
	GtaAudioBank._lock.lock()
	GtaAudioBank._evicted.erase(f)
	GtaAudioBank._hot.erase(f)
	GtaAudioBank._lock.unlock()
	# held streams: counted now, not summed
	var fh := "test/memory_round2_held.wav"
	GtaAudioBank._lock.lock()
	GtaAudioBank._streams[fh] = AudioStreamWAV.new()
	GtaAudioBank._used[fh] = Time.get_ticks_msec()
	GtaAudioBank._sizes[fh] = 1024
	GtaAudioBank._lock.unlock()
	var hold: AudioStream = GtaAudioBank._streams[fh]
	GtaAudioBank.trim_lru(15000, GtaAudioBank.CAP_BYTES)
	GtaAudioBank.trim_lru(15000, GtaAudioBank.CAP_BYTES)
	check(GtaAudioBank.held_now == 1, "held_now is the streams held at the last pass (%d), not a running sum" % GtaAudioBank.held_now)
	hold = null
	GtaAudioBank._lock.lock()
	GtaAudioBank._forget(fh)
	GtaAudioBank._evicted.erase(fh)
	GtaAudioBank._lock.unlock()

	vp.queue_free()
	await process_frame
	print("[test_memory_round2] %s" % ("PASS" if fails == 0 else "FAIL (%d)" % fails))
	quit(0 if fails == 0 else 1)
