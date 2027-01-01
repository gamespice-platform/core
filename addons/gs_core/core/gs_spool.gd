class_name GSSpool
extends RefCounted

## A reporter's unsent state on disk, so a server that is killed sends it on its next start.
## One file per owner, named after its process: [method recover] takes a dead process's file over by renaming it,
## which only one starter can win. There is none on web, or for a client without a credential.

const CHANNEL := "gs.spool"
const DIR := "user://gs_spool"

## Where a process's start time cannot be read (no /proc), a file untouched this long counts as left behind.
const STALE_SEC := 300

## Files of this process: path -> WeakRef of the spool holding it.
static var _held: Dictionary[String, WeakRef] = {}

var _dir := ""
var _prefix := ""
var _path := ""
var _failing := false


## The spool for what [param client] sends, keyed by a hash of its integration credential, so rows are
## never sent under another one. Null when the client holds none.
# hot-script: rules runs on an event: web report outbox, file IO per report. Per-tick work here: WRITE IT IN RUST.
static func for_client(kind: String, client: Object) -> GSSpool:
	var config: Variant = client.get("config") if client != null else null
	var token: Variant = (config as Object).get("integration_token") if config is Object else null
	return open(kind, GSHash.sha256_text(token).left(16)) if token is String and token != "" else null


# hot-script: rules runs on an event: web report outbox, file IO per report. Per-tick work here: WRITE IT IN RUST.
static func open(kind: String, key: String, dir: String = DIR) -> GSSpool:
	if key == "" or GSPlatform.is_web():
		return null
	var out := GSSpool.new()
	out._dir = dir
	out._prefix = "%s-%s-" % [kind, key]
	out._path = dir.path_join("%s%s-%d.bin" % [out._prefix, _owner(OS.get_process_id()), _held.size() + 1])
	_held[out._path] = weakref(out)
	return out


## What one dead process left behind, or an empty dictionary. Call it before the first [method save]:
## the file is this spool's from here, and stays until that replaces it.
# hot-script: rules runs at load, on an event or for tools. Per-tick work here: WRITE IT IN RUST.
func recover() -> Dictionary:
	if not DirAccess.dir_exists_absolute(_dir):
		return {}
	for name in DirAccess.get_files_at(_dir):
		var from := _dir.path_join(name)
		if not name.begins_with(_prefix) or not name.ends_with(".bin") or _is_live(from, name.trim_prefix(_prefix)):
			continue
		if DirAccess.rename_absolute(from, _path) != OK:
			continue
		var data := FileAccess.get_file_as_bytes(_path)
		var state: Variant = bytes_to_var(data) if data.size() >= 4 else null
		if state is Dictionary:
			return state
		GSLog.warn(CHANNEL, "a saved report queue could not be read; dropping it", {"file": name})
		save({})
	return {}


## Replaces the saved state; an empty dictionary removes the file.
# hot-script: rules runs on an event: web report outbox, file IO per report. Per-tick work here: WRITE IT IN RUST.
func save(state: Dictionary) -> void:
	if state.is_empty():
		if FileAccess.file_exists(_path):
			DirAccess.remove_absolute(_path)
		return
	var wrote := GSPaths.ensure_parent_dir(_path)
	if wrote.ok:
		wrote = GSPaths.write_bytes(_path, var_to_bytes(state))
	if not wrote.ok and not _failing:
		GSLog.result(CHANNEL, "the report queue is not being saved; a crash now loses it", wrote, GSLog.Level.WARN)
	_failing = not wrote.ok


## A process as "pid-start", the start in clock ticks since boot, which tells a reused pid apart
## ("0" when unknown or not running).
# hot-script: rules runs on an event: web report outbox, file IO per report. Per-tick work here: WRITE IT IN RUST.
static func _owner(pid: int) -> String:
	var start := "0"
	if DirAccess.dir_exists_absolute("/proc/%d" % pid):
		var f := FileAccess.open("/proc/%d/stat" % pid, FileAccess.READ)
		var line := f.get_line() if f != null else ""
		# Field 22, counted after the command name, which may hold spaces and brackets.
		start = line.substr(line.rfind(")") + 2).get_slice(" ", 19)
	return "%d-%s" % [pid, start if start.is_valid_int() else "0"]


## Whether the process (or, in this one, the spool) that wrote [param file] still runs; [param tail] is "pid-start-n.bin".
# hot-script: rules runs on an event: web report outbox, file IO per report. Per-tick work here: WRITE IT IN RUST.
static func _is_live(file: String, tail: String) -> bool:
	var mine := _owner(OS.get_process_id())
	var theirs := tail.get_slice("-", 0) + "-" + tail.get_slice("-", 1)
	if theirs == mine:
		return _held.has(file) and _held[file].get_ref() != null
	if mine.ends_with("-0"):
		return Time.get_unix_time_from_system() - FileAccess.get_modified_time(file) < STALE_SEC
	return _owner(theirs.to_int()) == theirs
