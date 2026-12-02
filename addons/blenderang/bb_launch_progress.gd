@tool
class_name BBLaunchProgress
extends CenterContainer

## How far Blender got opening a scene or a model from Godot. Blender takes
## seconds to start, and without this nothing would show the click did anything.
##
## It looks like the editor's own progress dialog, which saving the scene shows
## just before, but doesn't block the editor: Godot's part is done by then. Hiding
## it leaves Blender opening; an error shows it again.
##
## Blender reports through a status file named on launch
## ([code].pipeline/local/launch.<id>.json[/code], personal and gitignored), each
## version published atomically: [code]{"state": "running" | "done" | "error",
## "phase": text, "done": n, "total": n}[/code]. The startup Python
## ([BBLauncher]) writes the start, the end and errors; the extension writes the
## phases between ([code]bridge.report_progress[/code]), at most a few per second.
## A pipe from Blender's output would need no file, but Blender would block on
## its full pipe once Godot stops reading, and it lives far longer than the opening.

const POLL_INTERVAL: float = 0.2
const PREFIX: String = "launch."
## The editor's progress dialog is at least this wide.
const MIN_WIDTH: float = 500.0

var _panel: PanelContainer
var _title: Label
var _bar: ProgressBar
var _state: Label
var _button: Button
var _timer: Timer
var _pid: int = 0
var _status: String = ""
var _what: String = ""


func _init() -> void:
	visible = false
	set_anchors_and_offsets_preset(PRESET_FULL_RECT)
	z_index = RenderingServer.CANVAS_ITEM_Z_MAX
	mouse_filter = MOUSE_FILTER_IGNORE   # only the panel takes clicks
	_panel = PanelContainer.new()
	_panel.custom_minimum_size.x = MIN_WIDTH * EditorInterface.get_editor_scale()
	add_child(_panel)
	var main: VBoxContainer = VBoxContainer.new()
	_panel.add_child(main)
	_title = Label.new()
	_title.theme_type_variation = &"HeaderSmall"   # as in the editor's progress dialog
	main.add_child(_title)
	_bar = ProgressBar.new()
	_bar.theme_type_variation = &"PopupProgressBar"
	main.add_child(_bar)
	_state = Label.new()
	_state.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	main.add_child(_state)
	_button = Button.new()
	_button.size_flags_horizontal = SIZE_SHRINK_CENTER
	_button.pressed.connect(hide)
	main.add_child(_button)
	_timer = Timer.new()
	_timer.wait_time = POLL_INTERVAL
	_timer.timeout.connect(poll)
	add_child(_timer)


func _notification(what: int) -> void:
	if what == NOTIFICATION_THEME_CHANGED:
		_panel.add_theme_stylebox_override(&"panel", get_theme_stylebox(&"panel", &"PopupPanel"))


## A new status file for one launch, as an absolute path; empty when the
## personal folder can't be written (Blender then opens without progress).
static func new_status_path() -> String:
	if not BBPaths.ensure_local_dir():
		return ""
	return ProjectSettings.globalize_path(BBPaths.LOCAL_DIR.path_join("%s%s.json" % [PREFIX, BBOwnership.generate_id()]))


## Status files left behind by an editor that closed while Blender was opening.
static func remove_leftovers() -> void:
	var dir: DirAccess = DirAccess.open(BBPaths.LOCAL_DIR)
	if dir == null:
		return
	for file: String in dir.get_files():
		if file.begins_with(PREFIX):
			dir.remove(file)


## Follows the Blender process [param pid] opening [param what], which reports to [param status].
func track(pid: int, status: String, what: String) -> void:
	_end()
	if status.is_empty():
		hide()
		return
	_pid = pid
	_status = status
	_what = what
	_title.text = "Opening %s in Blender" % what
	_state.remove_theme_color_override(&"font_color")
	_bar.show()
	_button.text = "Hide"
	_button.tooltip_text = "Blender keeps opening"
	_show_phase("Starting Blender", 0, 0)
	show()
	_timer.start()


## Blender is still opening; another click would start a second one.
func is_busy() -> bool:
	return _pid != 0 and OS.is_process_running(_pid)


func what() -> String:
	return _what


func poll() -> void:
	if _pid == 0:
		return
	var state: Dictionary = {}
	if FileAccess.file_exists(_status):
		var parsed: Variant = JSON.parse_string(FileAccess.get_file_as_string(_status))
		if parsed is Dictionary:
			state = parsed
	var phase: String = str(state.get("phase", ""))
	match str(state.get("state", "")):
		"done":
			print("Blenderang: %s is open in Blender." % _what)
			_end()
			hide()
		"error":
			push_error("Blenderang: Blender could not open %s: %s" % [_what, phase])
			_fail(phase)
		_:
			if not OS.is_process_running(_pid):
				push_warning("Blenderang: Blender closed before it opened %s." % _what)
				_fail("Blender closed before it opened %s." % _what)
			elif not state.is_empty():
				_show_phase(phase, int(state.get("done", 0)), int(state.get("total", 0)))


func _show_phase(phase: String, done: int, total: int) -> void:
	_state.text = "%s%s…" % [phase, " %d/%d" % [done, total] if total > 0 else ""]
	_bar.indeterminate = total <= 0
	if total > 0:
		_bar.max_value = total
		_bar.value = done


## The message stays until it's closed or Blender is opened again.
func _fail(message: String) -> void:
	_end()
	_bar.hide()
	_state.text = message
	_state.add_theme_color_override(&"font_color", get_theme_color(&"error_color", &"Editor"))
	_button.text = "Close"
	_button.tooltip_text = ""
	show()


func _end() -> void:
	_timer.stop()
	if not _status.is_empty():
		DirAccess.remove_absolute(_status)
	_pid = 0
	_status = ""
