extends GSSimLoadGateNode

## Constants, signals, settings and state behind [GSLoadGate]; use [GSLoadGate].

## The [GSRegistry] name.
const SERVICE := &"gs_load_gate"
## Metadata the gate puts on its parent, read by [method of].
const META := &"gs_load_gate"
## Metadata a host puts on an ancestor to claim the covering job. Its value is an Object
## with [code]adopt_load_gate(gate)[/code].
const HOST_META := &"gs_load_gate_host"
## The reason [member require_camera] holds under.
const REASON_CAMERA := &"camera"
## The reason the gate holds under while waiting for a host or a warmup; never released by
## a game.
const REASON_SETTLE := &"settle"
## Settling: a body whose position moved less than this (metres) in a physics frame is still.
const REST_EPSILON := 0.001
## Settling: consecutive still physics frames after which a body counts as at rest.
const REST_FRAMES := 3
## Metadata on each frozen node while it settles (simulating, still covered, input off). A
## node that reads input itself can check it, or ask the gate's [method is_settling].
const SETTLING_META := &"gs_load_gate_settling"

enum State {
	CLOSED,   ## Something is held: covered, frozen nodes stopped.
	WARMING,  ## Nothing is held: materials are drawn once under the cover.
	OPEN,     ## Shown.
}

## Nothing is held any more; the warm-up under the cover starts now. A host warms and then
## calls [method host_finished].
signal ready_to_show()
## The cover has lifted and frozen nodes run again.
signal opened()
## Closed again after having been open (a map change). Not emitted for the initial state,
## which is closed.
signal closed()
## The status line or the fraction changed. [param fraction] is -1 for "no fraction".
signal progress_changed(fraction: float, text: String)

## Seconds after which the gate opens anyway, with a warning naming what was still held: a
## game that never releases must not leave the player behind a picture. Counted from each
## closing, or from the last [method GSLoadGate.advance] of a reason still held.
@export var timeout_sec: float = 20.0

## How far [method GSLoadGate.advance] can stretch [member timeout_sec], counted from the closing: a step that keeps
## advancing is slow, not stuck, and on a slow machine a step read file by file outlasted 20 s of cover shared with
## every step before it, so the game opened with that work undone. This still ends a step that advances forever. 0 = no ceiling.
@export var timeout_ceiling_sec: float = 120.0

## Longest a frame may spend on a hold's slice of work under the cover, in milliseconds. -1 picks 24 with no threads
## (a browser) and 0 elsewhere; `--cover-slice-msec=N` overrides. See [method slice_msec].
@export var cover_slice_msec: int = -1

## Hold until a current camera (3D or 2D) inside the game exists. A game with no camera of
## its own turns this off.
@export var require_camera: bool = true

## Physics frames to wait once nothing is held, so bodies land on collision that has just
## been built before the cover lifts.
@export var settle_physics_frames: int = 3

## The most physics frames the frozen nodes run, still covered, before the gate warms and
## opens, so a body frozen in the air lands out of sight. 30 because a 1 m drop takes 27
## frames at 60 Hz. 0 skips settling.
@export var settle_frames: int = 30

## End settling early once every frozen body is at rest: the engine says so (on floor, slower than [member settle_rest_speed]),
## or its position moved less than [constant REST_EPSILON] for [constant REST_FRAMES] frames, which a body lacking
## [code]is_on_floor()[/code] or velocity cannot fool. No position counts as rest.
@export var settle_until_rest: bool = true

## Metres per second under which a settling body counts as at rest.
@export var settle_rest_speed: float = 0.5

## Run [GSRenderWarmup] under the gate's own cover before lifting it (no host only).
@export var warm_up_on_open: bool = true

## Also warm everything under [member game_root], not only the [method warm_up] items. The level compiles as it is drawn under the cover
## anyway, and its quad-drawn copies are variants the real draw never uses: on FC web they cost 13 s of compiles per load, and crowded
## the browser's shader cache so a return visit compiled again. Off warms only the handed-in items.
@export var warm_game_root: bool = true

## With [member warm_game_root], skip hidden [Node3D] subtrees of [member game_root] ([code]skip_hidden[/code] of
## [method GSRenderWarmup.collect]): a hidden mesh the game keeps for picking is not drawn, so warming it only costs.
## Off by default, because a game may keep effects hidden under the root until they fire.
@export var warm_visible_only: bool = false

## A warm-up the gate closes under keeps drawing, and a later open reuses it, so every item is drawn once even when a
## hold lands mid-warm-up (cancelling logged "warm-up freed with 12 of 13 items never drawn"). Off cancels it on close.
@export var warm_survives_close: bool = true

## The warm-up's own cap. A headless run never draws, so this is what ends it there.
@export var warm_timeout_sec: float = 5.0

## Milliseconds a warm-up round may cost a frame; [member GSRenderWarmup.budget_msec]. One round of
## a game's every material was a 459 ms frame. 0 draws everything in rounds of the warm-up's batch size.
@export var warm_budget_msec: float = 40.0

## Seconds the gs-server-deploy shell's loading cover may spend on this warm-up before it lifts and leaves the rest to play
## (its own cap is 6; the shell reads this property from the gate or the game's root). 0 waits for all of it; a negative value
## leaves the shell's cap in force. A game with a heavy first draw on the web sets it so the compile happens behind the cover.
@export var warm_draw_max_sec: float = -1.0

## Light kinds the warm-up draws the items under too ([member GSRenderWarmup.light_passes]): a game whose muzzle
## flashes are omni lights or whose torches are spots sets them, or the first shot compiles every lit material in play.
## The launch option [code]cl_warm_lights[/code] ([method GSLoadBudget.warm_lights]) beats it. A host reads [method GSLoadGate.warm_light_passes].
@export_flags("Omni", "Spot", "Shadowed") var warm_lights: int = 0

## Seconds a host has, after [signal ready_to_show], to call [method host_finished].
@export var host_wait_sec: float = 10.0

## Mute the Master bus while the gate is closed (loading, a map change, settling, warming) and put it back when it opens, so no footstep, ambience, weapon or monster sound leaks from a world that is not shown yet. Only a mute this gate set is undone; a player-muted Master stays muted.
@export var mute_audio: bool = true

## Register as [constant SERVICE]. Off for a gate that must not replace another's entry.
@export var register_service: bool = true

## Registers as [code]gs_load_gate#scope[/code] instead when set.
@export var service_scope: StringName = &""

## The status line when nothing held says anything.
@export var default_text: String = "Loading"

## A scene to instance as the cover instead of [GSLoadingCover]. See [method _make_cover].
@export var cover_scene: PackedScene = null

## Adds a [GSBusyIndicator] (bottom-right progress bar and "may stutter" warning) bound to this gate,
## unless one is already registered. It also follows a registered content client; see [method GSLoadGate.watch_content].
@export var busy_indicator: bool = true

## Registry name of a content client (gs-cloud's is [code]gs_cloud_client[/code]) the indicator follows from the start. Empty follows none; see [method GSLoadGate.watch_content].
@export var content_service: StringName = &""

## The indicator this gate made or found, or null.
var indicator: GSBusyIndicator = null

## The cover, assignable before it is first needed. Anything with [code]show_cover()[/code],
## [code]hide_cover()[/code], [code]set_status(text)[/code] and
## [code]set_progress(fraction)[/code]; [GSLoadingCover] is the stock one.
var cover: Node = null

## The node whose subtree [member require_camera] looks in, and that [method collect_warm_items]
## collects from. The parent when unset.
var game_root: Node = null

var _state: State = State.CLOSED
## reason -> text
var _holds: Dictionary = {}
## reason -> [Callable, text]
var _requires: Dictionary = {}
## Insertion order of reasons, for "the newest says what is happening".
var _order: Array[StringName] = []
## instance id -> {"ref": WeakRef, "mode": int, "frozen": bool}
var _frozen: Dictionary = {}
var _warm_extra: Array = []
var _fraction: float = -1.0
var _progress_text: String = ""
var _last_text: String = ""
var _host: Object = null
var _closed_msec: int = 0
var _advanced_msec: int = 0
var _settled: int = 0
var _host_wait_msec: int = 0
var _warmup: Node = null
var _timed_out: Array[StringName] = []
var _added_user_signal := false
var _registered_as: StringName = &""
var _cover_made := false
var _settling := false
var _settle_done := false
var _settle_ran := 0
## instance id -> {"ref", "input", "unhandled", "key", "shortcut", "enabled"}: what settling
## turned off, restored when the gate opens.
var _input_held: Dictionary = {}
var _audio_muted := false
# Gates holding the Master mute (several in one process), and the mute state before the first one.
static var _mute_holders: int = 0
static var _mute_prior: bool = false


## True while this gate holds the Master bus muted.
func is_audio_muted() -> bool:
	return _audio_muted


## True while any gate holds the Master bus muted. A mixer pushing the sliders onto the buses asks this and leaves Master's mute alone
## (it unmuted Master under the cover, so gunshots and footsteps played while loading).
static func master_mute_held() -> bool:
	return _mute_holders > 0


## Puts the mute back when something unmuted Master while this gate is still closed.
func _keep_audio_muted() -> void:
	if _audio_muted and not AudioServer.is_bus_mute(0):
		AudioServer.set_bus_mute(0, true)


# hot-script: rules runs while loading, connecting or on a web request. Per-tick work here: WRITE IT IN RUST.
func _mute_audio() -> void:
	if _audio_muted or not mute_audio or not is_inside_tree():
		return
	_audio_muted = true
	if _mute_holders == 0:
		_mute_prior = AudioServer.is_bus_mute(0)
		AudioServer.set_bus_mute(0, true)
	_mute_holders += 1


func _unmute_audio() -> void:
	if not _audio_muted:
		return
	_audio_muted = false
	_mute_holders -= 1
	if _mute_holders == 0:
		AudioServer.set_bus_mute(0, _mute_prior)
