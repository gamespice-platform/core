class_name GSLoadProgress
extends RefCounted

## How far the loading work has got, as "stage, done of total", for the busy bar and the cover. Producers call
## [method report] as they go (or [method GSLoadGate.report], the same thing) and [method finish] when done; nothing holds a
## gate here, so a stage never keeps a cover up. A closed [GSLoadGate] shows the newest active stage's fraction and line when no
## one set its progress, and [GSBusyIndicator] shows it as its own source, so a game writes no code for it.
## Shared engine-wide (static): one bar, many producers. [method report] for a known stage only stores three ints, so it is safe
## in a per-item loop; the line is built only when a consumer reads [method text].

## Stock stages and their lines (see [method label]).
const MATERIALS := &"materials"
const SHADERS := &"shaders"
const WEAPONS := &"weapons"
const DOWNLOAD := &"download"
const MAP := &"map"
const CONTENT := &"content"

## A stage not reported for this long counts as finished: a producer that was freed mid-way never holds the bar.
const STALE_MSEC := 15000

const _LABELS := {
	MATERIALS: "Compiling materials",
	SHADERS: "Preparing shaders",
	WEAPONS: "Preparing weapons",
	DOWNLOAD: "Downloading content",
	MAP: "Building the map",
	CONTENT: "Loading content",
}

static var _stages: Array[StringName] = []
static var _done := PackedInt64Array()
static var _total := PackedInt64Array()
static var _at := PackedInt64Array()
static var _custom := {}
static var _serial := 0
static var _arrived_msec := 0


## [param stage] has [param done] of [param total] steps behind it (any unit: items, frames; bytes for [constant DOWNLOAD]).
## A [param total] of 0 or less ends the stage; done == total stays shown until [method finish] or [constant STALE_MSEC].
static func report(stage: StringName, done: int, total: int) -> void:
	var i := _stages.find(stage)
	if total <= 0:
		if i >= 0 and _total[i] > 0:
			_total[i] = 0
			_serial += 1
		return
	if i < 0:
		i = _stages.size()
		_stages.append(stage)
		_done.append(0)
		_total.append(0)
		_at.append(0)
	_done[i] = clampi(done, 0, total)
	_total[i] = total
	_at[i] = Time.get_ticks_msec()
	_serial += 1


## Ends [param stage]: it no longer drives the bar.
static func finish(stage: StringName) -> void:
	report(stage, 0, 0)


## Says bytes of a content download just arrived ([GSHttp]'s stall watchdog calls it, about once a second): a closed
## [GSLoadGate] counts its timeout from here, so a big map on a slow line is slow, not stuck.
# hot-script: rules runs while loading, connecting or on a web request. Per-tick work here: WRITE IT IN RUST.
static func note_arrival() -> void:
	_arrived_msec = Time.get_ticks_msec()


## When [method note_arrival] was last called ([method Time.get_ticks_msec]), 0 = never.
static func arrived_msec() -> int:
	return _arrived_msec


## Rises on every [method report] and [method finish]; a consumer rebuilds its line only when it changed.
static func serial() -> int:
	return _serial


## The newest active stage's index, or -1.
static func _newest() -> int:
	var now := Time.get_ticks_msec()
	var best := -1
	for i in _stages.size():
		if _total[i] > 0 and now - _at[i] <= STALE_MSEC and (best < 0 or _at[i] >= _at[best]):
			best = i
	return best


## True while any stage is active.
static func active() -> bool:
	return _newest() >= 0


## The newest active stage, or &"".
static func stage() -> StringName:
	var i := _newest()
	return _stages[i] if i >= 0 else &""


## The newest active stage's done / total (0..1), or -1 when none is active.
static func fraction() -> float:
	var i := _newest()
	return float(_done[i]) / float(_total[i]) if i >= 0 else -1.0


## Steps done and the total of [param which] (the newest active stage when &""); 0 when it is not active.
static func done(which: StringName = &"") -> int:
	var i := _newest() if which == &"" else _stages.find(which)
	return int(_done[i]) if i >= 0 and _total[i] > 0 else 0


static func total(which: StringName = &"") -> int:
	var i := _newest() if which == &"" else _stages.find(which)
	return int(_total[i]) if i >= 0 else 0


## The line shown for [param which]: one set by [method set_label], else the stock line, else "Loading".
static func label(which: StringName) -> String:
	if _custom.has(which):
		return _custom[which]
	return _LABELS.get(which, "Loading")


## Names a game's own stage (an already-translated line). The stock stages can be renamed too.
static func set_label(which: StringName, text: String) -> void:
	_custom[which] = text
	_serial += 1


## The newest active stage's line, or "" when none is active.
static func text() -> String:
	var s := stage()
	return label(s) if s != &"" else ""


## "12 of 40" for the newest active stage ("3 MB of 9 MB" for [constant DOWNLOAD]), "" when none.
static func detail() -> String:
	var i := _newest()
	if i < 0:
		return ""
	if _stages[i] == DOWNLOAD:
		return "%s of %s" % [GSPaths.format_bytes(_done[i]), GSPaths.format_bytes(_total[i])]
	return "%d of %d" % [_done[i], _total[i]]


## Forgets every stage (tests, a full reset between sessions).
static func reset() -> void:
	_stages.clear()
	_done.clear()
	_total.clear()
	_at.clear()
	_custom.clear()
	_arrived_msec = 0
	_serial += 1


static func describe() -> Dictionary:
	var out := {}
	for i in _stages.size():
		if _total[i] > 0:
			out[String(_stages[i])] = [_done[i], _total[i]]
	return out
