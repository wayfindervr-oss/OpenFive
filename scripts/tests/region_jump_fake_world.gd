extends "res://scripts/world/quest_world.gd"
## test_region_jump_1116's world: QuestWorld with its fast travel and pack check recorded. teleport_to switches the
## stand-in streamer's region, as the real one does through streamer.switch_region, and leaves the rig at the target.
## (Its own file, loaded at run time: quest_world.gd needs the Game autoload to compile.)

var travels: Array = []
var packs := {"island": true, "yankton": true}

func teleport_to(at: Vector3, yaw_deg := 0.0) -> void:
	travels.append([at, yaw_deg])
	var r := region_for(at)
	if packs.get(r, false):
		streamer.set("region", r)
	player.global_position = at

func _has_region(r: String) -> bool:
	return bool(packs.get(r, false))
