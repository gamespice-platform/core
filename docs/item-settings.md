<p align="right"><a href="README.md">← Back to docs</a></p>

# Item settings

Settings a workshop item ships with, changed by the player on the GameSpice site or in the game's Workshop menu. A choice belongs to **(player, item, game)**: the same pack can be set differently in two games.

## Adding a setting to an addon

One file, `addons/<addon>/item_settings.json`. Nothing else to register: publishing merges the files into the pack's `provides.settings`, and a project that links the addon reads them directly.

```json
{
  "item": "gamemann/fc-weapons-ww2",
  "title": "WW2 weapons",
  "settings": [
    {
      "name": "weapons_mode", "type": "string", "default": "add",
      "enum": ["add", "replace"],
      "enum_labels": {"add": "Add to the game's weapons", "replace": "Replace the game's weapons"},
      "label": "How these weapons join the game",
      "description": "Replace leaves only WW2 weapons in loadouts.",
      "games": ["game-fatal-contact"]
    }
  ]
}
```

| Key | Meaning |
| --- | --- |
| `name` | 1-48 of `a-z 0-9 _`; unique in the pack |
| `type` | `bool`, `int`, `float`, `string` (a `string` with `enum` is a choice) |
| `default` | required, must fit the type and limits |
| `label`, `description`, `group`, `unit` | shown to the player |
| `min`, `max`, `step` | numbers |
| `enum`, `enum_labels`, `max_length` | strings (`max_length` defaults to 200) |
| `visible_if` | `{other_name: value or [values]}` |
| `games` | game slugs the setting applies to; absent or `"*"` means all |

The game reads the result with `GSItemSettings.fields_for` + `GSItemSettings.resolve`. A setting changes what the game does only if the game reads it.

## Items a game ships with

A game lists its built-in packs in its root `provides.json`, so they appear in the Workshop next to subscribed items, can be turned off, and can have settings:

```json
"items": [
  {"content_id": "gamemann/fc-weapons", "title": "Modern weapons", "default": true},
  {"content_id": "gamemann/fc-weapons-ww2", "title": "WW2 weapons", "default": false}
]
```

## Values

Layered, later wins: the field's `default`, the player's value (account, or the newer local change not yet sent), then the server operator's override. A value that no longer fits its field is ignored.

On this device: `GSItemSettingsStore`, `user://gs_cloud/workshop/item_settings.json`:

```json
{"version": 1, "games": {"<game>": {"<content_id>": {"values": {}, "enabled": null, "servers": null, "dirty": false, "touched": [], "version": 0}}},
 "owner": "<account>", "accounts": [{"account": "<another>", "games": {}}]}
```

`touched` lists the parts changed here (`values`, `enabled`, `servers`), the only ones sync sends; absent when empty. `claim(account)` runs when a player signs in: another account's choices are put aside in `accounts` (the latest 8) and come back with it. Choices made before anyone signed in go to the first account that does; signing out leaves them in place.

`servers` null (or absent) means every server and solo, else `{"mode": "all"|"only", "list": [{"key", "name", "from_server"}]}`: `only` is on for the listed servers and not in solo; `list` is kept but ignored with `all`. At most 100 entries, `key` 200 characters, `name` 100. A new entry's key is the challenge's `join_audience`, else its `server_id`, else the lowercased `host:port`; a server matches an entry holding any of the three. A join records each pack the server required (`record_server`): without a subscription or a server choice it is on for that server only.

`enabled` null means the item's default. `dirty` marks a change the account has not taken; sync sends it, and the account's copy never overwrites it.

## Account API (the site)

`GET /api/app/v1/workshop/settings?game=<slug>` answers

```json
{"game": "<slug>", "items": [{"content_id": "owner/pack", "values": {}, "enabled": null, "servers": null, "version": 3}]}
```

`POST /api/app/v1/workshop/settings` with `{"game", "content_id", "values"?, "enabled"?, "servers"?, "version"?}` answers the saved item. `values` replaces all values (`{}` resets); an absent key leaves that part alone; `enabled` or `servers` null restores the default. A stale `version` is a 409 carrying the current item in `error.details.item`; absent means overwrite. Values are checked against the pack's schema and unknown names are dropped.
