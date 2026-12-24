extends SceneTree
## Perf round 72 on High (11) (converter/FORMATS.md "Perf round 72 on High (11): main thread while driving"):
##  (1) Particle effects (PtfxInstance.fast; QC_PTFX_FAST=0: as before): the emitter-level values and the behaviour curve
##      texture follow the evolutions they read, and a curve texture is shared per event and values. Two instances of
##      the same effect, one stepped as before and one fast, from the same random state, through the same evolutions and
##      camera distances: every uniform of every emitter's process and draw material (the curve texture texel by texel)
##      and the emitters' node state are equal at every step; a second fast instance at the same values reuses the
##      baked texture. Needs gamedata/ptfx (skips without it). The part runs from test_perf72_high11_ptfx.gd, loaded at
##      run time (the ptfx scripts must compile after the Game autoload exists).
##  (2) The switch back exists.
## Run: Godot --headless --path . --script res://scripts/tests/test_perf72_high11.gd

var fails := 0

func check(ok: bool, what: String) -> void:
	if not ok:
		fails += 1
	print("[test_perf72_high11] %s %s" % ["ok  " if ok else "FAIL", what])

func _initialize() -> void:
	_run.call_deferred()

func _run() -> void:
	await process_frame
	var part: RefCounted = load("res://scripts/tests/test_perf72_high11_ptfx.gd").new(self)
	await part.run()
	var fx := FileAccess.get_file_as_string("res://scripts/fx/ptfx_instance.gd")
	check(fx.contains("OS.get_environment(\"QC_PTFX_FAST\") != \"0\""), "QC_PTFX_FAST=0 switches the particle change off")
	print("[test_perf72_high11] %d failure(s)" % fails)
	quit(1 if fails > 0 else 0)
