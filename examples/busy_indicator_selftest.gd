extends Node

## Exercises GSBusyIndicator hiding under a host's own cover (Engine meta gs_host_cover_up).

class StubGate:
	extends Node

	var open := false

	func is_open() -> bool:
		return open

	func progress() -> float:
		return 0.5

	func status_text() -> String:
		return "Loading"


var _passed := 0
var _failed := 0


func _ready() -> void:
	GSLog.set_level(GSLog.Level.ERROR)
	print("gs-core busy indicator self-test")
	var ind := GSBusyIndicator.new()
	add_child(ind)
	_check("idle indicator draws nothing (no empty box bottom-right)", not ind.visible and not ind.is_showing())
	ind.begin(&"a", "Working", 0.25)
	_check("shows while busy", ind.is_showing())
	Engine.set_meta(GSBusyIndicator.HOST_COVER_META, true)
	await get_tree().process_frame
	await get_tree().process_frame
	_check("hidden under a host cover while still busy", not ind.is_showing() and ind.is_busy())
	ind.fail("Out of space")
	await get_tree().process_frame
	await get_tree().process_frame
	_check("an error is hidden under the cover too", not ind.is_showing())
	Engine.remove_meta(GSBusyIndicator.HOST_COVER_META)
	await get_tree().process_frame
	await get_tree().process_frame
	_check("back when the cover goes", ind.is_showing())
	ind.clear_error()
	await get_tree().process_frame
	var problem := {"message": "Not enough browser storage for this map's art (needs 1.1 GiB, 700 MiB free).", "action": "clear_downloaded_content", "bytes": 1181116006, "free": 734003200}
	ind.show_art_problem(problem)
	await get_tree().process_frame
	await get_tree().process_frame
	_check("an art problem is shown to the player", ind.is_showing() and ind.error_text() == problem["message"])
	var btns := ind.find_children("*", "Button", true, false)
	_check("with a clear-downloads button", btns.size() == 1 and (btns[0] as Button).visible)
	ind.clear_error()
	var gate := StubGate.new()
	gate.set_meta(&"art_problem", problem)
	ind.bind_gate(gate)
	await get_tree().process_frame
	_check("a closed gate's art_problem meta is shown once", ind.error_text() == problem["message"] and not gate.has_meta(&"art_problem"))
	gate.free()
	var panel := ind.find_children("*", "PanelContainer", true, false)[0] as PanelContainer
	_check("the panel sits 16 px from the corner by default", panel.offset_right == -16.0 and panel.offset_bottom == -16.0)
	ind.margin_bottom = 230.0
	ind.margin_right = 24.0
	_check("a game's margins move it clear of its HUD", panel.offset_right == -24.0 and panel.offset_bottom == -230.0)
	ind.begin(&"shot", "Working")
	await get_tree().process_frame
	_check("shows before a capture", ind.is_showing())
	await GSShotGate.wait_lifted(get_tree(), null)
	await get_tree().process_frame
	_check("wait_lifted hides the toast for a shot, still busy", GSBusyIndicator.capture_suppressed and not ind.is_showing() and ind.is_busy())
	GSBusyIndicator.capture_suppressed = false
	await get_tree().process_frame
	_check("back when capture suppression ends", ind.is_showing())
	await GSShotGate.wait_lifted(get_tree(), null, 15.0, 0.25, 1.0, false)
	_check("hide_busy=false leaves it", not GSBusyIndicator.capture_suppressed)
	await _live_play_checks()
	await _progress_stage_checks()
	print("%d passed, %d failed" % [_passed, _failed])
	get_tree().quit(1 if _failed > 0 or _passed < 19 else 0)


func _live_play_checks() -> void:
	var live := GSBusyIndicator.new()
	add_child(live)
	var gate := StubGate.new()
	live.bind_gate(gate)
	live.begin(GSBusyIndicator.DOWNLOAD_SOURCE, "Downloading content", 0.5, "2.5 MB of 4.3 MB")
	await get_tree().process_frame
	_check("before the gate opens a download shows", live.is_showing())
	gate.open = true
	await get_tree().process_frame
	await get_tree().process_frame
	_check("a background download is hidden once play is live", not live.is_showing() and live.is_busy())
	live.blocks_play = true
	await get_tree().process_frame
	_check("a download that blocks play shows", live.is_showing())
	live.blocks_play = false
	live.fail("Out of space")
	await get_tree().process_frame
	_check("an error shows in play", live.is_showing())
	live.clear_error()
	live.end(GSBusyIndicator.DOWNLOAD_SOURCE)
	await get_tree().process_frame
	_check("no tail toast after a background download in play", not live.is_showing())
	gate.free()
	live.queue_free()


func _progress_stage_checks() -> void:
	var one := GSBusyIndicator.new()
	add_child(one)
	var bar := one.find_children("*", "ProgressBar", true, false)[0] as ProgressBar
	GSLoadProgress.report(&"selftest", 0, 1)
	await get_tree().process_frame
	await get_tree().process_frame
	_check("a one-step stage moves the bar instead of an empty 0 of 1", one.is_showing() and bar.indeterminate)
	GSLoadProgress.report(&"selftest", 1, 4)
	await get_tree().process_frame
	await get_tree().process_frame
	_check("a counted stage fills the bar", not bar.indeterminate and is_equal_approx(bar.value / bar.max_value, 0.25))
	GSLoadProgress.finish(&"selftest")
	one.queue_free()


func _check(what: String, ok: bool) -> void:
	if ok:
		_passed += 1
	else:
		_failed += 1
		print("FAIL: ", what)
