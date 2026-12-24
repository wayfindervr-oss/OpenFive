class_name TaskReaper
extends RefCounted
## Stability round 14: WorkerThreadPool tasks whose owner was freed before they finished. Every pool task must be
## waited for once (its record is kept until then), but the owner's NOTIFICATION_PREDELETE must not wait: the
## 10-21 headset session's 9,323 ms frame was "wait.adpcm_voice" in the frame's flush, a re-tuned radio's voices
## freed while their decode tasks still queued behind the world's streaming loads in the pool. The owner hands its
## ids over here instead (the tasks themselves hold no reference to it), and they are collected once complete
## (FrameProbe's first node each frame, and every adopt).

static var _ids: Array[int] = []

static func adopt(ids: Array[int]) -> void:
	_ids.append_array(ids)
	reap()

## Collects the finished ones (never waits for a running task).
static func reap() -> void:
	if _ids.is_empty():
		return
	var keep: Array[int] = []
	for id in _ids:
		if WorkerThreadPool.is_task_completed(id):
			WorkerThreadPool.wait_for_task_completion(id)
		else:
			keep.append(id)
	_ids = keep

static func pending() -> int:
	return _ids.size()
