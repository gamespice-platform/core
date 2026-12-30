<p align="right"><a href="README.md">← Back to docs</a></p>

# `loading/`: the game is not ready to be seen yet

`GSLoadGate` is one node a game holds closed while its level, camera and players arrive, and that lifts a cover once they have. `GSLoadingCover` is the plain cover it shows when nothing else covers the screen. `examples/load_gate_selftest` is the suite.

## Why it exists

A delivered game is on screen the moment its scene is added. Its map usually arrives after signon, its camera after the local player spawns, its other players a snapshot or two later, and every material compiles the first time it is drawn (synchronously in a browser). Without a cover the player watches a half-built world, a body falling through floor that does not exist yet, and a stall at each first sight. The client shell already had a cover for a game that declared a duck-typed `ready_to_show` contract on its root; one game did. The gate makes the same thing a few lines for every game, and gives a cover outside the shell too (`./game.sh play`, a standalone run), where there was none.

## Using it

```gdscript
# The client's root, _ready():
gate = GSLoadGate.new()
add_child(gate)                                     # a child of the game's root
gate.hold(&"map", "Loading the map")                # until the level is built
gate.require(&"player", func() -> bool: return player != null, "Joining")
gate.warm_up(weapon_materials)                      # drawn once under the cover
# When the local body exists:
gate.freeze(player)                                 # stopped while held, settles under the cover, then shown
# When the level is in:
gate.release(&"map")
# A map change: hold again. The cover returns and frozen nodes stop until it is released.
```

- `hold(reason, text)` / `release(reason)`: the gate is closed while any reason is held. The newest reason with text is the cover's status line.
- `require(reason, predicate, text)`: held until the predicate returns true, asked every frame. A predicate whose object is freed counts as met.
- `require_camera` (on by default) holds `camera` until a current `Camera3D` or `Camera2D` inside the game exists. A game with no camera turns it off.
- `settle_physics_frames` (3): once nothing is held, physics frames to wait so bodies land on collision built that frame.
- **Settling** (on by default): once nothing is held and `settle_physics_frames` have run, the frozen nodes run again for up to `settle_frames` (30) physics frames, still covered, with their input off, and only then does the gate warm up and open. Without it a body frozen in the air started falling the frame the cover lifted: game-playlot's player visibly dropped a metre onto the floor. 30 because a 1 m drop takes 27 frames at 60 Hz. `settle_until_rest` (on) ends it once every frozen body is at rest, judged per body as either "the engine says so" (it has `is_on_floor()`, is on the floor, and is slower than `settle_rest_speed`, 0.5 m/s, by its `velocity` or `linear_velocity`; two frames) or "its `global_position` moved less than 1 mm (`REST_EPSILON`) for 3 physics frames in a row (`REST_FRAMES`)". The position test is the one that cannot be fooled: a body with no `is_on_floor()`/`velocity` used to count as at rest immediately, so the cover lifted on a body still falling, and a `CharacterBody3D` the game moves by script (not `move_and_slide`) always reports no floor and a velocity unrelated to its motion, so it always ran the whole cap. A node with no position (a plain `Node`) is at rest. A body spawned standing costs two or three frames. `settle_frames = 0` is the old behaviour, frozen until open. A hold while settling stops the nodes again, and the next release settles afresh; a map change (a hold while open) settles again too. During settling `state()` is still `CLOSED` and `is_open()` false, so a host and any code that checks `is_open()` see nothing new; `is_settling()` says which part of closed it is.
- **Input while settling.** A body whose `process_mode` is restored reads input as well as simulating, so the gate turns input off on each settling node and everything under it, and puts it back when it opens: the event callbacks (`set_process_input`, `_unhandled_input`, `_unhandled_key_input`, `_shortcut_input`), and an `input_enabled` property where there is one. That property is gs-player-controller's: a controller with it off still simulates with every input released (falls, slides to a stop, is pushed), which is exactly what settling needs, so the family's controllers need no change. Polling (`Input.is_action_pressed` in `_physics_process`) cannot be switched off from outside, so a node that polls input with no `input_enabled` is frozen with `freeze_input(node)` instead: like `freeze`, but stopped through settling as well, until open. Code elsewhere that reads input checks `is_open()` (false until settling and the warm-up are over), `is_settling()`, or the `gs_load_gate_settling` metadata (`SETTLING_META`) on the frozen node. The alternatives were worse: re-freezing input-reading children while their body runs breaks a body that reads its own input in its own `_physics_process`, and a family-wide "is input allowed" query would need every controller to call it.
- **Audio** (API 39): `mute_audio` (on) mutes the Master bus from the moment the gate closes (including the first close and a map change) until it opens or leaves the tree, so no footsteps, ambience, weapons or monsters are heard behind the cover. It restores the mute state it found, so a player-muted Master stays muted; `is_audio_muted()`.
- `set_progress(fraction, text)`: `-1` is "no fraction" (indeterminate bar).
- `freeze(node)`: the node's `process_mode` is `DISABLED` while closed and its own mode comes back when the gate opens, again after every re-close (it runs during settling, above); freed nodes are forgotten, `unfreeze(node)` restores at once, and a gate that leaves the tree restores everything.
- `timeout_sec` (20): counted from each closing, after which the gate opens anyway with one `GSLog.warn` naming every reason still held. A game that never releases must not leave the player behind a picture. `advance(reason)` (API 50) says a held step finished a piece of its work: the timeout then counts from that call, but never past `timeout_ceiling_sec` (120, 0 = no ceiling) after the closing. A content download whose bytes are still arriving counts the same way (API 70), with no call from the game. A step read file by file on a slow machine is slow, not stuck: FC's weapon models, read inline in headless on PH, outlasted 20 s of cover shared with every step before them, and the game opened with 15 of 19 unread.
- Signals: `closed` (again after having been open; the first, initial state is not announced), `ready_to_show` (nothing held; the warm-up starts), `opened`, `progress_changed(fraction, text)`.
- `GSLoadGate.of(node)` finds the gate from any node under the game (the gate puts `META` on its parent), else the registered one. It registers as `gs_load_gate`, or `gs_load_gate#<service_scope>`; `register_service = false` keeps a second gate in one process from replacing the first's entry.

## Who covers the screen

A host claims the job by putting `HOST_META` (`gs_load_gate_host`) on an ancestor of the gate, with an object that has `adopt_load_gate(gate)`. The gate calls it on entering the tree, shows nothing of its own, and after `ready_to_show` waits in `WARMING` for the host's `host_finished()` (at most `host_wait_sec`). A host that finds a gate later calls `hosted_by(host)`. GameSpice Server Deploy's shell is such a host: its loading screen shows the gate's line and bar, and it draws the materials itself.

With no host the gate shows its own cover and, once nothing is held, runs `GSRenderWarmup` on the current `Camera3D` (the tree's materials plus `warm_up` items, capped by `warm_timeout_sec`) before lifting it. It draws them in rounds sized to `warm_budget_msec` per frame (the launch option `cl_warm_frame_ms`, read through `GSLoadBudget.warm_frame_ms`, overrides it for every game) from the measured cost of the last round, so a game's first-draw compiles spread over many short frames instead of one long one; 0 restores one round per `batch_size`. `warm_game_root = false` leaves the tree out and warms only the `warm_up` items: the level compiles as it is drawn under the cover anyway, and on FC web its quad-drawn copies cost 13 s per load and crowded the browser's shader cache. `warm_visible_only` keeps the tree but leaves hidden `Node3D` subtrees out (Playlot keeps its batched boxes hidden for picking: ~48k one-mesh items, of which ~2k draw). The warm-up runs with `PROCESS_MODE_ALWAYS` because the camera is usually under a body the gate froze, and a disabled warm-up never reaches its own timeout. `warm_lights` (API 62) has the warm-up draw the items again under an omni and/or spot light (`GSRenderWarmup.light_passes`), for a game whose muzzle flashes or torches would otherwise compile every lit material the first time they light; a host reads `warm_light_passes()`, and `cl_warm_lights` overrides it.

The cover is subclass-or-assign: assign `gate.cover` (any node with `show_cover()`, `hide_cover()`, `set_status(text)`, `set_progress(fraction)`), set `cover_scene`, override `_make_cover()`, or subclass `GSLoadingCover` and override `_build()`. It shows at full opacity in the frame it is asked to: a fade-in is a quarter of a second of exactly what it is covering.

## Showing the cover in time, and the busy indicator

`gate.hold(...)` sets the cover visible at once, but nothing is drawn until the frame ends: a caller that holds and then unloads or installs a map in the same frame shows the cover seconds late (the 10 s late loading screen). `await gate.hold_shown(reason, text)` holds and waits one frame, so the cover is on screen before the heavy work starts. A map session should `await` the hold before its synchronous unload/install, not hold in the same frame it starts.

`GSBusyIndicator` (layer 125, above the cover) is a bottom-right panel with a progress bar, a line of status, a second line of detail ("12 MB of 340 MB, part 3 of 30") and the warning "Still loading, the game may stutter." The gate adds one (`busy_indicator`, on by default; reused when one is registered as `gs_busy_indicator`) and it follows the gate. `gate.watch_content()` (or `indicator.watch_service(name)`, `bind_cloud(client)`) also follows a content client by its signals (`job_progress_changed`, `progress_changed`, `phase_changed`, `failed`), so a download before play, when a shell skips its cover, still shows a bar. Once the bound gate is open (play is live) the panel stays hidden for downloads, mounts and the steady-frames tail, so it never draws over the HUD; an error still shows, and a host sets `blocks_play = true` while a download truly stops play. When the last source ends it stays until `steady_frames` (30) frames in a row take under `steady_msec` (80), at most `max_tail_sec` (45), which covers shader compiles and world builds after the gate opens. Other work can show it with `begin(reason, text, fraction, detail)` / `update` / `end`. A quota failure (`GSError.CODE_QUOTA`) stays up with its message and a "Clear downloaded content" button that calls the store's `clear_unpinned()`; any other failure shows its message. A hosted gate's progress is left to the host's cover. `margin_right` and `margin_bottom` (16 px) place it, so a game with a bottom-right HUD raises it clear. `GSBusyIndicator.capture_suppressed` (static) keeps the panel hidden for a screenshot: a software-rendered run never reaches the steady frames, so `GSShotGate.wait_lifted` sets it (argument `hide_busy`, default true).

### Real progress: GSLoadProgress

The work behind the cover reports how far it got, so the bar is a real fraction instead of a spinner. `GSLoadGate.report(stage, done, total)` (static, the same as `GSLoadProgress.report`) stores three ints per stage, cheap enough for a per-item loop; `report_done(stage)` or a `total` of 0 ends it, and a stage not reported for `STALE_MSEC` (15 s) stops counting. The newest active stage wins.

| Stage | Reported by | Line |
| --- | --- | --- |
| `materials` | `GSRenderWarmup` (items drawn of queued) | Compiling materials |
| `shaders` | `GSShaderGroupArm`, gs-game's `GSGameShaderWarm` | Preparing shaders |
| `weapons` | zee-gs-weapons' view warm-up | Preparing weapons |
| `download` | gs-cloud's job (bytes) | Downloading content |
| `map` | a `GSFrameSlice` made with that stage (`step(done, total)`) | Building the map |
| `content` | gs-cloud's slice loader (scripts and scenes) | Loading content |

A closed gate with no `set_progress` of its own shows the newest stage's fraction and line on its cover (and re-emits `progress_changed`, at most every `PROGRESS_EMIT_MSEC`, for a host's cover); an open gate shows none. `GSBusyIndicator` mirrors it as the `progress` source with a "12 of 40" detail, leaving `download` to a bound content client. A game names its own stage with `GSLoadProgress.set_label(stage, text)`; no game code is needed for the stock ones.

### Reading early: GSThreadedReads

A warm-up that loads a scene per item reads each file on the main thread, one long frame at a time under the cover. `GSThreadedReads.request(paths, type_hint)` asks the loader's worker threads for them before the map loads; the warm-up then waits a frame while `reading(path)` and calls `take(path)`, which also loads inline for a path never asked. Where `GSLoadBudget.loader_threads_usable()` is false (no threads, the web engine) nothing is asked and `take` is a plain `load()`. Pass `threaded = false` from the game's own switch to keep the old inline path. `drop()` ends what the warm-up skipped, so the loader holds nothing.

## Older shells

A shell built before the gate looks only at the game root: `signal ready_to_show`, `is_ready_to_show()`, `warm_up_items()`. The gate adds `ready_to_show` to its parent as a user signal (unless the root declares its own, which it then leaves alone) and emits it when it opens, so such a shell still covers until then. It cannot add methods, so a root that wants an older shell to warm its extra items keeps a `warm_up_items()` that returns `gate.warm_items()`.

## Things that look wrong and are not

- The gate is `PROCESS_MODE_ALWAYS`: it must keep counting under a paused tree and over the nodes it froze.
- A hold during `WARMING` goes back to `CLOSED` without `closed` (it was never open); a host checks the gate's state after its warm-up and keeps its screen up if the gate is closed again, and the next `ready_to_show` warms again.
- Settling, `freeze_input` and `is_settling` are part of API level 10: level 10 had not been tagged when they were added.
- A pack runs on the GameSpice Core its shell carries. A game naming `GSLoadGate` needs GameSpice Core API level 10 (its derived `requires.json` asks for it, and an older host refuses the pack rather than misrunning it).
- `load_gate_selftest` removes its `GSLog` sink in `_exit_tree`. With the sink left in `GSLog`'s static list the suite printed "0 failed" and then the process aborted at exit (`corrupted size vs. prev_size`, exit 134), in every section alone: the engine's teardown frees what the leftover Callable points at twice.
