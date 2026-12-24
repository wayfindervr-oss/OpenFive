extends RefCounted
## Perf round 72 on High (12): SubViewports made ahead, behind the loading screen. A Viewport's constructor asks the
## RenderingServer for its texture (viewport_get_texture): with the render thread on, a wait on the main thread for the
## frame in flight each time one was made in play (the vehicle dials' first set of a dashboard type, the scope's
## picture, a scope reticle's one-off render). take() hands out one made earlier (a fresh SubViewport, never in the tree,
## never configured), else makes one as before. QC_VP_POOL=0: always made at take(), as before.

static var enabled := OS.get_environment("QC_VP_POOL") != "0"
## made ahead at fill(): enough for the dashboard types, scopes and reticles met in a stretch of play (the freeway drive
## made 23 in one lap)
const FILL := 32
static var _pool: Array = []
## stats: handed out from the pool / made at take() (the pool empty or off)
static var taken := 0
static var made_late := 0
static var _exit_hooked := false

static func take() -> SubViewport:
	while enabled and not _pool.is_empty():
		var v: Variant = _pool.pop_back()
		if v != null and is_instance_valid(v):
			taken += 1
			return v
	made_late += 1
	return SubViewport.new()

## Main thread, behind a loading screen: tops the pool up to `n`.
static func fill(n := FILL) -> void:
	if not enabled:
		return
	if not _exit_hooked:
		var tree := Engine.get_main_loop() as SceneTree
		if tree != null and tree.root != null:
			tree.root.tree_exiting.connect(clear, CONNECT_ONE_SHOT)
			_exit_hooked = true
	while _pool.size() < n:
		_pool.append(SubViewport.new())

static func size() -> int:
	return _pool.size()

## Frees the pooled viewports (they are outside the tree: freed at exit, not leaked).
static func clear() -> void:
	for v in _pool:
		if v != null and is_instance_valid(v):
			(v as Node).free()
	_pool.clear()
