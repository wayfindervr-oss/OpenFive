extends RefCounted
## Gauges round (11-30), tests and captures only: dial movies from a scratch UI export (converter
## `QUESTCITY_UI_OUT=<dir>` + gfx_export.export_movies, e.g. dials_lazer before the lead re-exports the shared gamedata)
## put into GfxLibrary's caches as if they were in gamedata/ui: the movie definitions, their texture dictionary's PNGs
## and their gradient ramps. Movies already in gamedata/ui are left as they are.
##   QC_DIALS_EXTRA_MOVIES=<ui dir>   (the folder holding movies/ and tex/)

static func load_from_env() -> PackedStringArray:
	var dir := OS.get_environment("QC_DIALS_EXTRA_MOVIES")
	return load_dir(dir) if dir != "" else PackedStringArray()

static func load_dir(dir: String) -> PackedStringArray:
	var out := PackedStringArray()
	var md := dir.path_join("movies")
	for f in DirAccess.get_files_at(md):
		if not f.ends_with(".json"):
			continue
		var key := f.get_basename().to_lower()
		if GfxLibrary.has_movie(key):
			continue
		var d: Variant = JSON.parse_string(FileAccess.get_file_as_string(md.path_join(f)))
		if not (d is Dictionary):
			continue
		var def := GfxMovieDef.new()
		def.load_from(d)
		GfxLibrary._movies[key] = def
		var txd := str((d as Dictionary).get("txd", key)).to_lower()
		var td := dir.path_join("tex").path_join(txd)
		for t in DirAccess.get_files_at(td):
			if t.ends_with(".png"):
				GfxLibrary.set_texture(txd, t.get_basename(), _png(td.path_join(t)))
		var gd := dir.path_join("tex").path_join("grad")
		for g in DirAccess.get_files_at(gd):
			if g.begins_with(key + "_") and g.ends_with(".png"):
				GfxLibrary._textures["file:grad/" + g] = _png(gd.path_join(g), false)
		out.append(key)
	return out

static func _png(path: String, mips := true) -> Texture2D:
	var img := Image.new()
	if img.load_png_from_buffer(FileAccess.get_file_as_bytes(path)) != OK:
		return null
	if mips:
		img.generate_mipmaps()
	return ImageTexture.create_from_image(img)
