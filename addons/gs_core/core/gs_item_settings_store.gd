class_name GSItemSettingsStore
extends RefCounted

## The player's choices for workshop items on this device, one entry per (game, content_id):
## [code]{values, enabled, dirty, version}[/code]. [code]enabled[/code] null means "the item's default".
## [code]version[/code] is the account's version last seen; [code]dirty[/code] marks a change the
## account has not taken yet, which the server's copy never overwrites.
##
## The menu writes it, sync (GameSpice Cloud) pushes and pulls it, the game reads it.

const PATH := "user://gs_cloud/workshop/item_settings.json"


static func entry(game: String, content_id: String, path: String = PATH) -> Dictionary:
	var found: Variant = (_read(path).get(game, {}) as Dictionary).get(content_id, {})
	var e: Dictionary = found if found is Dictionary else {}
	return {
		"values": e.get("values", {}) if e.get("values") is Dictionary else {},
		"enabled": e.get("enabled") if e.get("enabled") is bool else null,
		"dirty": bool(e.get("dirty", false)),
		"version": int(e.get("version", 0)),
	}


## content_id -> entry for [param game].
static func entries(game: String, path: String = PATH) -> Dictionary:
	var out := {}
	for content_id: String in (_read(path).get(game, {}) as Dictionary):
		out[content_id] = entry(game, content_id, path)
	return out


## A change made on this device. [param values] replaces the stored values ({} resets to defaults).
static func save(game: String, content_id: String, values: Dictionary, enabled: Variant,
		path: String = PATH) -> GSResult:
	var e := entry(game, content_id, path)
	e["values"] = values
	e["enabled"] = enabled if enabled is bool else null
	e["dirty"] = true
	return _write(game, content_id, e, path)


## The account's copy. Refused (false) while a local change is still waiting to be sent.
static func apply_account(game: String, content_id: String, values: Dictionary, enabled: Variant,
		version: int, path: String = PATH) -> bool:
	var e := entry(game, content_id, path)
	if e["dirty"]:
		return false
	var want: Variant = enabled if enabled is bool else null
	if int(e["version"]) == version and e["values"] == values and e["enabled"] == want:
		return true
	return _write(game, content_id,
		{"values": values, "enabled": want, "dirty": false, "version": version}, path).ok


## The account took what was sent. [param sent] is that entry: a change made since stays dirty.
static func mark_synced(game: String, content_id: String, sent: Dictionary, version: int,
		path: String = PATH) -> void:
	var e := entry(game, content_id, path)
	e["version"] = version
	e["dirty"] = e["values"] != sent.get("values") or e["enabled"] != sent.get("enabled")
	_write(game, content_id, e, path)


## Whether the item is on: the player's choice, else [param fallback] (the item's default).
static func is_enabled(game: String, content_id: String, fallback: bool, path: String = PATH) -> bool:
	var chosen: Variant = entry(game, content_id, path)["enabled"]
	return chosen if chosen is bool else fallback


static func _read(path: String) -> Dictionary:
	if not FileAccess.file_exists(path):
		return {}
	var read := GSPaths.read_json(path)
	if not read.ok or not read.value is Dictionary:
		return {}
	var games: Variant = (read.value as Dictionary).get("games", {})
	return games if games is Dictionary else {}


static func _write(game: String, content_id: String, e: Dictionary, path: String) -> GSResult:
	var games := _read(path)
	var of_game: Dictionary = games.get(game, {})
	of_game[content_id] = e
	games[game] = of_game
	var made := GSPaths.ensure_parent_dir(path)
	if not made.ok:
		return made
	var wrote := GSPaths.write_json(path, {"version": 1, "games": games})
	if wrote.ok:
		GSWeb.sync_filesystem()
	return wrote
