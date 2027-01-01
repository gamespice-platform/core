class_name GSRenderWarmup
extends GSSimRenderWarmupNode

## Draws every material a scene will need once, out of sight, so shaders compile under a cover (the
## Compatibility renderer compiles synchronously on first draw). Items sit on a tiny instance past the near plane.
## Variants it cannot reach (skinned) still stall; lights that appear in play are reached with [member light_passes]. Use: [code]add_items(collect(level))[/code], [code]start()[/code], await [signal finished].

const CHANNEL := "gs.render_warmup"
const _Keys := preload("gs_render_warmup_keys.gd")

## Emitted once the items have been drawn for [member frames] frames and removed.
signal finished(count: int)

## Frames the items stay up. Two: the first draw compiles, and a renderer that compiles a
## shadow or depth variant a frame later gets its second chance.
@export var frames: int = 2

## Items put up per round (each round stays [member frames] frames). One round of thousands is a
## single frame of seconds that no cover can animate through and a desktop calls "not responding".
## 0 draws everything at once.
@export var batch_size: int = 1000

## Milliseconds a round may cost its frame. Above 0, rounds start at [member first_batch] items, stop placing at half the budget, and are then sized from the measured draw cost per item, up to [member batch_size].
## An item is priced at the dearer of the last round's mean and the dearest seen lately; a round grows at most [member growth] times the last. One item dearer than the budget still takes its frame.
@export var budget_msec: float = 0.0
## A round whose first frame takes this long (ms) is logged with the items it drew, so a trace shows
## which materials and meshes cost the compile. 0 logs none.
@export var slow_round_msec: float = 100.0

## Seconds without a drawn frame after which [signal finished] fires anyway: a headless run or a
## hidden window never draws, and a cover waiting on this must not wait for ever.
@export var timeout_sec: float = 5.0

## Items in the first budgeted round, before any cost is measured (capped by [member batch_size]). One: an unmeasured round of 16 first-draw compiles was a 4.2 s frame in the web shell;
## later rounds grow from the measured cost, by at most [member growth].
@export var first_batch: int = FIRST_BATCH

## Most a budgeted round may grow over the last, as a factor. Cheap rounds (pipelines already compiled) make the
## per-item estimate tiny, and a round sized from that alone can land on a run of uncompiled ones. 0 = no limit.
@export var growth: float = GROWTH

## What each round that kept to the budget leaves of the dearest per-item cost seen, from 0 (forget it at once) to 1 (hold it for good: once one item outran the budget, every later round is one item).
## Below 1 trades frame bound for pace: in the web shell, decay 0.5 let cheap rounds forget a 1.4 s compile and grow to a 2.7 s round. Under a loading screen pace matters more; in play, hold it.
@export var dear_decay: float = DEAR_DECAY

## Skips an item whose pipeline [method item_key] says another queued item already compiles: a scene's hundreds of
## [BaseMaterial3D]s collapse to the few dozen distinct shaders, and drawing the second of a pair compiles nothing.
## Anything [method item_key] cannot key (a particle process material) is always kept. Off draws every item.
@export var dedupe: bool = true

## Draws the items that cost most to compile first, by [method item_cost]. The rounds start at [member first_batch] and double, so dear compiles land in small early rounds and the cheap bulk fills the large later ones.
## Equal estimates keep their queue order. Off (the default: a software-GL A/B showed no gain beyond noise) draws in queue order.
@export var dear_first: bool = false

## Stays on whichever camera the viewport has: the warm-up is a top-level node that copies that camera's pose every
## frame, so it may be parented to anything (a gate outliving a camera swap) and never goes with a camera that is freed.
## Off (default) places the items in front of the parent [Camera3D], or where this node is.
@export var follow_camera: bool = false

## Render layer (1 to 20) the items are put on; 0 leaves them on the default layer. [method put_offstage] sets it, so
## a stage camera that sees only this layer draws the items and nothing else of the world.
@export_range(0, 20) var layer: int = 0

## Started under a viewport whose 3D is off ([member Viewport.disable_3d], a cover hiding the world), the warm-up
## puts its items on layer 20 and draws them in a stage of its own that shares the world (as [method put_offstage]):
## under a camera that draws nothing they would never compile, and land all at once on the first frame the world shows.
## Off leaves them under the dark camera until [member timeout_sec].
@export var offstage_when_3d_off: bool = true

## Light kinds the queue is drawn again under after the plain pass, a tiny dim light of that kind on the items: a lit program is specialised by
## whether an omni or spot light reaches it, so a muzzle flash first lit in play compiled every material it touched (ZZ web: 28 programs, 2.5 s).
## Omni and Spot together add a pass under one of each; Shadowed adds a shadow-casting pass per kind. 0: plain only.
@export_flags("Omni", "Spot", "Shadowed") var light_passes: int = 0

## [member light_passes] bits.
const LIGHT_OMNI := 1
const LIGHT_SPOT := 2
const LIGHT_SHADOW := 4
## Reach of a light pass's light, in metres: the items and nothing else of the world.
const LIGHT_RANGE := 0.05
## Energy of a light pass's light: lit (a light of 0 may be culled), never seen.
const LIGHT_ENERGY := 0.01

## Default [member first_batch].
const FIRST_BATCH := 1
## Default [member growth].
const GROWTH := 2.0
## Default [member dear_decay].
const DEAR_DECAY := 0.5
## Fewest items a budgeted round places. One: a round must make progress, and each further item dearer than the
## budget is another budget's worth over it.
const MIN_BATCH := 1

## Side of each instance, in metres. Small enough to be invisible at the near plane.
const SIZE := 0.0005
## Pixels of the [method put_offstage] stage: what compiles is per pipeline, not per pixel.
const STAGE_SIZE := Vector2i(64, 64)

var _items: Array = []
var _seen := {}
var _keys := {}  # pipeline key -> true, for the items queued
var _key_cache := {}  # material instance id -> key
var _skipped := 0  # items dropped as another's pipeline
var _drawn := 0
var _next := 0
var _placed := 0
var _started := false
var _done := false
var _start_msec := 0
var _quad: QuadMesh = null
var _proxied := {}
var _rounds := 0
var _cap := 0  # items the next budgeted round places
var _round_placed := 0
var _round_usec := 0  # when the current round was placed
var _round_first := 0  # index of the round's first item
var _draw_usec := 0  # the last frame_post_draw
var _first_cost_usec := 0  # placing to first draw of the current round
var _base_usec := -1  # cheapest frame with nothing new placed: the frame without the warm-up
var _dear_usec := 0.0  # dearest per-item cost seen lately; halved by each round that kept to the budget
var _longest_usec := 0  # dearest round's first frame
var _longest_items := 0  # and the items it held
var _over_rounds := 0  # rounds whose first frame passed the budget
var _frames_total := 0  # frames drawn since start
var _offset := 0.06  # metres past the camera
var _own_stage: SubViewport = null  # the stage start() made because the viewport's 3D was off
var _own_stage_cam: Camera3D = null
var _own_stage_src: Camera3D = null  # the camera whose pose it copies
var _passes: Array[int] = []  # light passes after the plain one, as light_pass_list
var _pass := 0  # light passes begun
var _pass_lights: Array[Light3D] = []  # the current pass's lights, kept while its rounds are cleared

## A mesh with more surfaces than this is drawn as one triangle per distinct material and
## vertex format, not as itself: a converted map is thousands of meshes, so drawing each
## was a ~18000-call frame. Zero: every mesh is warmed once per pipeline.
const PROXY_SURFACES := 0


## Every [Material] and [Mesh] a subtree draws: geometry's surface and override materials,
## and particles' process and draw-pass materials. [param into] dedupes across calls.
## [param skip_hidden] leaves out a hidden [Node3D] and its whole subtree: a game that folds its
## boxes into batches keeps the hidden originals for picking, one mesh each (Playlot: ~48k items, ~2k drawn).
## Off by default, because a game also warms effects it keeps hidden until they fire.
static func collect(root: Node, into: Array = [], skip_hidden: bool = false) -> Array:
	if root == null:
		return into
	var seen := {}
	for item: Variant in into:
		seen[item] = true
	var stack: Array[Node] = [root]
	while not stack.is_empty():
		var node: Node = stack.pop_back()
		if skip_hidden and node is Node3D and not (node as Node3D).visible:
			continue
		stack.append_array(node.get_children())
		var found: Array = []
		if node is MeshInstance3D:
			var mi := node as MeshInstance3D
			if mi.mesh != null:
				found.append(mi.mesh)
				for i in mi.mesh.get_surface_count():
					found.append(mi.get_active_material(i))
		if node is GeometryInstance3D:
			found.append((node as GeometryInstance3D).material_override)
			found.append((node as GeometryInstance3D).material_overlay)
		if node is MultiMeshInstance3D:
			var mm := (node as MultiMeshInstance3D).multimesh
			if mm != null and mm.mesh != null:
				found.append(mm)
		if node is GPUParticles3D:
			var gp := node as GPUParticles3D
			found.append(gp.process_material)
			for i in gp.draw_passes:
				found.append(gp.get_draw_pass_mesh(i))
		elif node is CPUParticles3D:
			found.append((node as CPUParticles3D).mesh)
		for item: Variant in found:
			if item != null and not seen.has(item):
				seen[item] = true
				into.append(item)
	return into


## Queues [Material]s, [Mesh]es, [MultiMesh]es (drawn instanced, one instance) and [ParticleProcessMaterial]s
## (anything else is ignored).
## Call before [method start].
func add_items(items: Array) -> void:
	for item: Variant in items:
		if (item is Material or item is Mesh or (item is MultiMesh and (item as MultiMesh).mesh != null)) and not _seen.has(item):
			_seen[item] = true
			if dedupe:
				var key := item_key(item, _key_cache)
				if key != "":
					if _keys.has(key):
						_skipped += 1
						continue
					_keys[key] = true
			_items.append(item)


## What decides the pipeline [param item] compiles: gs_render_warmup_keys.gd.
static func item_key(item: Variant, cache: Dictionary = {}) -> String:
	return _Keys.item_key(item, cache)


## A relative estimate of what [param item] costs the frame that first draws it: gs_render_warmup_keys.gd.
static func item_cost(item: Variant) -> float:
	return _Keys.item_cost(item)


func item_count() -> int:
	return _items.size()


## The queued items, in queue order (a copy).
func queued_items() -> Array:
	return _items.duplicate()


## Items [method add_items] dropped because another queued item compiles the same pipeline.
func skipped_count() -> int:
	return _skipped


## Puts every item in front of the parent camera (or wherever this node is) and starts
## counting frames. Called with nothing queued, it finishes on the next frame.
func start() -> void:
	if _started:
		return
	_started = true
	_start_msec = Time.get_ticks_msec()
	if dear_first:
		_order_by_cost()
	if not _items.is_empty():
		_passes = light_pass_list(light_passes)
	var cam := _camera()
	if offstage_when_3d_off and layer == 0 and cam != null and is_inside_tree() and get_viewport().disable_3d:
		_stage_self(cam)
	var near := cam.near if cam != null else 0.05
	_offset = near + 0.01
	if follow_camera:
		top_level = true
		_follow()
	else:
		# Just past the near plane, centred: inside every frustum, behind nothing.
		position = Vector3(0.0, 0.0, -_offset)
	_quad = QuadMesh.new()
	_quad.size = Vector2(SIZE, SIZE)
	if growth < 0.0 or (growth > 0.0 and growth < 1.0):
		GSLog.warn(CHANNEL, "growth %.2f cannot grow a round; use 1 or more, or 0 for no limit" % growth, {"growth": growth})
	if dear_decay < 0.0 or dear_decay > 1.0:
		GSLog.warn(CHANNEL, "dear_decay %.2f is outside 0..1; 0 forgets a dear item at once, 1 holds it" % dear_decay, {"dear_decay": dear_decay})
	var _c := RenderingServer.frame_post_draw.connect(_on_drawn)
	var first := maxi(first_batch, 1)
	_cap = first if batch_size <= 0 else mini(first, batch_size)
	_draw_usec = Time.get_ticks_usec()
	if not _items.is_empty():
		GSLoadProgress.report(GSLoadProgress.MATERIALS, 0, _total())
	_place_batch()
	GSLog.debug(CHANNEL, "warming %d materials and meshes" % _items.size(), {"items": _items.size(), "batch": batch_size, "budget_msec": budget_msec})


func _camera() -> Camera3D:
	if follow_camera:
		return get_viewport().get_camera_3d() if is_inside_tree() else null
	return get_parent() as Camera3D


## Puts this node just past the near plane of the viewport's camera (follow_camera only; no camera: stays put).
func _follow() -> void:
	var cam := get_viewport().get_camera_3d() if is_inside_tree() else null
	if cam != null:
		global_transform = cam.global_transform.translated_local(Vector3(0.0, 0.0, -_offset))


## Stops without drawing the rest and without the "freed with items never drawn" warning: the caller chose it.
## [signal finished] does not fire.
func cancel() -> void:
	if _started and not _done:
		GSLoadProgress.finish(GSLoadProgress.MATERIALS)
	_done = true
	if RenderingServer.frame_post_draw.is_connected(_on_drawn):
		RenderingServer.frame_post_draw.disconnect(_on_drawn)
	if is_inside_tree():
		queue_free()
	else:
		# Not a bare free(): a release (web) template has no free() in self's
		# method table, so the whole script fails to parse there, and a node
		# cannot free itself inside its own call anyway ("object is locked").
		call_deferred(&"free")


## True from [method start] until it finishes or is cancelled.
func is_running() -> bool:
	return _started and not _done


## Sorts the queue by [method item_cost], dearest first, equal costs in queue order.
func _order_by_cost() -> void:
	var rows: Array = []
	for i in _items.size():
		rows.append([item_cost(_items[i]), i])
	rows.sort_custom(func(a: Array, b: Array) -> bool: return a[0] > b[0] or (a[0] == b[0] and a[1] < b[1]))
	var sorted: Array = []
	for row: Array in rows:
		sorted.append(_items[row[1]])
	_items = sorted


## Rounds the items are drawn in. With [member budget_msec] the size follows the measured cost,
## so this is the rounds placed so far.
func batch_count() -> int:
	if budget_msec > 0.0:
		return maxi(_rounds, 1)
	if batch_size <= 0 or _items.is_empty():
		return 1
	return ceili(float(_items.size()) / float(batch_size))


## Puts the next round up and returns how many were placed: [member batch_size] items, or under a
## budget, [member _cap] instances or half the budget's time, whichever comes first.
# hot-script: rules runs while loading, connecting or on a web request. Per-tick work here: WRITE IT IN RUST.
func _place_batch() -> int:
	var budgeted := budget_msec > 0.0
	var end := _items.size() if batch_size <= 0 or budgeted else mini(_next + batch_size, _items.size())
	var t0 := Time.get_ticks_usec()
	var stop_usec := t0 + int(budget_msec * 500.0)
	_round_usec = t0
	_round_first = _next
	_rounds += 1
	var i := 0
	while _next < end:
		if budgeted and i > 0 and (i >= _cap or Time.get_ticks_usec() > stop_usec):
			break
		var node := _instance_for(_items[_next])
		_next += 1
		if node == null:
			continue
		# Spread a little so no two share a depth (a renderer may skip one fully hidden
		# behind another of the same pass); still well under a pixel apart.
		node.position = Vector3(float(i & 7) * SIZE, float((i >> 3) & 7) * SIZE, -float(i >> 6) * SIZE)
		add_child(node)
		i += 1
	_placed += i
	_round_placed = i
	return i


# hot-script: rules runs while loading, connecting or on a web request. Per-tick work here: WRITE IT IN RUST.
func _instance_for(item: Variant) -> Node3D:
	if item is ParticleProcessMaterial or (item is ShaderMaterial and (item as ShaderMaterial).shader != null and (item as ShaderMaterial).shader.get_mode() == Shader.MODE_PARTICLES):
		var gp := GPUParticles3D.new()
		gp.process_material = item
		gp.amount = 1
		gp.draw_pass_1 = _quad
		gp.emitting = true
		gp.visibility_aabb = AABB(Vector3.ONE * -0.01, Vector3.ONE * 0.02)
		if layer > 0:
			gp.layers = 1 << (layer - 1)
		return gp
	# The instance is made only once there is something to draw: one made and then dropped would
	# be an orphan node for the life of the process (420 per world build in mg-wipeout).
	if item is MultiMesh:
		var src_mm := item as MultiMesh
		var inner := src_mm.mesh
		if inner.get_surface_count() > PROXY_SURFACES:
			inner = _proxy_for(inner)
			if inner == null:
				return null
		# One instance in the source's instance format: the game's own multimesh may hold thousands.
		var one := MultiMesh.new()
		one.transform_format = src_mm.transform_format
		one.use_colors = src_mm.use_colors
		one.use_custom_data = src_mm.use_custom_data
		one.mesh = inner
		one.instance_count = 1
		var mk := SIZE / maxf(inner.get_aabb().get_longest_axis_size(), 0.001)
		var basis := Basis.from_scale(Vector3(mk, mk, mk))
		var centre := -inner.get_aabb().get_center() * mk
		if one.transform_format == MultiMesh.TRANSFORM_2D:
			one.set_instance_transform_2d(0, Transform2D(0.0, Vector2(mk, mk), 0.0, Vector2(centre.x, centre.y)))
		else:
			one.set_instance_transform(0, Transform3D(basis, centre))
		if one.use_colors:
			one.set_instance_color(0, Color.WHITE)
		if one.use_custom_data:
			one.set_instance_custom_data(0, Color(0.0, 0.0, 0.0, 0.0))
		var mmi := MultiMeshInstance3D.new()
		mmi.multimesh = one
		mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON
		if layer > 0:
			mmi.layers = 1 << (layer - 1)
		return mmi
	if item is Mesh:
		var mesh := item as Mesh
		if mesh.get_surface_count() > PROXY_SURFACES:
			mesh = _proxy_for(mesh)
			if mesh == null:
				return null
		var mi := _new_instance()
		mi.mesh = mesh
		# A mesh is drawn as itself (its vertex format is part of the variant), shrunk to
		# the same size as a quad.
		var extent := mesh.get_aabb().get_longest_axis_size()
		var k := SIZE / maxf(extent, 0.001)
		mi.scale = Vector3(k, k, k)
		mi.position -= mesh.get_aabb().get_center() * k
		return mi
	if item is Material:
		var mi := _new_instance()
		mi.mesh = _quad
		mi.material_override = item
		return mi
	return null


# hot-script: rules runs while loading, connecting or on a web request. Per-tick work here: WRITE IT IN RUST.
func _new_instance() -> MeshInstance3D:
	var mi := MeshInstance3D.new()
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON
	if layer > 0:
		mi.layers = 1 << (layer - 1)
	return mi


## Puts this warm-up (not started yet) on a hidden stage: a [SubViewport] that shares [param viewport]'s world and
## lights but whose camera, at the pose and lens of [param viewport]'s camera, sees only [param on_layer]. Its items
## compile there, a budgeted round a frame, while [param viewport] keeps its 3D off ([member Viewport.disable_3d]):
## a cover lifted off a world drawn behind it for the first time froze the web page 6-7 s in one frame compiling
## every shader at once (ZZ, hide-n-seek, prop-hunt). The stage goes with the warm-up. Returns the stage, or null
## (and leaves this alone) when [param viewport] has no 3D camera. Not from a [code]_ready[/code] under
## [param viewport] itself: it cannot take a child while it is adding its own.
func put_offstage(viewport: Viewport, on_layer: int = 20) -> SubViewport:
	var src := viewport.get_camera_3d() if viewport != null else null
	if src == null or is_inside_tree():
		return null
	layer = clampi(on_layer, 1, 20)
	var stage := _make_stage(viewport, src)
	var cam := stage.get_child(0) as Camera3D
	cam.add_child(self)
	viewport.add_child(stage)
	cam.global_transform = src.global_transform
	cam.current = true
	tree_exited.connect(stage.queue_free, CONNECT_ONE_SHOT)
	return stage


## The stage for a warm-up already in the tree under [param src] while its viewport's 3D is off: a child of
## this node (so it goes with it, and adding it never touches a viewport busy adding its own children) whose
## camera follows [param src] each frame.
func _stage_self(src: Camera3D) -> void:
	layer = 20
	_own_stage = _make_stage(get_viewport(), src)
	_own_stage_cam = _own_stage.get_child(0) as Camera3D
	_own_stage_src = src
	add_child(_own_stage)
	_own_stage_cam.global_transform = src.global_transform
	_own_stage_cam.current = true
	GSLog.debug(CHANNEL, "viewport 3D is off: warming on a stage of its own", {"layer": layer})


## A [SubViewport] sharing [param viewport]'s world and pipeline settings, with one camera at [param src]'s lens that sees only [member layer].
func _make_stage(viewport: Viewport, src: Camera3D) -> SubViewport:
	var stage := SubViewport.new()
	stage.name = "GSRenderWarmupStage"
	stage.world_3d = viewport.find_world_3d()
	stage.size = STAGE_SIZE
	stage.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	# The pipeline variants a viewport picks: the same shadow atlas and anti-aliasing as the one the game draws to.
	stage.msaa_3d = viewport.msaa_3d
	stage.screen_space_aa = viewport.screen_space_aa
	stage.positional_shadow_atlas_size = viewport.positional_shadow_atlas_size
	stage.positional_shadow_atlas_16_bits = viewport.positional_shadow_atlas_16_bits
	# The Compatibility renderer tonemaps in the scene shader (APPLY_TONEMAPPING) only when the viewport is not
	# scaled; GameSpice FX scales the game's viewport (render scale, dynamic resolution), so a stage left at 1:1
	# compiled every material in the other variant and the world recompiled all of them the frame the cover
	# lifted (27-34 programs, 2.3-3.5 s on the web in ZZ, hide-n-seek and prop-hunt).
	stage.scaling_3d_mode = viewport.scaling_3d_mode
	stage.scaling_3d_scale = viewport.scaling_3d_scale
	stage.use_hdr_2d = viewport.use_hdr_2d
	stage.process_mode = Node.PROCESS_MODE_ALWAYS
	var cam := Camera3D.new()
	cam.cull_mask = 1 << (layer - 1)
	cam.projection = src.projection
	cam.fov = src.fov
	cam.size = src.size
	cam.near = src.near
	cam.far = src.far
	cam.keep_aspect = src.keep_aspect
	cam.environment = src.environment
	cam.attributes = src.attributes
	cam.top_level = true
	stage.add_child(cam)
	return stage


## One triangle of each surface whose (material, vertex format) has not been drawn yet, in the
## surface's own format so its pipeline is the one the full mesh will use. Null if nothing is new.
# hot-script: rules runs while loading, connecting or on a web request. Per-tick work here: WRITE IT IN RUST.
func _proxy_for(source: Mesh) -> ArrayMesh:
	var mesh := source
	if not (source is ArrayMesh):
		# A primitive mesh has no surface format; an array copy of it does.
		var copy := ArrayMesh.new()
		for i in source.get_surface_count():
			copy.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, source.surface_get_arrays(i))
			copy.surface_set_material(i, source.surface_get_material(i))
		mesh = copy
	var out := ArrayMesh.new()
	for i in mesh.get_surface_count():
		if mesh.surface_get_primitive_type(i) != Mesh.PRIMITIVE_TRIANGLES:
			continue
		var fmt: int = mesh.surface_get_format(i)
		var mat := mesh.surface_get_material(i)
		var key := [mat.get_instance_id() if mat != null else 0, fmt]
		if _proxied.has(key):
			continue
		var arrays := _first_triangle(mesh.surface_get_arrays(i))
		if arrays.is_empty():
			continue
		_proxied[key] = true
		out.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays, [], {}, fmt & ~Mesh.ARRAY_FORMAT_INDEX)
		out.surface_set_material(out.get_surface_count() - 1, mat)
	return out if out.get_surface_count() > 0 else null


## The first triangle of a surface's arrays, every per-vertex array cut to its three vertices and
## moved to the origin; empty when the surface has fewer than three.
# hot-script: rules runs while loading, connecting or on a web request. Per-tick work here: WRITE IT IN RUST.
static func _first_triangle(arrays: Array) -> Array:
	var verts: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
	var count := verts.size()
	if count < 3:
		return []
	var picks: Array[int] = [0, 1, 2]
	var index: Variant = arrays[Mesh.ARRAY_INDEX]
	if index != null and (index as PackedInt32Array).size() >= 3:
		var idx := index as PackedInt32Array
		picks = [idx[0], idx[1], idx[2]]
	var out: Array = []
	out.resize(Mesh.ARRAY_MAX)
	for k in Mesh.ARRAY_MAX:
		var src: Variant = arrays[k]
		if src == null or k == Mesh.ARRAY_INDEX or (src as Variant).size() == 0:
			continue
		var stride: int = (src as Variant).size() / count
		var cut: Variant = src.slice(0, 0)
		for v in picks:
			cut.append_array(src.slice(v * stride, (v + 1) * stride))
		out[k] = cut
	var base: Vector3 = verts[picks[0]]
	var moved := PackedVector3Array()
	for v in picks:
		moved.append(verts[v] - base)
	out[Mesh.ARRAY_VERTEX] = moved
	return out


## Names the items of the round just drawn (resource path, else class and name) for the slow-round line.
# hot-script: rules runs while loading, connecting or on a web request. Per-tick work here: WRITE IT IN RUST.
func _log_slow_round(cost_usec: int) -> void:
	var names: Array[String] = []
	for i in range(_round_first, mini(_next, _items.size())):
		var item: Variant = _items[i]
		var label := str(item)
		if item is Resource:
			var res := item as Resource
			label = "%s %s" % [res.get_class(), res.resource_path if res.resource_path != "" else res.resource_name]
			if res is ShaderMaterial and (res as ShaderMaterial).shader != null:
				label += " shader=" + (res as ShaderMaterial).shader.resource_path
		names.append(label)
		if names.size() >= 8:
			break
	GSLog.info(CHANNEL, "slow warm-up round %d: %.0f ms for %d items: %s" % [_rounds, cost_usec / 1000.0, _round_placed, " | ".join(names)], {"round": _rounds, "msec": cost_usec / 1000.0})


# hot-script: rules runs while loading, connecting or on a web request. Per-tick work here: WRITE IT IN RUST.
func _on_drawn() -> void:
	_start_msec = Time.get_ticks_msec()
	var now := Time.get_ticks_usec()
	if _drawn == 0:
		_first_cost_usec = now - _round_usec
		if _first_cost_usec > _longest_usec:
			_longest_usec = _first_cost_usec
			_longest_items = _round_placed
		if budget_msec > 0.0 and _first_cost_usec > int(budget_msec * 1000.0):
			_over_rounds += 1
		if slow_round_msec > 0.0 and _first_cost_usec >= int(slow_round_msec * 1000.0):
			_log_slow_round(_first_cost_usec)
	elif _base_usec < 0 or now - _draw_usec < _base_usec:
		_base_usec = now - _draw_usec
	_draw_usec = now
	_drawn += 1
	_frames_total += 1
	if _drawn < frames:
		return
	var pass_done := _next >= _items.size()
	if pass_done and _pass >= _passes.size():
		_finish()
		return
	_drawn = 0
	for child in get_children():
		if child != _own_stage and not (child is Light3D and _pass_lights.has(child as Light3D)):
			child.queue_free()
	if pass_done:
		_begin_light_pass()
	GSLoadProgress.report(GSLoadProgress.MATERIALS, _done_count(), _total())
	if budget_msec > 0.0:
		_resize()
	_place_batch()


## Sizes the next budgeted round from the last: its first frame less the cheapest frame seen is
## what its items cost, and the budget less that frame is the room they get. Each item is priced at the
## dearer of that mean and the dearest seen lately, so one cheap round cannot size the next for a run of compiles.
# hot-script: rules runs while loading, connecting or on a web request. Per-tick work here: WRITE IT IN RUST.
func _resize() -> void:
	if _round_placed <= 0:
		return
	var base := maxi(_base_usec, 0)
	# A device whose bare frame already passes the budget still gives the warm-up half of it, or one item a
	# round would be the whole pace.
	var room := maxf(budget_msec * 1000.0 - float(base), budget_msec * 500.0)
	var cost := float(_first_cost_usec - base)
	var mean := maxf(cost / float(_round_placed), 1.0)
	if cost > room:
		_dear_usec = maxf(_dear_usec, mean)
	else:
		_dear_usec *= dear_decay
	var per_item := maxf(mean, _dear_usec)
	var n := int(room / per_item)
	if growth > 0.0:
		n = mini(n, int(float(_round_placed) * growth))
	_cap = maxi(n, MIN_BATCH)
	if batch_size > 0:
		_cap = mini(_cap, batch_size)


# hot-script: rules runs while loading, connecting or on a web request. Per-tick work here: WRITE IT IN RUST.
func _finish() -> void:
	if _done:
		return
	_done = true
	GSLoadProgress.finish(GSLoadProgress.MATERIALS)
	if RenderingServer.frame_post_draw.is_connected(_on_drawn):
		RenderingServer.frame_post_draw.disconnect(_on_drawn)
	# A renderer that drew and then stopped (a hidden tab) leaves items to compile in play; headless never drew.
	if _frames_total > 0 and left() > 0:
		GSLog.warn(CHANNEL, "warm-up timed out with items never drawn (left and items in the context); they will compile on first use", describe())
	finished.emit(_placed)
	queue_free()


func _exit_tree() -> void:
	if RenderingServer.frame_post_draw.is_connected(_on_drawn):
		RenderingServer.frame_post_draw.disconnect(_on_drawn)
	# Freed before its last round went up (its camera went away): those items compile on first use instead.
	if _started and not _done:
		GSLoadProgress.finish(GSLoadProgress.MATERIALS)
	if _started and not _done and left() > 0:
		GSLog.warn(CHANNEL, "warm-up freed with %d of %d items never drawn; they will compile on first use" % [left(), _items.size()], describe())


## Items not put up yet, counting the light passes still to come.
# hot-script: rules runs while loading, connecting or on a web request. Per-tick work here: WRITE IT IN RUST.
func left() -> int:
	return _items.size() - _next + _items.size() * (_passes.size() - _pass)


## Item draws in all passes: the plain one and each light pass.
func _total() -> int:
	return _items.size() * (1 + _passes.size())


# hot-script: rules runs while loading, connecting or on a web request. Per-tick work here: WRITE IT IN RUST.
func _done_count() -> int:
	return _items.size() * _pass + _next


## The light passes [param flags] ([member light_passes]) asks for, in draw order: each entry the
## [constant LIGHT_OMNI]/[constant LIGHT_SPOT] lights it puts up, with [constant LIGHT_SHADOW] when they cast shadows.
static func light_pass_list(flags: int) -> Array[int]:
	var out: Array[int] = []
	var kinds := flags & (LIGHT_OMNI | LIGHT_SPOT)
	for kind: int in [LIGHT_OMNI, LIGHT_SPOT]:
		if kinds & kind:
			out.append(kind)
	if kinds == LIGHT_OMNI | LIGHT_SPOT:
		out.append(kinds)
	if flags & LIGHT_SHADOW:
		for kind: int in [LIGHT_OMNI, LIGHT_SPOT]:
			if kinds & kind:
				out.append(kind | LIGHT_SHADOW)
	return out


## Light passes begun so far (0 during the plain pass).
func light_pass() -> int:
	return _pass


## Starts the next light pass: the last pass's lights go, this one's go up, and the queue is drawn from the top.
## Meshes are proxied again: a proxy is made only for a (material, format) not drawn yet, and every one was.
# hot-script: rules runs while loading, connecting or on a web request. Per-tick work here: WRITE IT IN RUST.
func _begin_light_pass() -> void:
	for light in _pass_lights:
		if is_instance_valid(light):
			light.queue_free()
	_pass_lights.clear()
	var lights := _passes[_pass]
	_pass += 1
	_next = 0
	_proxied.clear()
	var shadowed := (lights & LIGHT_SHADOW) != 0
	for kind: int in [LIGHT_OMNI, LIGHT_SPOT]:
		if lights & kind:
			var light := _pass_light(kind, shadowed)
			add_child(light)
			_pass_lights.append(light)
	GSLog.debug(CHANNEL, "drawing the queue again under a light", {"pass": _pass, "of": _passes.size(), "lights": lights})


## A light of [param kind] at the near plane facing the items, reaching them and nothing past them.
# hot-script: rules runs while loading, connecting or on a web request. Per-tick work here: WRITE IT IN RUST.
func _pass_light(kind: int, shadowed: bool) -> Light3D:
	var light: Light3D
	if kind == LIGHT_SPOT:
		var spot := SpotLight3D.new()
		spot.spot_range = LIGHT_RANGE
		spot.spot_angle = 60.0
		light = spot
	else:
		var omni := OmniLight3D.new()
		omni.omni_range = LIGHT_RANGE
		light = omni
	light.name = "WarmLight"
	light.light_energy = LIGHT_ENERGY
	light.shadow_enabled = shadowed
	if layer > 0:
		light.layers = 1 << (layer - 1)
		light.light_cull_mask = 1 << (layer - 1)
	# 1 cm towards the camera from the first item, a little off its axis: the items are lit, and a spot (facing -Z) faces them.
	light.position = Vector3(2.0 * SIZE, 2.0 * SIZE, 0.01)
	return light


func describe() -> Dictionary:
	return {"items": _items.size(), "deduped": _skipped, "started": _started, "drawn_frames": _drawn, "done": _done, "rounds": _rounds, "placed": _placed, "left": left(), "budget_msec": budget_msec, "longest_round_ms": snappedf(_longest_usec / 1000.0, 0.1), "longest_round_items": _longest_items, "over_budget_rounds": _over_rounds, "light_passes": _passes.size(), "light_pass": _pass}
