class_name GSCameraFade
extends Node
## Fades characters between a camera and its [member focus], and hides one that walks into the camera: a [member near] sphere goes transparent,
## a capsule to the focus sets [member faded]. Faded, not collided with, so a bot behind the player cannot pull the camera in.
## Fades every [GeometryInstance3D] under the hit body (or [member root_fn]'s), skipping any [Camera3D] subtree.
## A frame is one call of GameSpice Sim's `GSSimCameraFade`; without the library nobody fades.

const NATIVE_CLASS := &"GSSimCameraFade"
## The method a subclass may override: the native frame calls it then.
const HOOKS: PackedStringArray = ["_analytic"]
var _native: RefCounted = null
var _hooked := false

## Layers whose bodies fade: characters, never the level.
@export_flags_3d_physics var collision_mask: int = 0

## What the camera looks at. Null: only the near test runs.
var focus: Node3D = null

## Metres round the camera inside which a body is hidden outright.
@export var near: float = 0.25

## Radius of the line between the camera and the focus.
@export var line_radius: float = 0.25

## The line stops this far short of the focus, so the watched body is not on it.
@export var focus_clearance: float = 0.6

## How transparent a body on the line goes (0 opaque, 1 gone).
@export_range(0.0, 1.0) var faded: float = 0.7

## Seconds for a fade to go about two-thirds of the way.
@export var fade_time: float = 0.08

## [code](collider: Object) -> Node[/code]: whose meshes fade for a hit. Default: the
## collider itself.
var root_fn: Callable = Callable()

## [code]() -> Array[/code] of [Node3D]s that are not in the physics space (analytic players, remote
## figures with no client collider), each taken as an upright capsule of [member body_radius] and
## [member body_height] on its origin. Used as well as [member collision_mask], not instead.
var bodies_fn: Callable = Callable()

## The capsule [member bodies_fn]'s characters are taken as.
@export var body_radius: float = 0.35
@export var body_height: float = 1.8

var _excluded: Array[RID] = []

func _init() -> void:
	# After the camera has been placed for the frame, whatever placed it.
	process_priority = 1000
	_native = GSNativeHooks.make(NATIVE_CLASS, "characters at the camera do not fade")
	_hooked = GSNativeHooks.overridden(self, GSCameraFade, HOOKS, "camera fade")


func add_excluded_object(rid: RID) -> void:
	if rid.is_valid() and not _excluded.has(rid):
		_excluded.append(rid)


func remove_excluded_object(rid: RID) -> void:
	_excluded.erase(rid)


func clear_excluded_objects() -> void:
	_excluded.clear()


func _process(delta: float) -> void:
	var camera := get_parent() as Node3D

	if camera == null or not camera.is_inside_tree():
		return

	var to := camera.global_position

	if focus != null and is_instance_valid(focus) and focus.is_inside_tree():
		to = focus.global_position

	update(camera.global_position, to, delta)


## One frame's fade, for a caller placing its own camera without this node's parent.
## Returns how many bodies are faded or fading.
# native-twin: GSSimCameraFade.update
func update(camera_position: Vector3, focus_position: Vector3, delta: float) -> int:
	if _native == null:
		return 0
	return _native.call(&"update", self, _world(), camera_position, focus_position, delta, _hooked)  # perf-lint: allow dynamic_call optional native class, once a frame


## Puts every faded body back as it was. Call on leaving, or when the camera stops being
## this player's.
# native-twin: GSSimCameraFade.release
func release() -> void:
	if _native != null:
		_native.call(&"release")  # perf-lint: allow dynamic_call optional native class, once when the camera is left


func _exit_tree() -> void:
	release()


## Puts [member bodies_fn]'s characters at the camera or on the line into [param wanted], body to amount. A subclass may
## override it to add, drop or change bodies; `super()` is the stock test.
# native-twin: GSSimCameraFade.analytic
func _analytic(camera_position: Vector3, focus_position: Vector3, wanted: Dictionary) -> void:
	if _native != null:
		_native.call(&"analytic", self, camera_position, focus_position, wanted)  # perf-lint: allow dynamic_call optional native class, a subclass's super()


func _world() -> World3D:
	var node := get_parent() as Node3D

	if node != null and node.is_inside_tree():
		return node.get_world_3d()

	return null


## How many bodies are faded or fading now.
# native-twin: GSSimCameraFade.count
func faded_count() -> int:
	return _native.call(&"count") if _native != null else 0  # perf-lint: allow dynamic_call optional native class, a check asks


## Whether this body (or its [member root_fn] root) is faded more than half.
# native-twin: GSSimCameraFade.amount
func is_faded(node: Node) -> bool:
	return node != null and _native != null and float(_native.call(&"amount", node)) > 0.5  # perf-lint: allow dynamic_call optional native class, a check asks


func describe() -> Dictionary:
	return {
		"fading": faded_count(),
		"focus": focus.name if focus != null and is_instance_valid(focus) else "",
		"mask": collision_mask,
		"near": near,
	}


func describe_lines() -> PackedStringArray:
	return PackedStringArray([
		"camera fade: %d bodies, near %.2f m, %s" % [
			faded_count(), near, "line to a focus" if focus != null else "near only",
		]
	])
