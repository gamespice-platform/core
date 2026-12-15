extends Node
## GSWeb's filesystem sync off the web: callable unguarded, counts no failures, does not error.
## The browser half (a failed IndexedDB save counted, logged and retried) is seen with tools/idb_probe.sh (a real Chromium: user:// files kept after a tab closed right after a write burst).
## Run: godot --headless --path . res://examples/web_selftest.tscn

const CHECKS := 27

var _passed := 0
var _failed := 0


func _ready() -> void:
	GSLog.set_level(GSLog.Level.ERROR)
	_check(not GSWeb.has_new_sync_failures(0, 0), "no failures is nothing new")
	_check(GSWeb.has_new_sync_failures(2, 1), "a higher count is new")
	_check(not GSWeb.has_new_sync_failures(1, 1), "the same count is not reported twice")
	# sync_failures() once called int() on the null eval returns off-web and errored.
	_check(GSWeb.sync_failures() == 0, "a desktop build has counted no failed saves")
	GSWeb.sync_filesystem()
	_check(true, "sync_filesystem is a no-op off-web")
	var flushed := await GSWeb.flush_filesystem(get_tree(), 2, 0.05)
	_check(flushed.ok, "flush_filesystem succeeds off-web")
	var none := await GSWeb.flush_filesystem(null)
	_check(none.ok, "and without a tree")
	# The browser flush waits for a save numbered after its request (gs_web.js counts them).
	_check(GSWeb.flush_verdict(4, 4, 0, 0) == GSWeb.FLUSH_PENDING, "a save that began before the request does not end the flush")
	_check(GSWeb.flush_verdict(4, 5, 0, 0) == GSWeb.FLUSH_DONE, "a later save that committed ends it")
	_check(GSWeb.flush_verdict(4, 3, 1, 1) == GSWeb.FLUSH_PENDING, "old failures are not new ones")
	_check(GSWeb.flush_verdict(4, 5, 1, 2) == GSWeb.FLUSH_FAILED, "a new failure wins over a commit")
	_check(GSWeb.flush_verdict(0, 0, 0, 0) == GSWeb.FLUSH_PENDING, "no save yet is pending")
	_check(GSWeb.page() == null, "page() is null off-web")
	_check(GSWeb.heap_bytes() == 0, "heap_bytes is 0 off-web")
	_check(not GSWeb.object_store_ready() and not GSWeb.object_held("0".repeat(64)), "no object store off-web")
	_check(GSWeb.held_object_count() == 0 and not GSWeb.drop_object("0".repeat(64)) and GSWeb.clear_objects() == 0, "the object store calls are no-ops off-web")
	_check(not GSWeb.lock_keyboard().ok, "lock_keyboard reports no page off-web")
	_check(not GSWeb.post_to_parent({"type": "x"}).ok, "post_to_parent reports no page off-web")
	_check(not GSWeb.download_text("a", "a.txt").ok, "download_text reports no page off-web")
	_check(not GSWeb.set_tab_guard_armed(true).ok, "set_tab_guard_armed reports no page off-web")
	_check(not GSWeb.has_tab_guard() and not GSWeb.is_metered(), "no tab guard and not metered off-web")
	GSWeb.publish("k", "v")
	GSWeb.reload_page()
	_check(true, "publish and reload_page are no-ops off-web")
	_check(GSWeb.query_param_from("?a=1&b=two", "b") == "two" and GSWeb.query_param_from("", "b") == "", "query_param_from parses a search string")
	_check(GSWeb.query_param("press") == "" and GSWeb.pathname() == "", "page queries are empty off-web")
	var js := FileAccess.get_file_as_string("res://addons/gs_core/web/gs_web.js")
	_check(not js.is_empty() and not js.contains("eval(") and not js.contains("new Function("), "gs_web.js evaluates no string")
	_check(js.contains("idbSyncStarted") and js.contains("idbSyncDone") and js.contains("idbSyncFailed"), "gs_web.js numbers the saves flush_filesystem waits on")
	_check(js.contains("IDBIndex.prototype.openKeyCursor") and js.contains("count()"), "gs_web.js answers the save's key walk from memory and checks it against count()")
	print("%d passed, %d failed" % [_passed, _failed])
	if _passed + _failed != CHECKS:
		print("ERROR: %d checks ran, %d expected" % [_passed + _failed, CHECKS])
		get_tree().quit(1)
		return
	get_tree().quit(1 if _failed > 0 else 0)


func _check(ok: bool, what: String) -> void:
	if ok:
		_passed += 1
	else:
		_failed += 1
	print("  %s  %s" % ["ok  " if ok else "FAIL", what])
