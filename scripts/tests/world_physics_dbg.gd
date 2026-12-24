extends Node
## Debug output of the live ragdolls (QC_TEST_DBG=1 in test_world_physics.gd).

func _physics_process(_d: float) -> void:
	for p in get_tree().root.find_children("PedRagdoll", "", true, false):
		var r := p as PedRagdoll
		if Engine.get_physics_frames() % 18 == 0:
			print("  dbg v %.2f w %.2f t %.2f mode %d still %.2f support %.2f muscle %.2f root %s state %d clip %s" % [r.max_v, r.max_w, r.t, r.mode, r.still_t, r.support, r.muscle, r.root_position(), r.ped.state, r.ped.clip])
