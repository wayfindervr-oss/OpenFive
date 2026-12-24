class_name GtaTwinLoop
extends Node
## TwinLoopSound: two loops of one bed that the game swaps between so it never repeats. Every
## swap interval (min_swap..max_swap ms) the silent loop jumps to a random point and
## cross-fades in (min_xfade..max_xfade ms, equal power) while the playing one fades out
## (times read as milliseconds: INFERRED). The fade is kept in each player's meta
## "twin_db"; GtaTwinLoop.apply sets volume_db = base_db + gain_db + twin_db, the one place
## every caller writes a looping bed's level.

var players: Array = []          # [a, b]
var swap_ms := Vector2(200, 1000)
var xfade_ms := Vector2(200, 500)
var _active := 0
var _next := 0.0
var _fade_t := -1.0
var _fade_len := 0.3
var _rng := RandomNumberGenerator.new()

static func apply(p: Node) -> void:
	if is_instance_valid(p):
		p.set("volume_db", float(p.get_meta("base_db", 0.0)) + float(p.get_meta("gain_db", 0.0))
			+ float(p.get_meta("twin_db", 0.0)))

## Groups the players made for one resolve by their "twin" meta and starts a controller per pair.
static func attach_all(made: Array) -> void:
	var groups := {}
	for p in made:
		if is_instance_valid(p) and p.has_meta("twin"):
			var tw: Dictionary = p.get_meta("twin")
			if not groups.has(tw["id"]):
				groups[tw["id"]] = []
			groups[tw["id"]].append(p)
	for id in groups:
		var ps: Array = groups[id]
		if ps.size() != 2:
			continue
		var c: Node = load("res://scripts/audio/twin_loop.gd").new()
		var tw: Dictionary = ps[0].get_meta("twin")
		c.set("swap_ms", Vector2(float(tw["swap"][0]), float(tw["swap"][1])))
		c.set("xfade_ms", Vector2(float(tw["xfade"][0]), float(tw["xfade"][1])))
		c.set("players", ps)
		(ps[0] as Node).add_child(c)

func _ready() -> void:
	_rng.randomize()
	_active = _rng.randi() % 2
	for i in players.size():
		players[i].set_meta("twin_db", 0.0 if i == _active else -80.0)
		apply(players[i])
	_next = _swap_after()

func _swap_after() -> float:
	return _rng.randf_range(minf(swap_ms.x, swap_ms.y), maxf(swap_ms.x, swap_ms.y)) / 1000.0

static func _seek_random(p: Node, rng: RandomNumberGenerator) -> void:
	var len_s := float(p.get_meta("length_s", 0.0))
	var at := rng.randf() * maxf(len_s - 0.1, 0.0)
	var voice: Variant = p.get_meta("voice") if p.has_meta("voice") else null
	if voice != null and is_instance_valid(voice):
		voice.call("play", at, 0.0)
	elif p.has_method("play"):
		p.call("play", at)

func _process(delta: float) -> void:
	if players.size() != 2 or not is_instance_valid(players[0]) or not is_instance_valid(players[1]):
		return
	if _fade_t >= 0.0:
		_fade_t += delta
		var t := clampf(_fade_t / _fade_len, 0.0, 1.0)
		var inc: Node = players[1 - _active]
		var out: Node = players[_active]
		inc.set_meta("twin_db", linear_to_db(maxf(sin(t * PI * 0.5), 0.0001)))
		out.set_meta("twin_db", linear_to_db(maxf(cos(t * PI * 0.5), 0.0001)))
		apply(inc)
		apply(out)
		if t >= 1.0:
			_active = 1 - _active
			_fade_t = -1.0
			_next = _swap_after()
		return
	_next -= delta
	if _next <= 0.0:
		_seek_random(players[1 - _active], _rng)
		_fade_len = maxf(_rng.randf_range(minf(xfade_ms.x, xfade_ms.y), maxf(xfade_ms.x, xfade_ms.y)) / 1000.0, 0.02)
		_fade_t = 0.0
