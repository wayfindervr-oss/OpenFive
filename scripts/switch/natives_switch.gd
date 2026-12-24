extends RefCounted
## The character switch round (FORMATS "Character switch round 10-27"): the natives the game's switch scripts
## (selector, player_controller_b) call that no earlier round bound.

## current-build hash -> what it is, INFERRED from player_controller_b's call sites (none is a ysc_pins pin)
## 0xF06CB8927A8EE0DE (hash) -> hash, 4 sites in the whole install (one in player_controller_b, func 0x97F96): the
## answer goes through a 38-case switch over item hashes (func 0x97FEA) to a slot of the character's 44-slot item table
## (g114963.f_2370.f_539.f_298[char]), whose stored item is then compared with the asked hash. An answer outside the 38
## gives slot -1, an out-of-range array access that ends player_controller_b's thread (as it would in the game), so
## the game's answer is always one of the 38. Trevor's timetable pickers ask it twice (items 453432689, 205991906:
## "is Trevor wearing that?", funcs 0x98553 / 0x97B35); unbound it answered 0 and every switch to Trevor ended
## player_controller_b. Answered with the first case: the item table is empty in a new game, so every case reads "not
## wearing it", as the game's answer does there (INFERRED; with a loaded save's wardrobe the pick could differ).
const ITEM_GROUP_HASH := "0xF06CB8927A8EE0DE"
const ITEM_GROUP_FIRST := 1993361168

static func install(vm, _host) -> void:
	vm.register(ITEM_GROUP_HASH, func(_v, _t, _a: Array) -> Variant: return ITEM_GROUP_FIRST)
