class_name GSFrameCost
extends RefCounted

## What each system cost this frame, reported by the systems, so a slow frame is pinned on one. Off by default and free while off.
## [code]var t := GSFrameCost.now()[/code] (0 while disabled), then [code]GSFrameCost.add(&"navigation", t, "note")[/code].
## One reader drains it per frame with [method take] (GSHitchLog does, natively); only plain values are kept, since a script object in a static aborts teardown.

## Set by the profiler; systems only ever call [method now] and [method add].
static var enabled := false
## Also keep every span's start and end, so a profiler can rebuild who ran inside whom ([method take_events]).
static var trace := false

static var _rows := {}
static var _what := {}
static var _queries := {}


## The start stamp for [method add]: the time in microseconds, or 0 while disabled.
static func now() -> int:
	return Time.get_ticks_usec() if enabled else 0


## Charges the time since [param since_usec] to [param system]; [param what] names the worst call.
static func add(system: StringName, since_usec: int, what: String = "") -> void:
	if not enabled or since_usec <= 0:
		return
	_charge(system, since_usec, Time.get_ticks_usec() - since_usec, what)


## Charges [param usec] already measured by the caller to [param system]; a traced span is taken to end now.
static func add_usec(system: StringName, usec: int, what: String = "") -> void:
	if not enabled:
		return
	_charge(system, Time.get_ticks_usec() - usec if trace else 0, usec, what)


## One stamp per charge: a traced span starts at [param start_usec] exactly, so nested spans stay nested.
static func _charge(system: StringName, start_usec: int, usec: int, what: String) -> void:
	if trace:
		GSSimFrameCost.span(system, start_usec, usec)
	GSSimFrameCost.charge(_rows, _what, system, usec, what)


## Records a span of [param usec] from [param start_usec] under [param name] while tracing, without charging a system.
static func span(name: StringName, start_usec: int, usec: int) -> void:
	if trace:
		GSSimFrameCost.span(name, start_usec, usec)


## Counts one physics query of [param kind] (cast_motion, intersect_ray, ...) made by [param system], timed from
## [param since_usec]; [param count] is for a batch measured as one call. Traced as a span named "q.<kind>".
static func add_query(system: StringName, kind: StringName, since_usec: int, count: int = 1) -> void:
	if enabled and since_usec > 0:
		GSSimFrameCost.query(_queries, system, kind, since_usec, count, trace)


## This frame's queries as {system: {kind: {ms, calls, worst_ms}}}, and clears them.
static func take_queries() -> Dictionary:
	return GSSimFrameCost.take_queries(_queries)


## This frame's spans as {events: start, end, name id triples in microseconds, names: every name by id}, and clears them.
## [code]names[/code] only grows, so ids stay valid across frames.
static func take_events() -> Dictionary:
	return GSSimFrameCost.take_events()


## This frame's costs as {system: {ms, calls, worst_ms, what}}, and clears them for the next.
static func take() -> Dictionary:
	return GSSimFrameCost.take(_rows, _what)


## Drops anything reported and turns reporting off.
static func reset() -> void:
	enabled = false
	trace = false
	_rows.clear()
	_what.clear()
	_queries.clear()
	GSSimFrameCost.drop_events()


static func describe() -> String:
	return "GSFrameCost enabled=%s trace=%s pending=%d events=%d" % [enabled, trace, _rows.size(), GSSimFrameCost.pending_events()]
