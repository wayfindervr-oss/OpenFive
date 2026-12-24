class_name SaveUi
extends Node
## The saves' UI in a story session (one per ScriptHost, its child):
##  * the save menu the scripts open (savegame_bed: the safehouse bed, save_anywhere: the phone's Quick Save) with
##    SET_SAVE_MENU_ACTIVE, then poll GET_STATUS_OF_MANUAL_SAVE while it is 1: the game's FE_MENU_VERSION_SAVEGAME
##    menu (GfxPauseMenu version SAVEGAME: header "Save Game", tab SAVE, pause_menu_pages_save's slot list) on the
##    pause menu's panel (GameUi.open_save_menu). A slot chosen (and confirmed) is written (SaveRegistry
##    .finish_save_menu); Back cancels. Either way the status drops from 1 and the script carries on (the bed: its
##    wake-up, after the sleep's ADD_TO_CLOCK_TIME).
##  * the saving indicator (SavingHud: hud_saving.gfx bottom right) while an autosave or a manual save writes
##    (SaveRegistry.indicator_on), on its own flat screen (GfxScreen: a canvas layer, or the head-held panel in VR).
## Without a UI to show the menu on (headless runs, captures) the save is cancelled at once, as before.

const META := "save_ui"

var host: Node
var reg: SaveRegistry
var menu: GfxPauseMenu
var hud: SavingHud
var screen: GfxScreen
var saves := 0           # manual saves written through the menu
var menus := 0           # save menus opened
## tests: show the menu as a plain node when there is no GameUi (driven with menu.input)
static var bare_menu := false

static func attach(h: Node) -> SaveUi:
	if h.has_meta(META):
		return h.get_meta(META)
	var s := SaveUi.new()
	s.name = "SaveUi"
	s.host = h
	s.reg = SaveRegistry.of(h)
	h.set_meta(META, s)
	h.add_child.call_deferred(s)
	if s.reg != null:
		s.reg.save_menu_requested.connect(s._open_menu)
	return s

static func of(h: Node) -> SaveUi:
	return h.get_meta(META) if h != null and h.has_meta(META) else null

func _game_ui() -> Node:
	var p := host.get_parent() if host != null else null
	return p.get_node_or_null("GameUi") if p != null else null

# -- the save menu ----------------------------------------------------------------------------------------------------

func _open_menu(_ignore_vehicle: bool) -> void:
	var ui := _game_ui()
	if ui != null and ui.has_method("open_save_menu"):
		menu = ui.open_save_menu()
	elif bare_menu:
		menu = GfxPauseMenu.new()
		menu.version = GfxPauseMenu.SAVEGAME
		menu.name = "SaveMenu"
		add_child(menu)
	if menu == null:
		push_warning("[save] no save menu to show: the save is cancelled")
		reg.finish_save_menu("")
		return
	menus += 1
	if not menu.save_chosen.is_connected(_on_chosen):
		menu.save_chosen.connect(_on_chosen)
	print("[save] save menu open (%s)" % ("the pause menu panel" if ui != null else "bare"))

func _on_chosen(slot: String) -> void:
	var ok := reg.finish_save_menu(slot)
	if ok:
		saves += 1
	var ui := _game_ui()
	if ui != null and ui.has_method("close_save_menu"):
		ui.close_save_menu()
	elif menu != null and menu.get_parent() == self:
		menu.queue_free()
	menu = null

# -- the saving indicator ---------------------------------------------------------------------------------------------

func _process(_d: float) -> void:
	if reg == null:
		return
	var on := reg.indicator_on()
	if on and hud == null:
		_build_hud()
	if hud == null or on == hud.showing:
		return
	if on:
		hud.show_saving()
	else:
		hud.hide_saving()
	if screen != null:
		screen.refresh(on)

## The VR panel hangs on the rig, not under this node: it goes with the session.
func _exit_tree() -> void:
	if screen != null and screen.panel != null and is_instance_valid(screen.panel):
		screen.panel.queue_free()
	var ui := _game_ui()
	if menu != null and ui != null and ui.has_method("close_save_menu"):
		ui.close_save_menu()

func _build_hud() -> void:
	var vp := get_viewport()
	var vr := vp != null and vp.use_xr
	var ui := _game_ui()
	var rig: Node3D = ui.get("player") if ui != null else null
	screen = GfxScreen.make(self, vr, rig)
	screen.name = "SavingScreen"
	hud = SavingHud.new()
	hud.name = "SavingHud"
	screen.add_child(hud)
	screen.refresh(false)
