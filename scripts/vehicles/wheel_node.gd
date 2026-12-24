extends Node3D
## A wheel pivot / spin node of GtaVehicleModel (perf round 9): the wheels are drawn as one MultiMesh per wheel mesh
## and LOD, so a change of this node's transform (by whoever: set_wheel, the traffic's on-rails placement, police,
## cutscenes) tells the model to rewrite the wheel instances.

var model: Node = null

func _notification(what: int) -> void:
	if what == NOTIFICATION_LOCAL_TRANSFORM_CHANGED and model != null:
		model.wheel_moved()
