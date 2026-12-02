extends SceneTree

## E2E step 1 (Godot): the scene is marked as when clicking the button, saved,
## and the manifest and startup Python for Blender are exported. The state of all
## nodes is recorded so the end can verify nothing else changed.

const SCENE: String = "res://fixtures/scenes/basic.tscn"
const CUTSCENE: String = "res://cutscenes/intro.tres"

var _results: Array = []


func _initialize() -> void:
	_run.call_deferred()


func _run() -> void:
	var out: String = _arg("--out")
	var root: Node = (load(SCENE) as PackedScene).instantiate(PackedScene.GEN_EDIT_STATE_INSTANCE)
	root.scene_file_path = SCENE
	get_root().add_child(root)
	await process_frame

	var taken: Dictionary = {}
	for node: Node in BBOwnership.auto_mark_candidates(root):
		BBOwnership.assign_id(node, taken)
		taken[BBOwnership.get_id(node)] = node
	_record("7 models and 2 units marked", taken.size() == 9
		and BBOwnership.is_unit(root.get_node("Building"), root)
		and BBOwnership.is_unit(root.get_node("House"), root), str(taken.size()))

	var animation: Animation = Animation.new()
	var method: int = animation.add_track(Animation.TYPE_METHOD)
	animation.track_set_path(method, ^"Cutscenes")
	animation.track_insert_key(method, 0.5, {"method": &"cutscene_event", "args": []})
	animation.set_meta("bb_cutscene_source", "res://cutscenes/intro.glb")
	DirAccess.make_dir_recursive_absolute("res://cutscenes")
	var saved: Error = ResourceSaver.save(animation, CUTSCENE)
	# Referenced by path from the scene, not embedded into it.
	animation.take_over_path(CUTSCENE)
	_record("Godot-owned cutscene resource saved", saved == OK, error_string(saved))
	var library: AnimationLibrary = AnimationLibrary.new()
	library.add_animation(&"intro", animation)
	var player: AnimationPlayer = root.get_node("Cutscenes")
	player.add_animation_library(&"", library)

	var packed: PackedScene = PackedScene.new()
	packed.pack(root)
	_record("scene saved", ResourceSaver.save(packed, SCENE) == OK, "")
	var manifest: String = BBManifest.write(root)
	_record("manifest written", manifest == "res://.pipeline/basic-98ede406.json", manifest)

	_write(out.path_join("startup_expr.py"),
		BBLauncher.python_args(BBLauncher.startup_expression(ProjectSettings.globalize_path(manifest)))[1])
	_write(out.path_join("e2e_before.json"), JSON.stringify(E2E.snapshot(root), "\t"))
	_write(out.path_join("e2e_prepare.json"), JSON.stringify(_results, "\t"))
	quit(0)


func _record(name: String, passed: bool, message: String) -> void:
	_results.append({"name": "godot → manifest: " + name, "status": "pass" if passed else "fail", "message": message})


func _write(path: String, content: String) -> void:
	var file: FileAccess = FileAccess.open(path, FileAccess.WRITE)
	file.store_string(content)
	file.close()


func _arg(key: String) -> String:
	var args: PackedStringArray = OS.get_cmdline_user_args()
	var index: int = args.find(key)
	return args[index + 1] if index >= 0 else ""


const E2E = preload("res://tests/e2e/snapshot.gd")
