extends RefCounted

## The load gate self-test's [GSLoadProgress] section: stages reported through the gate, the cover line, the busy indicator source, [GSFrameSlice] stages, staleness and the download stage left to a bound content client. Runs against the self-test node [member t] for its helpers.

var t: Node


class FakeCloud extends RefCounted:
	signal phase_changed(phase: int, text: String)
	signal progress_changed(progress: Dictionary)
	signal job_progress_changed(snapshot: Dictionary)
	signal failed(error: GSError)
	var store: Object = null


func _init(selftest: Node) -> void:
	t = selftest


func test_load_progress() -> void:
	t._section("load progress")
	GSLoadProgress.reset()
	t._check(not GSLoadProgress.active() and GSLoadProgress.fraction() < 0.0 and GSLoadProgress.text() == "", "nothing reported: no stage, no fraction, no line")
	var gate: GSLoadGate = t._make()
	gate.hold(&"map", "Loading the map")
	var said: Array = []
	gate.progress_changed.connect(func(f: float, line: String) -> void: said.append([f, line]))
	var serial := GSLoadProgress.serial()
	GSLoadGate.report(GSLoadProgress.MATERIALS, 3, 12)
	t._check(GSLoadProgress.serial() != serial and GSLoadProgress.stage() == GSLoadProgress.MATERIALS, "GSLoadGate.report names the stage and moves the serial")
	t._check(is_equal_approx(GSLoadProgress.fraction(), 0.25) and GSLoadProgress.detail() == "3 of 12", "fraction and detail follow done of total", GSLoadProgress.detail())
	var slots: int = GSLoadProgress._stages.size()
	GSLoadGate.report(GSLoadProgress.MATERIALS, 3, 12)
	t._check(GSLoadProgress._stages.size() == slots, "a repeated report reuses its slot")
	t._check(is_equal_approx(gate.progress(), 0.25) and gate.status_text() == "Compiling materials", "a closed gate with no set_progress shows the stage", gate.status_text())
	await t._frames(1)
	t._check(not said.is_empty() and is_equal_approx(float(said[-1][0]), 0.25) and said[-1][1] == "Compiling materials", "the gate re-emits progress_changed for the covers", str(said))
	t._check((gate.cover as GSLoadingCover).status() == "Compiling materials", "and its own cover shows the line")
	var ind := gate.indicator
	t._check(ind != null and ind.describe()["sources"].has("progress"), "the busy indicator follows the stage as its own source", str(ind.describe() if ind != null else {}))
	var texts := ind.find_children("*", "Label", true, false).filter(func(l: Label) -> bool: return l.visible).map(func(l: Label) -> String: return l.text)
	var bar: ProgressBar = ind.find_children("*", "ProgressBar", true, false)[0]
	t._check(texts.has("3 of 12") and is_equal_approx(bar.value, 25.0) and not bar.indeterminate, "with a done-of-total detail and a real bar", "%s %s" % [texts, bar.value])
	gate.set_progress(0.9, "Own line")
	t._check(is_equal_approx(gate.progress(), 0.9) and gate.status_text() == "Own line", "a set_progress still wins over a stage")
	gate.set_progress(-1.0)
	GSLoadProgress.set_label(&"selftest_stage", "Doing the test")
	GSLoadProgress.report(&"selftest_stage", 1, 4)
	t._check(GSLoadProgress.stage() == &"selftest_stage" and GSLoadProgress.text() == "Doing the test", "the newest stage drives the line; a game names its own")
	GSLoadProgress.finish(&"selftest_stage")
	t._check(GSLoadProgress.stage() == GSLoadProgress.MATERIALS, "finishing it hands back to the older active stage")
	var slice := GSFrameSlice.new(40, GSLoadProgress.MAP)
	slice.step(5, 10)
	t._check(GSLoadProgress.stage() == GSLoadProgress.MAP and is_equal_approx(GSLoadProgress.fraction(), 0.5), "GSFrameSlice.step reports under its stage")
	slice.finish()
	GSFrameSlice.new().step(1, 2)
	t._check(GSLoadProgress.stage() == GSLoadProgress.MATERIALS, "finish ends it; a slice with no stage reports nothing")
	GSLoadProgress.finish(GSLoadProgress.MATERIALS)
	await t._frames(1)
	t._check(not GSLoadProgress.active() and not ind.describe()["sources"].has("progress") and gate.progress() < 0.0, "no active stage: the source ends and the gate has no fraction")
	GSLoadProgress.report(GSLoadProgress.WEAPONS, 1, 2)
	GSLoadProgress._at[GSLoadProgress._stages.find(GSLoadProgress.WEAPONS)] -= GSLoadProgress.STALE_MSEC + 1
	t._check(not GSLoadProgress.active(), "a stage not reported for STALE_MSEC no longer counts")
	ind.bind_cloud(FakeCloud.new())
	GSLoadProgress.report(GSLoadProgress.DOWNLOAD, 1048576, 4194304)
	await t._frames(1)
	t._check(not ind.describe()["sources"].has("progress") and gate.status_text() == "Downloading content", "a download stage is left to a bound content client; the gate still shows it")
	gate.release(&"map")
	await t._frames(6)
	t._check(gate.is_open() and gate.progress() < 0.0 and gate.status_text() != "Downloading content", "an open gate shows no stage")
	GSLoadProgress.reset()
	t._drop(gate)
