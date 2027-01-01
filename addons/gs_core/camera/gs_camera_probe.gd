class_name GSCameraProbe
extends RefCounted

## Keeps a camera out of geometry: a sphere swept from a pivot toward where the camera wants to be,
## the camera put no further out than the sphere got. Not SpringArm3D, which casts a ray through gaps,
## jumps on hit frames and excludes nothing. Eases in on a look-ahead sweep, slower out ([member ease_out_time]); presentation only.
## The sweeps and the ease are GameSpice Sim's `GSSimCameraProbe`; without the library the camera is where it was asked to be.

const NATIVE_CLASS := &"GSSimCameraProbe"
const WITHOUT := "cameras are not kept out of walls"

## The space the sweep runs in. A probe without one returns what it was asked for.
var world: World3D = null

## Layers the camera stops against: the level, and usually not other characters (those
## are faded instead; see [GSCameraFade]).
var collision_mask: int = 1

## The camera's own size. Bigger than the near plane's half-diagonal (about 0.05 m at the
## stock near distance), or the far side of a wall shows through the near plane.
var radius: float = 0.2

## How far ahead, in seconds, the second sweep looks along the way the line is moving.
var look_ahead: float = 0.2

## Seconds to close about two-thirds of the way in toward a nearer limit.
var pull_in_time: float = 0.1

## Seconds to close about two-thirds of the way back out once the limit is gone.
var ease_out_time: float = 0.3

## A pivot that moved further than this between two calls is a cut (a respawn, a new
## spectator target), and the camera starts at its answer rather than easing from the
## old place across the map.
var cut_distance: float = 4.0

## How far in from the hit the camera stops, on top of [member radius]. A sweep is
## imprecise in proportion to its length; this is what keeps "touching" from being "in".
var skin: float = 0.03

var _excluded: Array[RID] = []
var _last_usec: int = 0
## How long, in seconds, a camera that has not moved (same pivot, same wanted point) reuses the last sweep instead of casting
## again (one cast plus the look-ahead samples per frame is the probe's whole cost). 0 casts every frame, as before. A still
## camera has nothing to look ahead to, so the reused answer is the one a fresh sweep gives unless the world moved meanwhile.
var still_recheck: float = 0.1
## Whether nothing holds this camera back: GameSpice Sim is not loaded.
var is_free := false
var _native: RefCounted = null
## A game's own [method resolve], which a boom has to call.
var _hooked := false


func _init(p_world: World3D = null, p_mask: int = 1) -> void:
	world = p_world
	collision_mask = p_mask
	_native = GSNativeHooks.make(NATIVE_CLASS, WITHOUT)
	is_free = _native == null
	_hooked = GSNativeHooks.overridden(self, GSCameraProbe, ["resolve"], "camera probe")


## Never stop against this body: the player the camera hangs off, the vehicle it chases.
# hot-script: rules runs once at load or setup: at setup of the camera. Per-tick work here: WRITE IT IN RUST.
func add_excluded_object(rid: RID) -> void:
	if rid.is_valid() and not _excluded.has(rid):
		_excluded.append(rid)


func remove_excluded_object(rid: RID) -> void:
	_excluded.erase(rid)


func clear_excluded_objects() -> void:
	_excluded.clear()


func excluded() -> Array[RID]:
	return _excluded


## How far the hard limit cut the last answer short of the eased one: non-zero only on a
## frame the camera snapped in (an obstacle faster than the look-ahead).
func last_snap() -> float:
	return _state()[2]


## Forget the eased distance: the next answer starts where the sweep says.
# native-twin: GSSimCameraProbe.reset
func reset() -> void:
	_last_usec = 0
	if _native != null:
		_native.call(&"reset")


## Where the camera may be, eased. [param pivot] must itself be clear (a head, a vehicle's
## roof); [param wanted] is where the camera would be with nothing in the way.
# native-twin: GSSimCameraProbe.resolve
func resolve(pivot: Vector3, wanted: Vector3, delta: float) -> Vector3:
	if _native == null:
		return wanted
	return _native.call(&"resolve", self, pivot, wanted, delta)


## A frame of [param boom]: [method resolve] from its origin, and its children put there. Returns the boom's length.
# native-twin: GSSimCameraProbe.place
func place(boom: Node3D, wanted: Vector3, delta: float) -> float:
	if _native == null:
		return boom.global_position.distance_to(wanted)
	return _native.call(&"place", self, boom, wanted, delta, _hooked)


## [method resolve] for a whole transform: the basis is kept, the origin pulled in.
## Timed by its own clock, for a caller with no delta (a spectator manager asked for a
## transform). The first call, and any call after a second's silence, does not ease.
func clip_view(pivot: Vector3, wanted: Transform3D) -> Transform3D:
	var now := Time.get_ticks_usec()
	var delta := 0.0

	if _last_usec == 0 or now - _last_usec > 1_000_000:
		reset()
	else:
		delta = float(now - _last_usec) / 1_000_000.0

	_last_usec = now
	return Transform3D(wanted.basis, resolve(pivot, wanted.origin, delta))


## How far along [param from] → [param to] a sphere of [param p_radius] travels before it touches
## something, in metres; the whole length when clear. Also casts a ray, because `cast_motion` ignores
## a shape the sphere already overlaps at [param from]; the nearer wins.
static func clear_length(
	space: PhysicsDirectSpaceState3D,
	from: Vector3,
	to: Vector3,
	p_radius: float,
	mask: int,
	exclude: Array[RID] = []
) -> float:
	var native := _shared()
	if native == null:
		return from.distance_to(to)
	return native.call(&"clear_length", space, from, to, p_radius, mask, exclude)


## Whether a sphere of [param p_radius] at [param point] overlaps anything on [param mask].
## What a check asks of every frame of a scripted path: "never inside" is this, false.
static func is_inside(
	space: PhysicsDirectSpaceState3D,
	point: Vector3,
	p_radius: float,
	mask: int,
	exclude: Array[RID] = []
) -> bool:
	var native := _shared()
	return native != null and native.call(&"is_inside", space, point, p_radius, mask, exclude)


## Distance, hard limit, snap and wanted length of the last answer.
# native-twin: GSSimCameraProbe.state
func _state() -> PackedFloat64Array:
	if _native == null:
		return PackedFloat64Array([-1.0, 0.0, 0.0, 0.0])
	return _native.call(&"state")


func describe() -> Dictionary:
	var state := _state()
	return {
		"distance": state[0],
		"hard_limit": state[1],
		"snapped": state[2],
		"wanted": state[3],
		"radius": radius,
		"mask": collision_mask,
		"excluded": _excluded.size(),
	}


func describe_lines() -> PackedStringArray:
	var state := _state()
	return PackedStringArray([
		"camera probe: %.2f of %.2f m (limit %.2f), radius %.2f, %d excluded" % [
			state[0], state[3], state[1], radius, _excluded.size(),
		]
	])


## The one object the static questions share: queries run on the main thread, one at a time.
static var _asked: RefCounted = null


static func _shared() -> RefCounted:
	if _asked == null:
		_asked = GSNativeHooks.make(NATIVE_CLASS, WITHOUT)
	return _asked
