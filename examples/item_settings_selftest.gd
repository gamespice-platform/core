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

	print("item_settings_selftest: %s" % ("FAIL" if _failed else "PASS"))
	get_tree().quit(1 if _failed else 0)


func _check(what: String, ok: bool) -> void:
	if not ok:
		_failed += 1
		printerr("FAIL: ", what)
