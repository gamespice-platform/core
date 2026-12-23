class_name GSLoadingCover
extends CanvasLayer

## The plain cover a [GSLoadGate] shows when nothing else does: dark full screen with a soft accent glow, title, tip, status line, thin progress bar and percentage. Shown at full opacity, never fading in.
## Subclass and override [method _build], or give the gate any node with show_cover/hide_cover/set_status/set_progress
## ([member GSLoadGate.cover], [member GSLoadGate.cover_scene]). A host claiming the job means this is never built.

## Above every game's own UI layers.
const LAYER := 120
## Clear space kept round the text, and the widest the column grows: a long status wraps in a column this wide, centred.
const MARGIN := 24
const MAX_WIDTH := 560.0
## The UI typeface the loading screens and the menus share (Inter, OFL).
const FONT_PATH := "res://addons/gs_core/fonts/InterVariable.ttf"
const BAR_HEIGHT := 4

@export var background := Color(0.043, 0.051, 0.067, 1.0)
@export var text_color := Color(0.93, 0.95, 0.98, 1.0)
## The bar, its glow and the wash of light over the background.
@export var accent := Color(0.36, 0.78, 1.0, 1.0)
## Game name above the status line; empty builds no title.
@export var title := "":
	set(value):
		title = value
		_sync_text(0)
## Already-translated hint under the title; empty builds no tip.
@export var tip := "":
	set(value):
		tip = value
		_sync_text(1)
## Title colour; the default follows [member text_color].
@export var title_color := Color(0, 0, 0, 0)

var _root: Control = null
var _box: VBoxContainer = null
var _title: Label = null
var _tip: Label = null
var _status: Label = null
var _bar: ProgressBar = null
var _percent: Label = null
var _showing := false

static var _fonts: Dictionary = {}


func _init() -> void:
	layer = LAYER
	name = "LoadingCover"
	process_mode = Node.PROCESS_MODE_ALWAYS


func _ready() -> void:
	if _root == null:
		_build()
	visible = _showing


## Builds the view. Override for a different look; keep [member _status] and [member _bar]
## (or override [method set_status] and [method set_progress] too).
func _build() -> void:
	_root = ColorRect.new()
	(_root as ColorRect).color = background
	_root.set_anchors_preset(Control.PRESET_FULL_RECT)
	_root.mouse_filter = Control.MOUSE_FILTER_STOP
	add_child(_root)
	_root.add_child(_glow())

	# A margin of at least MARGIN around the column, so a long status wraps inside the screen instead of running edge to edge.
	var margin := MarginContainer.new()
	margin.set_anchors_preset(Control.PRESET_FULL_RECT)
	margin.mouse_filter = Control.MOUSE_FILTER_IGNORE
	for side in ["left", "right", "top", "bottom"]:
		margin.add_theme_constant_override("margin_" + side, MARGIN)
	_root.add_child(margin)
	_root.resized.connect(_fit_margin.bind(margin))
	_fit_margin.call_deferred(margin)
	var box := VBoxContainer.new()
	box.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	box.add_theme_constant_override("separation", 14)
	margin.add_child(box)
	_box = box
	_sync_text(0)
	_sync_text(1)

	_status = _line(16, text_color, 500)
	box.add_child(_status)

	_bar = ProgressBar.new()
	_bar.custom_minimum_size = Vector2(0, BAR_HEIGHT)
	_bar.show_percentage = false
	_bar.max_value = 100.0
	_bar.indeterminate = true
	_bar.add_theme_stylebox_override("background", bar_box(Color(1, 1, 1, 0.08)))
	var fill := bar_box(accent)
	fill.shadow_color = Color(accent, 0.45)
	fill.shadow_size = 6
	_bar.add_theme_stylebox_override("fill", fill)
	box.add_child(_bar)

	_percent = _line(13, Color(text_color, 0.55), 500)
	_percent.text = " "
	box.add_child(_percent)


## The shared UI face at a weight, or null where the addon's font did not come with it.
static func ui_font(weight: int = 400) -> Font:
	if _fonts.has(weight):
		return _fonts[weight]
	var base: Font = null
	if ResourceLoader.exists(FONT_PATH):
		base = load(FONT_PATH) as Font
	elif FileAccess.file_exists(FONT_PATH):
		var raw := FontFile.new()
		if raw.load_dynamic_font(FONT_PATH) == OK:
			base = raw
	var face: FontVariation = null
	if base != null:
		face = FontVariation.new()
		face.base_font = base
		var server := TextServerManager.get_primary_interface()
		face.variation_opentype = {server.name_to_tag("wght"): weight}
		face.opentype_features = {server.name_to_tag("tnum"): 1}
	_fonts[weight] = face
	return face


## A pill for a bar's track or fill.
static func bar_box(color: Color) -> StyleBoxFlat:
	var s := StyleBoxFlat.new()
	s.bg_color = color
	s.set_corner_radius_all(BAR_HEIGHT)
	return s


## A centred, wrapping line in the shared face.
func _line(size: int, color: Color, weight: int) -> Label:
	var label := Label.new()
	label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	label.add_theme_font_size_override("font_size", size)
	label.add_theme_color_override("font_color", color)
	var face := ui_font(weight)
	if face != null:
		label.add_theme_font_override("font", face)
	return label


## A soft light in the accent falling from the top, so the dark screen has some depth.
func _glow() -> TextureRect:
	var gradient := Gradient.new()
	gradient.set_color(0, Color(accent, 0.11))
	gradient.set_color(1, Color(accent, 0.0))
	var texture := GradientTexture2D.new()
	texture.gradient = gradient
	texture.fill = GradientTexture2D.FILL_RADIAL
	texture.fill_from = Vector2(0.5, 0.0)
	texture.fill_to = Vector2(0.5, 0.85)
	var rect := TextureRect.new()
	rect.texture = texture
	rect.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	rect.stretch_mode = TextureRect.STRETCH_SCALE
	rect.mouse_filter = Control.MOUSE_FILTER_IGNORE
	rect.set_anchors_preset(Control.PRESET_FULL_RECT)
	return rect


## Side margins: MARGIN, or more on a wide screen so the column is never wider than MAX_WIDTH.
func _fit_margin(margin: MarginContainer) -> void:
	var side := maxi(MARGIN, int((_root.size.x - MAX_WIDTH) * 0.5))
	margin.add_theme_constant_override("margin_left", side)
	margin.add_theme_constant_override("margin_right", side)


## Creates, updates or hides the title (0) or tip (1) label; nothing is built while empty.
func _sync_text(which: int) -> void:
	if _box == null:
		return
	var text := title if which == 0 else tip
	var label := _title if which == 0 else _tip
	if label == null:
		if text.is_empty():
			return
		if which == 0:
			label = _line(42, title_color if title_color.a > 0.0 else text_color, 700)
			label.autowrap_mode = TextServer.AUTOWRAP_OFF
			_title = label
		else:
			label = _line(15, Color(text_color, 0.6), 400)
			_tip = label
		_box.add_child(label)
		_box.move_child(label, 0 if which == 0 else (1 if _title != null else 0))
	label.text = text
	label.visible = not text.is_empty()


func set_title(text: String) -> void:
	title = text


func set_tip(text: String) -> void:
	tip = text


func show_cover() -> void:
	_showing = true
	visible = true


func hide_cover() -> void:
	_showing = false
	visible = false


func is_showing() -> bool:
	return _showing


func set_status(text: String) -> void:
	if _root == null:
		_build()
	_status.text = text


## 0..1, or negative for "no fraction" (the bar runs indeterminate).
func set_progress(fraction: float) -> void:
	if _root == null:
		_build()
	_bar.indeterminate = fraction < 0.0
	if fraction < 0.0:
		_percent.text = " "
		return
	_bar.value = clampf(fraction, 0.0, 1.0) * 100.0
	_percent.text = "%d%%" % roundi(_bar.value)


func status() -> String:
	return _status.text if _status != null else ""


func describe() -> Dictionary:
	return {
		"showing": _showing, "status": status(), "title": title, "tip": tip,
		"fraction": -1.0 if _bar == null or _bar.indeterminate else _bar.value / 100.0,
	}
