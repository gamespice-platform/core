extends Node

## Exercises [GSBytes]: every unit in both spellings, decimals, spacing and case, zero as unlimited, and refusals that name the field and clamp nothing.

const CHECKS := 43

var _passed := 0
var _failed := 0


func _ready() -> void:
	GSLog.set_level(GSLog.Level.ERROR)
	print("gs-core bytes self-test")
	_units()
	_forms()
	_refusals()
	_variants()
	_config()
	print("bytes: %d passed, %d failed" % [_passed, _failed])
	get_tree().quit(1 if _failed > 0 or _passed != CHECKS else 0)


func _units() -> void:
	var table := {
		"0": 0, "123": 123, "5B": 5, "1KB": 1024, "1KiB": 1024, "2MB": 2097152, "2MiB": 2097152,
		"4GB": 4294967296, "4GiB": 4294967296, "1TB": 1099511627776, "1TiB": 1099511627776,
	}
	for text: String in table:
		var r := GSBytes.parse(text, "q")
		_check(r.ok and int(r.value) == int(table[text]), "'%s' is %d bytes" % [text, int(table[text])])


func _forms() -> void:
	_check(int(GSBytes.parse("1.5GB").value) == 1610612736, "a decimal size parses")
	_check(int(GSBytes.parse(" 4 gib ").value) == 4294967296, "spacing and case are ignored")
	_check(not GSBytes.parse("1_000").ok, "underscores are refused, as the website refuses them")
	_check(int(GSBytes.parse(".5GB").value) == 536870912, "a leading-dot fraction parses")
	_check(int(GSBytes.parse("0.3KB").value) == 307, "a fraction of a unit rounds to the nearest byte")
	_check(int(GSBytes.parse("0GB").value) == 0, "0GB is still unlimited")
	_check(int(GSBytes.parse("512m").value) == 536870912, "a bare m is mebibytes")


func _refusals() -> void:
	for bad: String in ["", "GB", "4XB", "-1GB", "abc", "1..5GB", "99999999TB", "4GB extra", "1.5", "1e3", "1 2GB", "+1GB"]:
		var r := GSBytes.parse(bad, "quota_bytes")
		_check(not r.ok and r.code() == GSError.CODE_INVALID and r.error.message.contains("quota_bytes"), "'%s' is refused naming the field" % bad)


func _variants() -> void:
	_check(int(GSBytes.parse_variant(1024).value) == 1024, "an int passes through")
	_check(int(GSBytes.parse_variant(2048.0).value) == 2048, "a whole float passes")
	_check(not GSBytes.parse_variant(1.5).ok, "a fractional byte count is refused")
	_check(not GSBytes.parse_variant(-5).ok, "a negative int is refused")
	_check(int(GSBytes.parse_variant("2KB").value) == 2048, "text goes through parse")
	_check(not GSBytes.parse_variant(true).ok and not GSBytes.parse_variant(null).ok, "other types are refused")
	_check(int(GSBytes.parse("1TB").value) == (1 << 40), "TB agrees with the shift")


class SizeConfig extends GSConfig:
	@export var cache: int = 7
	@export var plain: int = 3

	func env_prefix() -> String:
		return "GS_SZ_"

	func size_keys() -> PackedStringArray:
		return PackedStringArray(["cache"])


func _config() -> void:
	var c := SizeConfig.new()
	c.apply_dictionary({"cache": "4GB", "plain": "12"})
	_check(c.cache == 4294967296 and c.plain == 12, "a size key reads 4GB; another int key stays a plain integer")
	c.apply_dictionary({"cache": 2048.0})
	_check(c.cache == 2048, "a size key takes a whole number")
	c.apply_dictionary({"cache": "banana"})
	_check(c.cache == 2048, "an unparseable size leaves the value and is logged under its key")
	c.apply_dictionary({"cache": "-1GB"})
	_check(c.cache == 2048, "a negative size is refused")
	c.apply_dictionary({"cache": "0"})
	_check(c.cache == 0, "0 stays 0, unlimited")
	_check(not GSConfig.new().size_keys().size(), "the base class declares no size keys")


func _check(cond: bool, label: String) -> void:
	if cond:
		_passed += 1
	else:
		_failed += 1
		print("  FAIL: ", label)
