@tool
extends EditorPlugin

## Tests in the real editor. The runner drives them with environment variables:
##   BB_TEST_EDITOR   phase (open_and_watch | restart | reload | context_menu | reimport | cutscene)
##   BB_TEST_OUT      folder for results
##   BB_FAKE_BLENDER  program that records its arguments instead of Blender
## Without BB_TEST_EDITOR the plugin does nothing, so the project opens normally.

const BRIDGE_SCRIPT: String = "addons/blenderang/plugin.gd"
const CutsceneFixture = preload("res://tests/cutscene_fixture.gd")
const WATCH_WAIT: float = 2.5
const DEADLINE: float = 90.0

var _results: Array = []
var _phase: String = ""
var _finished: bool = false


func _enter_tree() -> void:
	_phase = OS.get_environment("BB_TEST_EDITOR")
	if _phase.is_empty():
		return
	get_tree().create_timer(DEADLINE).timeout.connect(func() -> void:
		_record("(time limit)", false, "phase %s did not finish within %d s" % [_phase, DEADLINE])
		_finish()
	)
	_run.call_deferred()


func _run() -> void:
	var root: Node = await _wait_for_scene()
	var bridge: EditorPlugin = _find_bridge()
	_record("editor loaded the scene and the plugin", root != null and bridge != null, "scene=%s plugin=%s" % [root, bridge])
	if root == null or bridge == null:
		_finish()
		return
	EditorInterface.get_editor_settings().set_setting(
		"filesystem/import/blender/blender_path", OS.get_environment("BB_FAKE_BLENDER"))
	match _phase:
		"open_and_watch":
			await _phase_open_and_watch(bridge)
		"restart":
			await _phase_restart(bridge)
		"reload":
			await _phase_reload(bridge)
		"context_menu":
			await _phase_context_menu(bridge)
		"reimport":
			await _phase_reimport(bridge)
		"cutscene":
			await _phase_cutscene(bridge)
	_finish()


# ------------------------------------------------------------------ phases


func _phase_open_and_watch(bridge: EditorPlugin) -> void:
	var button: Button = bridge.get("_toolbar_button")
	_record("Blender button is in the 3D editor toolbar",
		button != null and button.is_inside_tree() and button.get_parent() != null, "")

	button.pressed.emit()
	var args: PackedStringArray = await _fake_blender_args()
	var root: Node = EditorInterface.get_edited_scene_root()
	var path: String = BBManifest.manifest_path(root)
	var manifest: String = ProjectSettings.globalize_path(path)
	_record("the button launches Blender with the manifest",
		args.size() == 2 and args[0] == "--python-expr" and args[1].contains(JSON.stringify(manifest)),
		"arguments: %s" % [args])
	_record("startup Python calls bb.open_from_godot", args.size() == 2 and args[1].contains("bpy.ops.bb.open_from_godot"), "")
	await _check_progress(bridge)

	var marked: PackedStringArray = []
	for node: Node in root.find_children("*", "", true, false):
		if BBOwnership.is_blender_owned(node, root):
			marked.append(str(node.name))
	marked.sort()
	_record("first open marks models and units",
		marked == PackedStringArray(["Barrel", "Building", "Character", "Crate", "Detached", "Helmet", "House", "InRotated", "Tower"]),
		"marked: %s" % [marked])

	var saved: String = FileAccess.get_file_as_string("res://fixtures/scenes/basic.tscn")
	_record("the scene is saved with the marks", saved.count("metadata/bb_id") == 9, "bb_id in file: %d" % saved.count("metadata/bb_id"))
	# In the editor glTF export skips nodes without an owner; this shows up here,
	# not outside the editor.
	var context: Dictionary = _glb_json(BBContext.path_for(path))
	var names: PackedStringArray = []
	for node: Dictionary in context.get("nodes", []):
		names.append(str(node.get("name", "")))
	_record("context from the editor contains the scene geometry",
		names.has("Building") and names.has("Player") and context.get("meshes", []).size() >= 3,
		"nodes: %s, meshes: %d" % [names, context.get("meshes", []).size()])

	var crate: Node3D = root.get_node("Props/Crate")
	var history: UndoRedo = _history(root)
	var version: int = history.get_version()
	await get_tree().create_timer(WATCH_WAIT).timeout
	_record("own manifest write is not loaded back", history.get_version() == version and crate.position.is_equal_approx(Vector3(2, 0, 3)),
		"history version %d to %d" % [version, history.get_version()])

	_move_in_manifest(path, "Crate", Vector3(7, 0, 3))
	var started: int = Time.get_ticks_msec()
	while not crate.position.is_equal_approx(Vector3(7, 0, 3)) and Time.get_ticks_msec() - started < WATCH_WAIT * 1000:
		await get_tree().process_frame
	_record("a change from Blender loads automatically", crate.position.is_equal_approx(Vector3(7, 0, 3)),
		"position %s after %d ms" % [crate.position, Time.get_ticks_msec() - started])

	history.undo()
	_record("Ctrl+Z undoes the loaded change in one step", crate.position.is_equal_approx(Vector3(2, 0, 3)), "position %s" % crate.position)

	crate.position.x = 14
	_move_in_manifest(path, "Crate", Vector3(15, 0, 3))
	version = history.get_version()
	var error: String = bridge.call("_import", root, false)
	var baseline_path: String = BBManifest.baseline_path(root)
	var accepted: String = FileAccess.get_file_as_string(baseline_path)
	var next: BBApply.Plan = BBApply.plan(root, BBApply.read_json(path), BBApply.read_json(baseline_path))
	_record("a conflict-only send advances the baseline without changing the scene",
		error.is_empty() and is_equal_approx(crate.position.x, 14.0) and history.get_version() == version
		and FileAccess.get_md5(path) == FileAccess.get_md5(baseline_path) and next.unresolved.is_empty(), error)
	BBManifest.store(path, "{\"format\":2}")
	error = bridge.call("_import", root, false)
	_record("a malformed send is rejected without removing nodes or advancing the baseline",
		not error.is_empty() and root.get_node_or_null("Props/Barrel") != null
		and FileAccess.get_file_as_string(baseline_path) == accepted, error)
	crate.position.x = 2
	bridge.call("_export", root)


func _phase_restart(bridge: EditorPlugin) -> void:
	# Before starting, the runner moved Crate in the manifest to (9, 0, 3).
	var root: Node = EditorInterface.get_edited_scene_root()
	var crate: Node3D = root.get_node("Props/Crate")
	await get_tree().create_timer(WATCH_WAIT).timeout
	_record("an old manifest isn't loaded blindly after the editor starts", crate.position.is_equal_approx(Vector3(2, 0, 3)), "position %s" % crate.position)

	bridge.call("_import", root, false)
	_record("loading changes manually works", crate.position.is_equal_approx(Vector3(9, 0, 3)), "position %s" % crate.position)


func _phase_reload(bridge: EditorPlugin) -> void:
	var button: Button = bridge.get("_toolbar_button")
	button.pressed.emit()
	await _fake_blender_args()
	var root: Node = EditorInterface.get_edited_scene_root()
	var selected: Array[Node] = [root.get_node("Props/Tower")]
	var tower: Node = selected[0]
	bridge.call("_unmark", selected, root)
	var added: Node = (load("res://fixtures/assets/crate.glb") as PackedScene).instantiate()
	added.name = "LateCrate"
	root.add_child(added)
	added.owner = root

	var path: String = BBManifest.manifest_path(root)
	_move_in_manifest(path, "Crate", Vector3(11, 0, 3))
	var sent_manifest: String = FileAccess.get_md5(path)
	var request: String = _request_reload(root.scene_file_path)
	var acknowledged: bool = await _wait_for_reload(request)
	_record("Godot rewrites the manifest and deletes the reload request",
		acknowledged and FileAccess.get_md5(path) != sent_manifest, "request: %s" % BBApply.read_json(request))
	var summary: Dictionary = _manifest_summary(path)
	_record("reload marks late models and respects Unmark selection",
		"LateCrate" in summary["models"] and "Tower" not in summary["models"]
		and not BBOwnership.is_blender_owned(tower, root) and tower.get_meta(BBOwnership.META_UNMARKED, false), "%s" % summary)
	var saved: String = FileAccess.get_file_as_string(root.scene_file_path)
	var crate: Node3D = root.get_node("Props/Crate")
	_record("reload imports pending Blender moves before saving and exporting",
		crate.position.is_equal_approx(Vector3(11, 0, 3)) and "metadata/bb_unmarked = true" in saved
		and FileAccess.get_md5(path) == FileAccess.get_md5(BBManifest.baseline_path(root)), "Crate: %s" % crate.position)
	bridge.call("_mark", selected, root)
	_record("Mark selection clears the opt-out", BBOwnership.is_blender_owned(tower, root)
		and not tower.has_meta(BBOwnership.META_UNMARKED), "")

	var history: UndoRedo = _history(root)
	var version: int = history.get_version()
	request = _request_reload(root.scene_file_path)
	acknowledged = await _wait_for_reload(request)
	_record("reload with no marks to add doesn't create an undo action",
		acknowledged and history.get_version() == version, "history version %d to %d" % [version, history.get_version()])

	var original_id: String = BBOwnership.get_id(crate)
	var copy: Node = crate.duplicate()
	copy.name = "CopiedCrate"
	var parent: Node = crate.get_parent()
	parent.add_child(copy)
	copy.owner = root
	# The previous path still wins if the duplicate is reordered ahead of the original.
	parent.move_child(copy, crate.get_index())
	request = _request_reload(root.scene_file_path)
	acknowledged = await _wait_for_reload(request)
	_record("reload gives the duplicate a new ID and preserves the original",
		acknowledged and BBOwnership.get_id(crate) == original_id
		and BBOwnership.is_blender_owned(copy, root) and BBOwnership.get_id(copy) != original_id, "")

	var second: String = "res://fixtures/scenes/second.tscn"
	request = _request_reload(second)
	acknowledged = await _wait_for_reload(request)
	var active: Node = EditorInterface.get_edited_scene_root()
	var second_manifest: Dictionary = BBApply.read_json(BBManifest.manifest_path(active))
	_record("reload can switch to and export another scene",
		acknowledged and active.scene_file_path == second and second_manifest.get("scene") == second,
		"active: %s, request: %s" % [active.scene_file_path, BBApply.read_json(request)])

	var basic: String = root.scene_file_path
	_move_in_manifest(path, "Crate", Vector3(12, 0, 3))
	request = _request_reload(basic)
	acknowledged = await _wait_for_reload(request)
	active = EditorInterface.get_edited_scene_root()
	var moved: Node3D = active.get_node_or_null("Props/Crate")
	_record("reload reconciles an inactive scene's pending send before export",
		acknowledged and active.scene_file_path == basic and moved != null and is_equal_approx(moved.position.x, 12.0),
		"active: %s, request: %s" % [active.scene_file_path, BBApply.read_json(request)])

	bridge.call("_open_scene", second)
	var baseline_path: String = BBManifest.baseline_path(root)
	var accepted: String = FileAccess.get_file_as_string(baseline_path)
	BBManifest.store(path, "{\"format\":2}")
	request = _request_reload(basic)
	var error_seen: bool = await _wait_for_reload(request, true)
	var failure: Dictionary = BBApply.read_json(request)
	_record("reload preserves a rejected inactive send and returns a tracked error",
		error_seen and str(failure.get("error", "")).contains("Rejected manifest") and failure.get("scene") == basic
		and failure.get("request") == request.get_file().get_basename().get_extension()
		and FileAccess.get_file_as_string(path) == "{\"format\":2}"
		and FileAccess.get_file_as_string(baseline_path) == accepted, "%s" % failure)
	BBManifest.store(path, accepted)
	var record: String = OS.get_environment("BB_TEST_OUT").path_join("fake_blender_args.txt")
	_record("reload does not launch Blender", not FileAccess.file_exists(record), "")

	var missing: String = "res://fixtures/scenes/missing.tscn"
	request = _request_reload(missing)
	error_seen = await _wait_for_reload(request, true)
	failure = BBApply.read_json(request)
	_record("missing reload scene gets a readable error", error_seen and failure.get("scene") == missing
		and failure.get("request") == request.get_file().get_basename().get_extension()
		and str(failure.get("error", "")).contains("not found"), "%s" % failure)


func _request_reload(scene: String) -> String:
	var id: String = BBOwnership.generate_id()
	var path: String = BBManifest.PIPELINE_DIR.path_join("%s.%s.reload" % [BBManifest.scene_key(scene), id])
	BBManifest.store(path, JSON.stringify({"scene": scene, "request": id}))
	return path


func _wait_for_reload(path: String, expect_error: bool = false) -> bool:
	var started: int = Time.get_ticks_msec()
	while Time.get_ticks_msec() - started < WATCH_WAIT * 1000:
		if expect_error:
			if BBApply.read_json(path).has("error"):
				return true
		elif not FileAccess.file_exists(path):
			return true
		await get_tree().process_frame
	return false


func _phase_context_menu(bridge: EditorPlugin) -> void:
	var opened: Array[String] = []
	var sources: Array[String] = []
	var picks: Array[String] = []
	var menu: EditorContextMenuPlugin = load("res://addons/blenderang/bb_context_menu.gd").new(
		func(path: String) -> void: opened.append(path), func(path: String) -> void: sources.append(path),
		func(path: String) -> void: picks.append(path))
	menu.call("_on_pressed", PackedStringArray(["res://fixtures/scenes/second.tscn"]))
	menu.call("_on_pressed", EditorInterface.get_edited_scene_root())
	_record("context menu gets the path from a file and from a scene tab",
		opened == ["res://fixtures/scenes/second.tscn", "res://fixtures/scenes/basic.tscn"], "dostal %s" % [opened])
	menu.call("_on_source_pressed", PackedStringArray(["res://fixtures/assets/crate.glb"]))
	_record("context menu gets the model from the FileSystem", sources == ["res://fixtures/assets/crate.glb"], "got %s" % [sources])
	menu.call("_on_pick_pressed", PackedStringArray(["res://fixtures/assets/crate.glb"]))
	_record("context menu picks a source for a model", picks == ["res://fixtures/assets/crate.glb"], "got %s" % [picks])

	# "Pick source .blend…" on a model without a source starts where its source belongs in the models folder.
	var models: String = ProjectSettings.globalize_path("res://").path_join("../pick_models").simplify_path()
	DirAccess.make_dir_recursive_absolute(models.path_join("fixtures/assets"))
	BBPaths.set_models_folder(models)
	bridge.call("pick_source_for", "res://fixtures/assets/crate.glb")
	var dialogs: Array = EditorInterface.get_base_control().get_children().filter(
		func(node: Node) -> bool: return node is EditorFileDialog and node.title.ends_with("crate.glb"))
	var start: String = dialogs[-1].current_dir if not dialogs.is_empty() else "no dialog"
	for dialog: Node in dialogs:
		dialog.queue_free()
	var asset: String = "res://fixtures/assets/crate.glb"
	DirAccess.make_dir_recursive_absolute(models.path_join("z"))
	DirAccess.make_dir_recursive_absolute(models.path_join("a"))
	var first: String = models.path_join("z/crate.blend")
	var second: String = models.path_join("a/crate.blend")
	FileAccess.open(first, FileAccess.WRITE).close()
	BBPaths.forget_models_index()
	BBPaths.find_in_models_folder(asset)
	FileAccess.open(second, FileAccess.WRITE).close()
	menu.call("_popup_menu", PackedStringArray([asset]))
	_record("opening a model menu reuses the models index",
		BBPaths.find_in_models_folder(asset) == "models://z/crate.blend", "")
	EditorInterface.get_resource_filesystem().filesystem_changed.emit()
	_record("a filesystem change invalidates the models index",
		BBPaths.find_in_models_folder(asset) == "models://a/crate.blend", "")
	DirAccess.remove_absolute(first)
	DirAccess.remove_absolute(second)
	BBPaths.set_models_folder("")
	_record("picking a source starts in the models folder", start == models.path_join("fixtures/assets"), "started in %s" % start)

	# The dock reports a renamed model (it moves only the file and its .import); its .bbsrc follows.
	var elsewhere: String = "res://fixtures/moved_source.blend"
	FileAccess.open(elsewhere, FileAccess.WRITE).close()
	BBPaths.write_override("res://fixtures/assets/crate.glb", elsewhere)
	EditorInterface.get_file_system_dock().files_moved.emit("res://fixtures/assets/crate.glb", "res://fixtures/assets/box.glb")
	var followed: String = BBPaths.source_for("res://fixtures/assets/box.glb")
	var left: bool = FileAccess.file_exists(BBPaths.override_path("res://fixtures/assets/crate.glb"))
	BBPaths.write_override("res://fixtures/assets/box.glb", "")
	BBPaths.write_override("res://fixtures/assets/crate.glb", "")
	DirAccess.remove_absolute(ProjectSettings.globalize_path(elsewhere))
	_record("a model moved in the FileSystem dock keeps its source", followed == "fixtures/moved_source.blend" and not left,
		"source %s, old .bbsrc left: %s" % [followed, left])

	# "Open source in Blender": the source next to the asset goes to Blender with the asset and the project.
	_record("missing manifest and source do not start Blender",
		BBLauncher.launch(ProjectSettings.globalize_path("res://.pipeline/absent.json")) == 0
		and BBLauncher.launch_source(models.path_join("absent.blend"), asset) == 0, "")
	var blend: String = "res://fixtures/assets/crate.blend"
	FileAccess.open(blend, FileAccess.WRITE).close()
	bridge.call("open_source_in_blender", "res://fixtures/assets/crate.glb")
	var source_args: PackedStringArray = await _fake_blender_args()
	DirAccess.remove_absolute(ProjectSettings.globalize_path(blend))
	_record("Blender gets the model's source, asset and project",
		source_args.size() == 2 and source_args[1].contains("bb.open_source")
		and source_args[1].contains(JSON.stringify(ProjectSettings.globalize_path(blend)))
		and source_args[1].contains("res://fixtures/assets/crate.glb"), "arguments: %s" % [source_args])

	bridge.call("open_scene_in_blender", "res://fixtures/scenes/second.tscn")
	var args: PackedStringArray = await _fake_blender_args()
	var root: Node = EditorInterface.get_edited_scene_root()
	_record("an inactive scene is opened first", root != null and root.scene_file_path == "res://fixtures/scenes/second.tscn",
		"active: %s" % (root.scene_file_path if root else "none"))
	var manifest: String = ProjectSettings.globalize_path(BBManifest.manifest_path(root))
	_record("Blender gets the second scene's manifest", args.size() == 2 and args[1].contains(JSON.stringify(manifest)), "arguments: %s" % [args])
	_record("the second scene is saved with a mark",
		FileAccess.get_file_as_string("res://fixtures/scenes/second.tscn").count("metadata/bb_id") == 1, "")


## Ctrl+S in a model's source rewrites its .glb and Godot reimports it while
## the scene is open. The next open in Blender must give the same manifest.
func _phase_reimport(bridge: EditorPlugin) -> void:
	var button: Button = bridge.get("_toolbar_button")
	button.pressed.emit()
	await _fake_blender_args()
	var path: String = BBManifest.manifest_path(EditorInterface.get_edited_scene_root())
	var before: Dictionary = _manifest_summary(path)
	_record("first open: model and terrain", before["models"] == ["CrateOnHill"] and before["terrain"] and before["terrain_mesh"],
		"%s" % before)

	# What Ctrl+S in Blender does: a source next to the asset and a new .glb.
	var asset: String = "res://fixtures/assets/crate.glb"
	var original: PackedByteArray = FileAccess.get_file_as_bytes(asset)
	DirAccess.copy_absolute(ProjectSettings.globalize_path("res://fixtures/assets/tower.glb"), ProjectSettings.globalize_path(asset))
	var blend: FileAccess = FileAccess.open("res://fixtures/assets/crate.blend", FileAccess.WRITE)
	blend.store_string("BLENDER")
	blend.close()
	await _reimport(asset)

	var root: Node = EditorInterface.get_edited_scene_root()
	var crate: Node = root.get_node_or_null("Nav/CrateOnHill")
	_record("the model stays marked after reimport", crate != null and BBOwnership.is_blender_owned(crate, root),
		"CrateOnHill=%s meta=%s" % [crate, crate.get_meta_list() if crate else []])

	button.pressed.emit()
	await _fake_blender_args()
	var after: Dictionary = _manifest_summary(path)
	_record("next open after reimport: model and terrain", after["models"] == ["CrateOnHill"] and after["terrain"] and after["terrain_mesh"],
		"%s" % after)
	_record("the model keeps its id after reimport", after["ids"] == before["ids"], "before %s, after %s" % [before["ids"], after["ids"]])
	_record("the model is linked from its source after reimport", after["tiers"] == ["library"], "%s" % after)

	# Other suites share the import cache, so the asset must stay the original.
	var file: FileAccess = FileAccess.open(asset, FileAccess.WRITE)
	file.store_buffer(original)
	file.close()
	DirAccess.remove_absolute(ProjectSettings.globalize_path("res://fixtures/assets/crate.blend"))
	await _reimport(asset)


func _phase_cutscene(bridge: EditorPlugin) -> void:
	const FOLDER: String = "res://editor_cutscene"
	const SOURCE: String = FOLDER + "/nested/intro.glb"
	const TARGET: String = FOLDER + "/nested/intro.tres"
	const HIDDEN: String = FOLDER + "/.hidden/ignored.glb"
	var level: String = EditorInterface.get_edited_scene_root().scene_file_path
	DirAccess.make_dir_recursive_absolute(SOURCE.get_base_dir())
	DirAccess.make_dir_recursive_absolute(HIDDEN.get_base_dir())
	var export: Error = CutsceneFixture.write_glb(SOURCE, level, 4.0)
	_record("cutscene GLB exported", export == OK, error_string(export))
	export = CutsceneFixture.write_glb(HIDDEN, level, 4.0)
	_record("hidden cutscene GLB exported", export == OK, error_string(export))
	var menu: PopupMenu = bridge.get("_menu")
	for i: int in menu.item_count:
		if menu.get_item_text(i) == "Update cutscene animations":
			menu.id_pressed.emit(menu.get_item_id(i))
			break
	var animation: Animation = load(TARGET) as Animation if FileAccess.file_exists(TARGET) else null
	_record("Tools menu updates a nested cutscene", _camera_endpoint(animation).is_equal_approx(Vector3(4, 5, 10)), "")
	_record("Tools menu skips hidden directories", not FileAccess.file_exists(BBCutscene.target_path(HIDDEN)), "")
	if animation != null:
		var event: int = animation.add_track(Animation.TYPE_METHOD)
		animation.track_set_path(event, ^".")
		animation.track_insert_key(event, 0.5, {"method": &"start_dialogue", "args": []})
		ResourceSaver.save(animation)
		# Wait for the first scan so the forced reimport updates a known asset.
		var filesystem: EditorFileSystem = EditorInterface.get_resource_filesystem()
		while filesystem.is_scanning():
			await get_tree().process_frame
		export = CutsceneFixture.write_glb(SOURCE, level, 8.0)
		_record("cutscene GLB rewritten", export == OK, error_string(export))
		await _reimport(SOURCE)
		_record("reimport refreshes the cached Animation", _camera_endpoint(animation).is_equal_approx(Vector3(8, 5, 10)), "")
		var kept: int = animation.find_track(^".", Animation.TYPE_METHOD)
		_record("reimport preserves the Godot event", kept >= 0 and not animation.track_is_imported(kept)
			and animation.method_track_get_name(kept, 0) == &"start_dialogue", "")
	for path: String in [SOURCE, TARGET, SOURCE + ".import", HIDDEN]:
		DirAccess.remove_absolute(path)
	for folder: String in [SOURCE.get_base_dir(), HIDDEN.get_base_dir(), FOLDER]:
		DirAccess.remove_absolute(folder)


func _camera_endpoint(animation: Animation) -> Vector3:
	if animation == null:
		return Vector3.INF
	var track: int = animation.find_track(^"Camera", Animation.TYPE_POSITION_3D)
	if track < 0 or animation.track_get_key_count(track) == 0:
		return Vector3.INF
	return animation.track_get_key_value(track, animation.track_get_key_count(track) - 1)


## Hard reimport: scan() would miss a change within the same second (same mtime)
## and the wait would never end. Goes through the same signals as a
## reimport after saving from Blender.
func _reimport(asset: String) -> void:
	EditorInterface.get_resource_filesystem().reimport_files(PackedStringArray([asset]))
	for _frame: int in 30:
		await get_tree().process_frame


func _manifest_summary(path: String) -> Dictionary:
	var manifest: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(path))
	var models: Array = []
	var ids: Array = []
	var tiers: Array = []
	var terrain: bool = false
	for item: Dictionary in manifest.get("nodes", []):
		if item.get("owner") == "blender":
			models.append(item["name"])
			ids.append(item["bb_id"])
			tiers.append(item.get("tier"))
		elif item.get("kind") == "terrain":
			terrain = true
	var names: Array = []
	for node: Dictionary in _glb_json("res://" + str(manifest.get("context_glb", ""))).get("nodes", []):
		names.append(node.get("name"))
	return {"models": models, "ids": ids, "tiers": tiers, "terrain": terrain, "terrain_mesh": names.has("TerrainMesh"), "context": names}


## The progress panel follows what Blender reports in the status file.
func _check_progress(bridge: EditorPlugin) -> void:
	var progress: BBLaunchProgress = bridge.get("_progress")
	var state: Label = progress.get("_state")
	var bar: ProgressBar = progress.get("_bar")
	var button: Button = progress.get("_button")
	await get_tree().create_timer(0.5).timeout
	_record("Blender exiting before it opened the scene is reported",
		progress.visible and not bar.visible and state.text.contains("closed before"), state.text)

	# A child process stands in for a Blender that keeps running.
	var blender: int = _sleeper()
	var status: String = BBLaunchProgress.new_status_path()
	progress.track(blender, status, "basic.tscn")
	_record("the panel shows right after launching", progress.visible and bar.visible and state.text.contains("Starting Blender"), state.text)
	await get_tree().process_frame
	var panel: Rect2 = progress.get("_panel").get_global_rect()
	var editor: Rect2 = EditorInterface.get_base_control().get_global_rect()
	_record("the panel is in the middle of the editor, like Godot's own progress dialog",
		panel.get_center().distance_to(editor.get_center()) < 2.0 and panel.size.x >= 500.0 * EditorInterface.get_editor_scale(),
		"panel %s, editor %s" % [panel, editor])

	button.pressed.emit()
	bridge.get("_toolbar_button").pressed.emit()
	await get_tree().create_timer(0.5).timeout
	var record: String = OS.get_environment("BB_TEST_OUT").path_join("fake_blender_args.txt")
	_record("another click while Blender is opening shows the hidden panel instead of a second Blender",
		not FileAccess.file_exists(record) and progress.visible, "")

	BBManifest.store(status, JSON.stringify({"state": "running", "phase": "Placing models", "done": 3, "total": 12}))
	await get_tree().create_timer(0.5).timeout
	_record("the panel shows Blender's phase and count",
		state.text.contains("Placing models 3/12") and not bar.indeterminate and is_equal_approx(bar.value, 3), state.text)
	BBManifest.store(status, JSON.stringify({"state": "done", "phase": ""}))
	await get_tree().create_timer(0.5).timeout
	_record("the panel goes away once the scene is open, with its file",
		not progress.visible and not FileAccess.file_exists(status), state.text)

	status = BBLaunchProgress.new_status_path()
	progress.track(blender, status, "basic.tscn")
	button.pressed.emit()
	BBManifest.store(status, JSON.stringify({"state": "error", "phase": "manifest does not exist: x.json"}))
	await get_tree().create_timer(0.5).timeout
	_record("an error from Blender shows the hidden panel again and stays",
		progress.visible and state.text.contains("manifest does not exist") and not progress.is_busy(), state.text)
	button.pressed.emit()
	OS.kill(blender)


## A process that keeps running: a headless Godot sleeping in an empty project.
func _sleeper() -> int:
	var folder: String = ProjectSettings.globalize_path("user://bb_sleeper")
	DirAccess.make_dir_recursive_absolute(folder)
	var project: FileAccess = FileAccess.open(folder.path_join("project.godot"), FileAccess.WRITE)
	project.store_string("config_version=5\n")
	project.close()
	var script: FileAccess = FileAccess.open(folder.path_join("sleep.gd"), FileAccess.WRITE)
	script.store_string("extends SceneTree\n\nfunc _initialize() -> void:\n\tOS.delay_msec(30000)\n\tquit()\n")
	script.close()
	return OS.create_process(OS.get_executable_path(), ["--headless", "--path", folder, "--script", "res://sleep.gd"])


# ------------------------------------------------------------------ helpers


func _wait_for_scene() -> Node:
	for _attempt: int in 600:
		var root: Node = EditorInterface.get_edited_scene_root()
		if root != null:
			await get_tree().process_frame
			return root
		await get_tree().process_frame
	return null


func _find_bridge() -> EditorPlugin:
	for node: Node in EditorInterface.get_base_control().get_tree().root.find_children("*", "EditorPlugin", true, false):
		var script: Script = node.get_script()
		if script != null and script.resource_path.ends_with(BRIDGE_SCRIPT):
			return node
	return null


func _history(root: Node) -> UndoRedo:
	var manager: EditorUndoRedoManager = EditorInterface.get_editor_undo_redo()
	return manager.get_history_undo_redo(manager.get_object_history_id(root))


## Arguments the fake Blender received; the base64 expression is decoded so
## tests check the real Python.
func _fake_blender_args() -> PackedStringArray:
	var record: String = OS.get_environment("BB_TEST_OUT").path_join("fake_blender_args.txt")
	for _attempt: int in 300:
		if FileAccess.file_exists(record):
			await get_tree().create_timer(0.2).timeout
			var lines: PackedStringArray = FileAccess.get_file_as_string(record).replace("\r\n", "\n").strip_edges().split("\n")
			DirAccess.remove_absolute(record)
			if lines.size() != 2:
				return lines
			# Windows passes the argument intact only without quotes and backslashes.
			_record("Blender argument survives Windows command-line quoting",
				not lines[1].contains("\"") and not lines[1].contains("\\") and not lines[1].contains("\n"), lines[1])
			var encoded := RegEx.create_from_string("b64decode\\('([A-Za-z0-9+/=]*)'\\)").search(lines[1])
			return PackedStringArray([lines[0], Marshalls.base64_to_utf8(encoded.get_string(1)) if encoded else lines[1]])
		await get_tree().create_timer(0.05).timeout
	return PackedStringArray()


## JSON part of a .glb file (without the binary buffer).
func _glb_json(path: String) -> Dictionary:
	var bytes: PackedByteArray = FileAccess.get_file_as_bytes(path)
	if bytes.size() < 20:
		return {}
	var length: int = bytes.decode_u32(12)
	var parsed: Variant = JSON.parse_string(bytes.slice(20, 20 + length).get_string_from_utf8())
	return parsed if parsed is Dictionary else {}


func _move_in_manifest(path: String, name: String, origin: Vector3) -> void:
	var manifest: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(path))
	for item: Dictionary in manifest["nodes"]:
		if item.get("name") == name:
			item["xform"][9] = origin.x
			item["xform"][10] = origin.y
			item["xform"][11] = origin.z
	BBManifest.store(path, JSON.stringify(manifest, "\t"))


func _record(name: String, passed: bool, message: String) -> void:
	_results.append({"name": "%s: %s" % [_phase, name], "status": "pass" if passed else "fail", "message": "" if passed else message})


func _finish() -> void:
	if _finished:
		return
	_finished = true
	var out: String = OS.get_environment("BB_TEST_OUT").path_join("editor_%s.json" % _phase)
	var file: FileAccess = FileAccess.open(out, FileAccess.WRITE)
	if file != null:
		file.store_string(JSON.stringify(_results, "\t"))
		file.close()
	get_tree().quit()
