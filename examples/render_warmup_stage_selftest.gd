extends Node3D

## [method GSRenderWarmup.put_offstage]: the items draw in a hidden stage that shares the world and sees only their
## layer, so a cover can keep the world's 3D off while they compile; the stage goes with the warm-up.

const CHECKS := 14

var _passed := 0
var _failed := 0


func _ready() -> void:
	GSLog.set_level(GSLog.Level.ERROR)
	print("gs-core render warm-up stage self-test")
	var cam := Camera3D.new()
	cam.fov = 61.0
	cam.near = 0.2
	add_child(cam)
	cam.make_current()
	cam.global_position = Vector3(4, 2, -1)
	# The root is busy adding its children during _ready: a stage can only be added a frame later.
	await get_tree().process_frame
	var vp := get_viewport()
	# A scaled viewport (GameSpice FX render scale) picks other scene shader variants: the stage must match it.
	var was_mode := vp.scaling_3d_mode
	var was_scale := vp.scaling_3d_scale
	vp.scaling_3d_mode = Viewport.SCALING_3D_MODE_BILINEAR
	vp.scaling_3d_scale = 0.75
	var warm := GSRenderWarmup.new()
	warm.timeout_sec = 0.3
	var stage := warm.put_offstage(vp, 19)
	_check(stage != null and stage.world_3d == vp.find_world_3d() and stage.get_parent() == vp, "the stage shares the viewport's world")
	var stage_cam := warm.get_parent() as Camera3D
	_check(stage_cam != null and stage_cam.cull_mask == 1 << 18 and is_equal_approx(stage_cam.fov, 61.0) and is_equal_approx(stage_cam.near, 0.2) and stage_cam.global_position.is_equal_approx(cam.global_position), "its camera sees only the warm layer, at the game camera's pose and lens")
	_check(vp.get_camera_3d() == cam, "the game's camera stays the viewport's")
	_check(stage != null and stage.scaling_3d_mode == Viewport.SCALING_3D_MODE_BILINEAR and is_equal_approx(stage.scaling_3d_scale, 0.75) and stage.use_hdr_2d == vp.use_hdr_2d, "the stage copies the viewport's 3D scaling")
	vp.scaling_3d_mode = was_mode
	vp.scaling_3d_scale = was_scale
	warm.add_items([StandardMaterial3D.new(), BoxMesh.new()])
	warm.start()
	var layered := warm.get_children().all(func(n: Node) -> bool: return (n as VisualInstance3D).layers == 1 << 18)
	_check(warm.get_child_count() >= 1 and layered, "its items are on that layer only")
	var bare := GSRenderWarmup.new()
	_check(bare.put_offstage(null) == null, "no viewport, no stage")
	bare.free()
	await warm.finished
	await get_tree().process_frame
	await get_tree().process_frame
	_check(not is_instance_valid(stage), "the stage is freed with the warm-up")
	# Started under the game camera while the viewport's 3D is off: it stages itself.
	vp.disable_3d = true
	var dark := GSRenderWarmup.new()
	dark.timeout_sec = 0.3
	cam.add_child(dark)
	dark.add_items([StandardMaterial3D.new()])
	dark.start()
	var own := dark.get_node_or_null(^"GSRenderWarmupStage") as SubViewport
	var own_cam := own.get_child(0) as Camera3D if own != null else null
	_check(own != null and own.world_3d == vp.find_world_3d() and own_cam != null and own_cam.cull_mask == 1 << 19 and dark.layer == 20, "3D off: it draws on a stage of its own, seeing only layer 20")
	_check(vp.get_camera_3d() == cam, "the game's camera stays the viewport's under a self-staged warm-up")
	await warm_or_frames(dark)
	_check(not is_instance_valid(own), "its own stage goes with it")
	vp.disable_3d = false
	var lit := GSRenderWarmup.new()
	cam.add_child(lit)
	lit.add_items([StandardMaterial3D.new()])
	lit.start()
	_check(lit.get_node_or_null(^"GSRenderWarmupStage") == null and lit.layer == 0, "3D on: no stage, default layer")
	lit.cancel()
	_test_multimesh(cam)
	_test_primitive_keys()
	cam.queue_free()
	print("%d passed, %d failed" % [_passed, _failed])
	if _passed + _failed != CHECKS:
		print("ERROR: %d checks ran, %d expected" % [_passed + _failed, CHECKS])
	get_tree().quit(0 if _failed == 0 and _passed == CHECKS else 1)


## Waits for [param warm] to finish, then two frames for its queue_free.
func warm_or_frames(warm: GSRenderWarmup) -> void:
	if is_instance_valid(warm) and warm.is_running():
		await warm.finished
	await get_tree().process_frame
	await get_tree().process_frame


func _check(condition: bool, what: String) -> void:
	if condition:
		_passed += 1
	else:
		_failed += 1
	print("  %s  %s" % ["ok  " if condition else "FAIL", what])


## A MultiMesh draws instanced, a shader variant of its own: collected from its node, drawn as one instance.
## A solid primitive's layout is read once per class and uv2 setting: any size keys alike, uv2 and class apart.
func _test_primitive_keys() -> void:
	var small := BoxMesh.new()
	var big := BoxMesh.new()
	big.size = Vector3(9.0, 0.6, 9.0)
	var uv2 := BoxMesh.new()
	uv2.add_uv2 = true
	var first := GSRenderWarmup.item_key(uv2)
	_check(GSRenderWarmup.item_key(small) == GSRenderWarmup.item_key(big) and first != GSRenderWarmup.item_key(small)
		and GSRenderWarmup.item_key(uv2) == first and GSRenderWarmup.item_key(CylinderMesh.new()) != GSRenderWarmup.item_key(small),
		"primitive meshes key by class and uv2, not size, cached or not")


func _test_multimesh(cam: Camera3D) -> void:
	var many := MultiMesh.new()
	many.transform_format = MultiMesh.TRANSFORM_3D
	many.use_colors = true
	many.mesh = BoxMesh.new()
	many.instance_count = 64
	var mmi := MultiMeshInstance3D.new()
	mmi.multimesh = many
	add_child(mmi)
	var found := GSRenderWarmup.collect(mmi)
	_check(found.has(many) and GSRenderWarmup.item_key(many).begins_with("multimesh:") and GSRenderWarmup.item_key(many) != GSRenderWarmup.item_key(many.mesh), "collect takes a MultiMesh, keyed apart from its mesh")
	var inst := GSRenderWarmup.new()
	inst.layer = 18
	cam.add_child(inst)
	inst.add_items([many])
	inst.start()
	var drawn := inst.get_child(0) as MultiMeshInstance3D if inst.get_child_count() > 0 else null
	_check(drawn != null and drawn.multimesh != many and drawn.multimesh.instance_count == 1 and drawn.multimesh.use_colors and drawn.multimesh.mesh != null and drawn.layers == 1 << 17, "a MultiMesh is drawn as one instance in its own format, on the warm layer")
	inst.cancel()
	mmi.queue_free()
