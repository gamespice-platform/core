class_name GSHitchLog
extends GSSimHitchLogCore

## Records every frame longer than [member threshold_ms] with what changed during it, so a spike can be named. Each hitch carries the frame's split
## (physics, script, render, wait) and deltas of counters that betray causes (pipeline compiles, nodes and resources, memory, draw calls, log lines, [method mark] labels)
## Wall time comes from the engine's iteration signals, not the smoothed, clamped delta. [code]start(get_tree())[/code], then [code]report()[/code].
## The watching ([method start], [method stop], [method mark], [signal frame_measured]) is native; the reports are here.

const CHANNEL := "gs.hitch"


## Hitches per minute over the whole recording.
func per_minute() -> float:
	var secs := watched_usec() / 1.0e6
	return hitches.size() * 60.0 / maxf(secs, 1.0)


## Human lines: the totals, then the worst [param top] hitches with their cause hints.
func report(top: int = 15) -> PackedStringArray:
	var out := PackedStringArray()
	out.append("HITCH frames=%d hitches=%d (>=%.0f ms) per_min=%.1f worst=%.1f ms p50=%.1f p99=%.1f" % [
		frames, hitches.size(), threshold_ms, per_minute(), worst_ms, percentile(0.5), percentile(0.99)])
	var sorted := hitches.duplicate()
	sorted.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return a.ms > b.ms)
	for h: Dictionary in sorted.slice(0, top):
		out.append("HITCH t=%.1fs %.1f ms [phys %.1f script %.1f render %.1f wait %.1f] %s%s%s%s" % [
			h.t, h.ms, h.physics, h.script, h.render, h.wait, _fmt(h.deltas), top_systems(h.get("systems", {})),
			(" marks=" + ", ".join(h.marks)) if not (h.marks as Array).is_empty() else "",
			(" new=" + ", ".join(h.added)) if not (h.added as Array).is_empty() else ""])
	return out


## The same totals as a Dictionary, for a tool that compares runs.
func summary() -> Dictionary:
	return {"frames": frames, "hitches": hitches.size(), "per_min": per_minute(),
		"worst_ms": worst_ms, "p50_ms": percentile(0.5), "p99_ms": percentile(0.99)}


## " systems=a 4.1ms, b 2.0ms" for the [param top] costliest of a frame's systems, or "".
static func top_systems(systems: Dictionary, top: int = 3) -> String:
	if systems.is_empty():
		return ""
	var names := systems.keys()
	names.sort_custom(func(a: Variant, b: Variant) -> bool: return systems[a].ms > systems[b].ms)
	var parts: Array[String] = []
	for n: Variant in names.slice(0, top):
		parts.append("%s %.1fms" % [n, systems[n].ms])
	return " systems=" + ", ".join(parts)


func _fmt(d: Dictionary) -> String:
	var parts: Array[String] = []
	for k: String in d:
		parts.append("%s%+d" % [k, d[k]])
	return " ".join(parts)
