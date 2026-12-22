extends RefCounted

## The camera suite's crowd section: a game's own crowd test runs with native on, and both sides pick the same bodies.


class OwnCrowd extends GSCameraFade:
	var asked := 0

	func _analytic(camera_position: Vector3, focus_position: Vector3, wanted: Dictionary) -> void:
		asked += 1
		super(camera_position, focus_position, wanted)


func run(suite: Node) -> void:
	suite._section("The native crowd test fades whom the script fades, and an override still runs")
	var crowd: Array[Node3D] = []
	for i in 200:
		var body := Node3D.new()
		body.position = Vector3(-90.0 + (i % 20) * 0.13, -1.0 + (i % 7) * 0.31, (i / 20) * 0.5)
		body.visible = i % 11 != 0
		suite.add_child(body)
		crowd.append(body)
	var stock := GSCameraFade.new()
	var own := OwnCrowd.new()
	for fade: GSCameraFade in [stock, own]:
		fade.bodies_fn = func() -> Array: return crowd
		fade.update(Vector3(-89.0, 0.6, 4.0), Vector3(-88.7, 0.4, 0.0), 0.1)
	suite._check(stock._wanted == own._wanted and not own._wanted.is_empty(), "both fade the same %d of 200 (native %s)" % [
		own._wanted.size(), stock._crowd != null])
	suite._check(own._crowd == null and own.asked == 1, "an overridden _analytic ran")
	stock.free()
	own.free()
	for body in crowd:
		body.queue_free()
