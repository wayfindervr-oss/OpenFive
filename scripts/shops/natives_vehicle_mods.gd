extends RefCounted
## The vehicle mod natives (shops round 10-27) over the game's mod kits (VehicleMods, gamedata/vehicles/<model>/
## mods.json): what Los Santos Customs' script (carmod_shop) and the missions' vehicle-setup applier call. The state is
## the host's entity state ("mod_kit", "mods" {slot: index}, "toggles", "colours", "livery"), which GET_VEHICLE_MOD /
## GET_VEHICLE_COLOURS / IS_TOGGLE_MOD_ON (natives_core) read back and the scripts' own saves keep; a vehicle in the
## world (GtaVehicle) gets the parts drawn and the handling changed (VehicleMods.apply).
## SET_VEHICLE_MOD / REMOVE_VEHICLE_MOD / TOGGLE_VEHICLE_MOD / SET_VEHICLE_MOD_KIT / SET_VEHICLE_LIVERY /
## SET_VEHICLE_COLOURS are unnamed in this build: natives_pins aliases their hashes (ysc_pins has the evidence).

static func _model(host, veh: int) -> String:
	var n: Node = host.entity(veh)
	if n is GtaVehicle and (n as GtaVehicle).model != null:
		return (n as GtaVehicle).model.model_name
	var mh: int = host.entity_model(veh) & 0xFFFFFFFF
	return str(host._vehicle_models.get(mh, ""))

static func _apply(host, veh: int) -> void:
	var n: Node = host.entity(veh)
	if n == null:
		return
	var st: Dictionary = host.entity_state(veh)
	VehicleMods.apply(n, int(st.get("mod_kit", 0)), st.get("mods", {}), st.get("toggles", {}))

static func install(vm, host) -> void:
	vm.register("GET_NUM_MOD_KITS", func(v, _t, a: Array) -> Variant:
		return VehicleMods.kit_count(_model(host, v.as_int(a[0]))))
	vm.register("SET_VEHICLE_MOD_KIT", func(v, _t, a: Array) -> Variant:
		host.entity_state(v.as_int(a[0]))["mod_kit"] = v.as_int(a[1])
		return null)
	vm.register("GET_VEHICLE_MOD_KIT", func(v, _t, a: Array) -> Variant:
		return int(host.entity_state(v.as_int(a[0])).get("mod_kit", 0)))
	vm.register("GET_NUM_VEHICLE_MODS", func(v, _t, a: Array) -> Variant:
		var veh: int = v.as_int(a[0])
		return VehicleMods.count(_model(host, veh), int(host.entity_state(veh).get("mod_kit", 0)), v.as_int(a[1])))
	vm.register("SET_VEHICLE_MOD", func(v, _t, a: Array) -> Variant:
		var veh: int = v.as_int(a[0])
		var st: Dictionary = host.entity_state(veh)
		var mods: Dictionary = st.get_or_add("mods", {})
		mods[v.as_int(a[1])] = v.as_int(a[2])
		if a.size() > 3 and v.as_int(a[3]) != 0:
			st.get_or_add("mod_variation", {})[v.as_int(a[1])] = 1
		_apply(host, veh)
		return null)
	vm.register("REMOVE_VEHICLE_MOD", func(v, _t, a: Array) -> Variant:
		var veh: int = v.as_int(a[0])
		(host.entity_state(veh).get_or_add("mods", {}) as Dictionary).erase(v.as_int(a[1]))
		_apply(host, veh)
		return null)
	vm.register("TOGGLE_VEHICLE_MOD", func(v, _t, a: Array) -> Variant:
		var veh: int = v.as_int(a[0])
		host.entity_state(veh).get_or_add("toggles", {})[v.as_int(a[1])] = v.as_int(a[2]) != 0
		_apply(host, veh)
		return null)
	vm.register("IS_TOGGLE_MOD_ON", func(v, _t, a: Array) -> Variant:
		return 1 if bool(host.entity_state(v.as_int(a[0])).get("toggles", {}).get(v.as_int(a[1]), false)) else 0)
	vm.register("GET_VEHICLE_MOD_VARIATION", func(v, _t, a: Array) -> Variant:
		return int(host.entity_state(v.as_int(a[0])).get("mod_variation", {}).get(v.as_int(a[1]), 0)))
	# (vehicle, slot, index) -> the part's menu label (a string; "NULL" where none, as the docs say)
	vm.register("GET_MOD_TEXT_LABEL", func(v, _t, a: Array) -> Variant:
		var veh: int = v.as_int(a[0])
		var l := VehicleMods.label(_model(host, veh), int(host.entity_state(veh).get("mod_kit", 0)), v.as_int(a[1]), v.as_int(a[2]))
		return v.string_ptr(l if l != "" else "NULL"))
	vm.register("SET_VEHICLE_COLOURS", func(v, _t, a: Array) -> Variant:
		var veh: int = v.as_int(a[0])
		host.entity_state(veh)["colours"] = [v.as_int(a[1]), v.as_int(a[2])]
		var n: Node = host.entity(veh)
		if n != null:
			VehicleMods.set_colours(n, v.as_int(a[1]), v.as_int(a[2]))
		return null)
	vm.register("SET_VEHICLE_LIVERY", func(v, _t, a: Array) -> Variant:
		host.entity_state(v.as_int(a[0]))["livery"] = v.as_int(a[1])
		return null)
	vm.register("GET_VEHICLE_LIVERY", func(v, _t, a: Array) -> Variant:
		return int(host.entity_state(v.as_int(a[0])).get("livery", -1)))
