extends SceneTree
## Help text legibility (11-11), headless and synthetic (no game files): the panels' eye-buffer quad (the footprint
## filter, premultiplied, following the handle quad's material), the script screen as a composition layer with a copy
## of its viewport, the numbers behind them, and QC_OLD_HELP_TEXT=1 putting all of it back.
## Run: Godot --headless --path . --script res://scripts/ui/tests/test_help_text.gd
## The checks are in help_text_checks.gd, loaded two frames in (after the autoloads: 11-30 follow-up).

func _initialize() -> void:
	_start.call_deferred()

func _start() -> void:
	await process_frame
	await process_frame
	root.add_child((load("res://scripts/ui/tests/help_text_checks.gd") as GDScript).new())
