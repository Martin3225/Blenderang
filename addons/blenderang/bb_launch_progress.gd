@tool
class_name BBLaunchProgress
extends HBoxContainer

## How far Blender got opening a scene or a model from Godot, in the editor's
## top bar: Blender takes seconds to start and build the scene, and without it
## nothing would show that the click did anything.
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

var _label: Label
var _bar: ProgressBar
var _close: Button
var _timer: Timer
var _pid: int = 0
var _status: String = ""
var _what: String = ""


func _init() -> void:
	visible = false
	_label = Label.new()
	_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_label.mouse_filter = Control.MOUSE_FILTER_PASS
	add_child(_label)
	_bar = ProgressBar.new()
	_bar.custom_minimum_size = Vector2(120, 0)
	_bar.show_percentage = false
	_bar.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	add_child(_bar)
	_close = Button.new()
	_close.flat = true
	_close.icon = EditorInterface.get_editor_theme().get_icon(&"Close", &"EditorIcons")
	_close.tooltip_text = "Hide (Blender keeps opening)"
	_close.pressed.connect(_stop)
	add_child(_close)
	_timer = Timer.new()
	_timer.wait_time = POLL_INTERVAL
	_timer.timeout.connect(poll)
	add_child(_timer)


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


## Follows the Blender process [param pid] opening [param what].
func track(pid: int, status: String, what: String) -> void:
	_stop()
	_pid = pid
	_status = status
	_what = what
	_show("Starting Blender", 0, 0)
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
	match str(state.get("state", "")):
		"done":
			print("Blenderang: %s is open in Blender." % _what)
			_stop()
		"error":
			_fail(str(state.get("phase", "")))
			push_error("Blenderang: Blender could not open %s: %s" % [_what, state.get("phase", "")])
		_:
			if not OS.is_process_running(_pid):
				_fail("Blender closed before it opened %s." % _what)
				push_warning("Blenderang: " + _label.tooltip_text)
			elif not state.is_empty():
				_show(str(state.get("phase", "")), int(state.get("done", 0)), int(state.get("total", 0)))


func _show(phase: String, done: int, total: int) -> void:
	_label.remove_theme_color_override(&"font_color")
	_label.text = "Blender: %s%s…" % [phase, " %d/%d" % [done, total] if total > 0 else ""]
	_label.tooltip_text = "Opening %s in Blender" % _what
	_bar.visible = true
	_bar.indeterminate = total <= 0
	if total > 0:
		_bar.max_value = total
		_bar.value = done
	visible = true


## The message stays until it's closed or Blender is opened again.
func _fail(message: String) -> void:
	_end()
	_label.text = "Blender: %s" % message.get_slice("\n", 0)
	_label.tooltip_text = message
	_label.add_theme_color_override(&"font_color", EditorInterface.get_editor_theme().get_color(&"error_color", &"Editor"))
	_bar.visible = false
	visible = true


func _stop() -> void:
	_end()
	visible = false


func _end() -> void:
	_timer.stop()
	if not _status.is_empty():
		DirAccess.remove_absolute(_status)
	_pid = 0
	_status = ""
