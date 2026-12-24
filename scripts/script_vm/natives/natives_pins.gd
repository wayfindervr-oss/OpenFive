extends RefCounted
## Natives this build's tables leave unnamed, pinned to a nativedb name from how the story scripts call them
## (converter/gta5/ysc_pins.py holds each pin's evidence; test_ysc_pins checks the two tables agree). Each hash
## binds to the host's implementation of that name (YscVm / YscVmNative.register_alias), so a pin needs no
## re-export of the scripts and no second implementation. Install last: an alias resolves by name when a
## script first calls the native.

const ALIASES := {
	"0xBE8776D2466E9EA6": "GET_ANIM_INITIAL_OFFSET_POSITION",
	"0x5ED9595F4AC7D134": "PLAY_ENTITY_ANIM",
	"0x6D75623C644D6F83": "SET_ENTITY_ANIM_CURRENT_TIME",
	"0x458AA1A01F53901E": "SET_ENTITY_ANIM_SPEED",
	"0x7A6103DCF5EE8CC3": "GET_ANIM_INITIAL_OFFSET_ROTATION",
	"0x81A27DBBC2296EB2": "GET_SYNCHRONIZED_SCENE_RATE",
	"0xBE291C733F237949": "SET_PED_PRELOAD_VARIATION_DATA",
	"0xEC129CEFDDA0A303": "SET_PED_PRELOAD_PROP_DATA",
	"0xB76612E72B637A6B": "HAS_PED_PRELOAD_VARIATION_DATA_FINISHED",
	"0x14491B5694114619": "HAS_PED_PRELOAD_PROP_DATA_FINISHED",
	"0x7991957B46F22F47": "REQUEST_VEHICLE_ASSET",
	"0x16CFE70936BA84C7": "HAS_VEHICLE_ASSET_LOADED",
	"0xCE41CD0179F8640B": "REMOVE_VEHICLE_ASSET",
	"0x70BCE9B2354D8E3D": "TASK_SCRIPTED_ANIMATION",
	"0x157F3D5A4AAB2C50": "GET_TIME_POSITION_IN_RECORDING",
	"0x3EE1A6D743332852": "IS_PLAYER_WANTED_LEVEL_GREATER",
	"0x1D2DAF2A41FFC4A0": "STOP_PLAYBACK_RECORDED_VEHICLE",
	"0xCFBD89D2F1F18961": "SET_AUDIO_FLAG",
	"0x1FC87F78B679BE3D": "IS_MISSION_COMPLETE_READY_FOR_UI",
	"0xE7B45027762DEFE7": "GET_PLAYER_WANTED_LEVEL",
	"0x6652E84A43F51B8B": "IS_PLAYER_BEING_ARRESTED",
	"0xF8A8852F99E201DD": "IS_VALID_INTERIOR",
	"0x63C8DCBEC1CF8225": "TASK_GO_STRAIGHT_TO_COORD",
	"0xE99B9AC112F55D16": "IS_ENTITY_UPRIGHT",
	"0x69D23632E4288DBD": "CREATE_CAM",
	"0x9B3A50426C952520": "START_CUTSCENE_AT_COORDS",
	"0x48FA483FE4F18CFE": "RELEASE_NAMED_SCRIPT_AUDIO_BANK",
	"0x54DA32C15F7A6ABA": "GET_CONVERTIBLE_ROOF_STATE",
	"0x232B023FE4D977E2": "LOWER_CONVERTIBLE_ROOF",
	"0xF8F35890F43ED2AE": "GET_INTERIOR_FROM_ENTITY",
	"0xAB74A6FE5E16479E": "GET_ROOM_KEY_FROM_ENTITY",
	"0x2D34ECA1A2A76C38": "GET_CAM_ANIM_CURRENT_PHASE",
	"0x3D634C7F6A6D4CA4": "GET_RENDERED_CHARACTER_HEIGHT",
	"0x8679173785B8D495": "GET_COORDS_AND_ROTATION_OF_CLOSEST_OBJECT_OF_TYPE",
	"0x546238515F929872": "GET_NUMBER_OF_FREE_STACKS_OF_THIS_SIZE",
	"0x89568FA9A6BC0B4A": "IS_PED_DEAD_OR_DYING",
	"0x2AEBE39F6BF7D6BC": "SET_VEHICLE_ENGINE_HEALTH",
	"0x4C7724D572378B05": "GET_VEHICLE_ENGINE_HEALTH",
	"0x0F7BCDD970AAA9B9": "CAN_REGISTER_MISSION_DOORS",
	"0xD3CE8D1E6564B011": "IS_THIS_MODEL_A_CAR",
	"0x78B050AFBA6D1517": "IS_THIS_MODEL_A_BIKE",
	"0xA341ACB237C23A75": "REGISTER_WORLD_POINT_SCRIPT_BRAIN",
	"0x173751E886F8E9AB": "IS_WORLD_POINT_WITHIN_BRAIN_ACTIVATION_RANGE",
	"0x71C1A46B17126AA4": "IS_OBJECT_WITHIN_BRAIN_ACTIVATION_RANGE",
	"0x23EB5FC236231892": "TASK_LEAVE_VEHICLE",
	"0xFFA2B456A81EA1EB": "DRAW_SPRITE",
	"0x25DD447A6EB3A86F": "END_TEXT_COMMAND_DISPLAY_TEXT",
	"0x32D86930C15E1159": "GET_TEXTURE_RESOLUTION",
	"0x21564F65F997D833": "GET_ACTUAL_SCREEN_RESOLUTION",
	"0x4AE9635532D92447": "GET_ASPECT_RATIO",
	"0x8450270DC5896D39": "SET_VEHICLE_MOD",
	"0xC87E4FAD00AEDD4B": "REMOVE_VEHICLE_MOD",
	"0xF5501FF9869DAC7C": "TOGGLE_VEHICLE_MOD",
	"0xB5AD06DDA85E2E8F": "SET_VEHICLE_MOD_KIT",
	"0xA1C03303EC67320B": "SET_VEHICLE_LIVERY",
	"0xD133EF7430EDCD09": "SET_VEHICLE_COLOURS",
	"0xB0E14182FAD64944": "DOES_PICKUP_EXIST",
	"0xDDFB0941A19702BE": "REMOVE_PICKUP",
	"0x1D56B24774D5E23C": "HAS_PICKUP_BEEN_COLLECTED",
	# -- missions round 19 -- (entity, vec3) -> vec3, held since round 17 (natives_pins.HELD; family1's boom catch broke
	# with it while ATTACH_ENTITY_TO_ENTITY, entity bones and GET_ENTITY_ROTATION were missing): the world point in the
	# entity's frame (ysc_pins has the evidence: franklin0's boxcar doors, re_cartheft's wheel bones)
	"0xAD8278DAEC2CC059": "GET_OFFSET_FROM_ENTITY_GIVEN_WORLD_COORDS",
	# -- release 0.1 (12-21) -- names the 10-07 table gave and the chain ran on, which a fresh conversion's table (12-07
	# re-derivation) leaves unnamed (ysc_pins has the evidence). Scripts exported with names bind by name and never reach
	# these; a fresh export binds them here without a re-export (franklin0's van_get_out attach, the player's weapon).
	# ATTACH_VEHICLE_TO_TRAILER / PRESENCE_EVENT_UPDATESTAT_INT (pinned too) have no host implementation either way
	"0x2DCB8CA1FE6895AB": "ATTACH_SYNCHRONIZED_SCENE_TO_ENTITY",
	"0x23B29877D0BE9547": "GET_CURRENT_PED_WEAPON",
	"0xAAA71DD7E9059338": "SET_BLOCKING_OF_NON_TEMPORARY_EVENTS",
	"0x49F8918E2DC5FFBC": "GET_PED_CONFIG_FLAG",
	"0x196704C916969409": "IS_AIM_CAM_ACTIVE",
	"0x6F21822F60DC0945": "IS_PED_SPRINTING",
	"0x4465D55576678706": "IS_DISABLED_CONTROL_PRESSED",
	"0x365DC1E8054AF31A": "GET_ENTITY_BONE_INDEX_BY_NAME",
	"0x0FD8B5F4BB15CD71": "TASK_STAND_STILL",
	"0xF8A78594664D23A6": "GET_ENTITY_MAX_HEALTH",
}

## HELD (missions round 17): identified and implemented by name, not bound by hash yet, because binding it changes a
## mission the harness passes; run_scripted_story.gd --held-pins=1 binds them (TEST ONLY) until the lead decides. Empty
## since missions round 19 (GET_OFFSET_FROM_ENTITY_GIVEN_WORLD_COORDS is an alias now).
const HELD := {
}

## INFERRED, not pins: bound by hash from their use, but the evidence does not single the name out.
const INFERRED := {
	# -- missions round 21: family2 --
	# (string) once, then () -> BOOL in family2's intro gate (0x4B0: static 1448 guards the first call, with
	# "family_2_Timelapse_srl"; 0x51A ANDed with HAS_ANIM_DICT_LOADED / HAS_MODEL_LOADED / GET_IS_WAYPOINT_RECORDING_LOADED);
	# cablecar 0x251DA / 0x251ED the same pair with a 6 s timer; 124 sites in 105 scripts, the property scripts'
	# "not IS_PLAYER_SWITCH_IN_PROGRESS and B()" before a release: PREFETCH_SRL(srl) and IS_SRL_LOADED (natives_world:
	# the prefetch is a no-op, loaded once the world has streamed). Unbound, family2 waited at its intro forever
	"0xADF8AA2F22A19163": "PREFETCH_SRL",
	"0xEBCB9138B2CABF20": "IS_SRL_LOADED",
	# (vehicle, -1, 0) -> BOOL: family2 0x29A7F on the bike it gives Jimmy (static 137[297]) right after IS_VEHICLE_DRIVEABLE
	# and "Jimmy not in it": when FALSE it clears his tasks and gives him the other bike; nativedb's
	# IS_VEHICLE_SEAT_FREE(vehicle, seatIndex, isTaskRunning) is the only 3-argument seat query with that shape
	# (natives_mission: GET_PED_IN_VEHICLE_SEAT's seat empty)
	"0xC39AE5D390581AD5": "IS_VEHICLE_SEAT_FREE",
	# (vehicle, recording static 291, script name static 289, 15.0, 786549) -> nothing: family2 0x27D9B on Jimmy's bike once
	# it is within 4 m of the cycle path's start, with the same recording / name pair GET_POSITION_OF_VEHICLE_RECORDING_AT_TIME
	# reads at 0x27DCC; a float speed and a driving-style mask (786549, the TASK_VEHICLE_DRIVE_TO_COORD style family) make
	# it START_PLAYBACK_RECORDED_VEHICLE_USING_AI(vehicle, recording, script, speed, drivingStyle), nativedb's only
	# 5-argument playback start (natives_mission: played as the recording)
	"0x3EF00C934572535B": "START_PLAYBACK_RECORDED_VEHICLE_USING_AI",
	# -- headset round 11-02: the taxi fare --
	# (x1, y1, z1, x2, y2, z2, 511, 0, 7) -> handle, 250 sites in 40 story scripts (taxi, bail bonds, hunting, re_*):
	# Taxi_Procedural 0x88BB starts it from 1 m ahead of the taxi's windscreen bone to the fare's head (offset (0, 0.25,
	# 0.9)), keeps the handle at struct +409, reads it with GET_SHAPE_TEST_RESULT (status 2 = ready, 0 = start again)
	# and has the fare hail the taxi only when nothing is hit (static 104 -> 2). nativedb has two 9-argument LOS probes
	# returning a shape-test handle: START_SHAPE_TEST_LOS_PROBE (pinned on 0x14C30F326F5883DA, MP and cheat_controller)
	# and START_EXPENSIVE_SYNCHRONOUS_SHAPE_TEST_LOS_PROBE; the host answers both the same way (a ray, ready at once).
	# Unbound (handle 0) the probe was restarted every frame and the fare never reacted to the taxi
	"0x120E577522852984": "START_EXPENSIVE_SYNCHRONOUS_SHAPE_TEST_LOS_PROBE",
	# (x, y, z, &float) -> BOOL, 4 sites, family2 only: 0x250AA loops on it for each jet ski's spawn point by the yacht
	# ((-2023.6, -1047.0, 0.69)) and stores the out into the point's z before CREATE_VEHICLE(seashark); 0x25BDC the same
	# for the yacht's position: GET_WATER_HEIGHT(x, y, z, float* height) (natives_core)
	"0xF85C2BE613AD7903": "GET_WATER_HEIGHT",
	# -- missions round 22: family2's canal chase --
	# (x, y, z, x1, y1, z1, x2, y2, z2, BOOL) -> float, the only 10-argument float-returning line query nativedb has
	# beside GET_CLOSEST_POINT_ON_LINE (-> Vector3, named in this build): family2 0x23E02 passes the player's or a
	# rider's position and two consecutive points of a route array (static 1340, 3 floats each), multiplies the result
	# by GET_TOTAL_DURATION_OF_VEHICLE_RECORDING / (points - 1) and adds the segment index x the same: a time along the
	# riders' route, compared rider against player (0x23716). Unbound it answered 0 for both, so nobody was ever ahead
	"0xA2DD309FA5FD1435": "GET_RATIO_OF_CLOSEST_POINT_ON_LINE",
	# (entity) -> BOOL, 459 sites in 66 scripts (re_* 102, taxi 42): family2 0x24818 records the time while a rider's
	# jet ski reads FALSE and, once it has read TRUE for over 1 s and IS_SPHERE_VISIBLE (pinned) is FALSE at both the
	# jet ski and its target, moves it (the out-of-sight catch-up); 0x233E4 loses a rider only past its range AND
	# while it reads TRUE; 0xFCC deletes the yacht's peds only when all of them read TRUE: IS_ENTITY_OCCLUDED
	"0xF6C26AE940C14749": "IS_ENTITY_OCCLUDED",
	# -- missions round 23: the clothes shop --
	# (ped, x, y, z, 135.0) -> BOOL: clothes_shop_sp 0x172B82, in the loop over the shop's browse locates (struct +187:
	# +1 the locate's point, +13 its angled area's two ends, +26 the width) right after GET_DISTANCE_BETWEEN_COORDS(player,
	# point) < 7 and IS_ENTITY_IN_ANGLED_AREA(player, area): PLAYER_PED_ID, the same point and a float angle; again at
	# 0x172A75 / 0x172D5B (the prompt dropped when it reads FALSE). nativedb's only (ped, vector, float) -> BOOL heading
	# test is IS_PED_HEADING_TOWARDS_POSITION(ped, x, y, z, p4) (natives_clothes). Unbound (0) the counter never offered
	# the browse menu (shops round 2: "none opened the menu")
	"0xA702E444F81F0A83": "IS_PED_HEADING_TOWARDS_POSITION",
	# (PLAYER_PED_ID, 0, 0, 0) -> Ped: clothes_shop_sp 0x11939B stores the result at the shop struct +620+2 (and g4520103),
	# then gives it the player's components (MP: GET / SET_PED_COMPONENT_VARIATION on it, 0x1193F6), puts it 30 m under
	# the browse point with SET_ENTITY_COORDS_NO_OFFSET / FREEZE_ENTITY_POSITION / SET_ENTITY_VISIBLE(0) and the browse
	# waits on DOES_ENTITY_EXIST of it (0x11932D): a ped made from the player's ped with three flags is nativedb's
	# CLONE_PED(ped, isNetwork, bScriptHostPed, copyHeadBlendFlag) (natives_clothes)
	"0xEA797D2F13BCD0AA": "CLONE_PED",
	# (ped) -> BOOL, 3,320 sites in 530 scripts, nearly always as "not A(ped) or not HAVE_ALL_STREAMING_REQUESTS_COMPLETED
	# (ped)" before a ped is shown (clothes_shop_sp 0x119525 on the clone above; the heists' crew peds, agency_heist1
	# 0x2F572; the MP character creators): the pair nativedb has for a ped's head blend and streaming is
	# HAS_PED_HEAD_BLEND_FINISHED(ped) (natives_clothes: true while the ped exists, its head loaded with it)
	"0x4CEC77F224BCD884": "HAS_PED_HEAD_BLEND_FINISHED",
	# -- missions round 20: ropes (natives_rope.gd) --
	# (x, y, z, rx, ry, rz, length, type, max, min, speed, b, b, b, f, b, ptr) -> int, 45 sites in 15 scripts: the only
	# 17-argument native nativedb has; family3 0x22796 stores it in static 3700 and passes 3700 straight to
	# ATTACH_ENTITIES_TO_ROPE (named in this build) with the deck and the truck: ADD_ROPE
	"0x0689621FADCB043F": "ADD_ROPE",
	# (&rope) -> BOOL, 106 sites: "if not A(&3700) then ADD_ROPE -> 3700" (family3 0x22756) and the guard before the rope's
	# detach / delete (0x22D40): DOES_ROPE_EXIST (nativedb's int* form)
	"0x3E2705A53B1D4A09": "DOES_ROPE_EXIST",
	# (&rope), 73 sites: family3 0x22D71 after both ends are detached, docks_prep1 / finale_heist2b on their ropes' statics:
	# DELETE_ROPE (int*)
	"0x51EC3CEC568ABB81": "DELETE_ROPE",
	# (rope, entity), 50 sites: family3 0x22D59 / 0x22D63 on the rope with the two entities ATTACH_ENTITIES_TO_ROPE joined
	# (the deck 3338, the truck 3218), right before the delete: DETACH_ROPE_FROM_ENTITY
	"0x6DE0DFF01BAFA2BC": "DETACH_ROPE_FROM_ENTITY",
	# (rope, string static 3059), 4 sites, each right after ADD_ROPE on the new rope (family3 0x227A3, 0x24761, 0x248B3,
	# 0x91F1B): LOAD_ROPE_DATA(rope, preset)
	"0x4244303B05A2EF30": "LOAD_ROPE_DATA",
	# () and () -> BOOL: family3 0x2275E calls the first, then ADD_ROPE only while the second answers TRUE; 23 / 36 sites;
	# () 36 sites, family3 0x22D75 right after DELETE_ROPE: ROPE_LOAD_TEXTURES, ROPE_ARE_TEXTURES_LOADED,
	# ROPE_UNLOAD_TEXTURES
	"0x162DAE7141F06640": "ROPE_LOAD_TEXTURES",
	"0xC54A9DA207D0D713": "ROPE_ARE_TEXTURES_LOADED",
	"0xEBB9FF9FD0CF4CB2": "ROPE_UNLOAD_TEXTURES",
	# (ped, int, 0), 17 sites in 5 story missions: family3 0x13C09 opens a sequence with it (ped 0, static 3808 = 0 / 250 /
	# 1250, the stagger 0x13E46 sets beside 3809 for the other ped) before TASK_FOLLOW_NAV_MESH_TO_COORD to the front door,
	# then waits for both peds not IS_PED_IN_ANY_VEHICLE (0x13CD9): TASK_LEAVE_ANY_VEHICLE(ped, delay, flags) (natives_waypoints;
	# TASK_LEAVE_VEHICLE is pinned on 0x23EB5FC236231892)
	"0x092B9247AF00F5CF": "TASK_LEAVE_ANY_VEHICLE",
	# -- missions round 20: rayfire map objects (natives_rayfire.gd) --
	# (x, y, z, radius, name) -> object, 319 sites in 256 scripts: family3 0x23C5A ((-1020.5, 663.41, 154.75), 50.0,
	# "des_stilthouse": the stilt house's composite is placed at (-1020.499, 663.41, 154.747)), nativedb's example
	# (des_tvsmash) in the same shape: GET_RAYFIRE_MAP_OBJECT
	"0xC8C12645F5A0E13B": "GET_RAYFIRE_MAP_OBJECT",
	# (object) -> BOOL guarding every use of that answer (380 sites): DOES_RAYFIRE_MAP_OBJECT_EXIST
	"0x502101046E18AD3F": "DOES_RAYFIRE_MAP_OBJECT_EXIST",
	# (object) -> int compared with 5, 7, 10, 12 (876 sites) and (object, int) with 4, 6, 9, 12, 13 (628 sites): family3's pull
	# sets 4 and waits for 5, sets 6 and reads 7: the state getter / setter, nativedb's "subtract 1" pair
	"0xEB4069FA281FFD9B": "GET_STATE_OF_RAYFIRE_MAP_OBJECT",
	"0xBF86159B8525B1AE": "SET_STATE_OF_RAYFIRE_MAP_OBJECT",
	# (object) -> float compared with 0.1475, 0.433, 0.875 while the state reads 7 (family3 0x23CF4, 0x23D6E, 0x23DE5):
	# GET_RAYFIRE_MAP_OBJECT_ANIM_PHASE
	"0xEAD3338566510A40": "GET_RAYFIRE_MAP_OBJECT_ANIM_PHASE",
	# -- missions round 19 (natives_attach.gd, entity_bones.gd) --
	# (entity) -> BOOL guarding 0x837D67618BF89034 on the same entity in 145 places ("if A(x) then B(x, 1, 1)"), 24 times on
	# an entity the script attached with ATTACH_ENTITY_TO_ENTITY; franklin0 0xF5F plays CHOP_GROWL_TO_SIT when Chop (static
	# 1176) is not it: IS_ENTITY_ATTACHED
	"0xA3736D76B0E93E93": "IS_ENTITY_ATTACHED",
	# (entity, BOOL, BOOL), 55 sites in 19 story missions on entities the script attached: family1 0x1ECA7 (Jimmy, 1, 1)
	# right before the drop scene, 0x21F58 / 0x220C7 the thrown box (static 3230) before it flies at Franklin; family3
	# 0x2087 after the attached check above: DETACH_ENTITY(entity, dynamic, collision)
	"0x837D67618BF89034": "DETACH_ENTITY",
	# (entity, bone index) -> vec3, 106 sites: the index from GET_ENTITY_BONE_INDEX_BY_NAME (wheel_lf, seat_pside_f,
	# engine, windscreen) or GET_PED_BONE_INDEX; the answer is a world point (CREATE_OBJECT there, fbi3 0x9B643;
	# TASK_LOOK_AT_COORD, jewelry_prep1a 0xEB86; IS_ENTITY_AT_COORD, minute2 0x30B41; PLAY_SOUND_FROM_COORD,
	# re_securityvan 0x2171; GET_OFFSET_FROM_ENTITY_GIVEN_WORLD_COORDS on the same vehicle, re_cartheft 0x41F):
	# GET_WORLD_POSITION_OF_ENTITY_BONE
	"0x75DF72FC74EED046": "GET_WORLD_POSITION_OF_ENTITY_BONE",
	# (ped) -> BOOL, 39 sites: franklin0 0x24FEA re-tasks Chop along "hood8" (TASK_FOLLOW_WAYPOINT_RECORDING from the closest
	# waypoint) when it is FALSE; 46 times it guards 0x3A4A0A988D382998(ped, 2.0 / 3.0, FALSE) on the same ped. Unbound
	# (0), Chop was re-tasked every frame (missions round 18): IS_WAYPOINT_PLAYBACK_GOING_ON_FOR_PED, and the guarded one
	# WAYPOINT_PLAYBACK_OVERRIDE_SPEED(ped, speed, p2) (both bound by name in natives_waypoints; neither name has a hash
	# in this build's tables). NOT BOUND (missions round 19): bound, franklin0 stalls in stage 3 (Chop never leads on to D after
	# the boxcar door; unbound it passes, frame 26438), so the host's route state does not answer the way the game's does yet:
	# "0xBD08B11F7404F5CD": "IS_WAYPOINT_PLAYBACK_GOING_ON_FOR_PED", "0x3A4A0A988D382998": "WAYPOINT_PLAYBACK_OVERRIDE_SPEED"
	# -- missions round 18 --
	# () -> BOOL: franklin0's let-out (0x25D2) calls START_PRELOADED_CONVERSATION (0x2CF7) when it answers TRUE, else asks
	# for a new conversation (FKN0_OPEN, 0x23EA4); dialogue_handler (0x35DB, 0x542B, 0x5565) clears its "preload pending"
	# flag g21890 when it and IS_MOBILE_PHONE_CALL_ONGOING are TRUE: GET_IS_PRELOADED_CONVERSATION_READY (bound by name).
	# Unbound, the let-out's conversation stayed preloaded and IS_SCRIPTED_CONVERSATION_ONGOING held D in the van
	"0x22258A5EB34183DC": "GET_IS_PRELOADED_CONVERSATION_READY",
	# -- missions round 17, the towing core (tonya1 0x277EC, natives_tow.gd) --
	# (tow truck, vehicle) -> BOOL, 28 sites in tonya1: the truck in static 2951 (a towtruck / towtruck2, checked by
	# GET_ENTITY_MODEL at 0x2793F) and the job's target car (static 2796[0].f_6), polled through the "hook the car" and
	# "tow it to the drop-off" states (0x2A74E, 0x2D075); launcher_Tonya 0xC662 asks it of the player's vehicle when that
	# is a towtruck2: IS_VEHICLE_ATTACHED_TO_TOW_TRUCK(towTruck, vehicle)'s shape
	"0x4A64AADF9B40D2AF": "IS_VEHICLE_ATTACHED_TO_TOW_TRUCK",
	# (tow truck) -> entity, tonya1 0x32F1D: DOES_ENTITY_EXIST / IS_ENTITY_A_VEHICLE on the answer, then "not the target
	# car" -> the wrong-car help: GET_ENTITY_ATTACHED_TO_TOW_TRUCK
	"0x314C37CF34534BCB": "GET_ENTITY_ATTACHED_TO_TOW_TRUCK",
	# (event name, 0) -> BOOL polled before a scored synchronized scene ("ARM_1_IG_1_LAMAR_DRIVES_OFF", armenian1
	# 0x44819; "PROLOGUE_BLAST_SECURITY_DOORS_MASTER", prologue1 0x8A4A3): PREPARE_SYNCHRONIZED_AUDIO_EVENT's shape,
	# but 0xA8327B614CA7628F is pinned as that native already (prologue1's PRO_IG_1), so one of the two is a variant
	"0xB3157976738FC0C0": "PREPARE_SYNCHRONIZED_AUDIO_EVENT",
	# (clip set name) -> BOOL / (clip set name): the names are movement clip sets ("move_m@bag" 112 sites, armenian3's
	# "clipset@missarmenian3@franklin_driving", whose stage 7 waits on the load); REQUEST_CLIP_SET / HAS_CLIP_SET_LOADED
	# or the ANIM_SET pair (same shapes, same kind of names). The host answers both pairs alike (loaded).
	"0x8175BC6D49412468": "HAS_CLIP_SET_LOADED",
	"0x73DEEAB0747FB17C": "REQUEST_CLIP_SET",
	# (string) and (string) -> BOOL, a request then a wait on it, always with the player's action-mode movement names
	# ("MICHAEL_ACTION", "FRANKLIN_ACTION", "TREVOR_ACTION": jewelry_heist stage 5's load loop 0xA057E, fbi1, fbi5a,
	# finale_heist2b, the fm_* controllers): REQUEST_ACTION_MODE_ASSET / HAS_ACTION_MODE_ASSET_LOADED (missions round 28)
	"0xEC6AB0F95905E8F0": "REQUEST_ACTION_MODE_ASSET",
	"0x2B3F2546A5C7ED4F": "HAS_ACTION_MODE_ASSET_LOADED",
	# (audio bank name, FALSE, -1) -> BOOL loaded (176 sites in 45 scripts: "TIME_LAPSE" 36, "SAFEHOUSE_MICHAEL_SIT_SOFA",
	# "SCRIPT\FBI_01_DMW_02", "VENDING_MACHINE"): REQUEST_SCRIPT_AUDIO_BANK's shape, which this build names on another
	# hash, so REQUEST_MISSION_AUDIO_BANK or REQUEST_AMBIENT_AUDIO_BANK; family1's time-lapse waits on it (0x97ECD)
	"0x91476A70AA1CB09A": "REQUEST_MISSION_AUDIO_BANK",
	# (ped, 0) -> BOOL, 223 scripts: prologue1's buddy move 0x88B57 re-tasks the crew member (aim, then
	# TASK_COMBAT_HATED_TARGETS_AROUND_PED) only while it answers FALSE, after moving his defensive sphere; 0x398 the same
	# for each cop. IS_PED_IN_COMBAT(ped, any target)'s shape; IS_PED_RAGDOLL-like queries take one argument
	"0x1B32E388988DD296": "IS_PED_IN_COMBAT",
	# (ped, FALSE) then (ped, TRUE), no result, 137 scripts: prologue1 0x88B3B / 0x7ED25 call it twice on a crew member
	# right before SET_PED_SPHERE_DEFENSIVE_AREA moves his area on: REMOVE_PED_DEFENSIVE_AREA(ped, toggle)'s shape
	"0x805B057FA4E28531": "REMOVE_PED_DEFENSIVE_AREA",
	# (vehicle, float), 207 scripts: carmod_shop's repair sets it to 1000.0 right after SET_VEHICLE_ENGINE_HEALTH
	# (0x11AF92), family1 0x93AA7 to 1250.0 beside the engine's 1250.0, 0x3FC0 to 0.0 beside the engine's 0.0: the petrol
	# tank (SET_VEHICLE_PETROL_TANK_HEALTH) or body health setter, the same shape
	"0xDF9DC0584881B7AF": "SET_VEHICLE_PETROL_TANK_HEALTH",
	# (vehicle) -> float: family1 0x3FB3 zeroes 0xDF9DC0584881B7AF's value while this answers > 0, as it does the engine's
	# with GET_VEHICLE_ENGINE_HEALTH just before (Michael's car kept dead away from LSC): its getter
	"0x31B58D7972181BFA": "GET_VEHICLE_PETROL_TANK_HEALTH",
	# (model) -> BOOL: the third class carmod_shop's vehicle check accepts beside cars and bikes (0x1B114E; LSC modifies
	# cars, bikes and quads), ORed with the bike test in cellphone_controller 0x5116's open-vehicle check
	"0x9910CD0D8626AA28": "IS_THIS_MODEL_A_QUADBIKE",
	# (model) -> BOOL: ORed with the bike and quad tests in the open-vehicle checks (cellphone_controller 0x5106,
	# carmod_shop 0x09029C) and refused by carmod_shop (0x092448 after the three accepted classes): pedal bikes
	"0x3801E353091A2E42": "IS_THIS_MODEL_A_BICYCLE",
	# (model) -> BOOL, 8334 sites: ORed with IS_THIS_MODEL_A_PLANE in the flight checks (flow_controller 0x036C50, armenian2
	# 0x03F64C, then a VTOL by name): the helicopter test
	"0xBA16CD57E37AC32A": "IS_THIS_MODEL_A_HELI",
	# (2, 51) -> BOOL, 6 sites: context_controller 0x235 reads it for INPUT_CONTEXT on the frontend pad and fires a
	# registered context prompt (the bed's "sleep") only when it AND IS_CONTROL_JUST_PRESSED(2, 51) are true: the gate on
	# the same control, IS_CONTROL_ENABLED's shape (the PAD queries left unnamed in this build)
	"0x9924343EC2EAE1E4": "IS_CONTROL_ENABLED",
	# (model) -> BOOL, 1572 sites: the first test on a vehicle's model after DOES_ENTITY_EXIST / IS_VEHICLE_DRIVEABLE in
	# carmod_shop's modifiable checks (0x1B1DFA, 0x172681: FALSE refuses the car, "This vehicle cannot be modified") and
	# before flow_controller 0x3A8E8's special-edition models (dominator2, buffalo3, gauntlet2): IS_MODEL_VALID's shape
	# (IS_MODEL_IN_CDIMAGE is named on another hash; IS_MODEL_A_VEHICLE would fit too: true for every car either way)
	"0xAD1840C2E6AF7D5E": "IS_MODEL_VALID",
	# (pad, action), no result, 25 sites in carmod_shop alone: a menu calls it every frame on its own frontend controls
	# (2: 201 accept, 202 back, 189 / 190 left / right, 241 / 242 scroll, 180 / 181; carmod_shop 0x1776C6) right before
	# DISABLE_CONTROL_ACTION shuts the rest off, cellphone_flashhand on the phone's (0: 173-175, 180, 181):
	# SET_INPUT_EXCLUSIVE(control, action)'s shape (nativedb PAD). Recorded only; the menus read their input either way
	"0x4CC1CF98851922CE": "SET_INPUT_EXCLUSIVE",
	# -- missions round 11, the shared core (natives at least 90% of the story missions reach) --
	# (dlc hash) -> BOOL, 4966 sites: every constant passed is a DLC pack's name hash (joaat "mpbusiness2", "mpheist",
	# "mpindependence", "mplowrider", "mpgunrunning", "mpchristmas2018", "mpsum2"...: 21 of the 30 constants are pack
	# names), the library's "is this pack's content in" checks: IS_DLC_PRESENT (the only DLC query of that shape)
	"0x087611B922B50F13": "IS_DLC_PRESENT",
	# (vehicle, 5.0) -> BOOL (dropped), 1418 sites: right after CREATE_VEHICLE or SET_ENTITY_COORDS / _HEADING on a
	# vehicle (family1 0x93A6A, 0x939; the saved-vehicle restore): SET_VEHICLE_ON_GROUND_PROPERLY(vehicle, p1)
	"0x1DE99C193C7EC64B": "SET_VEHICLE_ON_GROUND_PROPERLY",
	# (&vehicle), 6187 sites: the alternative to SET_VEHICLE_AS_NO_LONGER_NEEDED on the same array entry (family1 0x3ED9,
	# "if the mission ends cleanly, delete") and on statics family1 fills from CREATE_VEHICLE (71, 72, 3047) as its
	# cutscenes start: DELETE_VEHICLE (the pointer form; DELETE_PED / _OBJECT are named on other hashes)
	"0x8C1F7D7A31B2A38E": "DELETE_VEHICLE",
	# (entity) -> BOOL, 5725 sites: guards DELETE_PED / SET_VEHICLE_AS_NO_LONGER_NEEDED on a seat's occupant (family1
	# 0x2EEA, 0x94D87) and precedes SET_ENTITY_AS_MISSION_ENTITY when FALSE (carmod_shop 0x7760): IS_ENTITY_A_MISSION_ENTITY
	"0x110821AE6C63DD4F": "IS_ENTITY_A_MISSION_ENTITY",
	# (ped, prop anchor, 1) -> int, 1083 sites: read beside GET_PED_PROP_TEXTURE_INDEX on the same anchor and stored as
	# its drawable (the outfit save, family1 0x94A1; GET_HASH_NAME_FOR_PROP's drawable argument 0x5827E): GET_PED_PROP_INDEX
	"0xB204F40D393426B6": "GET_PED_PROP_INDEX",
	# (ped, component) -> int, 1202 sites: the third value read after GET_PED_DRAWABLE_ / _TEXTURE_VARIATION and handed to
	# SET_PED_COMPONENT_VARIATION's palette argument (family1 0x99FF, 0x2E899, 0x57970): GET_PED_PALETTE_VARIATION
	"0xDAF263B0E792EAEC": "GET_PED_PALETTE_VARIATION",
	# () -> BOOL, 851 sites: "a god text is up and no conversation runs -> CLEAR_PRINTS" (family1 0x42DF) and the
	# library's "is the objective text showing" helper (0x10D8F): IS_MESSAGE_BEING_DISPLAYED (bound by that name already)
	"0xFBA523E6F8ACE541": "IS_MESSAGE_BEING_DISPLAYED",
	# (float, float, 3), 1246 sites: (4.0, 9.0, 3), (3.0, 2.0, 3), (3.5, 2.0, 3) at a mission's set pieces, no result, next to
	# nothing it could configure: REPLAY_RECORD_BACK_FOR_TIME(seconds before, seconds after, flags) (the replay editor)
	"0xA62957B100C8DE6D": "REPLAY_RECORD_BACK_FOR_TIME",
	# (player, BOOL), 536 sites: between SET_ALL_RANDOM_PEDS_FLEE and SET_POLICE_IGNORE_PLAYER with the same toggle, on and
	# off as a cutscene starts and ends (family1 0x2892, 0x2914): SET_EVERYONE_IGNORE_PLAYER
	"0xAC50C24F47D00104": "SET_EVERYONE_IGNORE_PLAYER",
	# (model) -> BOOL, 504 sites: ORed with the plane, heli (inferred) and one more class test in the vehicle-class
	# refusals (family1 0x9A69F, vehicle_gen_controller 0x1C82) and "not a heli and not this" in the garage checks
	# (vehicle_gen_controller 0x2B728): IS_THIS_MODEL_A_BOAT (bound by name on the vehicle index's type)
	"0xEA4F815FDC353FEF": "IS_THIS_MODEL_A_BOAT",
	# -- the vehicle-setup reader every mission links (family1 0x8A21: one struct per vehicle, saved and restored) --
	# (vehicle) -> string copied into the struct's 16-character text label (f_1) and compared with a saved plate by
	# ARE_STRINGS_EQUAL (0x9A550): GET_VEHICLE_NUMBER_PLATE_TEXT; (vehicle) -> int stored at f_0 right after it: the
	# plate's style, GET_VEHICLE_NUMBER_PLATE_TEXT_INDEX
	"0xCA7159F2C5FF745A": "GET_VEHICLE_NUMBER_PLATE_TEXT",
	"0x4F06416A18248EA0": "GET_VEHICLE_NUMBER_PLATE_TEXT_INDEX",
	# (vehicle, &f_5, &f_6) and (vehicle, &f_7, &f_8): two colour pairs read first (family1 also reads the car's into
	# statics 5922 / 5923 before suppressing its model, 0x9151D): GET_VEHICLE_COLOURS, GET_VEHICLE_EXTRA_COLOURS
	"0xFF4B16F297D9CB3E": "GET_VEHICLE_COLOURS",
	"0x741D9B0685E67684": "GET_VEHICLE_EXTRA_COLOURS",
	# (vehicle, &r, &g, &b) into f_62..64, the RGB triple next to the window tint: GET_VEHICLE_TYRE_SMOKE_COLOR
	"0x9D35AABAEE206518": "GET_VEHICLE_TYRE_SMOKE_COLOR",
	# (vehicle) -> int f_65, reset to 0 when it reads -1 for a model without tints (0x8B1F): GET_VEHICLE_WINDOW_TINT
	"0xDA63CE76F9AAB439": "GET_VEHICLE_WINDOW_TINT",
	# (vehicle, 1..12) -> BOOL into a bit each: the twelve vehicle extras, IS_VEHICLE_EXTRA_TURNED_ON
	"0x5318DF85BEB6B95F": "IS_VEHICLE_EXTRA_TURNED_ON",
	# (vehicle, 2 / 3 / 0 / 1) -> BOOL into bits 28-31: the four neon sides, GET_VEHICLE_NEON_ENABLED
	"0xF1B79038130E3C08": "GET_VEHICLE_NEON_ENABLED",
	# (vehicle, FALSE) -> BOOL, then GET_CONVERTIBLE_ROOF_STATE into f_68 when TRUE (and LOWER / RAISE on restore,
	# 0x93FB5): IS_VEHICLE_A_CONVERTIBLE
	"0x7943BD10E2A03FAC": "IS_VEHICLE_A_CONVERTIBLE",
	# (vehicle) -> int switched on 0..5 under IS_THIS_MODEL_A_PLANE (deployed / closing / opening / retracted ... bits 22-23):
	# GET_LANDING_GEAR_STATE
	"0x68F7F7C5DF6717F8": "GET_LANDING_GEAR_STATE",
	# (vehicle) -> int, "0 -> no mods to read" at the top of the mods reader (0x8D94) and "> 0 and a toggle slot (17-22)"
	# (0x21172): GET_NUM_MOD_KITS
	"0x90E3EAFF8AAA1A42": "GET_NUM_MOD_KITS",
	# (vehicle, 23 / 24) -> int stored beside GET_VEHICLE_MOD for the front and back wheel slots: the custom tyres,
	# GET_VEHICLE_MOD_VARIATION
	"0xEFDD8C5443F6C9E4": "GET_VEHICLE_MOD_VARIATION",
	# (vehicle) -> int switched on 255, 0..13 right after IS_TOGGLE_MOD_ON(vehicle, 22) (xenon headlights):
	# GET_VEHICLE_XENON_LIGHT_COLOR_INDEX (255 = the default colour)
	"0xD6BA8C57BDF9DEB9": "GET_VEHICLE_XENON_LIGHT_COLOR_INDEX",
	# () -> int, the bound of a loop calling 0x92EAC7DBD5D1D750(i, &struct) -> BOOL and then IS_CONTENT_ITEM_LOCKED on
	# the struct's lock hash when its model (f_1) is the one asked about (family1 0x9A8D8): GET_NUM_DLC_VEHICLES and
	# GET_DLC_VEHICLE_DATA (the DLC vehicle list; none with no DLC present)
	"0x62B04373BFAD9B85": "GET_NUM_DLC_VEHICLES",
	"0x92EAC7DBD5D1D750": "GET_DLC_VEHICLE_DATA",
	# money round 10-27: the hold-up checks of shoprobberies 0x578..0x5D1 (and re_atmrobbery / re_securityvan /
	# re_shoprobbery's): armed (GET_CURRENT_PED_WEAPON not unarmed) and ((P(player) and IS_PED_FACING_PED(clerk, 45) and
	# IS_ENTITY_AT_ENTITY 5 x 5 x 2) or Q(player, clerk) or R(player, clerk)) -> the store is held up (static 593).
	# P (player) -> BOOL is the free aim; Q and R (player, entity) -> BOOL the aim at the clerk: nativedb's
	# IS_PLAYER_FREE_AIMING_AT_ENTITY / IS_PLAYER_TARGETTING_ENTITY (which is which is not singled out: the host answers
	# both alike, natives_aim)
	"0x1C751EF63BF4D501": "IS_PLAYER_FREE_AIMING",
	"0xE5D813FA6F741B01": "IS_PLAYER_FREE_AIMING_AT_ENTITY",
	"0x41754DC6001F6313": "IS_PLAYER_TARGETTING_ENTITY",
	# (ped, flags 2 / 4 / 6 / 7) -> BOOL ahead of every hold-up and aim check (shoprobberies 0xC5BC (player, 7) before
	# the aim at the clerk; re_securityvan's guards (ped, 4 / 6) 13 sites): IS_PED_ARMED's (Ped, int typeFlags)
	"0x11552FA9DCB8E126": "IS_PED_ARMED",
	# (joaat PICKUP_PORTABLE_CRATE_UNFIXED, x, y, z, 0, model) -> Object stored as the cash bag the clerk's scene plays
	# (shoprobberies 0x1039C: static 85.f_28, then PLAY_SYNCHRONIZED_ENTITY_ANIM on it and CREATE_PICKUP of the money
	# at its coordinates): CREATE_PORTABLE_PICKUP's (pickup hash, x, y, z, place on ground, model) -> Object
	"0x29F49A5884D2FD3C": "CREATE_PORTABLE_PICKUP",
	# (bag, FALSE, FALSE) as the clerk's scene puts the bag down (shoprobberies 0xE945 / 0xE960, states 3 / 4), before
	# the wait for the bag on the player: PREVENT_COLLECTION_OF_PORTABLE_PICKUP's (Object, BOOL, BOOL)
	"0x26909BE8B0CCD35B": "PREVENT_COLLECTION_OF_PORTABLE_PICKUP",
	# (entity, BOOL, FALSE), 105 sites in 6 story scripts checked (prologue1 21, family1 29, armenian1 17, franklin0 16,
	# family3 10, shoprobberies 12): on PLAYER_PED_ID and script peds as much as on objects ((PLAYER_PED_ID, 1, 0) family3
	# 0xAC5F; (ped 3160, 1, 0) after IS_PED_INJURED, 0x27C08; the deck object 3338 (0, 0)), toggled on and off on the same
	# statics (prologue1 1190 / 1191 / 1194, family1 3047 / 3048): SET_ENTITY_VISIBLE(entity, toggle, p2) (bound by name,
	# natives_world). Missions round 20: was PREVENT_COLLECTION_OF_PORTABLE_PICKUP (money round 10-27), a pickup query
	# called on peds and the player does not fit
	"0x4285E11B28063EE0": "SET_ENTITY_VISIBLE",
	# (bag, PLAYER_PED_ID) -> BOOL polled until the take is paid (shoprobberies 0xE972, then 0xD5F4 the cash library;
	# 0xEA2E at the exit): IS_ENTITY_ATTACHED_TO_ENTITY's (Entity, Entity) -> BOOL
	"0x21478251925DBFD7": "IS_ENTITY_ATTACHED_TO_ENTITY",
	# (the event's point x, y, z, 2.5) -> BOOL gating re_atmrobbery's start (0x291, with the player within 120 m of the
	# mugger), polled every frame by the random events: CAM::IS_SPHERE_VISIBLE's (x, y, z, radius) -> BOOL
	"0x7B780C491DEC834E": "IS_SPHERE_VISIBLE",
	# () -> BOOL in all 33 re_* scripts and main: false to launch a random event (re_atmrobbery 0xD28F, beside
	# GET_MISSION_FLAG), true while the event is the running one (0xCC26): GET_RANDOM_EVENT_FLAG (natives_money)
	"0x9FA91AA1AC724CD0": "GET_RANDOM_EVENT_FLAG",
	# -- money round 2 (10-27) --
	# (script name), main's ambient loop (0xC0978 launcher_golf, 0xC09A5 launcher_Hunting_Ambient): called when
	# GET_NUMBER_OF_THREADS_RUNNING_THE_SCRIPT_WITH_THIS_HASH(script) == 0 and the player is within 209 m of the
	# script's world point (ambient.ipl / ambient_leeds.ipl): the brain is let start again without the player leaving
	# its range first, nativedb BRAIN::REACTIVATE_NAMED_WORLD_BRAINS_WAITING_TILL_OUT_OF_RANGE(scriptName) (script_brains)
	"0x8C0CA18CAAE89A2D": "REACTIVATE_NAMED_WORLD_BRAINS_WAITING_TILL_OUT_OF_RANGE",
	# (PLAYER_ID) -> BOOL: launcher_Hunting_Ambient 0x526 clears its "can trigger" local when FALSE, right after
	# CAN_PLAYER_START_MISSION; taxi_procedural 0xEB5 (GET_PLAYER_INDEX) returns at once when FALSE. IS_PLAYER_CONTROL_ON
	# and IS_PLAYER_READY_FOR_CUTSCENE are named on other hashes: nativedb's IS_PLAYER_SCRIPT_CONTROL_ON(player)
	# (natives_odd_jobs: the host's player control)
	"0x206A708429803A39": "IS_PLAYER_SCRIPT_CONTROL_ON",
	# -- missions round 24 --
	# (blip) -> 3 floats: vehicle_gen_controller 0x8EF / 0x940 pass the blip it keeps in g79127.f_583 and compare the
	# vector with the point it blipped (f_584 / f_587, the player's last vehicle) within 0.5 m (0x104A); when they differ
	# it removes the blip (0xA3C) and adds it again at the point (0xC04 / 0xC58). A blip handle in, a position out: nativedb's
	# GET_BLIP_COORDS(blip) (natives_ui: the point the blip was added or moved to, an entity blip's entity). Unbound it read
	# (0, 0, 0) and the blip by Michael's house was re-made every frame (missions round 23's "blip leak")
	"0x3CF9D442F2C902BD": "GET_BLIP_COORDS",
	# -- missions round 25 --
	# (door hash) -> int: lester1 calls it 15 times, always on a door-system hash it registered (ADD_DOOR_TO_SYSTEM) and
	# compared with 1: 0x19288 / 0x192F7 "!= 1 -> DOOR_SYSTEM_SET_DOOR_STATE(door, 1 ...)" (lock the Lifeinvader office's
	# doors behind the player), 0x19366-0x19401 "== 1 and |DOOR_SYSTEM_GET_OPEN_RATIO| <= 0.1" for all four (locked and
	# shut: then the office's peds are deleted and static 588 cleared, 0x195B3). A door hash in, the state the scripts set
	# with DOOR_SYSTEM_SET_DOOR_STATE out: the door system's state getter, nativedb DOOR_SYSTEM_GET_DOOR_STATE /
	# _PENDING_STATE (the host applies a state at once, so the two agree). No other hash of the build's tables is named
	# either. Unbound it read 0: 588 stayed 1, lester1's per-frame 0x9ACBD disabled the phone (g21649.f_1 = 1) every frame
	# on the sofa, and the detonator call could never be made
	"0x117BCCA03F7A311A": "DOOR_SYSTEM_GET_DOOR_STATE",
	# -- missions round 26: jewelry_setup1's trigger --
	# (entity) -> BOOL, 240 sites / 31 scripts, always on an entity right before an anim or synchronized scene is put on
	# it: prologue1 0x874 before IS_ENTITY_PLAYING_ANIM, armenian3 0x7CDBF ANDed with the scene phase before a new
	# CREATE_SYNCHRONIZED_SCENE, mission_triggerer_A 0x78288 on the factory door (GET_CLOSEST_OBJECT_OF_TYPE 551491569)
	# before Lester's lead-in scene. nativedb's 1-argument entity queries of that use: DOES_ENTITY_HAVE_DRAWABLE (chosen)
	# or DOES_ENTITY_HAVE_SKELETON; the host answers both alike (an entity it holds is whole). Unbound it read 0 and
	# jewelry_setup1's lead-in (static 1505 / 1500, the trigger's conversation) never started: the mission never launched
	"0xF98CC1C0E657B6CB": "DOES_ENTITY_HAVE_DRAWABLE",
	# (x, y, z, radius, model, scene, anim, dict, blend in, blend out, flags, mover blend) -> BOOL (27 sites / 11 scripts,
	# with STOP_SYNCHRONIZED_MAP_ENTITY_ANIM on the same point / model): nativedb's only 12-argument synchronized-scene
	# call on a map entity, PLAY_SYNCHRONIZED_MAP_ENTITY_ANIM (natives_world: answered as started)
	"0xB75A7F8E568F3BE6": "PLAY_SYNCHRONIZED_MAP_ENTITY_ANIM",
	# (2, control) -> FLOAT, 654 sites / 55 scripts on the stick axes (218-221 SCRIPT_LEFT / RIGHT_AXIS_X / Y, 239 / 240
	# the cursor, 327 / 328), always "* 127.0, FLOOR" into a stick value (the shared stick reader, jewelry_setup1 0x798F1:
	# the glasses camera's look): the unbound normal of a control, GET_CONTROL_UNBOUND_NORMAL; then, for a control the
	# 384-site (2, control) -> BOOL 0x5CCBA474776568B7 does not report (left unbound: 0), the same read through
	# 0xC3B77DE416935168 -> GET_DISABLED_CONTROL_UNBOUND_NORMAL (the reader's "disabled controls too" path). Both read
	# ScriptControls' axes (natives_mission). Unbound, every script stick read 0 and the glasses camera never turned
	"0x4AAE7492E7D81A57": "GET_CONTROL_UNBOUND_NORMAL",
	"0xC3B77DE416935168": "GET_DISABLED_CONTROL_UNBOUND_NORMAL",
	# -- missions round 27: jewelry_setup1's glasses camera --
	# Four unnamed natives always found together (the same 28-29 scripts: jewelry_setup1, carsteal3 and the fm_content_*
	# scoping missions): () -> INT (39 sites), (INT, x, y, z, r) -> void (80), (INT) -> BOOL (48), (INT) -> void (60).
	# jewelry_setup1 0x7F792 makes one per invisible glasses target, gives it the target's point and 0.1 m, reads it with
	# IS_ENTITY_ON_SCREEN / IS_SPHERE_VISIBLE when a photo is taken (0x7E31D) and frees it at the stage's end (0x7D21F).
	# nativedb's only family of that shape: GRAPHICS' tracked points (natives_mission)
	"0x5008F9D1AD061D8C": "CREATE_TRACKED_POINT",
	"0x9C0020A372AF7F16": "SET_TRACKED_POINT_INFO",
	"0x8018AA59F97FA9E3": "IS_TRACKED_POINT_VISIBLE",
	"0x4FD2A45FD634CE58": "DESTROY_TRACKED_POINT",
	# -- missions round 28: the jewel preps --
	# (x, y, z, radius, BOOL) -> BOOL, 16 sites (mission_triggerer_A / _D, taxi_procedural): jewelry_prep1a's trigger
	# ANDs it over its scene's points before it builds the Bugstars depot (0x77C94: (155.74, -3098.89, 4.93), (159.80,
	# -3085.96, 5.0), (159.06, -3085.0, 5.01), 0.5 m, and by the hour (203.68, -3132.46) / (162.67, -3115.61), 1 m) and the
	# mission itself puts its guards on scenario points at the same places (DOES_SCENARIO_OF_TYPE_EXIST_IN_AREA
	# WORLD_HUMAN_SMOKING at (203.68, -3132.46)); the population data has scenario points at each of the first four
	# (WORLD_HUMAN_STAND_MOBILE, SMOKING x2, SMOKING): nativedb's (x, y, z, radius, mustBeFree) -> BOOL
	# DOES_SCENARIO_EXIST_IN_AREA. Unbound (0) the depot's scene was never made and prep1a never launched
	"0x81E5E9AE1379B068": "DOES_SCENARIO_EXIST_IN_AREA",
	# (vehicle) -> BOOL, 24 sites in 10 scripts (taxi_procedural before the fare gets in or out, carmod_shop on the player's
	# car before the menu, family3, michael2, The Jewel Store Job 0xA4907: the crew's car at Little Portola before its
	# riders get out with TASK_LEAVE_VEHICLE): nativedb's (vehicle) -> BOOL VEHICLE::IS_VEHICLE_STOPPED (natives_world)
	"0x1CE980E99A2A6FB6": "IS_VEHICLE_STOPPED",
	# () -> INT, 159 sites in 157 scripts (the shared weapon-select library and The Jewel Store Job 0xA16B1 / 0xA16D5:
	# compared with WEAPON_BZGAS and another weapon hash while HUD component 19, the weapon wheel, is up): nativedb's only
	# () -> Hash wheel query, HUD_GET_WEAPON_WHEEL_CURRENTLY_HIGHLIGHTED (natives_mission)
	"0xAE146ED24909CAF4": "HUD_GET_WEAPON_WHEEL_CURRENTLY_HIGHLIGHTED",
	# (vehicle, 2000, 786469: a driving-style mask, FALSE) right after START_PLAYBACK_RECORDED_VEHICLE and a 0.1 playback
	# speed ramped back up (jewelry_heist 0x94E16, the fallen crew bike; extreme1, family2, fanatic3): nativedb's only
	# (Vehicle, int time, int drivingStyle, BOOL) playback native
	"0xD9CBCF1C9EAC9D15": "SET_PLAYBACK_TO_USE_AI_TRY_TO_REVERT_BACK_LATER",
	# missions round 28, the spline cams (the same 19 heist / exile / fbi scripts' shot library; jewelry_heist 0x8AAC3 builds
	# one on cam 60 after CREATE_CAMERA): (cam, cam2, length ms, flags) after a node cam is made (lengths 1000 / 500 /
	# 300), (cam, length ms, p2) the gameplay-frame nodes (0 and 1000); (cam) -> float compared with 1.0 (225 sites in 55
	# scripts), (cam) -> int counted up with IADD 1 / ILT, (cam) -> float compared with 1.0 per node
	# (weapon hash) -> Hash, 288 sites in 66 scripts, always followed by REQUEST_MODEL / HAS_MODEL_LOADED of the result
	# (chinese1 0x... with WEAPON_CARBINERIFLE before the lab's cutscene): GET_WEAPONTYPE_MODEL (missions round 29, INFERRED)
	"0xA0A2925EDC6DDA6D": "GET_WEAPONTYPE_MODEL",
	# (ped, x, y, z, -1, FALSE, 0.0, ...11 args) before IS_PED_IN_COVER of the same ped (chinese1 0x86xxx: Chef in the
	# lab; 277 sites in 34 scripts): nativedb's only 11-argument cover task, TASK_PUT_PED_DIRECTLY_INTO_COVER (round 29)
	"0x994B4C04761C0AA0": "TASK_PUT_PED_DIRECTLY_INTO_COVER",
	# (ped, weapon hash, component hash) -> bool, 106 sites in gunclub_shop (its owned-component ticks) and trevor2's
	# Ammu-Nation stage (PLAYER_PED_ID, WEAPON_SNIPERRIFLE, the advanced scope / the suppressor; the stage goes on once
	# both are true): HAS_PED_GOT_WEAPON_COMPONENT (missions round 29, INFERRED)
	"0x5EDED4B3E1A48E68": "HAS_PED_GOT_WEAPON_COMPONENT",
	# (string) and (string) -> bool on "move_ped_crouched" / "move_ped_crouched_strafing" (movement clip sets), ANDed
	# with HAS_ANIM_DICT_LOADED before trevor2's Ron gets out of his car at the airfield (5 sites, trevor2 and
	# jewelry_heist): the anim-set pair, REQUEST_ANIM_SET / HAS_ANIM_SET_LOADED (missions round 29, INFERRED)
	# (hour, minute, second), 6 sites, all in mission_triggerer_b: the time-lapse that takes the clock to a mission's
	# hours (the mission table's f_13 / f_14, then 0, 0), beside the TIME_LAPSE audio bank and the spline camera, and
	# the faded-screen skip to them: ADVANCE_CLOCK_TIME_TO (missions round 30, INFERRED; only triggerer threads move
	# the clock with it, natives_world)
	"0xCBE10A13619B9FAA": "ADVANCE_CLOCK_TIME_TO",
	# (vehicle) -> BOOL, one site (trevor2 0xABEC7): a plane's "still fit" test beside IS_VEHICLE_DRIVEABLE and the stuck
	# timers, false fails the mission with SJC_F_CARGO ("The plane was badly damaged"): ARE_PLANE_PROPELLERS_INTACT
	# (missions round 30, INFERRED; nativedb's one-argument plane-damage BOOL that is true when healthy)
	"0x7C1AFBB397B1066E": "ARE_PLANE_PROPELLERS_INTACT",
	# (vehicle) -> BOOL, 6 sites in trevor2, on the planes only (4432[1] / [2]); false fails with SJC_F_CUBALA ("The plane's
	# landing gear was badly damaged", fail 18 at 0xAB8BC); false also has the script restore the plane's health (0x2736):
	# IS_PLANE_LANDING_GEAR_INTACT (missions round 30, INFERRED)
	"0x61F41693A4648B46": "IS_PLANE_LANDING_GEAR_INTACT",
	# (x, y, z, radius) -> int compared "> 0", 4 sites: chinese2 0x178EB / 0x17919 on its petrol trail's points (static
	# 461, radius 0.6) once they are poured: the lit point nearest the house's end picks the explosion's variant (0x1767D:
	# lit within the first 18 points -> "shoot the gasoline", static 2665 = 3) and point 17 must burn (goal 38) before
	# the house goes up; mission_triggerer_b 0x92B60 on two points at Trevor's trailer (radius 2.06) before Nervous Ron's
	# lead-in. A count of fires within range: GET_NUMBER_OF_FIRES_IN_RANGE (missions round 31, INFERRED; natives_fire.
	# First read as a petrol decal test: decals answering it lit the "molotov" variant before any fire, 2665 = 1)
	"0xE8D2BD34CCB74431": "GET_NUMBER_OF_FIRES_IN_RANGE",
	# (ped) -> BOOL, 72 scripts (the race meet's "player shooting near the racers", chinese2's pour with the can, the
	# shops' reactions): IS_PED_SHOOTING (named in FORMATS since the money round; bound in missions round 31, natives_fire)
	"0x65F146FF416F109F": "IS_PED_SHOOTING",
	# (ped, 1) -> entity, 2 sites: chinese2 0x105A5 (DOES_ENTITY_EXIST on it, then its Gun_Nuzzle bone's world point for
	# the jerry can's pour) and jewelry_heist 0x9AA8A (a particle effect started on it): the weapon object in the hand,
	# GET_CURRENT_PED_WEAPON_ENTITY_INDEX (missions round 31, INFERRED; natives_fire)
	"0x484426882F80CACE": "GET_CURRENT_PED_WEAPON_ENTITY_INDEX",
	# (blip, int) with 255 right after SET_BLIP_COLOUR / SET_BLIP_SCALE on a new blip and 0 to hide one (trevor1 0x873B2 /
	# 0x87484, jewelry_heist, chinese2's trail points 0x10425: hidden as each is poured), and (blip) -> int compared
	# with 255 / 0 beside it (chinese2 0x26BD, 0x10413): the alpha pair, SET_BLIP_ALPHA / GET_BLIP_ALPHA (missions
	# round 31, INFERRED; natives_ui keeps the alpha)
	"0xF42EBD7CD0682A8B": "SET_BLIP_ALPHA",
	"0xF03FBAFA0284124E": "GET_BLIP_ALPHA",
	"0xA336AFF285251641": "REQUEST_ANIM_SET",
	"0x60C643DC13B0C72B": "HAS_ANIM_SET_LOADED",
	"0x300A997AE991C0A8": "CAN_PED_SEE_HATED_PED",   # (ped, ped) -> BOOL, trevor1's threat on Ortega (natives_mission)
	"0xF5317F0839442D94": "ADD_CAM_SPLINE_NODE_USING_CAMERA",
	"0x471C8924B79628DE": "ADD_CAM_SPLINE_NODE_USING_GAMEPLAY_FRAME",
	"0x37831F682BE7F41E": "GET_CAM_SPLINE_PHASE",
	"0x9A48A1707E9DECA8": "GET_CAM_SPLINE_NODE_INDEX",
	"0x5B4403BBB70E3566": "GET_CAM_SPLINE_NODE_PHASE",
	"0x8764A5B95AE1F967": "IS_EXPLOSION_IN_SPHERE",   # (type, x, y, z, radius): jewelry_heist 0xA18CB, BZ gas (21) in the vent
	# -- odd jobs round 1 (11-09) --
	# (vehicle) -> float, called only while IS_PLAYBACK_GOING_ON_FOR_VEHICLE (Traffick_Ground 0xEEB2 / 0xF0E3: the drop
	# plane on its recording) and compared with per-drop constants 260-990 (0x15C64...): a distance along the recording,
	# not the ms GET_TIME_POSITION_IN_RECORDING (pinned on 0x157F3D5A4AAB2C50) answers. Unbound, the drop never came and
	# the job waited at the mobile home: GET_POSITION_IN_RECORDING (INFERRED; natives_odd_jobs, metres along the path)
	"0x942B90900E176BD7": "GET_POSITION_IN_RECORDING",
	# -- random events (11-15, natives_waypoints._install_ped_tasks; FORMATS "Random events (11-15)") --
	# Task natives the random events (re_*) give their peds, unbound until now: the peds stood where they were made, and
	# inside OPEN_SEQUENCE_TASK (ped 0) the steps were dropped. Each named from its argument shapes against the public
	# native documentation's TASK natives of the same arity, and from where the scripts call it:
	# (ped, PLAYER_PED_ID, 0, 16) right after CLEAR_PED_TASKS, 1,021 sites in 274 scripts (re_muggings 0x28AC: the mugger
	# turned on the player; re_prisonvanbreak 0x545: the escapee): TASK_COMBAT_PED(ped, target, 0, 16), the idiom
	# (bound to the random events' scripts only: natives_waypoints.re_task_scope, natives_combat TASK_COMBAT_PED_RE)
	"0x62A5310368A20EFA": "TASK_COMBAT_PED_RE",
	# (ped, PLAYER_PED_ID, 250.0 / 1000.0, -1, FALSE, FALSE), 954 sites; re_muggings 0x311 the victim, re_domestic 0x7378 as
	# a sequence's only step: TASK_SMART_FLEE_PED(ped, threat, safe distance, flee time, pavements, nearest hated)
	"0xD844F5E50DAB6FF7": "TASK_SMART_FLEE_PED",
	# (ped, 40000.0, 0), 374 sites, the last step of the events' sequences (re_muggings 0x1F99 after the victim's clip;
	# re_domestic 0x4EAC the other branch of a TASK_FOLLOW_NAV_MESH_TO_COORD): TASK_WANDER_STANDARD(ped, heading, flags)
	"0x761F56E633460973": "TASK_WANDER_STANDARD",
	# (ped, PLAYER_PED_ID / a ped, -1, 2.0-6.0, 1.0-2.0, 2.0, 0), 250 sites; re_prisonvanbreak 0x981 the ranger to his
	# partner after the drive: TASK_GO_TO_ENTITY(ped, target, duration, distance, move blend ratio, slow-down, flags)
	"0xAB3658A740EED98E": "TASK_GO_TO_ENTITY",
	# (ped, entity, 0 / -1 / 5000), 901 sites, after a TASK_LOOK_AT_ENTITY on the same pair (re_muggings 0x3D1,
	# re_prisonvanbreak 0x995): TASK_TURN_PED_TO_FACE_ENTITY(ped, entity, duration)
	"0x0E95B96CFEFE7B61": "TASK_TURN_PED_TO_FACE_ENTITY",
	# (ped, x, y, z, 3000 / 8000) and GET_ENTITY_COORDS of a ped as the point (re_prisonvanbreak 0xB7F, after a
	# TASK_LOOK_AT_COORD at the same point), 227 sites: TASK_TURN_PED_TO_FACE_COORD(ped, x, y, z, duration)
	"0xCD76801E1106CABE": "TASK_TURN_PED_TO_FACE_COORD",
	# (ped, 300-15000), 236 sites, a sequence's first step before a walk (re_prisonvanbreak 0x9F9: 15 s, re_domestic 0x4534):
	# TASK_PAUSE(ped, ms) (TASK_STAND_STILL is named on 0x0FD8B5F4BB15CD71)
	"0x5524CAF18378DF39": "TASK_PAUSE",
	# (ped, PLAYER_PED_ID, 2.5, 0.0, 0.0, 1.0, 5000, 0.1, TRUE), 56 sites (re_hitch_lift 0x95E0, the hitcher to beside the
	# player): TASK_FOLLOW_TO_OFFSET_OF_ENTITY(ped, entity, offset x / y / z, speed, timeout, stopping range, persist)
	"0x329B82704ED2A3E3": "TASK_FOLLOW_TO_OFFSET_OF_ENTITY",
	# (ped, string, 0, TRUE), 1,071 sites in 343 scripts, the strings scenario names (re_hitch_lift 0x2A84 after the walk
	# to the roadside): TASK_START_SCENARIO_IN_PLACE(ped, scenario, delay, play enter clip)
	"0x21B9EFA4B4AA3A5B": "TASK_START_SCENARIO_IN_PLACE",
	# (ped, ped, -1 / 5000, BOOL), 364 sites, after a go-to-while-aiming on the same pair (re_muggings 0x7330, re_arrests
	# 0x453 the officer at the suspect): TASK_AIM_GUN_AT_ENTITY(ped, entity, duration, instant blend)
	"0x646DE293036A3499": "TASK_AIM_GUN_AT_ENTITY",
}

## Unnamed natives whose name is not known but whose answer in a running story game is (INFERRED from their use):
## the hash is bound to that constant.
const CONSTANTS := {
	# () -> int, 223 scripts: a game-state value the scripts compare with 1 to run their normal per-frame work and with 5
	# for an MP transition (carmod_shop 0xADD9D / maintransition 0x1549A3 return their "7" state on 5). shop_controller's
	# state 0 (0xA7DF) returns at once unless it is 1, so unbound (0) no shop script (carmod_shop for family1's LSC,
	# clothes, Ammu-Nation, barbers, tattoos) was ever launched; stats_controller 0x3A42 and standard_global_init 0xA3D9
	# (the ob_tv world-point scripts) are gated the same way. 1 in a running single-player game.
	"0xC5C8FC4D42BFD749": 1,
	# () -> BOOL, 10 sites, only in the five heist controllers (heist_ctrl_jewel / docks / rural / agency / finale): the
	# planning board's asset load is gated on it twice (heist_ctrl_jewel 0xE04B: no request of the board's text slot 5,
	# HEIST_BULLETIN_BOARD's movie instances and its audio bank unless it reads TRUE; 0xE523: the board reads "loaded" only
	# while it is TRUE). Unbound, the board never loaded after jewelry_setup1's planning cutscene and the flow waited on
	# the board (flow command 1208, type da19fb1f) forever. Its name is not known; 1 lets the story's boards load
	# (missions round 28, INFERRED)
	"0x369A4B2B92F12461": 1,
	# () -> BOOL, 9 sites in 4 scripts (trevor1, michael1, exile3, rural_bank_heist), always ANDed after a cutscene's
	# and a clip dictionary's loaded checks before the scene starts (trevor1 0x87941: the trailer in the river, its
	# end cutscene; 0x82055 then calls 0x32BBBA949DBE76E8 () as a start). A readiness poll of the same kind; its name is
	# not known. Unbound (0), trevor1 waited at the river forever; 1 lets the scene start (missions round 28, INFERRED)
	"0xE2B94989E87636A6": 1,
}

## Natives the naming round named whose host binding breaks a mission on the chain until the host's timing matches the
## game's: left as they were unbound (no effect). Empty since scripts round 9: SET_SYNCHRONIZED_SCENE_RATE (deferred in
## round 8) is bound again; prologue1's stage 3 resumes the scenes it paused for pro_mcs_1 once the kick-down scene
## (static 619) passes phase 0.3 (0x9310C), which fired at the stage's first frame while the host's own clip scenes held
## script scene slots (ScriptHost.create_scene internal).
const DEFERRED: Array[String] = []

static func install(vm, _host) -> void:
	for nm in DEFERRED:
		vm.register(nm, func(_v, _t, _a: Array) -> Variant: return null)
	for k in CONSTANTS:
		var value: int = CONSTANTS[k]
		vm.register(k, func(_v, _t, _a: Array) -> Variant: return value)
	if not vm.has_method("register_alias"):
		push_error("[script_vm] this libysc has no register_alias: rebuild it (scripts/script_vm/native/build.ps1 -All); pinned natives stay unbound")
		return
	for k in ALIASES:
		vm.register_alias(k, ALIASES[k])
	for k in INFERRED:
		vm.register_alias(k, INFERRED[k])
