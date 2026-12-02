@tool
extends EditorPlugin

## Controls for the Godot ↔ Blender bridge.
##
## The main path is one click on each side: [i]Open in Blender[/i]
## here (button in the 3D editor toolbar, right-click on a scene tab or on
## a [code].tscn[/code] in the FileSystem), [i]Send to Godot[/i] in Blender.
## Changes from Blender are loaded into the open scene automatically.

const MENU_NAME: String = "Blenderang"
const PERSONAL_SOURCE_NOTICE: String = """%s is outside the Godot project and the models folder.

The path is not saved in the project, it only applies to you. Others on the team won't see this source and can't edit the model; they will still see only the .glb.

To give everyone the source, put the .blend inside the project or the models folder and pick it again."""
const WATCH_INTERVAL: float = 1.0

enum Action {
	OPEN_IN_BLENDER,
	MARK_SELECTION,
	UNMARK_SELECTION,
	MARK_PROPS,
	PICK_SOURCE,
	SET_MODELS_FOLDER,
	EXPORT_MANIFEST,
	IMPORT_MANIFEST,
	UPDATE_CUTSCENES,
}

var _menu: PopupMenu
var _toolbar_button: Button
var _progress: BBLaunchProgress
var _context_menus: Array[EditorContextMenuPlugin] = []
var _watch: Timer
## The last manifest content the plugin knows about (it wrote it itself, or
## has already imported it). Different content on disk means a change from Blender.
var _known_md5: Dictionary = {}
## Node marks of open scenes from just before a reimport, keyed by scene path.
var _marks_before_reimport: Dictionary = {}


func _enter_tree() -> void:
	_menu = PopupMenu.new()
	_menu.add_item("Open scene in Blender", Action.OPEN_IN_BLENDER)
	_menu.add_separator("Advanced")
	_menu.add_item("Mark selection as Blender-owned", Action.MARK_SELECTION)
	_menu.add_item("Unmark selection", Action.UNMARK_SELECTION)
	_menu.add_item("Auto-mark models and units", Action.MARK_PROPS)
	_menu.add_item("Pick source .blend for selection…", Action.PICK_SOURCE)
	_menu.add_item("Set models folder…", Action.SET_MODELS_FOLDER)
	_menu.add_separator()
	_menu.add_item("Export manifest only", Action.EXPORT_MANIFEST)
	_menu.add_item("Load changes from Blender manually", Action.IMPORT_MANIFEST)
	_menu.add_item("Update cutscene animations", Action.UPDATE_CUTSCENES)
	_menu.id_pressed.connect(_on_action)
	add_tool_submenu_item(MENU_NAME, _menu)

	_toolbar_button = Button.new()
	_toolbar_button.text = "Blender"
	_toolbar_button.icon = BBIcons.blender()
	_toolbar_button.flat = true
	_toolbar_button.tooltip_text = "Open scene in Blender"
	_toolbar_button.pressed.connect(_on_toolbar_pressed)
	add_control_to_container(CONTAINER_SPATIAL_EDITOR_MENU, _toolbar_button)

	BBLaunchProgress.remove_leftovers()
	_progress = BBLaunchProgress.new()
	EditorInterface.get_base_control().add_child(_progress)

	for slot: int in [
		EditorContextMenuPlugin.CONTEXT_SLOT_SCENE_TABS,
		EditorContextMenuPlugin.CONTEXT_SLOT_FILESYSTEM,
	]:
		var menu: EditorContextMenuPlugin = preload("bb_context_menu.gd").new(open_scene_in_blender, open_source_in_blender, pick_source_for)
		add_context_menu_plugin(slot, menu)
		_context_menus.append(menu)

	_watch = Timer.new()
	_watch.wait_time = WATCH_INTERVAL
	_watch.timeout.connect(_poll)
	add_child(_watch)
	_watch.start()

	BBTerrain.register_settings()
	BBPaths.register_settings()

	var filesystem: EditorFileSystem = EditorInterface.get_resource_filesystem()
	filesystem.filesystem_changed.connect(BBPaths.forget_models_index)
	filesystem.resources_reimporting.connect(_on_reimporting)
	filesystem.resources_reimported.connect(_on_reimported)
	EditorInterface.get_file_system_dock().files_moved.connect(_on_file_moved)


func _exit_tree() -> void:
	remove_tool_menu_item(MENU_NAME)
	_menu = null
	remove_control_from_container(CONTAINER_SPATIAL_EDITOR_MENU, _toolbar_button)
	_toolbar_button.queue_free()
	_toolbar_button = null
	_progress.queue_free()
	_progress = null
	for menu: EditorContextMenuPlugin in _context_menus:
		remove_context_menu_plugin(menu)
	_context_menus.clear()
	var filesystem: EditorFileSystem = EditorInterface.get_resource_filesystem()
	filesystem.filesystem_changed.disconnect(BBPaths.forget_models_index)
	filesystem.resources_reimporting.disconnect(_on_reimporting)
	filesystem.resources_reimported.disconnect(_on_reimported)
	EditorInterface.get_file_system_dock().files_moved.disconnect(_on_file_moved)
	_watch.queue_free()
	_watch = null


func _on_toolbar_pressed() -> void:
	var root: Node = EditorInterface.get_edited_scene_root()
	if root == null:
		push_warning("Blenderang: no scene is open.")
		return
	_open_in_blender(root)


## Entry point from the context menus. A scene that isn't active in the
## editor is opened first, since the manifest and bb_id marks come from the open tree.
func open_scene_in_blender(path: String) -> void:
	var root: Node = _open_scene(path)
	if root == null:
		push_error("Blenderang: could not open scene %s." % path)
		return
	_open_in_blender(root)


func _open_scene(path: String) -> Node:
	var root: Node = EditorInterface.get_edited_scene_root()
	if root != null and root.scene_file_path == path:
		return root
	EditorInterface.open_scene_from_path(path)
	root = EditorInterface.get_edited_scene_root()
	return root if root != null and root.scene_file_path == path else null


## Entry point from the FileSystem context menu: the model's source .blend in
## Blender without a scene; saving it there regenerates the asset.
func open_source_in_blender(asset: String) -> void:
	var stored: String = BBPaths.source_for(asset)
	if stored.is_empty():
		push_warning("Blenderang: %s has no source .blend." % asset)
		return
	if _blender_busy():
		return
	var source: String = BBPaths.absolute_source(stored)
	_launch(source.get_file(), func(status: String) -> int: return BBLauncher.launch_source(source, asset, status))


## A second click while Blender is still starting would open a second Blender;
## the progress shows up again instead.
func _blender_busy() -> bool:
	if not _progress.is_busy():
		return false
	push_warning("Blenderang: Blender is still opening %s." % _progress.what())
	_progress.show()
	return true


## Starts Blender with [param start] (takes the status file to report to, returns
## the process id) and follows the opening of [param what].
func _launch(what: String, start: Callable) -> void:
	var status: String = BBLaunchProgress.new_status_path()
	var pid: int = start.call(status)
	if pid > 0:
		print("Blenderang: launching Blender with %s." % what)
		_progress.track(pid, status, what)


## The FileSystem dock moved or renamed a file (one by one for a whole folder);
## a model keeps its source .blend.
func _on_file_moved(old_file: String, new_file: String) -> void:
	if BBPaths.MODEL_EXTENSIONS.has(new_file.get_extension().to_lower()):
		BBPaths.follow_move(old_file, new_file)


func _on_action(id: int) -> void:
	if id == Action.SET_MODELS_FOLDER:
		_set_models_folder()
		return
	if id == Action.UPDATE_CUTSCENES:
		_update_cutscenes_in("res://")
		EditorInterface.get_resource_filesystem().scan()
		return
	var root: Node = EditorInterface.get_edited_scene_root()
	if root == null:
		push_warning("Blenderang: no scene is open.")
		return
	match id:
		Action.OPEN_IN_BLENDER:
			_open_in_blender(root)
		Action.MARK_SELECTION:
			_mark(EditorInterface.get_selection().get_selected_nodes(), root)
		Action.UNMARK_SELECTION:
			_unmark(EditorInterface.get_selection().get_selected_nodes(), root)
		Action.MARK_PROPS:
			_mark(BBOwnership.auto_mark_candidates(root), root)
		Action.PICK_SOURCE:
			_pick_source()
		Action.EXPORT_MANIFEST:
			_export(root)
		Action.IMPORT_MANIFEST:
			_import(root, false)


## The whole Godot → Blender path in one click.
func _open_in_blender(root: Node) -> void:
	if _blender_busy():
		return
	var error: String = _refresh_manifest(root)
	if not error.is_empty():
		push_warning("Blenderang: %s" % error)
		return
	var manifest: String = ProjectSettings.globalize_path(BBManifest.manifest_path(root))
	_launch(root.scene_file_path.get_file(), func(status: String) -> int: return BBLauncher.launch(manifest, status))


## Refreshes both the manifest and the baseline without starting Blender.
func _refresh_manifest(root: Node) -> String:
	if root.scene_file_path.is_empty():
		return "Save the scene first, the manifest is named after it."
	_mark(BBOwnership.auto_mark_candidates(root), root)
	# The bb_id marks must be on disk, otherwise the import wouldn't find them.
	if EditorInterface.save_scene() != OK:
		return "Could not save the scene."
	if _export(root).is_empty():
		return "Could not export the manifest."
	return ""


## Sets the exact path to the source .blend of the selected asset. It's
## written to a file next to the asset, so it applies to all its instances
## and to the whole team.
func _pick_source() -> void:
	var selected: Array[Node] = EditorInterface.get_selection().get_selected_nodes()
	if selected.size() != 1 or selected[0].scene_file_path.is_empty():
		push_warning("Blenderang: select exactly one instanced node.")
		return
	pick_source_for(selected[0].scene_file_path)


## Entry point from the FileSystem context menu too: a file dialog for the asset's
## source, starting at the current source, otherwise in the models folder where the
## asset's source belongs by convention.
func pick_source_for(asset: String) -> void:
	var dialog: EditorFileDialog = EditorFileDialog.new()
	dialog.file_mode = EditorFileDialog.FILE_MODE_OPEN_FILE
	# Whole disk: the source doesn't have to be in the project, not everyone on the team has the sources.
	dialog.access = EditorFileDialog.ACCESS_FILESYSTEM
	dialog.add_filter("*.blend", "Blender files")
	dialog.title = "Source .blend for %s" % asset.get_file()
	var current: String = BBPaths.source_for(asset)
	var folder: String = BBPaths.models_folder()
	if not current.is_empty():
		dialog.current_path = BBPaths.absolute_source(current)
	elif not folder.is_empty():
		var mirrored: String = folder.path_join(BBPaths.models_relative(asset).get_base_dir())
		dialog.current_dir = mirrored if DirAccess.dir_exists_absolute(mirrored) else folder
	else:
		dialog.current_path = ProjectSettings.globalize_path("res://" + BBPaths.expected_source_for(asset))
	dialog.file_selected.connect(func(path: String) -> void:
		dialog.queue_free()
		var choice: BBPaths.SourceChoice = BBPaths.choose_source(asset, path)
		if choice == BBPaths.SourceChoice.FAILED:
			push_error("Blenderang: could not save %s as the source for %s." % [path, asset.get_file()])
			return
		var personal: bool = choice == BBPaths.SourceChoice.PERSONAL
		EditorInterface.get_resource_filesystem().scan()
		print("Blenderang: %s → %s%s" % [asset.get_file(), path, " (only for you)" if personal else ""])
		if personal:
			_warn_personal_source(path)
	)
	dialog.canceled.connect(dialog.queue_free)
	EditorInterface.get_base_control().add_child(dialog)
	dialog.popup_centered_ratio(0.6)


## Where the team's shared folder of source .blend files is on this disk. Saved
## only for you; paths into the folder written to [code].bbsrc[/code] are relative
## to it, so they work for everyone wherever they keep it.
func _set_models_folder() -> void:
	var dialog: EditorFileDialog = EditorFileDialog.new()
	dialog.file_mode = EditorFileDialog.FILE_MODE_OPEN_DIR
	dialog.access = EditorFileDialog.ACCESS_FILESYSTEM
	dialog.title = "Models folder (shared source .blend files)"
	var current: String = BBPaths.models_folder()
	if not current.is_empty():
		dialog.current_dir = current
	dialog.dir_selected.connect(func(path: String) -> void:
		dialog.queue_free()
		if BBPaths.set_models_folder(path):
			print("Blenderang: models folder → %s (only for you)" % BBPaths.models_folder())
		else:
			push_error("Blenderang: could not save the models folder %s." % path)
	)
	dialog.canceled.connect(dialog.queue_free)
	EditorInterface.get_base_control().add_child(dialog)
	dialog.popup_centered_ratio(0.6)


func _warn_personal_source(path: String) -> void:
	var notice: AcceptDialog = AcceptDialog.new()
	notice.title = "Source outside the project"
	notice.dialog_text = PERSONAL_SOURCE_NOTICE % path
	notice.confirmed.connect(notice.queue_free)
	notice.canceled.connect(notice.queue_free)
	EditorInterface.get_base_control().add_child(notice)
	notice.popup_centered()


func _mark(nodes: Array[Node], root: Node) -> void:
	var duplicates: Array[Node] = []
	var taken: Dictionary = BBOwnership.collect_ids(root, duplicates, BBApply.baseline_paths(root))
	var candidates: Array[Node] = nodes.duplicate()
	for duplicate: Node in duplicates:
		if not candidates.has(duplicate):
			candidates.append(duplicate)
	var undo: EditorUndoRedoManager = get_undo_redo()
	var marked: int = 0
	for node: Node in candidates:
		if node.owner != root or not node is Node3D:
			continue
		var needs_id: bool = not BBOwnership.is_blender_owned(node, root) or duplicates.has(node)
		var was_unmarked: bool = node.has_meta(BBOwnership.META_UNMARKED)
		if not needs_id and not was_unmarked:
			continue
		if marked == 0:
			undo.create_action("Blenderang: mark nodes", UndoRedo.MERGE_DISABLE, root)
		if needs_id:
			var id: String = BBOwnership.generate_id()
			while taken.has(id):
				id = BBOwnership.generate_id()
			taken[id] = node
			_undo_meta(undo, node, BBOwnership.META_ID, id)
		if was_unmarked:
			_undo_meta(undo, node, BBOwnership.META_UNMARKED, null)
		marked += 1
	if marked > 0:
		undo.commit_action()
		print("Blenderang: marked %d nodes." % marked)


func _unmark(nodes: Array[Node], root: Node) -> void:
	var undo: EditorUndoRedoManager = get_undo_redo()
	var changed: bool = false
	for node: Node in nodes:
		if node.owner != root or not node is Node3D:
			continue
		var had_id: bool = BBOwnership.is_blender_owned(node, root)
		if not had_id and node.get_meta(BBOwnership.META_UNMARKED, false):
			continue
		if not changed:
			undo.create_action("Blenderang: unmark nodes", UndoRedo.MERGE_DISABLE, root)
			changed = true
		if had_id:
			_undo_meta(undo, node, BBOwnership.META_ID, null)
		_undo_meta(undo, node, BBOwnership.META_UNMARKED, true)
	if changed:
		undo.commit_action()


func _undo_meta(undo: EditorUndoRedoManager, node: Node, key: StringName, value: Variant) -> void:
	var previous: Variant = node.get_meta(key) if node.has_meta(key) else null
	undo.add_do_method(node, &"set_meta", key, value)
	undo.add_undo_method(node, &"set_meta", key, previous)


func _export(root: Node) -> String:
	var path: String = BBManifest.write(root)
	if path.is_empty():
		return ""
	_known_md5[path] = FileAccess.get_md5(path)
	print("Blenderang: manifest written to %s" % path)
	return path


## Saving a source in Blender regenerates the .glb and Godot reimports it.
## In open scenes Godot replaces its instances with new nodes without metadata,
## so the model would stop being editable in Blender and the parent node
## (NavigationRegion3D) would swallow the terrain too. The marks are
## therefore remembered before the reimport and restored after it.
func _on_reimporting(_resources: PackedStringArray) -> void:
	_marks_before_reimport.clear()
	for root: Node in EditorInterface.get_open_scene_roots():
		if not root.scene_file_path.is_empty():
			_marks_before_reimport[root.scene_file_path] = BBOwnership.snapshot_marks(root)


func _on_reimported(resources: PackedStringArray) -> void:
	# The editor rebuilds the scenes only after this signal.
	_restore_marks.call_deferred()
	for path: String in resources:
		_update_cutscene.call_deferred(path)


func _update_cutscenes_in(folder: String) -> void:
	var dir: DirAccess = DirAccess.open(folder)
	if dir == null:
		return
	for file: String in dir.get_files():
		_update_cutscene(folder.path_join(file))
	for child: String in dir.get_directories():
		if not child.begins_with(".") and not dir.is_link(child):
			_update_cutscenes_in(folder.path_join(child))


func _update_cutscene(path: String) -> void:
	if path.get_extension().to_lower() not in ["glb", "gltf"] or not BBCutscene.is_cutscene(path):
		return
	var result: Dictionary = BBCutscene.update(path)
	print("Blenderang: %s — wrote %d cutscene tracks, kept %d Godot tracks." %
		[result["animation"], result["written"], result["kept"]])
	for problem: String in result["problems"]:
		push_warning("Blenderang: " + problem)


func _restore_marks() -> void:
	for root: Node in EditorInterface.get_open_scene_roots():
		var marks: Dictionary = _marks_before_reimport.get(root.scene_file_path, {})
		var restored: int = BBOwnership.restore_marks(root, marks)
		if restored > 0:
			print("Blenderang: restored marks on %d nodes in scene %s after reimport." % [restored, root.scene_file_path.get_file()])
	_marks_before_reimport.clear()


func _poll() -> void:
	_poll_manifest()
	_poll_reload_requests()


func _poll_reload_requests() -> void:
	var dir: DirAccess = DirAccess.open(BBManifest.PIPELINE_DIR)
	if dir == null:
		return
	for file: String in dir.get_files():
		if file.get_extension() != "reload":
			continue
		var path: String = BBManifest.PIPELINE_DIR.path_join(file)
		var request: Dictionary = BBApply.read_json(path)
		if request.has("error"):
			continue
		var scene: String = str(request.get("scene", ""))
		var id: String = str(request.get("request", ""))
		var error: String
		if id.length() == 16 and id.is_valid_hex_number(false) \
				and file == "%s.%s.reload" % [BBManifest.scene_key(scene), id]:
			error = _reload_scene(scene)
		else:
			error = "Invalid reload request."
		if error.is_empty():
			if not dir.file_exists(file) or dir.remove(file) == OK:
				continue
			error = "Could not remove the reload request."
		if dir.file_exists(file):
			BBManifest.store(path, JSON.stringify({"scene": scene, "request": id, "error": error}))


func _reload_scene(scene: String) -> String:
	if not scene.begins_with("res://") or not ResourceLoader.exists(scene, "PackedScene"):
		return "Scene not found: %s" % scene
	var root: Node = _open_scene(scene)
	if root == null:
		return "Could not open scene %s." % scene
	var path: String = BBManifest.manifest_path(root)
	if FileAccess.file_exists(path) and FileAccess.get_md5(path) != FileAccess.get_md5(BBManifest.baseline_path(root)):
		var error: String = _import(root, true)
		if not error.is_empty():
			return error
	return _refresh_manifest(root)


## Changes from Blender load automatically: after "Send to Godot" Blender
## rewrites the manifest, which is detected here by a change in content.
## Only the manifest of the currently open scene is checked.
func _poll_manifest() -> void:
	var root: Node = EditorInterface.get_edited_scene_root()
	if root == null or root.scene_file_path.is_empty():
		return
	var path: String = BBManifest.manifest_path(root)
	if not FileAccess.file_exists(path):
		return
	var md5: String = FileAccess.get_md5(path)
	if not _known_md5.has(path):
		# A send may have arrived while Godot was closed. Leave it for manual import.
		if md5 != FileAccess.get_md5(BBManifest.baseline_path(root)):
			push_warning("Blenderang: pending changes for %s. Use \"Load changes from Blender manually\" to import them." % root.scene_file_path)
		_known_md5[path] = md5
		return
	if _known_md5[path] == md5:
		return
	_import(root, true)


func _import(root: Node, automatic: bool) -> String:
	var path: String = BBManifest.manifest_path(root)
	var file: FileAccess = FileAccess.open(path, FileAccess.READ)
	if file == null:
		var error: String = "Could not read manifest for %s: %s." % [root.scene_file_path, error_string(FileAccess.get_open_error())]
		push_warning("Blenderang: " + error)
		return error
	var payload: String = file.get_as_text()
	file.close()
	_known_md5[path] = payload.md5_text()
	var parsed: Variant = JSON.parse_string(payload)
	var baseline_path: String = BBManifest.baseline_path(root)
	var baseline: Dictionary = BBApply.read_json(baseline_path)
	var manifest: Dictionary = parsed if parsed is Dictionary else {}
	var plan: BBApply.Plan = BBApply.plan(root, manifest, baseline)
	if not plan.rejected.is_empty():
		var error: String = "Rejected manifest for %s: %s" % [root.scene_file_path, plan.rejected]
		push_warning("Blenderang: " + error)
		return error
	var ops: Array[Dictionary] = BBApply.operations(root, plan)
	BBApply.commit(root, ops, get_undo_redo())
	if not ops.is_empty() or not plan.unresolved.is_empty():
		print("Blenderang: from Blender %s%s" % [plan.summary(ops), " (Ctrl+Z to undo)" if not ops.is_empty() else ""])
	elif not automatic:
		print("Blenderang: no changes.")
	for problem: String in plan.unresolved:
		push_warning("Blenderang: %s" % problem)
	if not BBManifest.store(baseline_path, payload):
		return "Could not update the baseline for %s." % root.scene_file_path
	return ""
