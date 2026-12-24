extends RefCounted
## Memory in play (11-11): the renderer allocator's A/B file must not outlive its A/B.
##
## Engine patch 0003 reads user://qc_vma.cfg (`block_mb=<n>`, `free_empty=<0|1>`) before the project's own settings
## (64 MB blocks, empty blocks given back). The 11-01 device A/B's "session A" file (`block_mb=256`, `free_empty=0`:
## VMA's defaults) was never removed: every headset session from 11-01 to 11-11 ran with it (each log's first lines:
## `[qc_vma] preferred block 256 MB, empty blocks one kept per block vector (VMA default) (user://qc_vma.cfg)`), and
## the 11-11 play session held 2,016 MB of device memory in blocks for 1,165-1,378 MB of allocations.
##
## At start (MemBudget._ready, every platform):
##   * a file whose values differ from the project's is named in the log, every start;
##   * a file older than EXPIRE_S (two days) is renamed to qc_vma.cfg.expired, so the next start runs the project's
##     settings (the engine has read the file before any script runs: this start still uses it);
##   * a line `keep=1` in the file keeps it for as long as it is there (a long A/B); the engine ignores that line.
## QC_OLD_VMA_CFG=1: nothing is renamed (the line is still printed).

const PATH := "user://qc_vma.cfg"
const EXPIRE_S := 2 * 86400

## The file's settings: {"block_mb": int, "free_empty": bool, "keep": bool} (only the keys it sets).
static func parse(text: String) -> Dictionary:
	var out := {}
	for raw in text.split("\n"):
		var line := raw.strip_edges()
		if line.begins_with("block_mb="):
			out["block_mb"] = clampi(line.get_slice("=", 1).to_int(), 0, 256)
		elif line.begins_with("free_empty="):
			out["free_empty"] = line.get_slice("=", 1).to_int() != 0
		elif line.begins_with("merge_lights="):
			out["merge_lights"] = line.get_slice("=", 1).to_int() != 0
		elif line == "keep=1":
			out["keep"] = true
	return out

## What the file changes against the project's settings ("" when nothing).
static func differs(cfg: Dictionary, project_block_mb: int, project_free_empty: bool) -> String:
	var parts := PackedStringArray()
	if cfg.has("block_mb") and int(cfg["block_mb"]) != project_block_mb:
		parts.append("block %d MB instead of %d" % [int(cfg["block_mb"]) if int(cfg["block_mb"]) > 0 else 256, project_block_mb if project_block_mb > 0 else 256])
	if cfg.has("free_empty") and bool(cfg["free_empty"]) != project_free_empty:
		parts.append("empty blocks %s instead of %s" % ["freed" if bool(cfg["free_empty"]) else "kept", "freed" if project_free_empty else "kept"])
	return ", ".join(parts)

## The check. Returns "" (no file), "kept" or "expired"; `now_unix` and `path` are arguments for the test.
static func check(path: String = PATH, now_unix: int = -1, old := OS.get_environment("QC_OLD_VMA_CFG") == "1") -> String:
	if not FileAccess.file_exists(path):
		return ""
	var cfg := parse(FileAccess.get_file_as_string(path))
	var age := (now_unix if now_unix >= 0 else int(Time.get_unix_time_from_system())) - int(FileAccess.get_modified_time(path))
	var d := differs(cfg, int(ProjectSettings.get_setting("rendering/rendering_device/vulkan/qc_vma_block_size_mb", 0)),
		bool(ProjectSettings.get_setting("rendering/rendering_device/vulkan/qc_vma_free_empty_blocks", false)))
	var expire := age > EXPIRE_S and not bool(cfg.get("keep", false)) and not old
	print("[mem] %s is %.1f days old and sets %s%s" % [path, age / 86400.0, d if not d.is_empty() else "what the project sets",
		": renamed to .expired, the next start runs the project's settings" if expire else (" (keep=1)" if cfg.get("keep", false) else "")])
	if not expire:
		return "kept"
	var dir := DirAccess.open(path.get_base_dir())
	if dir != null and dir.file_exists(path.get_file() + ".expired"):
		dir.remove(path.get_file() + ".expired")   # (an earlier expiry's copy)
	if dir == null or dir.rename(path.get_file(), path.get_file() + ".expired") != OK:
		push_warning("[mem] %s could not be renamed: remove it by hand" % path)
		return "kept"
	return "expired"
