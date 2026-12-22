extends Node

## [GSNativeHooks]: a subclass that overrides a hook is found (also through a subclass between), one that only adds
## methods is not, and neither is the base itself.

const CHECKS := 5
const HOOKS: PackedStringArray = ["step", "apply"]


class Base extends RefCounted:
	func step() -> void:
		pass

	func apply() -> void:
		pass


class Adds extends Base:
	func more() -> void:
		pass


class Steps extends Adds:
	func step() -> void:
		pass


class Below extends Steps:
	pass


var _passed := 0
var _failed := 0


func _ready() -> void:
	GSLog.set_level(GSLog.Level.ERROR)
	_check(not GSNativeHooks.overridden(Base.new(), Base, HOOKS, "test"), "the base overrides nothing")
	_check(not GSNativeHooks.overridden(Adds.new(), Base, HOOKS, "test"), "adding a method overrides nothing")
	_check(GSNativeHooks.overridden(Steps.new(), Base, HOOKS, "test"), "an overridden hook is found")
	_check(GSNativeHooks.overridden(Below.new(), Base, HOOKS, "test"), "one inherited from a subclass between is found")
	_check(GSNativeHooks.overrides(Steps, Base, HOOKS) == PackedStringArray(["step"]), "only the overridden hook is named")
	print("native hooks: %d passed, %d failed" % [_passed, _failed])
	get_tree().quit(1 if _failed > 0 or _passed != CHECKS else 0)


func _check(ok: bool, what: String) -> void:
	if ok:
		_passed += 1
	else:
		_failed += 1
		printerr("FAIL: ", what)
