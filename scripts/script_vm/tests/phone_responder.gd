extends RefCounted
## TEST ONLY: stands in for the phone's Scaleform movie in headless runs (no GfxPlayer frames there).
## The phone scripts ask the movie for the highlighted item (GET_CURRENT_SELECTION, a method return
## value) when the player presses select; this answers with `selection`, which the scripted player
## sets as it "navigates". Everything else keeps the natives' stub answers.

var selection := 0
var _pending := {}  ## ret id -> method name

func attach(host) -> void:
	host.ui_responder = self
	host.ui_called.connect(_on_ui)

func _on_ui(kind: String, data: Dictionary) -> void:
	if kind == "movie_method" and data.get("returns", false):
		_pending[int(data.get("ret_id", 0))] = str(data.get("method", ""))

func ui_query(native_name: String, args: Array) -> Variant:
	match native_name:
		"IS_SCALEFORM_MOVIE_METHOD_RETURN_VALUE_READY":
			return true
		"GET_SCALEFORM_MOVIE_METHOD_RETURN_VALUE_INT":
			var m: String = _pending.get(int(args[0]) if args.size() > 0 else -1, "")
			return selection if m == "GET_CURRENT_SELECTION" or m == "" else 0
	return null
