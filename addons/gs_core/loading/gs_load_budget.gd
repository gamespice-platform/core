class_name GSLoadBudget
extends RefCounted

## The launch options that pace the warm-ups behind a loading cover, shared by every game: the per-frame budget for
## material, mesh and sound warm-ups ([code]cl_warm_frame_ms[/code]) and whether a threaded resource read really runs beside the frame.
## Each is read from [code]--option value[/code] after [code]--[/code] on the command line, or the web page's [code]?option=value[/code].

## The launch option naming the warm-ups' per-frame budget in ms.
const WARM_FRAME_OPTION := "cl_warm_frame_ms"
## The launch option naming the light passes of the warm-ups ([member GSRenderWarmup.light_passes]).
const WARM_LIGHTS_OPTION := "cl_warm_lights"
## The launch option that turns threaded resource reads back on in the threaded web engine, for a measurement.
const WEB_LOADER_THREADS_OPTION := "web_loader_threads"


## [param option]'s value from the command line ([code]--option value[/code]) or the page's query, "" when absent.
static func launch_value(option: String) -> String:
	var found := value_in(OS.get_cmdline_user_args(), option)
	if found != "":
		return found
	return GSWeb.query_param(option) if GSWeb.available() else ""


## [param option]'s value in [param args] ([code]--option value[/code] or [code]--option=value[/code]), "" when absent.
static func value_in(args: PackedStringArray, option: String) -> String:
	var flag := "--" + option
	var with_value := flag + "="
	for i in args.size():
		var arg := args[i]
		if arg == flag:
			return args[i + 1] if i + 1 < args.size() else ""
		if arg.begins_with(with_value):
			return arg.substr(with_value.length())
	return ""


## The per-frame budget in ms for the warm-ups behind the loading screen, from [code]cl_warm_frame_ms[/code]:
## 0 is unlimited (everything in one frame); unset or not a number gives [param fallback], the stage's own default.
static func warm_frame_ms(fallback: float) -> float:
	return budget_from(launch_value(WARM_FRAME_OPTION), fallback)


## The warm-ups' light passes from [code]cl_warm_lights[/code] ([method lights_from]); unset gives [param fallback].
static func warm_lights(fallback: int) -> int:
	return lights_from(launch_value(WARM_LIGHTS_OPTION), fallback)


## [param text] as [member GSRenderWarmup.light_passes] bits: a number (0 is none), or names joined by commas
## ([code]omni,spot,shadow[/code], [code]none[/code]); empty or unreadable gives [param fallback].
static func lights_from(text: String, fallback: int) -> int:
	var t := text.strip_edges().to_lower()
	if t == "":
		return fallback
	if t.is_valid_int():
		return clampi(t.to_int(), 0, GSRenderWarmup.LIGHT_OMNI | GSRenderWarmup.LIGHT_SPOT | GSRenderWarmup.LIGHT_SHADOW)
	var bits := 0
	for word in t.split(",", false):
		match word.strip_edges():
			"omni":
				bits |= GSRenderWarmup.LIGHT_OMNI
			"spot":
				bits |= GSRenderWarmup.LIGHT_SPOT
			"shadow", "shadowed":
				bits |= GSRenderWarmup.LIGHT_SHADOW
			"none", "off":
				pass
			_:
				return fallback
	return bits


## [param text] as a budget in ms: 0 or more, or [param fallback] when empty or not a number.
static func budget_from(text: String, fallback: float) -> float:
	if text == "" or not text.is_valid_float():
		return fallback
	return maxf(text.to_float(), 0.0)


## Whether a threaded resource read really runs beside the frame: the one switch for every load_threaded_request meant to keep a read off it.
## Not on the threaded web engine, whose worker reads wait for the main thread between frames (FC time to in-game 91-172 s against 79-81 s),
## so there reads run inline a slice at a time. The page's [code]?web_loader_threads=1[/code] puts them back for a measurement.
static func loader_threads_usable() -> bool:
	if not GSPlatform.has_threads():
		return false
	return not GSPlatform.is_web() or launch_value(WEB_LOADER_THREADS_OPTION) == "1"
