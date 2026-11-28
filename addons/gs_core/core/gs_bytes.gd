class_name GSBytes
extends RefCounted

## Byte sizes a person types: "512MB", "4 GiB", "1.5TB", "0". Both spellings of a unit mean the same
## binary size (1 GB = 1 GiB = 1024^3 bytes), the base [method GSPaths.format_bytes] prints.

const _UNITS: Dictionary = {
	"": 1, "b": 1,
	"k": 1024, "kb": 1024, "kib": 1024,
	"m": 1048576, "mb": 1048576, "mib": 1048576,
	"g": 1073741824, "gb": 1073741824, "gib": 1073741824,
	"t": 1099511627776, "tb": 1099511627776, "tib": 1099511627776,
}
const _MAX_BYTES := 1 << 60


## Parses [param text] to a byte count (0 stays 0: callers read it as unlimited). A failure is
## [code]GSError.CODE_INVALID[/code] naming [param field]; nothing is clamped or guessed.
static func parse(text: String, field: String = "size") -> GSResult:
	var t := text.strip_edges().to_lower().replace("_", "").replace(" ", "")
	var split := t.length()
	while split > 0 and not ((t[split - 1] >= "0" and t[split - 1] <= "9") or t[split - 1] == "."):
		split -= 1
	var number := t.substr(0, split)
	var unit := t.substr(split)
	if number == "" or not number.is_valid_float() or not _UNITS.has(unit):
		return GSResult.fail(GSError.CODE_INVALID, "%s: '%s' is not a size; write a byte count or a number with B, KB, MB, GB, TB, KiB, MiB, GiB or TiB, e.g. 4GB." % [field, text])
	var bytes := number.to_float() * float(_UNITS[unit])
	if (unit == "" or unit == "b") and bytes != floorf(bytes):
		return GSResult.fail(GSError.CODE_INVALID, "%s: '%s' is not a whole number of bytes." % [field, text])
	if bytes < 0.0 or not is_finite(bytes) or bytes >= float(_MAX_BYTES):
		return GSResult.fail(GSError.CODE_INVALID, "%s: '%s' is out of range." % [field, text])
	return GSResult.success(int(bytes))


## [method parse] for a value that may already be a number (a JSON file holds either).
static func parse_variant(value: Variant, field: String = "size") -> GSResult:
	if value is int:
		if int(value) < 0:
			return GSResult.fail(GSError.CODE_INVALID, "%s: %d is negative." % [field, int(value)])
		return GSResult.success(int(value))
	if value is float:
		var f := float(value)
		if f < 0.0 or not is_finite(f) or f != floorf(f) or f >= float(_MAX_BYTES):
			return GSResult.fail(GSError.CODE_INVALID, "%s: %s is not a whole byte count." % [field, str(f)])
		return GSResult.success(int(f))
	if value is String or value is StringName:
		return parse(String(value), field)
	return GSResult.fail(GSError.CODE_INVALID, "%s: expected a number or text like 4GB." % field)
