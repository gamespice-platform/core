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
## The largest count a JSON number or the website's bytes.ts holds exactly: 2^53 - 1. Both sides refuse above it.
const _MAX_BYTES := 9007199254740991

static var _shape: RegEx


## Parses [param text] to a byte count (0 stays 0: callers read it as unlimited). A failure is
## [code]GSError.CODE_INVALID[/code] naming [param field]; nothing is clamped or guessed.
## The shape is the website's `ParseBytes` exactly (the shared table is gs-cloud examples/fixtures/bytes_parity.json):
## digits with an optional fraction (".5GB" too), optional whitespace, an optional unit. No exponent ("1e3"),
## sign, grouping ("1_000") or inner spaces ("1 2GB"). A fraction of a unit rounds to the nearest byte;
## a bare byte count (or "B") must be whole.
# hot-script: rules runs at setup or on an event: config, files, results and logs. Per-tick work here: WRITE IT IN RUST.
static func parse(text: String, field: String = "size") -> GSResult:
	if _shape == null:
		_shape = RegEx.create_from_string("^(\\d+(?:\\.\\d+)?|\\.\\d+)\\s*([A-Za-z]*)$")
	var m := _shape.search(text.strip_edges())
	if m == null:
		return GSResult.fail(GSError.CODE_INVALID, "%s: '%s' is not a size; write a byte count or a number with B, KB, MB, GB, TB, KiB, MiB, GiB or TiB, e.g. 4GB." % [field, text.strip_edges().left(40)])
	var number := m.get_string(1)
	var unit := m.get_string(2).to_lower()
	if not _UNITS.has(unit):
		return GSResult.fail(GSError.CODE_INVALID, "%s: unknown unit '%s'; use B, KB, MB, GB, TB (or KiB, MiB, GiB, TiB)." % [field, m.get_string(2)])
	if (unit == "" or unit == "b") and number.contains("."):
		return GSResult.fail(GSError.CODE_INVALID, "%s: '%s' is not a whole number of bytes; add a unit for a fraction (0.5GB)." % [field, text.strip_edges()])
	var bytes := roundf(number.to_float() * float(_UNITS[unit]))
	if not is_finite(bytes) or bytes > float(_MAX_BYTES):
		return GSResult.fail(GSError.CODE_INVALID, "%s: '%s' is out of range." % [field, text.strip_edges()])
	return GSResult.success(int(bytes))


## [method parse] for a value that may already be a number (a JSON file holds either).
# hot-script: rules runs at setup or on an event: config, files, results and logs. Per-tick work here: WRITE IT IN RUST.
static func parse_variant(value: Variant, field: String = "size") -> GSResult:
	if value is int:
		if int(value) < 0:
			return GSResult.fail(GSError.CODE_INVALID, "%s: %d is negative." % [field, int(value)])
		return GSResult.success(int(value))
	if value is float:
		var f := float(value)
		if f < 0.0 or not is_finite(f) or f != floorf(f) or f > float(_MAX_BYTES):
			return GSResult.fail(GSError.CODE_INVALID, "%s: %s is not a whole byte count." % [field, str(f)])
		return GSResult.success(int(f))
	if value is String or value is StringName:
		return parse(String(value), field)
	return GSResult.fail(GSError.CODE_INVALID, "%s: expected a number or text like 4GB." % field)
