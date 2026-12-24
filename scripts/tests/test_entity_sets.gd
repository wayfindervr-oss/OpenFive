extends SceneTree
## Streamer entity-set index and toggling on a synthetic manifest (no game data).
## Run: Godot --headless --path . --script res://scripts/tests/test_entity_sets.gd

const Streamer := preload("res://scripts/world/streamer.gd")

func _init() -> void:
	var ok := true
	# joaat as the converter (gta5.hashes): csr_beforeMission = 0x1e387ff0
	ok = ok and Streamer.hash_name("csr_beforeMission") == 0x1e387ff0
	ok = ok and Streamer.hash_name("CSR_BEFOREMISSION") == 0x1e387ff0
	var box := [[0, 0, 0], [1, 1, 1]]
	var m := {
		"version": 3, "grids": {"0": 64.0}, "hd_variants": [0.0, 20.0, 60.0], "spawn": [0, 0, 0],
		"entity_sets": {"v_carshowroom:1e387ff0": true, "v_carshowroom:e0c83293": false, "~f4385d0d@-1920.65,-578.57,11.74": true},
		"units": {
			"s0c": {"tris": 1, "gpu_bytes": 1, "shadow": true, "aabb": box, "pages": []},
			"s0e0": {"tris": 1, "gpu_bytes": 1, "shadow": true, "aabb": box, "pages": []},
			"s0e1": {"tris": 1, "gpu_bytes": 1, "shadow": true, "aabb": box, "pages": []},
			"s0h0": {"tris": 1, "gpu_bytes": 1, "shadow": true, "aabb": box, "pages": []},
		},
		"pages": {},
		"cells": [{"id": 0, "level": 1, "parent": -1, "open": true, "aabb": box, "self": null, "children": [], "subs": [0], "timed": []}],
		"subs": [{"id": 0, "cell": 0, "aabb": box, "grid": [0, 0], "core": "s0c", "variants": [null, null, null], "timed": [],
			"sets": [["s0e0", "v_carshowroom:1e387ff0"], ["s0e1", "v_carshowroom:e0c83293"], ["s0h0", "~f4385d0d@-1920.65,-578.57,11.74"]], "collision": null}],
	}
	var s = Streamer.new()
	var d := Streamer.build_index(m, 0)
	s.man = d
	s.s_es_off = d["s_es_off"]; s.s_es_u = d["s_es_u"]; s.s_es_k = d["s_es_k"]; s.es_keys = d["es_keys"]
	for k in s.es_keys:
		s.es_active[k] = bool(d["entity_sets"].get(k, false))
	ok = ok and s.is_entity_set_active("v_carshowroom", "csr_beforeMission")
	ok = ok and not s.is_entity_set_active("v_carshowroom", "csr_inMission")
	ok = ok and s.set_entity_set("v_carshowroom", "csr_inMission", true)
	ok = ok and s.is_entity_set_active("v_carshowroom", 0xe0c83293)
	ok = ok and not s.set_entity_set("v_carshowroom", "no_such_set", true)
	# cutscene-hidden map entity (prop_cs_sm_27_gate = 0xf4385d0d): shown, hidden within radius, shown again
	var hk := "~f4385d0d@-1920.65,-578.57,11.74"
	ok = ok and bool(s.es_active.get(hk, false))
	ok = ok and s.hide_map_entity(0xf4385d0d, Vector3(-1920.6, -578.6, 11.7), 1.3, true) == 1 and not s.es_active[hk]
	ok = ok and s.hide_map_entity(0xf4385d0d, Vector3(-1900.0, -578.6, 11.7), 1.3, false) == 0 and not s.es_active[hk]
	ok = ok and s.hide_map_entity(0xf4385d0d, Vector3(-1920.6, -578.6, 11.7), 1.3, false) == 1 and s.es_active[hk]
	s.free()
	print("[test_entity_sets] ", "PASS" if ok else "FAIL")
	quit(0 if ok else 1)
