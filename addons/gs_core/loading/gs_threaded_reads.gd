class_name GSThreadedReads
extends RefCounted

## Resource reads started early on the loader's worker threads and taken later on the main thread, so a warm-up finds
## its scenes read instead of reading each in one long frame. Where [method GSLoadBudget.loader_threads_usable] is
## false nothing is requested and [method take] is a plain [code]load()[/code]. Usage: docs/loading.md.

## Paths asked of the loader and not taken yet.
var _asked := PackedStringArray()


## Starts reading every path in [param paths] that exists and is not already cached, typed [param type_hint]; does
## nothing when [param threaded] is false or [method GSLoadBudget.loader_threads_usable] is. Returns how many started.
func request(paths: PackedStringArray, type_hint: String = "", threaded: bool = true) -> int:
	if not threaded or not GSLoadBudget.loader_threads_usable():
		return 0
	var started := 0
	for path in paths:
		if path == "" or _asked.has(path) or ResourceLoader.has_cached(path) or not ResourceLoader.exists(path):
			continue
		if ResourceLoader.load_threaded_request(path, type_hint) == OK:
			_asked.append(path)
			started += 1
	return started


## Whether [param path] was asked and its read is still running: the caller waits a frame and asks again.
func reading(path: String) -> bool:
	return _asked.has(path) and ResourceLoader.load_threaded_get_status(path) == ResourceLoader.THREAD_LOAD_IN_PROGRESS


## Whether [param path] was asked and not taken yet.
func asked(path: String) -> bool:
	return _asked.has(path)


## How many asked paths are not taken yet.
func pending() -> int:
	return _asked.size()


## The resource at [param path]: the loader's read when it was asked (blocking until done if it is still
## [method reading]), else a plain [code]load()[/code]. Null for a missing file; a failed read is loaded again inline,
## so the engine's own error names the file.
func take(path: String) -> Resource:
	if path == "" or not ResourceLoader.exists(path):
		return null
	var at := _asked.find(path)
	if at < 0:
		return load(path)
	_asked.remove_at(at)
	var res := ResourceLoader.load_threaded_get(path)
	return res if res != null else load(path)


## Ends every request not taken yet (a read still running finishes on its thread and is dropped), so nothing the
## warm-up skipped stays held by the loader.
func drop() -> void:
	for path in _asked:
		if ResourceLoader.load_threaded_get_status(path) != ResourceLoader.THREAD_LOAD_INVALID_RESOURCE:
			var _dropped := ResourceLoader.load_threaded_get(path)
	_asked.clear()
