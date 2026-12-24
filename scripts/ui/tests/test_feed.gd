extends SceneTree
## Headless check of the feed (GfxFeed on game_stream.gfx): a ticker posted shows as the movie's FEED_TICKER with the
## text, a second stacks over it, removal takes it off, the timer takes the rest. Also the game's "Cheat activated"
## text from the text tables (CHEAT_ACTIVATED + CHEAT_INVINCIBILITY).
## Run: Godot --headless --path . --script res://scripts/ui/tests/test_feed.gd   (skips without game_stream exported)

var fails := 0

func _check(ok: bool, what: String) -> void:
	print("[test_feed] %s: %s" % ["ok  " if ok else "FAIL", what])
	if not ok:
		fails += 1

func _initialize() -> void:
	if not GfxLibrary.has_movie("game_stream"):
		print("[test_feed] SKIP: game_stream not exported (gamedata/ui/movies)")
		quit(0)
		return
	_run.call_deferred()

func _components(feed: GfxFeed) -> Array:
	var vm := feed.player.vm
	var o := feed.player.root_clip().as_object()
	var tl: Variant = o.get_member(vm, "TIMELINE")
	var src: AsObject = tl if tl is AsObject else o
	var list: Variant = src.get_member(vm, "componentList")
	var pend: Variant = src.get_member(vm, "pendingSSObjList")
	var out := []
	if list is AsArray:
		for c in (list as AsArray).items:
			out.push_back(c)
	return out

func _text_of(c: Variant, vm) -> String:
	var mc: Variant = vm.get_member(c, "mc")
	var content: Variant = vm.get_member(mc, "CONTENT")
	var tf: Variant = vm.get_member(content, "bodyTF")
	return str(vm.get_member(tf, "htmlText")) + str(vm.get_member(tf, "text"))

func _run() -> void:
	var feed := GfxFeed.new()
	root.add_child(feed)
	await process_frame
	var tables := PackedStringArray(["global"])
	var line := GfxText.compose("CHEAT_ACTIVATED", [{"label": "CHEAT_INVINCIBILITY"}], tables)
	print("[test_feed] the game's text: '%s'" % line)
	_check(line.contains("nvincib") and not line.contains("~a~"), "CHEAT_ACTIVATED + CHEAT_INVINCIBILITY composes from the text tables")
	var id := feed.post_ticker(line)
	for i in 30:
		await process_frame
	var comps := _components(feed)
	_check(comps.size() == 1, "one ticker in the movie's component list (%d)" % comps.size())
	if comps.size() == 1:
		var t := _text_of(comps[0], feed.player.vm)
		_check(t.contains("nvincib"), "the ticker's text field holds the line (%s)" % t.left(120))
	var id2 := feed.post_ticker("second")
	for i in 30:
		await process_frame
	_check(_components(feed).size() == 2, "a second ticker stacks (%d)" % _components(feed).size())
	feed.remove(id)
	for i in 60:
		await process_frame
	_check(feed.count() == 1, "THEFEED_REMOVE_ITEM takes one off (%d left)" % feed.count())
	var t0 := Time.get_ticks_msec()
	while feed.count() > 0 and Time.get_ticks_msec() - t0 < 12000:
		await process_frame
	_check(feed.count() == 0, "the feed's timer takes the rest off (after %.1f s)" % ((Time.get_ticks_msec() - t0) / 1000.0))
	print("[test_feed] %s (%d failed)" % ["PASS" if fails == 0 else "FAIL", fails])
	quit(0 if fails == 0 else 1)
