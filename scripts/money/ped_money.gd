extends RefCounted
## The cash a ped carries and drops when it dies (money round, 10-27).
##
## The game gives each ped an amount of money (GET_PED_MONEY / SET_PED_MONEY) and, when a ped whose personality has
## ShouldRewardMoneyOnDeath (pedpersonality.ymt, via peds.ymt: 70 of 96 personalities; not the animals, the prisoners
## or the Altruist cult) dies with money on it, leaves it beside the body as a PICKUP_MONEY_VARIABLE pickup
## (prop_cash_pile_01, glowing green) worth that amount. Here:
##  * an ambient ped's amount is drawn once, when first asked (a script's GET_PED_MONEY, or its death), uniformly in
##    AMBIENT_MONEY (INFERRED: the amount is the game's code, not data; to measure against the real game's drops);
##  * a script's ped carries what the script gave it (SET_PED_MONEY), else nothing (INFERRED: missions' enemies are
##    not seen dropping cash in the bar so far; to check);
##  * the drop is made at the body's place on the ground, DROP_OFFSET_M aside (INFERRED), and the ped's money is 0
##    afterwards (it is in the pickup).
## Every death goes through CombatDeath.kill (shots, melee, blasts, fire, struck by a car), which calls on_death.

const Data := preload("res://scripts/money/money_data.gd")
const Pickups := preload("res://scripts/money/pickups.gd")
const META := "qc_money"
## an ambient ped's money, $ (INFERRED)
const AMBIENT_MONEY := Vector2i(5, 40)
const DROP_OFFSET_M := 0.4
const DROP_TYPE := "PICKUP_MONEY_VARIABLE"

static var _rng: RandomNumberGenerator = null
static var disabled := false   ## (tests, tools) no drops
static var drops := 0   ## (tests, captures)

static func rng() -> RandomNumberGenerator:
	if _rng == null:
		_rng = RandomNumberGenerator.new()
		_rng.randomize()
	return _rng

static func _model_of(ped: Node) -> String:
	var m: Variant = ped.get("model")
	return str(m) if m != null else ""

static func is_script_ped(ped: Node) -> bool:
	return ped.has_meta("qc_on_kill") or ped.has_meta("qc_script_ped")

static func is_player(ped: Node) -> bool:
	var s: Variant = ped.get_script()
	return ped.name == "Player" or (s is Script and (s as Script).get_global_name() == &"Player")

## The money a ped carries (drawn for an ambient ped the first time).
static func money_of(ped: Node) -> int:
	if ped == null or not is_instance_valid(ped):
		return 0
	if ped.has_meta(META):
		return int(ped.get_meta(META))
	var m := 0
	if not is_script_ped(ped) and not is_player(ped) and not AmbientAnimals.of_ped(ped):
		var model := _model_of(ped)
		if model == "" or Data.rewards_money(model):
			m = rng().randi_range(AMBIENT_MONEY.x, AMBIENT_MONEY.y)
	ped.set_meta(META, m)
	return m

static func set_money(ped: Node, amount: int) -> void:
	if ped != null and is_instance_valid(ped):
		ped.set_meta(META, maxi(amount, 0))

## A ped died (CombatDeath.kill): its cash is left beside it. Returns the pickup handle (0: nothing dropped).
static func on_death(ped: Node3D) -> int:
	if disabled or ped == null or not is_instance_valid(ped) or not ped.is_inside_tree() or is_player(ped):
		return 0
	if AmbientAnimals.of_ped(ped):
		return 0
	var model := _model_of(ped)
	if model != "" and not Data.rewards_money(model):
		return 0
	var amount := money_of(ped)
	if amount <= 0:
		return 0
	var pk: Node = Pickups.of(ped.get_tree())
	if pk == null:
		return 0
	var side := ped.global_basis.x.normalized() * DROP_OFFSET_M * (1.0 if rng().randf() < 0.5 else -1.0)
	var h: int = pk.create(DROP_TYPE, ped.global_position + side, amount, false, true)
	if h != 0:
		ped.set_meta(META, 0)
		drops = int(drops) + 1
	return h
