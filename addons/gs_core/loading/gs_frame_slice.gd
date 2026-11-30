class_name GSFrameSlice
extends RefCounted

## A time budget for a long synchronous build behind a loading cover: ask [method due] in the loop and [code]await pause()[/code] when it is true, so the cover keeps animating and the window is not "not responding".

## Milliseconds of work between pauses. A cover has no gameplay to protect, but under 50 ms keeps a spinner moving.
var budget_ms: int = 40
## The [GSLoadProgress] stage [method step] reports under; &"" reports nothing.
var stage: StringName = &""

var _since: int = 0


## [param progress_stage] names the [GSLoadProgress] stage the loop's [method step] calls report (e.g. [constant GSLoadProgress.MAP]).
func _init(budget: int = 40, progress_stage: StringName = &"") -> void:
	budget_ms = budget
	stage = progress_stage
	_since = Time.get_ticks_msec()


## Reports [param done] of [param total] under [member stage] (nothing when it is &""): the busy bar shows how far the loop got.
## Cheap enough to call every item; a loop that only knows its progress at a pause calls it there.
func step(done: int, total: int) -> void:
	if stage != &"":
		GSLoadProgress.report(stage, done, total)


## Ends [member stage] once the loop is done.
func finish() -> void:
	if stage != &"":
		GSLoadProgress.finish(stage)


## Whether the budget since the last pause is spent.
func due() -> bool:
	return Time.get_ticks_msec() - _since >= budget_ms


## Waits one frame and restarts the budget. A host with no tree (a test) returns at once.
func pause() -> void:
	var tree := Engine.get_main_loop() as SceneTree
	if tree != null:
		await tree.process_frame
	_since = Time.get_ticks_msec()
