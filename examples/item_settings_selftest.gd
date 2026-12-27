extends Node

const PATH := "user://item_settings_selftest.json"

var _failed := 0


func _ready() -> void:
	var raw := [
		{"name": "mode", "type": "string", "enum": ["add", "replace"], "default": "add"},
		{"name": "count", "type": "int", "min": 1, "max": 5, "default": 2, "games": ["b"]},
		{"name": "Bad Name", "type": "bool", "default": true},
		{"name": "no_default", "type": "bool"},
	]
	var fields := GSItemSettings.fields_for(raw, "a")
	_check("invalid and other-game fields are left out", fields.size() == 1)
	_check("game b sees two", GSItemSettings.fields_for(raw, "b").size() == 2)
	var got := GSItemSettings.resolve(fields, [{"mode": "replace"}, {"mode": "nonsense"}])
	_check("a value that does not fit leaves the layer under it", got["mode"] == "replace")
	_check("clean drops unknown names", GSItemSettings.clean(fields, {"mode": "add", "x": 1}) == {"mode": "add"})

	if FileAccess.file_exists(PATH):
		DirAccess.remove_absolute(PATH)
	_check("default enabled", GSItemSettingsStore.is_enabled("a", "o/p", true, PATH))
	GSItemSettingsStore.save("a", "o/p", {"mode": "replace"}, false, PATH)
	_check("saved off", not GSItemSettingsStore.is_enabled("a", "o/p", true, PATH))
	_check("another game is untouched", GSItemSettingsStore.is_enabled("b", "o/p", true, PATH))
	_check("account does not overwrite a waiting change",
		not GSItemSettingsStore.apply_account("a", "o/p", {}, null, 4, PATH))
	var sent := GSItemSettingsStore.entry("a", "o/p", PATH)
	GSItemSettingsStore.mark_synced("a", "o/p", sent, 5, PATH)
	_check("synced", not GSItemSettingsStore.entry("a", "o/p", PATH)["dirty"])
	_check("then the account wins", GSItemSettingsStore.apply_account("a", "o/p", {"mode": "add"}, null, 6, PATH))
	_check("account value stored", GSItemSettingsStore.entry("a", "o/p", PATH)["values"] == {"mode": "add"})

	var store := GSItemSettingsStore
	_check("untouched servers are not sent", not store.entry("a", "o/p", PATH)["has_servers"])
	store.record_server("a", "o/s", "key:1", "One", false, PATH)
	store.record_server("a", "o/s", "key:2", "Two", false, PATH)
	var on: Variant = store.entry("a", "o/s", PATH)["servers"]
	_check("a join limits it to those servers", on["mode"] == "only" and on["list"].size() == 2)
	_check("on there", store.on_for_server(on, "key:2"))
	_check("off elsewhere and in solo",
		not store.on_for_server(on, "key:3") and not store.on_for_server(on, ""))
	store.record_server("a", "o/sub", "key:1", "One", true, PATH)
	_check("a subscription stays everywhere", store.entry("a", "o/sub", PATH)["servers"] == null)
	_check("unknown mode is the default", store.clean_servers({"mode": "some"}) == null)

	_check_full_list()
	_check_accounts()
	_check_untrusted_schema()
	print("item_settings_selftest: %s" % ("FAIL" if _failed else "PASS"))
	get_tree().quit(1 if _failed else 0)


func _check_full_list() -> void:
	var store := GSItemSettingsStore
	var chosen: Array = []
	for i in store.MAX_SERVERS:
		chosen.append({"key": "mine:%d" % i, "name": "", "from_server": false})
	store.set_servers("a", "o/full", {"mode": "only", "list": chosen}, PATH)
	var before := FileAccess.get_file_as_string(PATH)
	store.record_server("a", "o/full", "key:new", "New", false, PATH)
	_check("a list full of the player's own servers is left alone",
		FileAccess.get_file_as_string(PATH) == before)
	chosen[3]["from_server"] = true
	store.set_servers("a", "o/full", {"mode": "only", "list": chosen}, PATH)
	store.record_server("a", "o/full", "key:new", "New", false, PATH)
	var on: Variant = store.entry("a", "o/full", PATH)["servers"]
	_check("else a server a join added makes room", store.on_for_server(on, "key:new")
		and not store.on_for_server(on, "mine:3") and on["list"].size() == store.MAX_SERVERS)


func _check_accounts() -> void:
	var store := GSItemSettingsStore
	DirAccess.remove_absolute(PATH)
	store.save("a", "o/p", {"mode": "guest"}, null, PATH)
	store.claim("", PATH)
	_check("a guest owns nothing", store.entry("a", "o/p", PATH)["values"] == {"mode": "guest"})
	store.claim("alice", PATH)
	_check("the first account takes what was chosen before", store.entry("a", "o/p", PATH)["dirty"])
	store.claim("bob", PATH)
	_check("the next one sees none of it", store.entries("a", PATH).is_empty())
	store.save("a", "o/p", {"mode": "bob"}, false, PATH)
	store.claim("alice", PATH)
	var back := store.entry("a", "o/p", PATH)
	_check("and it is back, still unsent, with its owner",
		back["values"] == {"mode": "guest"} and back["dirty"] and back["enabled"] == null)
	store.claim("bob", PATH)
	_check("so is the other's", store.entry("a", "o/p", PATH)["values"] == {"mode": "bob"})
	for i in store.MAX_ACCOUNTS + 3:
		store.claim("other%d" % i, PATH)
		store.save("a", "o/p", {"n": str(i)}, null, PATH)
	var kept: Array = (GSPaths.read_json(PATH).value as Dictionary)["accounts"]
	_check("only the latest are kept", kept.size() == store.MAX_ACCOUNTS
		and str(kept[0]["account"]) == "other%d" % (store.MAX_ACCOUNTS + 1))
	store.claim("backbone:zed", PATH)
	store.save("a", "o/p", {"mode": "zed"}, null, PATH)
	store.claim("zed", PATH)
	_check("a sign-in's spelling of an account is the site's", store.entry("a", "o/p", PATH)["values"] == {"mode": "zed"})
	store.record_server("a", "o/p", "key:s", "S", false, PATH)
	store.forget_servers("a", "o/p", PATH)
	var left := store.entry("a", "o/p", PATH)
	_check("forgetting the servers keeps the rest unsent", left["servers"] == null
		and left["values"] == {"mode": "zed"} and left["touched"] == ["values"] and left["dirty"])


func _check_untrusted_schema() -> void:
	var many: Array = []
	for i in 500:
		many.append({"name": "f%d" % i, "type": "bool", "default": true})
	_check("a pack cannot fill the screen", GSItemSettings.fields_for(many).size() == GSItemSettings.MAX_FIELDS)
	for bad: Dictionary in [
		{"name": "x", "type": "string", "default": "", "max_length": "long"},
		{"name": "x", "type": "string", "default": "a", "enum": ["a", {"b": 1}]},
		{"name": "x", "type": "string", "default": "a", "enum": ["a"], "enum_labels": {"a": []}},
		{"name": "x", "type": "bool", "default": true, "label": "x".repeat(5000)},
	]:
		_check("refused: %s" % str(bad).left(80), GSItemSettings.fields_for([bad]).is_empty())


func _check(what: String, ok: bool) -> void:
	if not ok:
		_failed += 1
		printerr("FAIL: ", what)
