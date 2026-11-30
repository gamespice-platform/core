extends Node

## Exercises [GSLoadBudget]: launch options in both spellings, and the warm budget's unlimited zero, clamp and fallback.

const CHECKS := 11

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
	_check(GSLoadBudget.loader_threads_usable() == GSPlatform.has_threads(), "threaded reads follow the platform off the web")
	print("load budget: %d passed, %d failed" % [_passed, _failed])
	get_tree().quit(1 if _failed > 0 or _passed != CHECKS else 0)


func _check(ok: bool, what: String) -> void:
	if ok:
		_passed += 1
		print("  ok   " + what)
	else:
		_failed += 1
		print("  FAIL " + what)
