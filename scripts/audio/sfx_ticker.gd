extends Node
## The pool holder's clock (GtaSoundVoice): ends the voices that carry an envelope life (one-shot SFX,
## audio round 13) with their release fade. One node for every pooled voice: no timer or tween per voice.

func _process(delta: float) -> void:
	GtaSoundVoice.tick(delta)
