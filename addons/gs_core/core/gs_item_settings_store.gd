class_name GSItemSettingsStore
extends RefCounted

## The player's choices for workshop items on this device, one entry per (game, content_id):
## [code]{values, enabled, servers, dirty, touched, version}[/code]. [code]enabled[/code] null means "the item's default",
## [code]servers[/code] null means every server and solo.
## [code]version[/code] is the account's version last seen; [code]dirty[/code] marks a change the
## account has not taken yet, which the server's copy never overwrites; [code]touched[/code] names the
## keys changed here, the only ones a sync sends (the account keeps what is omitted).
##
## The menu writes it, sync (GameSpice Cloud) pushes and pulls it, the game reads it.

const PATH := "user://gs_cloud/workshop/item_settings.json"
const MODE_ALL := "all"
const MODE_ONLY := "only"
const MAX_SERVERS := 100
const MAX_SERVER_KEY := 200
const MAX_SERVER_NAME := 100


static func entry(game: String, content_id: String, path: String = PATH) -> Dictionary:
	var found: Variant = (_read(path).get(game, {}) as Dictionary).get(content_id, {})
	var e: Dictionary = found if found is Dictionary else {}
	return {
		"values": e.get("values", {}) if e.get("values") is Dictionary else {},
		"enabled": e.get("enabled") if e.get("enabled") is bool else null,
		"servers": clean_servers(e.get("servers")),
		# Never set nor pulled: sync leaves the account's `servers` alone.
		"has_servers": e.has("servers"),
		"dirty": bool(e.get("dirty", false)),
		"touched": e.get("touched", []) if e.get("touched") is Array else [],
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
	var want: Variant = enabled if enabled is bool else null
	if e["values"] != values:
		_touch(e, "values")
	# Not `!=`: GDScript refuses to compare a bool with null.
	if typeof(e["enabled"]) != typeof(want) or (want != null and e["enabled"] != want):
		_touch(e, "enabled")
	e["values"] = values
	e["enabled"] = want
	return _write(game, content_id, e, path)


## Limits the item to servers, or null for the default (every server and solo).
static func set_servers(game: String, content_id: String, servers: Variant,
		path: String = PATH) -> GSResult:
	var e := entry(game, content_id, path)
	e["servers"] = clean_servers(servers)
	e["has_servers"] = true
	_touch(e, "servers")
	return _write(game, content_id, e, path)


## A join to server [param key] required this pack. Without a subscription or a choice of servers it
## becomes on for that server only; a server list gains the server; "all servers" stays as it is.
## [param key] is one key or every alias of the server, the one to record first.
static func record_server(game: String, content_id: String, key: Variant, server_name: String,
		subscribed: bool, path: String = PATH) -> void:
	var keys := server_aliases(key)
	if keys.is_empty():
		return
	var now: Variant = entry(game, content_id, path)["servers"]
	var list: Array = []
	if now == null:
		if subscribed:
			return
	elif now["mode"] == MODE_ALL:
		return
	else:
		list = (now["list"] as Array).duplicate(true)
		for server: Dictionary in list:
			if server["key"] in keys:
				return
	# A full list forgets the oldest server a join added, never one the player chose.
	if list.size() >= MAX_SERVERS:
		for i in list.size():
			if list[i]["from_server"]:
				list.remove_at(i)
				break
	list.append({"key": keys[0], "name": server_name, "from_server": true})
	set_servers(game, content_id, {"mode": MODE_ONLY, "list": list}, path)


## [param raw] as a valid [code]servers[/code] value, or null. Over-long and extra entries are cut.
static func clean_servers(raw: Variant) -> Variant:
	if not raw is Dictionary or not (raw as Dictionary).get("mode") in [MODE_ALL, MODE_ONLY]:
		return null
	var list: Array = []
	var given: Variant = raw.get("list", [])
	for server: Variant in (given if given is Array else []):
		if list.size() >= MAX_SERVERS:
			break
		if not server is Dictionary or str(server.get("key", "")) == "":
			continue
		list.append({
			"key": str(server["key"]).left(MAX_SERVER_KEY),
			"name": str(server.get("name", "")).left(MAX_SERVER_NAME),
			"from_server": server.get("from_server") == true,
		})
	return {"mode": str(raw["mode"]), "list": list}


## Whether [param servers] has the item on for server [param key] ("" is solo).
static func on_for_server(servers: Variant, key: Variant) -> bool:
	if not servers is Dictionary or servers.get("mode") != MODE_ONLY:
		return true
	for server: Dictionary in servers.get("list", []):
		if server.get("key") in server_aliases(key):
			return true
	return false


## A server is known by up to three keys (join audience, server id, host:port): [param key] is one
## of them or all, as a list. Empty (solo) gives none.
static func server_aliases(key: Variant) -> PackedStringArray:
	var out := PackedStringArray()
	for one: String in (PackedStringArray([key]) if key is String else PackedStringArray(key)):
		if one != "":
			out.append(one.left(MAX_SERVER_KEY))
	return out


## The account's copy. Refused (false) while a local change is still waiting to be sent.
static func apply_account(game: String, content_id: String, values: Dictionary, enabled: Variant,
		version: int, path: String = PATH, servers: Variant = false) -> bool:
	var e := entry(game, content_id, path)
	if e["dirty"]:
		return false
	var want: Variant = enabled if enabled is bool else null
	# Anything but null or a Dictionary means the account's answer carried no `servers`.
	var has := typeof(servers) == TYPE_NIL or typeof(servers) == TYPE_DICTIONARY
	var on: Variant = clean_servers(servers) if has else e["servers"]
	if int(e["version"]) == version and e["values"] == values and e["enabled"] == want \
			and e["servers"] == on and (e["has_servers"] or not has):
		return true
	return _write(game, content_id, {"values": values, "enabled": want, "servers": on,
		"has_servers": has or e["has_servers"], "dirty": false, "version": version}, path).ok


## The account took what was sent. [param sent] is that entry: a change made since stays dirty.
static func mark_synced(game: String, content_id: String, sent: Dictionary, version: int,
		path: String = PATH) -> void:
	var e := entry(game, content_id, path)
	e["version"] = version
	# A key stays queued while what was sent (nothing, after a 409) is not what is stored.
	e["touched"] = e["touched"].filter(
		func(k: String) -> bool: return not sent.has(k) or var_to_str(e[k]) != var_to_str(sent[k]))
	e["dirty"] = not e["touched"].is_empty()
	_write(game, content_id, e, path)


## Whether the item is on: the player's choice, else [param fallback] (the item's default).
static func is_enabled(game: String, content_id: String, fallback: bool, path: String = PATH) -> bool:
	var chosen: Variant = entry(game, content_id, path)["enabled"]
	return chosen if chosen is bool else fallback


static func _touch(e: Dictionary, key: String) -> void:
	if key not in e["touched"]:
		e["touched"].append(key)
	e["dirty"] = true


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
	var kept := e.duplicate()
	if not kept.get("has_servers", false):
		kept.erase("servers")
	kept.erase("has_servers")
	if (kept.get("touched", []) as Array).is_empty():
		kept.erase("touched")
	of_game[content_id] = kept
	games[game] = of_game
	var made := GSPaths.ensure_parent_dir(path)
	if not made.ok:
		return made
	var wrote := GSPaths.write_json(path, {"version": 1, "games": games})
	if wrote.ok:
		GSWeb.sync_filesystem()
	return wrote
