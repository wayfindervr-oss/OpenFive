extends SceneTree
## Headset round 11-02 probe: a reflex sight's eye box. For each reflex optic: the window (the reflex quad) and how
## far the eye may sit off the sight's axis with the collimated dot still on the window (its bore-parallel ray through
## the quad), against the shot's own tolerance (WeaponScope.EYE_OFF_AXIS_OUT) and the emissive the reticle gets.
##   Godot --headless --path . --script res://scripts/combat/tools/reflex_eyebox.gd

const CASES := [["WEAPON_ASSAULTRIFLE", "COMPONENT_AT_SCOPE_MACRO"], ["WEAPON_SMG", "COMPONENT_AT_SCOPE_MACRO_02"],
	["WEAPON_MICROSMG", "COMPONENT_AT_SCOPE_MACRO"]]

static func _f(v: Variant) -> float:
	return float(v) if v != null else -1.0

func _init() -> void:
	_run.call_deferred()

func _run() -> void:
	for c in CASES:
		var h := HeldWeapon.new()
		root.add_child(h)
		if not h.setup(str(c[0])) or not h.equip_component(str(c[1])) or h.scope == null or h.scope.reflex_quad() == null:
			print("[reflex_eyebox] %s %s: no reflex quad" % c)
			h.free()
			continue
		await process_frame
		var s: WeaponScope = h.scope
		var q := s.reflex_quad()
		var size: Vector2 = (q.mesh as QuadMesh).size
		var mat := q.material_override as ShaderMaterial
		print("[reflex_eyebox] %s %s: window %.1f x %.1f mm, eye box +-%.1f mm across / +-%.1f mm up (shot test +-%.0f mm), reticle %.2f deg across, emissive %.1f" % [
			c[0], c[1], size.x * 1000.0, size.y * 1000.0, size.x * 500.0, size.y * 500.0, WeaponScope.EYE_OFF_AXIS_OUT * 1000.0,
			rad_to_deg(atan(float(mat.get_shader_parameter("ret_tan")))) * 2.0, _f(mat.get_shader_parameter("emissive"))])
		h.free()
	quit(0)
