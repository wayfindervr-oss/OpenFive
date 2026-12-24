extends SceneTree
## Gauges round (11-30 headset: the asterope's dial faces showed no needles): every exported vehicle's dashboard dials,
## headless, as the seated player gets them (VehicleDials.attach(model, true), the live set).
##
## The game draws a vehicle's dials when its model has a dials render target (a material whose diffuse is a
## script_rt_* placeholder: the dashboard movie is drawn into it). Per vehicle this records:
##   rt        the render target ("" = the game draws no dials: none expected here either)
##   type      the dashboardType as read (VehicleDials.dash_type_of) and the raw vehicles.meta value
##   movie     the Scaleform movie and, for dashboard.gfx, whether the layout class drawn is the type's own (the movie's
##             SET_VEHICLE_TYPE draws DIAL_TAILGATER for VDT_DEFAULT and for any type it has no class for)
##   needles   the needle clips found in the movie (CONTENT.DIALS.*_dialMC / *_guageMC, the digital *TXT fields) and
##             how many follow the values (rest -> driving: rotation, frame or text changes)
##   surfaces  the model's surfaces sampling the live dials texture (HD body / all LODs)
##   faces     blended surfaces of the HD body lying on the dials surfaces (a dial face in the alpha bucket) that are
##             not drawn before them (render priority not below the dials material's: the sort picks the order)
##   aircraft  80 knots and +1000 ft/min read on the faces (air speed needle 172.5 deg, vertical speed 0 deg)
## A vehicle with a render target passes when the dials are made with its own layout, at least one needle is found and
## moves, at least one HD surface shows them, no blended face can be drawn over them and (aircraft) the readings match
## the faces. A vehicle without one passes when no dials are made.
## Prints the vehicles where the game has needles and ours does not; writes captures/dials_survey/survey[_old].csv.
## Run: Godot --headless --path . --script res://scripts/tests/test_vehicle_dials_survey.gd
##   QC_OLD_DIALS=1             the dials as before the gauges round (the "before" survey)
##   QC_TEST_ONLY=a,b           these models only
##   QC_DIALS_EXTRA_MOVIES=dir  dial movies from a scratch UI export (dials_lazer before the shared re-export)

const DialsExtra := preload("res://scripts/tests/dials_extra_movies.gd")

## the needle clips the movies' SET_DASHBOARD_DIALS turn (dashboard.gfx, aircraft_dials.gfx, dials_lazer.gfx)
const NEEDLES := ["speedo_dialMC", "rpm_dialMC", "rpm_dialMCDigital", "fuel_dialMC", "templ_dialMC", "oilpressure_dialMC",
	"oiltemp_dialMC", "watertemp_dialMC", "vacuum_dialMC", "boost_dialMC", "fuel_guageMC", "temp_guageMC",
	"compass_dialMC", "roll_dialMC", "pitch_dialMC", "altitude_big_dialMC", "altitude_small_dialMC",
	"verticalspeed_dialMC", "battery_dialMC", "fuelpsi_dialMC"]
## the digital readouts (VDT_TRUCKDIGI's text fields)
const TEXTS := ["speedoTXT", "speedoTXT2", "rpmTXT", "rpmTXT2", "tempTXT", "tempTXT2", "fuelTXT"]
const PKG := "com.rockstargames.gtav.levelDesign.DashboardDials."

var fails := 0
var rows: Array[String] = []

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		print("ok   ", what)

func _gm(p: GfxPlayer, o: Variant, k: String) -> Variant:
	return p.vm.get_member(o, k) if o != null else null

func _init() -> void:
	await process_frame
	var idx := FileAccess.open("res://gamedata/vehicles/index.json", FileAccess.READ)
	if idx == null or not GfxLibrary.has_movie("dashboard"):
		print("skip  (vehicles or dashboard movie not exported)")
		quit(0)
		return
	var extra := DialsExtra.load_from_env()
	var old := VehicleDials.old_dials()
	print("dials survey: %s%s" % ["QC_OLD_DIALS=1 (before)" if old else "current",
		(", extra movies " + ", ".join(extra)) if not extra.is_empty() else ""])
	var models: Dictionary = JSON.parse_string(idx.get_as_text())
	var only: PackedStringArray = OS.get_environment("QC_TEST_ONLY").split(",") if OS.has_environment("QC_TEST_ONLY") else PackedStringArray()
	var names: Array = models.keys()
	names.sort()
	# the layout each render target is drawn with by the vehicles that name their type (data: one type per target)
	var rt_types := {}
	var mans := {}
	for m in names:
		var path := "res://gamedata/vehicles/%s/vehicle.json" % m
		if not FileAccess.file_exists(path):
			continue
		var man: Variant = JSON.parse_string(FileAccess.get_file_as_string(path))
		if not (man is Dictionary):
			continue
		mans[m] = man
		var raw: Variant = (man as Dictionary).get("vehicle", {}).get("dashboardType", "")
		var rt := VehicleDials.rt_name(man)
		if rt != "" and raw is String and raw != "":
			if not rt_types.has(rt):
				rt_types[rt] = {}
			rt_types[rt][raw] = int(rt_types[rt].get(raw, 0)) + 1
	var with_rt := 0
	var ok_rt := 0
	var missing: Array[String] = []
	var notes: Array[String] = []
	var no_rt_ok := 0
	var no_rt := 0
	rows.append("model,kind,rt,raw_type,type,movie,layout,layout_ok,needles,moved,hd_surfaces,surfaces,faces_over,ok,why")
	for m in names:
		if not mans.has(m) or (not only.is_empty() and not (m in only)):
			continue
		var man: Dictionary = mans[m]
		var rt := VehicleDials.rt_name(man)
		var raw: Variant = man.get("vehicle", {}).get("dashboardType", "")
		var t := VehicleDials.dash_type_of(man)
		var kind := str(man.get("vehicle", {}).get("type", "")).trim_prefix("VEHICLE_TYPE_").to_lower()
		var r := {"model": m, "kind": kind, "rt": rt, "raw": JSON.stringify(raw).replace(",", ";"), "type": t, "movie": "",
			"layout": "", "layout_ok": false, "needles": 0, "moved": 0, "hd": 0, "surf": 0, "faces": 0, "why": ""}
		var ok := false
		if rt == "":
			# the game draws no dials here: none made here either (no model load needed: attach needs a render target)
			no_rt += 1
			ok = true
			no_rt_ok += 1
			r["why"] = "no render target (the game draws none)"
		else:
			with_rt += 1
			await _vehicle(m, t, r)
			ok = r["why"] == ""
			if ok:
				ok_rt += 1
			else:
				missing.append("%s (%s, %s): %s" % [m, kind, t if t != "" else "no type", r["why"]])
			# the render target's own layout (the vehicles that name their type): a vehicle drawn with another
			var want: Dictionary = rt_types.get(rt, {})
			var main_t := ""
			for k in want:
				if main_t == "" or int(want[k]) > int(want[main_t]):
					main_t = k
			if main_t != "" and t != "" and _layout_class(main_t) != _layout_class(t) and VehicleDials.movie_for(main_t) == VehicleDials.movie_for(t):
				notes.append("%s: %s draws %s on %s, the placeholder of %s (%s)" % [m, t, _layout_class(t), rt, main_t, _layout_class(main_t)])
		rows.append("%s,%s,%s,%s,%s,%s,%s,%s,%d,%d,%d,%d,%d,%s,%s" % [m, kind, rt, r["raw"], t, r["movie"], r["layout"], r["layout_ok"],
			r["needles"], r["moved"], r["hd"], r["surf"], r["faces"], ok, str(r["why"]).replace(",", ";")])
	_write("survey_old.csv" if old else "survey.csv")
	print("")
	print("== dials survey (%s)" % ("QC_OLD_DIALS=1" if old else "current"))
	print("  vehicles with a dials render target: %d, dials found and set up: %d" % [with_rt, ok_rt])
	print("  vehicles without one (the game draws none): %d, none made here: %d" % [no_rt, no_rt_ok])
	print("  the game has needles and ours does not: %d" % missing.size())
	for s in missing:
		print("      " + s)
	if not notes.is_empty():
		print("  notes (a vehicle's layout is not its render target's usual one; the game's own data):")
		for s in notes:
			print("      " + s)
	check(missing.is_empty(), "every vehicle with a dials render target shows its own layout's needles, moving, on its HD surfaces")
	print("%d failure(s)" % fails)
	quit(1 if fails > 0 else 0)

## dashboard.gfx's class for a type, as its SET_VEHICLE_TYPE picks it (VDT_SPORTBK: DIAL_MOTORBIKE; VDT_DEFAULT and
## the types without a branch: DIAL_TAILGATER); the aircraft movies: the movie itself.
static func _layout_class(t: String) -> String:
	var mv := VehicleDials.movie_for(t)
	if mv != "dashboard":
		return mv
	if t == "VDT_DEFAULT":
		return "DIAL_TAILGATER"
	if t == "VDT_SPORTBK":
		return "DIAL_MOTORBIKE"
	return "DIAL_" + t.trim_prefix("VDT_")

## The movie a type needs: VDT_MAVERICK aircraft_dials, VDT_LAZER dials_lazer (its render target's layout), the rest
## dashboard.gfx.
static func _want_movie(t: String) -> String:
	if t == "VDT_MAVERICK":
		return "aircraft_dials"
	if t == "VDT_LAZER":
		return "dials_lazer"
	return "dashboard"

func _needles(p: GfxPlayer) -> Dictionary:
	var out := {}
	var tl: Variant = p.get_value_path("TIMELINE")
	var dials: Variant = _gm(p, _gm(p, tl, "CONTENT"), "DIALS")
	if dials == null:
		return out
	for n in NEEDLES:
		var mc: Variant = _gm(p, dials, n)
		if mc != null:
			# a needle turns (_rotation); the digital gauges step frames (temp_guageMC / fuel_guageMC gotoAndStop)
			var rot: Variant = _gm(p, mc, "_rotation")
			var fr: Variant = _gm(p, mc, "_currentframe")
			out[n] = Vector2(float(rot) if rot != null else 0.0, float(fr) if fr != null else 0.0)
	for n in TEXTS:
		var tf: Variant = _gm(p, dials, n)
		if tf != null:
			out[n] = str(_gm(p, tf, "text"))
	return out

func _vehicle(m: String, t: String, r: Dictionary) -> void:
	var model := GtaVehicleModel.new()
	root.add_child(model)
	if not model.load_vehicle(m):
		r["why"] = "the model does not load"
		model.queue_free()
		await process_frame
		return
	await process_frame
	var d := VehicleDials.attach(model, true)
	if d == null:
		r["why"] = "no dials made (type '%s', %d render-target materials)" % [t, VehicleDials.rt_materials(model).size()]
		_done(m, model, null)
		await process_frame
		return
	var p := d.player
	r["movie"] = VehicleDials.movie_for(t)
	var why: Array[String] = []
	if p == null or p.movie_def == null:
		why.append("the movie did not load")
	else:
		# the layout: the type's own movie, and in dashboard.gfx the type's own class
		var layout_ok: bool = r["movie"] == _want_movie(t)
		if not layout_ok:
			why.append("%s drawn with %s (its render target is %s's layout)" % [t, r["movie"], _want_movie(t)])
		if r["movie"] == "dashboard":
			var tl: Variant = p.get_value_path("TIMELINE")
			var dash: Variant = _gm(p, tl, "currentDash")
			var cls_name := _layout_class(t)
			var cls: Variant = p.vm.global
			for part in (PKG + cls_name).split("."):
				cls = _gm(p, cls, part)
			r["layout"] = cls_name
			var same: bool = cls != null and dash != null and _gm(p, dash, "__proto__") == _gm(p, cls, "prototype")
			if not same:
				layout_ok = false
				why.append("layout %s not drawn (class %s)" % [cls_name, "missing" if cls == null else "not the one made"])
		else:
			r["layout"] = r["movie"]
		r["layout_ok"] = layout_ok
		# the needles: found, and moving from rest to driving
		var a := {}
		var b := {}
		if d.aircraft:
			d.update_aircraft(0.0, 0.0, 0.0, 0.0, 0.0, 0.0)
			await process_frame
			a = _needles(p)
			d.update_aircraft(90.0, 20.0, 10.0, 150.0, 8.0, 800.0)
			await process_frame
			b = _needles(p)
			# the readings on the faces (AIR SPEED KNOTS: 160 at 345 deg; VERTICAL SPEED: 0 at -90, +1000 ft/min at 0)
			d.update_aircraft(0.0, 0.0, 0.0, 80.0, 1000.0 / 196.850394, 0.0)
			await process_frame
			var c := _needles(p)
			var asi: Variant = c.get("speedo_dialMC")
			var vsi: Variant = c.get("verticalspeed_dialMC")
			if asi is Vector2 and vsi is Vector2 and (absf(wrapf(asi.x - 172.5, -180.0, 180.0)) > 1.0 or absf(wrapf(vsi.x, -180.0, 180.0)) > 1.0):
				why.append("80 knots / 1000 ft/min read %.0f / %.0f deg (the faces: 172 / 0)" % [asi.x, vsi.x])
		else:
			var top: Variant = _gm(p, _gm(p, p.get_value_path("TIMELINE"), "currentDash"), "TOP_SPEED")
			var top_f := float(top) if top != null else 100.0
			d.update_car(0.0, 0.0, VehicleDials.REST_FUEL, 0.0, 1)
			await process_frame
			a = _needles(p)
			d.update_car(0.7, top_f * 0.5, 0.3, 0.8, 3)
			await process_frame
			b = _needles(p)
		var moved := 0
		for k in a:
			var va: Variant = a[k]
			var vb: Variant = b.get(k)
			if (va is Vector2 and vb is Vector2 and (absf(va.x - vb.x) > 0.5 or va.y != vb.y)) or (va is String and str(va) != str(vb)):
				moved += 1
		r["needles"] = a.size()
		r["moved"] = moved
		if a.is_empty():
			why.append("no needle clips in the movie")
		elif moved == 0:
			why.append("no needle follows the values")
	# the surfaces: which of the model's surfaces sample the live texture
	var tex := d.texture()
	var hd_mi: MeshInstance3D = model.body.get("hd")
	for mi in model.find_children("*", "MeshInstance3D", true, false):
		var mm := mi as MeshInstance3D
		for s in mm.get_surface_override_material_count():
			var mat := mm.get_surface_override_material(s) as ShaderMaterial
			var ga: Variant = mat.get_shader_parameter("glass_alpha") if mat != null else null
			if mat != null and mat.get_shader_parameter("albedo_tex") == tex and ga != null and float(ga) >= 1.0:
				r["surf"] = int(r["surf"]) + 1
				if mm == hd_mi:
					r["hd"] = int(r["hd"]) + 1
	if int(r["hd"]) == 0:
		why.append("no HD surface shows the dials (%d on other LODs)" % int(r["surf"]))
	elif hd_mi != null:
		# the draw order: a blended surface of the same mesh lying over the target (a dial face, vehicle_dash_emissive
		# in the alpha bucket) must be drawn before it (a lower render priority); with equal priorities the sort decides
		var under := _faces_over(hd_mi, tex)
		r["faces"] = under.size()
		if not under.is_empty():
			why.append("drawn with %d blended surface(s) over it at the same or a later priority (%s)" % [under.size(), ", ".join(under)])
	r["why"] = "; ".join(why)
	print("  %-14s %-8s %-30s %-14s %-16s needles %2d moved %2d hd %d%s" % [m, r["kind"], r["rt"], t, r["layout"], r["needles"], r["moved"],
		r["hd"], ("   <- " + r["why"]) if r["why"] != "" else ""])
	_done(m, model, d)
	await process_frame

## The blended surfaces of `mi` lying on the dials surfaces (30 % of their vertices within 3 cm of the dials surfaces'
## box) whose render priority is not below the dials material's: [material name ...].
func _faces_over(mi: MeshInstance3D, tex: Texture2D) -> Array[String]:
	var out: Array[String] = []
	var box := AABB()
	var have := false
	var prio := 0
	for s in mi.mesh.get_surface_count():
		var mat := mi.get_surface_override_material(s) as ShaderMaterial
		if mat == null or mat.get_shader_parameter("albedo_tex") != tex:
			continue
		prio = mat.render_priority
		for v in (mi.mesh.surface_get_arrays(s)[Mesh.ARRAY_VERTEX] as PackedVector3Array):
			if not have:
				box = AABB(v, Vector3.ZERO)
				have = true
			else:
				box = box.expand(v)
	if not have:
		return out
	box = box.grow(0.03)
	for s in mi.mesh.get_surface_count():
		var mat := mi.get_surface_override_material(s) as ShaderMaterial
		# (VehicleMaterials: the blended surfaces have priority 1, opaque and cut-out ones 0 (the opaque pass))
		if mat == null or mat.get_shader_parameter("albedo_tex") == tex or mat.render_priority < maxi(prio, 1):
			continue
		var vs: PackedVector3Array = mi.mesh.surface_get_arrays(s)[Mesh.ARRAY_VERTEX]
		var n_in := 0
		for v in vs:
			if box.has_point(v):
				n_in += 1
		if vs.size() > 0 and float(n_in) / vs.size() > 0.3:
			var src := mi.mesh.surface_get_material(s)
			out.append(src.resource_name if src != null else "surface %d" % s)
	return out

func _done(m: String, model: GtaVehicleModel, d: VehicleDials) -> void:
	if d != null and is_instance_valid(d):
		d.queue_free()
	model.queue_free()
	GtaVehicleModel.evict.call_deferred(m)

func _write(name: String) -> void:
	var dir := "res://captures/dials_survey"
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(dir))
	var f := FileAccess.open(dir.path_join(name), FileAccess.WRITE)
	if f == null:
		return
	f.store_line("# gauges round 11-30 dials survey (scripts/tests/test_vehicle_dials_survey.gd)")
	for line in rows:
		f.store_line(line)
	print("-> %s" % ProjectSettings.globalize_path(dir.path_join(name)))
