class_name PlayerHealth
extends Node
## The player's health (combat e2): the ped health convention the game's scripts use for the player (200 at full,
## dead below 100: the same rule as CombatHits' peds -- INFERRED for the player), armour taken first. The radar's
## health / armour bars (GfxRadar.health / armour, percent of the 100..200 range: minimap.gfx SET_PLAYER_HEALTH /
## SET_PLAYER_ARMOUR) follow every change, whoever makes it (a hit, the scripts' SET_ENTITY_HEALTH / SET_PED_ARMOUR
## through ScriptCombat, the respawn). Death ("WASTED", the respawn at a hospital) is DeathFlow's.
##
## Sprint energy (`stamina`, 0..100): sprinting drains it, anything else refills it; empty, the player cannot sprint
## until it is back over STAMINA_RESUME. The drain shrinks with the character's Stamina stat (SP<n>_STAMINA, 0..100:
## at 100 the sprint never tires, as the game's maxed stat). The rates are INFERRED (the game's sprint energy is code);
## GTA V's HUD shows no bar for it (minimap.gfx's bars are health, armour, the special ability and, under water, air).

signal died
signal changed(health: float, armour: float)
## a hit taken (the damage overlay, DamageOverlay): `from` the source's world position (Vector3.INF: not known)
signal hit(amount: float, from: Vector3)

const MAX := 200.0
const DEAD_BELOW := 100.0
## the PlayerHealth node's group (the UI bridge leaves the radar's bars to it)
const GROUP := &"qc_player_health"
## INFERRED: seconds of sprint from full at a 0 Stamina stat, and the refill rate (energy % per second)
const SPRINT_S_AT_STAT0 := 10.0
const STAMINA_REFILL := 20.0
const STAMINA_RESUME := 25.0

var health := MAX:
	set(v):
		health = v
		_radar()
var armour := 0.0:
	set(v):
		armour = v
		_radar()
var wanted: Wanted
## The scripts' SET_ENTITY_INVINCIBLE / the capture's invincible player: no damage taken.
var invincible := false
## DeathFlow runs WASTED and the respawn (it restores the health): no placeholder restore here, and no damage
## while dead.
var flow_handles := false
var dead := false
## sprint energy, percent
var stamina := 100.0
## the character's Stamina stat (0..100); ScriptHost's SP<n>_STAMINA when a story runs (stamina_stat_from)
var stamina_stat := 0.0
var exhausted := false

func _ready() -> void:
	add_to_group(GROUP)
	_radar()

func damage(amount: float, from := Vector3.INF) -> void:
	if invincible or dead:
		return
	if amount > 0.0:
		hit.emit(amount, from)
	var a := minf(armour, amount)
	armour -= a
	health -= amount - a
	changed.emit(health, armour)
	if health < DEAD_BELOW and flow_handles:
		dead = true
		died.emit()
		return
	if health < DEAD_BELOW:
		died.emit()
		health = MAX
		armour = 0.0
		if wanted != null:
			wanted.set_level(0)

## One frame of the sprint (Player): whether the player may sprint now (`wants`: the sprint input held while moving).
func sprint(delta: float, wants: bool) -> bool:
	if wants and not exhausted:
		var drain := (100.0 / SPRINT_S_AT_STAT0) * (1.0 - clampf(stamina_stat, 0.0, 100.0) / 100.0)
		stamina = maxf(stamina - drain * delta, 0.0)
		if stamina <= 0.0 and drain > 0.0:
			exhausted = true
	else:
		stamina = minf(stamina + STAMINA_REFILL * delta, 100.0)
		if exhausted and stamina >= STAMINA_RESUME:
			exhausted = false
	return wants and not exhausted

## The Stamina stat of the playing character from the scripts' stats (ScriptHost.stats: joaat key -> value), when there.
func stamina_stat_from(host: Object, character: String) -> void:
	if host == null or not ("stats" in host):
		return
	var sp: int = {"player_zero": 0, "player_one": 1, "player_two": 2}.get(character, 0)
	var key := YscVm.wrap32(YscVm.joaat("SP%d_STAMINA" % sp))
	var st: Dictionary = host.get("stats")
	if st.has(key) or st.has(key & 0xFFFFFFFF):
		stamina_stat = float(st.get(key, st.get(key & 0xFFFFFFFF, 0)))

var _radar_node: Node = null

## (also every half second: a radar made after this node gets the bars)
func _process(_d: float) -> void:
	if Engine.get_process_frames() % 36 == 0:
		_radar()

func _radar() -> void:
	if not is_inside_tree():
		return
	if _radar_node == null or not is_instance_valid(_radar_node):
		_radar_node = get_tree().get_first_node_in_group(GfxRadar.GROUP)
	if _radar_node != null:
		_radar_node.set("health", clampf((health - DEAD_BELOW) / (MAX - DEAD_BELOW) * 100.0, 0.0, 100.0))
		_radar_node.set("armour", clampf(armour, 0.0, 100.0))
