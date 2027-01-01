class_name GSNativeHooks
extends RefCounted

## Whether a game's own subclass must keep a system on its GDScript path. An addon whose Rust twin replaces methods a
## game may override asks here once per object, before it takes the twin: an override wins, and the log says so once.

const CHANNEL := "native"

## Script instance id to the hooks it overrides, per base class name. A script's methods do not change while it is loaded.
static var _found: Dictionary[String, PackedStringArray] = {}
## The classes already reported missing.
static var _missing: Dictionary[StringName, bool] = {}


## A new [param native_class] of GameSpice Sim, or null where the library is not loaded, logged once with what does not
## work then: for a system that has no script version.
# hot-script: rules runs once at load or setup: binds native classes and checks overrides once per owner. Per-tick work here: WRITE IT IN RUST.
static func make(native_class: StringName, without: String) -> RefCounted:
	if ClassDB.class_exists(native_class):
		return ClassDB.instantiate(native_class) as RefCounted
	if not _missing.has(native_class):
		_missing[native_class] = true
		GSLog.warn(CHANNEL, "GameSpice Sim is not loaded or too old: %s" % without, {"class": native_class})
	return null


## Whether [param owner]'s script, a subclass of [param base], overrides one of [param hooks]. Logged once per script,
## naming [param system] and the methods, as the reason that system runs in script for it.
# hot-script: rules runs once at load or setup: binds native classes and checks overrides once per owner. Per-tick work here: WRITE IT IN RUST.
static func overridden(owner: Object, base: Script, hooks: PackedStringArray, system: String) -> bool:
	var script: Script = owner.get_script()
	if script == null or script == base:
		return false
	var key := "%s:%d" % [system, script.get_instance_id()]
	if not _found.has(key):
		_found[key] = overrides(script, base, hooks)
		if not _found[key].is_empty():
			GSLog.info(CHANNEL, "a game script overrides this system, so it runs in GDScript", {
				"system": system, "script": script.resource_path, "methods": ", ".join(_found[key])})
	return not _found[key].is_empty()


## Reports, once per script and as an error, the [param methods] of [param base] that [param owner]'s script overrides
## although [param system] runs in GameSpice Sim and has no place left to call them; [param instead] says what to
## override. For a method whose step is gone: one the native loop can still ask belongs in [method overridden].
# hot-script: rules runs at setup or on an event: config, files, results and logs. Per-tick work here: WRITE IT IN RUST.
static func moved(owner: Object, base: Script, methods: PackedStringArray, system: String, instead: String) -> void:
	var script: Script = owner.get_script()
	if script == null or base == null or script == base:
		return
	var key := "moved %s:%d" % [system, script.get_instance_id()]
	if _found.has(key):
		return
	_found[key] = overrides(script, base, methods)
	if not _found[key].is_empty():
		GSLog.error(CHANNEL, "a game script overrides methods that no longer run: this system moved to GameSpice Sim", {
			"system": system, "script": script.resource_path, "methods": ", ".join(_found[key]), "instead": instead})


## The script named [param file] ("dr_course.gd") in [param owner]'s script chain, or null. For a script that cannot
## preload the one extending it.
static func stock(owner: Object, file: String) -> Script:
	var found: Script = null
	var script: Script = owner.get_script()
	while script != null:
		if script.resource_path.get_file() == file:
			found = script
		script = script.get_base_script()
	return found


## Which of [param hooks] [param script] defines again over [param base]. [method Script.get_script_method_list] lists a
## method once per script that defines it, so an override counts one more than the base's.
# hot-script: rules runs at load, on an event or for tools. Per-tick work here: WRITE IT IN RUST.
static func overrides(script: Script, base: Script, hooks: PackedStringArray) -> PackedStringArray:
	var out := PackedStringArray()
	var own := _counts(script, hooks)
	var before := _counts(base, hooks)
	for i in hooks.size():
		if own[i] > before[i]:
			out.append(hooks[i])
	return out


# hot-script: rules runs at load, on an event or for tools. Per-tick work here: WRITE IT IN RUST.
static func _counts(script: Script, hooks: PackedStringArray) -> PackedInt32Array:
	var counts := PackedInt32Array()
	counts.resize(hooks.size())
	for method: Dictionary in script.get_script_method_list():
		var at := hooks.find(method["name"])
		if at >= 0:
			counts[at] += 1
	return counts
