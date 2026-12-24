extends RefCounted
## Stability round 20: the desktop soak's (and, likely, the headset's) freezes. Godot's AudioStreamGeneratorPlayback
## holds its AudioStreamGenerator by a raw pointer. A player that stops (or is freed, or is given another stream)
## leaves its old playback fading out in the audio thread's mix for a buffer or so; when the player's reference was
## the generator's last one, that fade reads a freed generator: get_stream_sampling_rate() from reused memory, a
## garbage rate, and AudioStreamPlaybackResampled::mix's refill loop (while mix_offset >= the buffer) runs for
## billions of rounds with the AudioServer's mutex held. The audio thread spins at 100 % of a core and the main thread
## stops at its next AudioServer lock (an AudioStreamWAV setter, a bus): the 10-25 watchdog's crumb "amb.dup <wave>",
## AudioServer.lock() from the watchdog never returned, the spinning thread's stack in _mix_step ->
## AudioStreamPlaybackResampled::mix -> AudioStreamGeneratorPlayback::_mix_internal.
## Every generator a player drops is held here for HOLD_MS (long past the fade and the playback's removal) and then
## released on the main thread. guard(player) does it when the player leaves the tree (queue_free, a parent freed);
## hold(stream) when a caller replaces a player's generator.

const HOLD_MS := 1500

static var _held: Array = []   # [msec, AudioStream], oldest first
static var _lock := Mutex.new()
static var held_total := 0

static func hold(s: Variant) -> void:
	if not (s is AudioStream):
		return
	var now := Time.get_ticks_msec()
	var drop: Array = []
	_lock.lock()
	_held.append([now, s])
	held_total += 1
	while _held.size() > 1 and now - int(_held[0][0]) > HOLD_MS:
		drop.append(_held.pop_front())
	_lock.unlock()
	drop.clear()   # (the releases outside the lock)

## Holds the player's stream when it leaves the tree (once per player; safe to call again).
static func guard(p: Node) -> void:
	if p == null or p.has_meta("qc_stream_guard"):
		return
	p.set_meta("qc_stream_guard", true)
	p.tree_exiting.connect(_on_exit.bind(p))

static func _on_exit(p: Node) -> void:
	if is_instance_valid(p):
		hold(p.get("stream"))

static func count() -> int:
	_lock.lock()
	var n := _held.size()
	_lock.unlock()
	return n
