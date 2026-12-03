extends Node3D

## light_passes draws the queue again under each light kind; the lights stay through a pass's rounds and the
## meshes are drawn again (not skipped as already proxied). Headless never draws, so the frames are counted by hand.

const CHECKS := 9

var _passed := 0
var _failed := 0


func _ready() -> void:
	GSLog.set_level(GSLog.Level.ERROR)
	print("gs-core render warm-up light passes self-test")
	var O := GSRenderWarmup.LIGHT_OMNI
	var S := GSRenderWarmup.LIGHT_SPOT
	var H := GSRenderWarmup.LIGHT_SHADOW
	_check(GSRenderWarmup.light_pass_list(0).is_empty(), "no light passes by default")
	_check(GSRenderWarmup.light_pass_list(O) == [O], "omni is one pass")
	_check(GSRenderWarmup.light_pass_list(O | S) == [O, S, O | S], "both kinds add a pass under one of each")
	_check(GSRenderWarmup.light_pass_list(S | H) == [S, S | H], "shadowed adds a shadow-casting pass per kind")
	var cam := Camera3D.new()
	add_child(cam)
	var warm := GSRenderWarmup.new()
	warm.timeout_sec = 30.0
	warm.light_passes = O | S
	cam.add_child(warm)
	var box := BoxMesh.new()
	warm.add_items([box, StandardMaterial3D.new()])
	warm.start()
	_check(warm.left() == 2 * 3 and warm.light_pass() == 0, "three light passes queue the items three more times (left %d)" % warm.left())
	var lit_kinds: Array = []
	var drawn_meshes := 0
	for pass_index in 3:
		for f in warm.frames:
			warm.call(&"_on_drawn")
		var lights := warm.get_children().filter(func(n: Node) -> bool: return n is Light3D and not n.is_queued_for_deletion())
		var kinds := 0
		for light: Light3D in lights:
			kinds |= S if light is SpotLight3D else O
			var reach: float = light.get(&"omni_range") if light is OmniLight3D else light.get(&"spot_range")
			if reach > GSRenderWarmup.LIGHT_RANGE + 0.001:
				kinds = -1
		lit_kinds.append(kinds)
		drawn_meshes += warm.get_children().filter(func(n: Node) -> bool: return n is MeshInstance3D and not n.is_queued_for_deletion()).size()
	_check(lit_kinds == [O, S, O | S], "each pass is lit by its own lights, short-ranged (%s)" % [lit_kinds])
	_check(drawn_meshes == 6, "every item is drawn again in each light pass, meshes too (%d)" % drawn_meshes)
	_check(warm.left() == 0 and warm.describe()["light_passes"] == 3, "all passes placed")
	var done: Array = []
	warm.finished.connect(func(n: int) -> void: done.append(n))
	for f in warm.frames:
		warm.call(&"_on_drawn")
	_check(done == [8], "finished after the last pass, counting every draw (%s)" % [done])
	await get_tree().process_frame
	cam.queue_free()
	print("%d passed, %d failed" % [_passed, _failed])
	if _passed + _failed != CHECKS:
		print("ERROR: %d checks ran, %d expected." % [_passed + _failed, CHECKS])
		get_tree().quit(1)
		return
	get_tree().quit(1 if _failed > 0 else 0)


func _check(condition: bool, what: String) -> void:
	if condition:
		_passed += 1
		print("  ok    %s" % what)
	else:
		_failed += 1
		print("  FAIL  %s" % what)
