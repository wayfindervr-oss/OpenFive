class_name FrontendState
extends RefCounted
## Stability round 14 (the 10-21 playtest: "the sticks and buttons still drive the player while I navigate the menu
## tabs"): true while a full-screen frontend menu (GameUi's pause menu, the scripts' save menu) has the inputs. The
## game gives the pad to the frontend then: every gameplay reader (the rig's moves and turns, weapons, the car, the
## radio, the travel menu) checks gameplay_input_blocked() and ignores the sticks and buttons. (A class of its own,
## with no dependencies, so the audio and vehicle tools that load those readers do not pull in the UI.)

static var open := false
## the PC cheat console's text entry has the keyboard (CheatConsole, desktop): typing does not move the player
static var text_entry := false

## WASTED / BUSTED (the 11-07 playtest: "after getting wasted or busted they can still move and act"): the player's
## control is taken from the death until the respawn's fade in (DeathFlow), as the game's respawn controller does
static var death_lock := false

static func gameplay_input_blocked() -> bool:
	return open or text_entry or death_lock
