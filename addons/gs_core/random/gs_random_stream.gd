class_name GSRandomStream
extends GSSimRandomStream

## A named, counter-based, splittable random stream: a draw is a pure function of (key, index), so peers drawing in a different order never diverge.
## [method at] takes any index with no history; [method stream] derives a child by name; [method next] advances a counter.
## splitmix64 is not cryptographic and the seed is public: nothing secret from a player may depend on it.

## Constants of splitmix64 as signed 64-bit values: written in hex they are above 2^63 and parse as floats.
const _GAMMA := -7046029254386353131  # 0x9E3779B97F4A7C15
const _MIX_A := -4658895280553007687  # 0xBF58476D1CE4E5B9
const _MIX_B := -7723592293110705685  # 0x94D049BB133111EB

## 53 bits, every bit a float64 mantissa holds; taking fewer once left a unit that never exceeded 0.5.
const _UNIT_BITS := 53
const _UNIT_SCALE := 1.0 / 9007199254740992.0  # 2^53

var _key: int = 0
var _name: StringName = &""
var _counter: int = 0

## A cached second sample from Box-Muller, which produces two at a time.
var _gauss_spare: float = 0.0
var _gauss_has_spare: bool = false

func _init(p_seed: int = 0, p_name: StringName = &"") -> void:
	_name = p_name
	_key = _mix(p_seed ^ _hash_name(p_name))



# hot-script: rules runs at load, on an event or for tools. Per-tick work here: WRITE IT IN RUST.
func name() -> StringName:
	return _name



## Where the counter is. Only meaningful for the sequential draws.
func counter() -> int:
	return _counter


func set_counter(value: int) -> void:
	_counter = maxi(0, value)


func reset() -> void:
	_counter = 0
	_gauss_has_spare = false


## Everything needed to continue this stream on another machine.
## The key rather than the seed: a child derived by name cannot be rebuilt without its parent.
func state() -> Dictionary:
	return {
		"key": _key,
		"name": String(_name),
		"counter": _counter,
		"spare": _gauss_spare,
		"has_spare": _gauss_has_spare,
	}


## Adopts a state produced by [method state].
## Named [code]adopt[/code], not [code]set_state[/code]: a receiver must take the index it is given, not allocate one.
func adopt(s: Dictionary) -> GSResult:
	if not s.has("key"):
		return GSResult.fail(GSError.CODE_INVALID, "a stream state needs a key")
	_key = int(s.get("key", 0))
	_name = StringName(str(s.get("name", "")))
	_counter = maxi(0, int(s.get("counter", 0)))
	_gauss_spare = float(s.get("spare", 0.0))
	_gauss_has_spare = bool(s.get("has_spare", false))
	return GSResult.success(self)


## An independent copy, at the same position.
func duplicate_stream() -> GSRandomStream:
	var c := GSRandomStream.new()
	c.adopt(state())
	return c


func describe_lines() -> PackedStringArray:
	var out := PackedStringArray()
	out.append("stream %s" % (String(_name) if _name != &"" else "<unnamed>"))
	out.append("  key      %d" % _key)
	out.append("  counter  %d" % _counter)
	out.append("  next     %.6f" % unit_at(_counter))
	return out


func _to_string() -> String:
	return "GSRandomStream(%s @%d)" % [String(_name), _counter]


## Compatibility entry point for the four-input mixer.
static func _mix4_script(a: int, b: int, c: int, d: int) -> int:
	return mix4(a, b, c, d)


## Logical (zero-filling) right shift.
## [code]>>[/code] is arithmetic on a signed int and keeps the sign bits; masking after the shift fixes that.
static func _unsigned_shift(value: int, bits: int) -> int:
	if bits <= 0:
		return value
	if bits >= 64:
		return 0
	return (value >> bits) & ((1 << (64 - bits)) - 1)
