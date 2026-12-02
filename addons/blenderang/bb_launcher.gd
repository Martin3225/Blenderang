@tool
class_name BBLauncher
extends RefCounted

## Launches Blender with the scene already built from the manifest.
##
## The Blender path comes from the editor setting Godot itself uses for
## importing .blend: [code]Editor Settings ▸ FileSystem ▸ Import ▸ Blender ▸
## Blender Path[/code]. On Linux it may also point to the flatpak wrapper
## [code]/var/lib/flatpak/exports/bin/org.blender.Blender[/code].

const SETTING_BLENDER_PATH: String = "filesystem/import/blender/blender_path"


static func blender_path() -> String:
	var settings: EditorSettings = EditorInterface.get_editor_settings()
	if not settings.has_setting(SETTING_BLENDER_PATH):
		return ""
	return str(settings.get_setting(SETTING_BLENDER_PATH))


## Python that opens the scene from the manifest after Blender starts.
## Blender reports how far it got to [param status_abs] (see [BBLaunchProgress]).
static func startup_expression(manifest_abs: String, status_abs: String = "") -> String:
	# A JSON string is also a valid Python literal, including the backslashes
	# in Windows paths.
	return _deferred_call("bpy.ops.bb.open_from_godot(filepath=%s, status=%s)" % [
		JSON.stringify(manifest_abs), JSON.stringify(status_abs)], status_abs)


## Python that opens a model's source .blend without a scene; saving it
## regenerates [param asset] in the project at [param root_abs].
static func source_expression(source_abs: String, asset: String, root_abs: String, status_abs: String = "") -> String:
	return _deferred_call("bpy.ops.bb.open_source(filepath=%s, asset=%s, root=%s, status=%s)" % [
		JSON.stringify(source_abs), JSON.stringify(asset), JSON.stringify(root_abs), JSON.stringify(status_abs)],
		status_abs)


## In the GUI the call is deferred with a timer, because during
## [code]--python-expr[/code] no window exists yet and the operator would have
## no context. In [code]--background[/code] timers don't run, so it's called right away.
##
## A failure would otherwise only reach Blender's console and leave an empty
## window: it's shown in a popup (in the background re-raised). Without the
## extension the operator doesn't exist, which gets its own message; so does an
## older extension that doesn't know an argument.
##
## The start, the end and a failure go to [param status] here, so Godot hears
## about them even without the extension; the extension reports the phases between.
##
## Blender shows its splash (recent files) after this runs, and would leave it
## frozen over the window while the scene builds. It's turned off in the user's
## preferences only until the call, then put back as it was, unsaved.
static func _deferred_call(call: String, status: String) -> String:
	return "\n".join([
		"import bpy",
		"_bb_prefs = bpy.context.preferences",
		"_bb_splash = (_bb_prefs.view.show_splash, _bb_prefs.is_dirty)",
		"_bb_prefs.view.show_splash = False",
		"_bb_status_path = %s" % JSON.stringify(status),
		"def _bb_status(state, phase=''):",
		"    if not _bb_status_path:",
		"        return",
		"    import json, os, time",
		"    temporary = '%s.%d.tmp' % (_bb_status_path, os.getpid())",
		"    for _ in range(10):",
		"        try:",
		"            with open(temporary, 'w', encoding='utf-8') as handle:",
		"                json.dump({'state': state, 'phase': phase}, handle)",
		"            os.replace(temporary, _bb_status_path)",
		"            return",
		"        except OSError:",
		"            time.sleep(0.02)",
		"def _bb_fail(error):",
		"    message = str(error).strip().removeprefix('Error: ')",
		"    if 'could not be found' in message or 'unrecognized' in message:",
		"        message = 'The Blenderang extension is not installed or enabled in this Blender,\\nor it is older than the Godot plugin.'",
		"    print('Blenderang:', message)",
		"    _bb_status('error', message)",
		"    if bpy.app.background:",
		"        raise RuntimeError('Blenderang: ' + message) from None",
		"    wm = bpy.context.window_manager",
		"    def draw(menu, _context):",
		"        import textwrap",
		"        for paragraph in message.splitlines():",
		"            for line in textwrap.wrap(paragraph, 100):",
		"                menu.layout.label(text=line)",
		"    with bpy.context.temp_override(window=wm.windows[0]):",
		"        wm.popup_menu(draw, title='Blenderang: opening from Godot failed', icon='ERROR')",
		"def _bb_open():",
		"    _bb_prefs.view.show_splash, _bb_prefs.is_dirty = _bb_splash",
		"    try:",
		"        " + call,
		"    except Exception as error:",
		"        _bb_fail(error)",
		"    else:",
		"        _bb_status('done')",
		"_bb_status('running', 'Blender started')",
		"if bpy.app.background:",
		"    _bb_open()",
		"else:",
		"    bpy.app.timers.register(lambda: _bb_open() and None, first_interval=0.2)",
	])


## Starts Blender on the scene; returns its process id, 0 when it didn't start.
static func launch(manifest_abs: String, status_abs: String = "") -> int:
	if not FileAccess.file_exists(manifest_abs):
		push_error("Blenderang: manifest not found at %s." % manifest_abs)
		return 0
	return _launch(startup_expression(manifest_abs, status_abs))


## Starts Blender on a model's source; returns its process id, 0 when it didn't start.
static func launch_source(source_abs: String, asset: String, status_abs: String = "") -> int:
	if not FileAccess.file_exists(source_abs):
		push_error("Blenderang: source .blend not found at %s." % source_abs)
		return 0
	var root: String = ProjectSettings.globalize_path("res://").trim_suffix("/")
	return _launch(source_expression(source_abs, asset, root, status_abs))


static func _launch(expression: String) -> int:
	var executable: String = blender_path()
	if executable.is_empty() or not FileAccess.file_exists(executable):
		push_error(
			"Blenderang: set the Blender path in Editor Settings ▸ FileSystem ▸ Import ▸ Blender ▸ Blender Path (currently: \"%s\")"
			% executable
		)
		return 0
	var pid: int = OS.create_process(executable, python_args(expression))
	if pid <= 0:
		push_error("Blenderang: could not start Blender (%s)." % executable)
		return 0
	return pid


## Blender arguments that run [param expression].
## On Windows [method OS.create_process] builds one command line and wraps an
## argument containing spaces in quotes without escaping the quotes and
## backslashes inside it, so the expression (JSON strings, Windows paths,
## newlines) would reach Blender cut apart. Base64 contains none of those.
static func python_args(expression: String) -> PackedStringArray:
	return PackedStringArray([
		"--python-expr",
		"import base64; exec(base64.b64decode('%s').decode('utf-8'))" % Marshalls.utf8_to_base64(expression),
	])
