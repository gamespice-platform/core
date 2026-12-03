extends Node

## Exercises [GSLoadBudget]: launch options in both spellings, and the warm budget's unlimited zero, clamp and fallback;
## and [GSThreadedReads]: asked only where reads are threaded, taken read or loaded inline, dropped.

const CHECKS := 24

var _passed := 0
var _failed := 0


func _ready() -> void:
	GSLog.set_level(GSLog.Level.ERROR)
	print("gs-core load budget self-test")
	var args := PackedStringArray(["--map", "dm_box", "--cl_warm_frame_ms=12", "--web_loader_threads"])
	_check(GSLoadBudget.value_in(args, "map") == "dm_box", "a spaced option is read")
	_check(GSLoadBudget.value_in(args, "cl_warm_frame_ms") == "12", "an option=value is read")
	_check(GSLoadBudget.value_in(args, "web_loader_threads") == "", "a trailing flag with no value is empty")
	_check(GSLoadBudget.value_in(args, "missing") == "", "an absent option is empty")
	_check(GSLoadBudget.value_in(args, "cl_warm") == "", "a prefix of an option does not match")
	_check(is_equal_approx(GSLoadBudget.budget_from("", 8.0), 8.0), "unset gives the fallback")
	_check(is_equal_approx(GSLoadBudget.budget_from("abc", 8.0), 8.0), "not a number gives the fallback")
	_check(is_equal_approx(GSLoadBudget.budget_from("0", 8.0), 0.0), "0 stays 0 (unlimited)")
	_check(is_equal_approx(GSLoadBudget.budget_from("-3", 8.0), 0.0), "a negative budget clamps to 0")
	_check(is_equal_approx(GSLoadBudget.budget_from("2.5", 8.0), 2.5), "a fractional budget is kept")
	_check(GSLoadBudget.lights_from("", 1) == 1, "unset light passes give the fallback")
	_check(GSLoadBudget.lights_from("omni, Spot", 0) == GSRenderWarmup.LIGHT_OMNI | GSRenderWarmup.LIGHT_SPOT, "light passes by name")
	_check(GSLoadBudget.lights_from("none", 3) == 0 and GSLoadBudget.lights_from("0", 3) == 0, "none and 0 turn light passes off")
	_check(GSLoadBudget.lights_from("5", 0) == 5 and GSLoadBudget.lights_from("99", 0) == 7, "light passes as bits, clamped")
	_check(GSLoadBudget.lights_from("torch", 2) == 2, "an unknown name gives the fallback")
	_check(GSLoadBudget.loader_threads_usable() == GSPlatform.has_threads(), "threaded reads follow the platform off the web")
	_threaded_reads()
	print("load budget: %d passed, %d failed" % [_passed, _failed])
	get_tree().quit(1 if _failed > 0 or _passed != CHECKS else 0)


func _threaded_reads() -> void:
	var scene := "res://examples/bounded_buffer_selftest.tscn"
	var other := "res://examples/admin_identity_selftest.tscn"
	var want := 1 if GSLoadBudget.loader_threads_usable() else 0
	var reads := GSThreadedReads.new()
	var started := reads.request(PackedStringArray([scene, "res://examples/missing.tscn", ""]), "PackedScene")
	_check(started == want, "reads: only an existing path is asked, and only where reads are threaded")
	_check(reads.pending() == want and reads.asked(scene) == (want == 1), "reads: the asked path is pending")
	var res := reads.take(scene)
	_check(res is PackedScene, "reads: take gives the scene")
	_check(reads.pending() == 0 and not reads.reading(scene), "reads: a taken path is no longer pending")
	_check(reads.request(PackedStringArray([scene]), "PackedScene") == 0, "reads: a path still held is cached, not asked again")
	_check(reads.take("res://examples/missing.tscn") == null, "reads: a missing file is null")
	_check(reads.request(PackedStringArray([other]), "", false) == 0, "reads: threaded off asks nothing")
	var _n := reads.request(PackedStringArray([other]))
	reads.drop()
	_check(reads.pending() == 0 and reads.take(other) is PackedScene, "reads: drop ends every request; take then loads inline")


func _check(ok: bool, what: String) -> void:
	if ok:
		_passed += 1
		print("  ok   " + what)
	else:
		_failed += 1
		print("  FAIL " + what)
