extends Node

## Exercises [GSSpool]: a dead process's file is taken over once, a live one's never, credentials stay apart, and values keep their types.

const CHECKS := 14
const DIR := "user://spool_selftest"

var _passed := 0
var _failed := 0


class Config extends RefCounted:
	var integration_token := ""


class Client extends RefCounted:
	var config := Config.new()


func _ready() -> void:
	GSLog.set_level(GSLog.Level.ERROR)
	print("gs-core spool self-test")
	GSPaths.remove_tree(DIR)
	_takeover()
	_same_process()
	_credentials()
	GSPaths.remove_tree(DIR)
	print("spool: %d passed, %d failed" % [_passed, _failed])
	get_tree().quit(1 if _failed > 0 or _passed != CHECKS else 0)


## Writes a state as a process that no longer runs would have.
func _leave(kind: String, key: String, owner: String, state: Variant) -> void:
	GSPaths.ensure_dir(DIR)
	GSPaths.write_bytes(DIR.path_join("%s-%s-%s-1.bin" % [kind, key, owner]), var_to_bytes(state))


func _takeover() -> void:
	var state := {"n": 3, "f": 0.1, "id": &"p1", "list": [{"a": null}]}
	_leave("t", "k", "999999999-5", state)
	var a := GSSpool.open("t", "k", DIR)
	var b := GSSpool.open("t", "k", DIR)
	var got := a.recover()
	_check(got == state and got["n"] is int, "a dead process's state comes back with its types")
	_check(b.recover().is_empty(), "and only once")
	_check(DirAccess.get_files_at(DIR).size() == 1, "it stays on disk until it is replaced")
	a.save({"n": 4})
	a.save({})
	_check(DirAccess.get_files_at(DIR).is_empty(), "an empty state removes the file")
	_leave("t", "k", "999999999-5", "not a state")
	_check(a.recover().is_empty() and DirAccess.get_files_at(DIR).is_empty(), "an unreadable state is dropped")
	if GSSpool._owner(OS.get_process_id()).ends_with("-0"):
		_leave("t", "k", "1-1", {"n": 1})
		_check(a.recover().is_empty(), "without start times a fresh file is left alone")
	else:
		_leave("t", "k", "%d-1" % OS.get_process_id(), {"n": 1})
		_check(a.recover() == {"n": 1}, "a reused pid does not keep a dead file alive")
	a.save({})


func _same_process() -> void:
	var a := GSSpool.open("s", "k", DIR)
	a.save({"n": 1})
	var b := GSSpool.open("s", "k", DIR)
	_check(b.recover().is_empty(), "a live spool of this process keeps its file")
	a = null
	_check(b.recover() == {"n": 1}, "a freed one's is taken over")
	b.save({})


func _credentials() -> void:
	var client := Client.new()
	_check(GSSpool.for_client("c", client) == null, "a client without a credential has no spool")
	_check(GSSpool.for_client("c", RefCounted.new()) == null, "nor one without a config")
	client.config.integration_token = "secret-token"
	var a := GSSpool.for_client("c", client)
	_check(a != null and not a._path.contains("secret"), "a credential gives one that does not name it")
	_check(GSSpool.for_client("c", client)._prefix == a._prefix, "the same one each time")
	client.config.integration_token = "another"
	_check(GSSpool.for_client("c", client)._prefix != a._prefix, "and another for another credential")
	_leave("c", "k1", "999999999-5", {"n": 1})
	_check(GSSpool.open("c", "k2", DIR).recover().is_empty(), "another credential's file is not taken")


func _check(ok: bool, what: String) -> void:
	if ok:
		_passed += 1
	else:
		_failed += 1
		print("FAIL: %s" % what)
