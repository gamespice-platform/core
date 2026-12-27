class_name GSItemSettings
extends RefCounted

## Settings a workshop item ships with and a player changes, per game.
##
## An addon declares them in [code]addons/<addon>/item_settings.json[/code]; publishing merges those
## files into the pack's [code]provides.settings[/code]. docs/item-settings.md has the format.
## The player's values live in [GSItemSettingsStore]; here is the schema and how values are layered.

const FRAGMENT_FILE := "item_settings.json"
## A game lists the items it ships with in the [code]items[/code] key of its root provides.json.
const GAME_FILE := "res://provides.json"
const TYPES: Array[String] = ["bool", "int", "float", "string"]
## The most a pack may declare: its schema is someone else's data, drawn on the player's screen.
const MAX_FIELDS := 64
const MAX_ENUM := 64
const MAX_TEXT := 400
const _KEEP: Array[String] = ["label", "description", "group", "unit", "min", "max", "step", "enum",
	"enum_labels", "visible_if", "games", "max_length"]


## The valid fields of [param raw] that apply to [param game] ("" for any game). Invalid fields are
## left out: a pack made by a newer client must not break an older one.
static func fields_for(raw: Variant, game: String = "") -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	if not raw is Array:
		return out
	var seen := {}
	for entry: Variant in raw:
		if out.size() >= MAX_FIELDS:
			break
		if not entry is Dictionary or field_error(entry as Dictionary) != "":
			continue
		var field: Dictionary = entry
		var games: Array = field.get("games", [])
		if game != "" and not games.is_empty() and not games.has(game) and not games.has("*"):
			continue
		var name := str(field["name"])
		if seen.has(name):
			continue
		seen[name] = true
		var clean_field := {"name": name, "type": str(field.get("type", "bool"))}
		for key in _KEEP:
			if field.has(key):
				clean_field[key] = field[key]
		var fallback: Variant = coerce(clean_field, field.get("default"))
		clean_field["default"] = fallback if fallback != null else _zero(clean_field)
		out.append(clean_field)
	return out


## Why [param field] is not a usable declaration, or "". The publisher refuses on this.
static func field_error(field: Dictionary) -> String:
	var name := str(field.get("name", ""))
	if not is_name(name):
		return "setting name '%s' must be 1-48 of a-z, 0-9 and _" % name
	var type := str(field.get("type", "bool"))
	if not TYPES.has(type):
		return "%s: type '%s' is not one of %s" % [name, type, ", ".join(TYPES)]
	if field.has("enum") and (type != "string" or not field["enum"] is Array
			or (field["enum"] as Array).is_empty() or (field["enum"] as Array).size() > MAX_ENUM):
		return "%s: enum must be a list of 1 to %d values on a string setting" % [name, MAX_ENUM]
	for key: String in ["min", "max", "step"]:
		if field.has(key) and not (field[key] is int or field[key] is float):
			return "%s: %s must be a number" % [name, key]
	for key: String in ["label", "description", "group", "unit"]:
		if field.has(key) and (not field[key] is String or (field[key] as String).length() > MAX_TEXT):
			return "%s: %s must be text of at most %d characters" % [name, key, MAX_TEXT]
	var limit: Variant = field.get("max_length", 200)
	if not (limit is int or limit is float) or limit < 1:
		return "%s: max_length must be a number above 0" % name
	if type == "string" and field.has("enum"):
		for value: Variant in field["enum"]:
			if not value is String or (value as String).length() > MAX_TEXT:
				return "%s: every enum value must be text of at most %d characters" % [name, MAX_TEXT]
	if field.has("visible_if") and not field["visible_if"] is Dictionary:
		return "%s: visible_if must be an object" % name
	if field.has("games") and not field["games"] is Array:
		return "%s: games must be a list" % name
	if field.has("enum_labels"):
		if not field["enum_labels"] is Dictionary:
			return "%s: enum_labels must be an object of value to text" % name
		for shown: Variant in (field["enum_labels"] as Dictionary).values():
			if not shown is String or (shown as String).length() > MAX_TEXT:
				return "%s: every enum label must be text of at most %d characters" % [name, MAX_TEXT]
	if not field.has("default") or coerce(field, field["default"]) == null:
		return "%s: needs a default that fits its type and limits" % name
	return ""


static func is_name(name: String) -> bool:
	if name.is_empty() or name.length() > 48:
		return false
	for i in name.length():
		var c := name.unicode_at(i)
		if not (c == 95 or (c >= 48 and c <= 57) or (c >= 97 and c <= 122)):
			return false
	return true


## [param value] as the field's type, or null when it does not fit.
static func coerce(field: Dictionary, value: Variant) -> Variant:
	match str(field.get("type", "bool")):
		"bool":
			return value if value is bool else null
		"int", "float":
			if not (value is int or value is float):
				return null
			var n := float(value)
			if not is_finite(n) or (field["type"] == "int" and n != roundf(n)):
				return null
			if field.has("min") and n < float(field["min"]):
				return null
			if field.has("max") and n > float(field["max"]):
				return null
			return int(n) if field["type"] == "int" else n
		"string":
			if not value is String:
				return null
			if field.has("enum") and not (field["enum"] as Array).has(value):
				return null
			if (value as String).length() > int(field.get("max_length", 200)):
				return null
			return value
	return null


## The defaults of [param fields], overlaid with each of [param layers] in order (later wins).
## A value that no longer fits its field is skipped, so the layer under it shows.
static func resolve(fields: Array[Dictionary], layers: Array[Dictionary] = []) -> Dictionary:
	var out := {}
	for field in fields:
		var name: String = field["name"]
		out[name] = field["default"]
		for layer in layers:
			var v: Variant = coerce(field, layer.get(name))
			if v != null:
				out[name] = v
	return out


## Only the keys of [param values] that are a field of [param fields] with a fitting value.
static func clean(fields: Array[Dictionary], values: Dictionary) -> Dictionary:
	var out := {}
	for field in fields:
		var v: Variant = coerce(field, values.get(field["name"]))
		if v != null:
			out[field["name"]] = v
	return out


## content_id -> {title, settings} from every [code]addons/*/item_settings.json[/code] under
## [param root], which is how a game reads the addons linked into its own project.
static func load_local(root: String = "res://addons") -> Dictionary:
	var out := {}
	var names := DirAccess.get_directories_at(root)
	# A linked addon is a symlink, which some platforms list as a file.
	names.append_array(DirAccess.get_files_at(root))
	names.sort()
	for dir in names:
		var path := root.path_join(dir).path_join(FRAGMENT_FILE)
		if not FileAccess.file_exists(path):
			continue
		var read := GSPaths.read_json(path)
		if not read.ok or not read.value is Dictionary:
			GSLog.warn("item.settings", "unreadable settings file", {"path": path})
			continue
		var doc: Dictionary = read.value
		var item := str(doc.get("item", ""))
		if item == "" or not doc.get("settings") is Array:
			GSLog.warn("item.settings", "settings file needs 'item' and 'settings'", {"path": path})
			continue
		var entry: Dictionary = out.get(item, {"title": str(doc.get("title", item)), "settings": []})
		(entry["settings"] as Array).append_array(doc["settings"] as Array)
		out[item] = entry
	return out


## The items the game ships with: [{content_id, title, default}] from its provides.json.
static func game_items(path: String = GAME_FILE) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	if not FileAccess.file_exists(path):
		return out
	var read := GSPaths.read_json(path)
	if not read.ok or not read.value is Dictionary:
		return out
	var items: Variant = (read.value as Dictionary).get("items", [])
	if not items is Array:
		return out
	for raw: Variant in items:
		if raw is Dictionary and str((raw as Dictionary).get("content_id", "")) != "":
			var item: Dictionary = raw
			out.append({
				"content_id": str(item["content_id"]),
				"title": str(item.get("title", item["content_id"])),
				"default": bool(item.get("default", true)),
			})
	return out


static func _zero(field: Dictionary) -> Variant:
	match str(field["type"]):
		"int":
			return int(field.get("min", 0))
		"float":
			return float(field.get("min", 0.0))
		"string":
			return str((field["enum"] as Array)[0]) if field.has("enum") else ""
	return false
