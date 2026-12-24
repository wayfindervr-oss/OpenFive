extends RefCounted
## Memory round (10-31): the script entities a script has let go. SET_PED_AS_NO_LONGER_NEEDED and its kin marked the
## entity "not mission" and nothing ever removed it: every random event's peds and cars, every shop's or odd job's
## leftovers stayed in the world (and in ObjectDB: the 10-29 session's Main/ScriptHost +1.1k objects a minute). In
## the game the population owns such an entity from then on and removes it once it is out of the player's range and
## view (INFERRED: the public native notes describe a released entity as handed to the population; the ranges below
## are ours).
## tick() (ScriptHost, every CHECK_S): a released ped, vehicle or object beyond CULL_M of the player (vehicles
## VEHICLE_CULL_M), outside the camera's view, not the player's vehicle, not carrying the player, not attached to
## something kept, is deleted as DELETE_ENTITY would. Mission entities (never released) are left alone.

const CHECK_S := 2.0
const CULL_M := 150.0          ## peds and objects (INFERRED: past the ambient population's own spawn ring)
const VEHICLE_CULL_M := 250.0  ## vehicles (INFERRED: the game keeps cars to a longer range than peds)
const PER_TICK := 8            ## at most this many deleted per check (their frees spread over frames)

static var culled := 0         ## entities removed in the session (memory prints, tests)

static func tick(host: Node, delta: float, state: Dictionary) -> void:
	state["t"] = float(state.get("t", 0.0)) - delta
	if float(state["t"]) > 0.0:
		return
	state["t"] = CHECK_S
	var player: Node3D = host.get("player")
	if player == null or not is_instance_valid(player) or not player.is_inside_tree():
		return
	var at := player.global_position
	var cam: Camera3D = player.get_viewport().get_camera_3d() if player.get_viewport() != null else null
	var ph: int = host.call("player_handle")
	var pveh: int = host.call("ped_vehicle", ph)
	var n_del := 0
	for h in host.call("entity_handles"):
		if n_del >= PER_TICK:
			break
		if h == ph or h == pveh:
			continue
		var st: Dictionary = host.call("entity_state", h)
		if bool(st.get("mission", true)) or st.has("attached_to") or st.has("attach"):
			continue
		var n: Node3D = host.call("entity", h)
		if n == null or not n.is_inside_tree():
			continue
		var kind: String = host.call("entity_kind", h)
		var far := VEHICLE_CULL_M if kind == "vehicle" else CULL_M
		if n.global_position.distance_to(at) < far:
			continue
		if cam != null and XrView.in_frustum(cam, n.global_position):
			continue
		if kind == "vehicle" and int(host.call("ped_vehicle", ph)) == h:
			continue
		host.call("delete_entity", h)
		n_del += 1
	culled += n_del
