class_name VehicleModelDebug
extends RefCounted
## Debug helpers for the vehicle comparisons (not used in play).

static var _hidden: StandardMaterial3D

static func hidden() -> StandardMaterial3D:
	if _hidden == null:
		_hidden = StandardMaterial3D.new()
		_hidden.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		_hidden.albedo_color = Color(0, 0, 0, 0)
	return _hidden
