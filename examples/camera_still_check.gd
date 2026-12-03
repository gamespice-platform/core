extends RefCounted
## camera_selftest's still-camera check, kept out of that file: a camera that has not moved reuses its last sweep
## ([member GSCameraProbe.still_recheck]) and answers what a sweep every frame answers.


## Whether [param probe] (default still_recheck) and a probe that sweeps every frame agree after [param frames] frames.
static func agrees(world: World3D, mask: int, probe: GSCameraProbe, pivot: Vector3, wanted: Vector3, frames: int) -> bool:
	var every := GSCameraProbe.new(world, mask)
	every.still_recheck = 0.0
	var reused := Vector3.ZERO
	var swept := Vector3.ZERO
	for _i in frames:
		reused = probe.resolve(pivot, wanted, 1.0 / 60.0)
		swept = every.resolve(pivot, wanted, 1.0 / 60.0)
	return reused.is_equal_approx(swept)
