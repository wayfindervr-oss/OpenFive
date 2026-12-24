extends SceneTree
## Combat round 5: what hud_reticle.gfx's CONTENT holds at its sniper frames (WeaponScope.reticle's source).
##   Godot --headless --path . --script res://scripts/combat/tools/reticle_probe.gd

func _dump(o: GfxDisplayObject, ind: String) -> void:
	print("%s%s id %d vis %s depth %d" % [ind, o.name, o.char_id, o.visible, o.depth])
	if o is GfxSprite and ind.length() < 8:
		for c in (o as GfxSprite).children:
			_dump(c, ind + "  ")

func _init() -> void:
	var p := GfxPlayer.new()
	get_root().add_child(p)
	print("load ", p.load_movie("hud_reticle"))
	var content := p.root_clip().attach_movie("CONTENT", "content", 1, null)
	print("content ", content)
	if content == null:
		quit(1)
		return
	var ret: Variant = content.child_by_name("reticleMC")
	print("ret ", ret, " labels ", (ret as GfxSprite).labels if ret is GfxSprite else "-")
	if ret is GfxSprite:
		(ret as GfxSprite).goto_label("WEAPON_SNIPER", false)
	p.run_queue()
	_dump(content, "")
	quit(0)
