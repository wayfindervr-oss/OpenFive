extends CharacterBody3D
## Stand-in for scripts/player/player.gd in headless tests: the members
## VehicleDriver uses (head, seated, interacted).
signal interacted
var seated := false
var head: Camera3D:
	get:
		return get_meta("head") if has_meta("head") else null
