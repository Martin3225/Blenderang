extends SceneTree

## E2E step 3 (Godot): loads the changes from Blender, saves the scene, loads it
## again from disk and compares it with the fingerprint from step 1.

const SCENE: String = "res://fixtures/scenes/basic.tscn"
const E2E = preload("res://tests/e2e/snapshot.gd")
const CUTSCENE_SOURCE: String = "res://cutscenes/intro.glb"
const CUTSCENE_TARGET: String = "res://cutscenes/intro.tres"

var _results: Array = []


func _initialize() -> void:
	_run.call_deferred()


func _run() -> void:
	var out: String = _arg("--out")
	var root: Node = _load()
	var manifest: Dictionary = BBApply.read_json(BBManifest.manifest_path(root))
	var baseline: Dictionary = BBApply.read_json(BBManifest.baseline_path(root))
	var plan: BBApply.Plan = BBApply.plan(root, manifest, baseline)
	var ops: Array[Dictionary] = BBApply.operations(root, plan)
	_record("change plan", plan.rejected.is_empty() and plan.summary(ops) == "moved 4, reparented 0, added 1, removed 1, unresolved 0",
		plan.summary(ops))
	BBApply.new().execute(ops)

	var packed: PackedScene = PackedScene.new()
	packed.pack(root)
	ResourceSaver.save(packed, SCENE)
	root.get_parent().remove_child(root)
	root.free()
	root = _load()

	_record("Crate's move is in the saved scene", _origin(root, "Props/Crate").is_equal_approx(Vector3(5, 0, 3)),
		str(_origin(root, "Props/Crate")))
	var rotated: Basis = BBManifest.global_xform(root.get_node("Rotated/InRotated"), root).basis
	var expected: Basis = Basis(Vector3.UP, deg_to_rad(135)).scaled(Vector3(2, 2, 2))
	_record("rotation under a rotated and scaled parent", _basis_near(rotated, expected), "%s vs %s" % [rotated, expected])

	var copy: Node3D = root.get_node_or_null("Props/TowerCopy")
	_record("the duplicate is a new instance under Props", copy != null and copy.scene_file_path == "res://fixtures/assets/tower.glb",
		"node: %s" % copy)
	if copy != null:
		_record("the duplicate has its own id", BBOwnership.get_id(copy) != BBOwnership.get_id(root.get_node("Props/Tower")), "")
		_record("the duplicate stands where Blender put it", _origin(root, "Props/TowerCopy").is_equal_approx(Vector3(1, 0, 1)),
			str(_origin(root, "Props/TowerCopy")))
	_record("gear moved with the model and stayed its child",
		_origin(root, "Character/Helmet").is_equal_approx(Vector3(7, 1.8, -2)), str(_origin(root, "Character/Helmet")))
	_record("House moved as a whole", _origin(root, "House").is_equal_approx(Vector3(14, 0, 8)),
		str(_origin(root, "House")))
	_record("deleted Barrel is gone", root.get_node_or_null("Props/Barrel") == null, "")
	_record("a helper object from Blender didn't come through", root.find_child("Helper", true, false) == null, "")

	var before: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(out.path_join("e2e_before.json")))
	var after: Dictionary = E2E.snapshot(root)
	var changed: PackedStringArray = []
	var house_changed: PackedStringArray = []
	for path: String in before:
		if path.begins_with("Props/Crate") or path.begins_with("Rotated/InRotated") or path.begins_with("Props/Barrel") \
				or path.begins_with("Character"):
			continue
		if path == "House" or path.begins_with("House/"):
			if not after.has(path) or not E2E.same(before[path], after[path], Vector3(6, 0, 0)):
				house_changed.append(path)
		elif not after.has(path) or not E2E.same(before[path], after[path]):
			changed.append(path)
	for path: String in after:
		if not before.has(path) and path != "Props/TowerCopy" and not path.begins_with("Props/TowerCopy/"):
			changed.append(path)
	_record("House parts and geometry moved with it without changes of their own",
		before.has("House/Keg") and before.has("House/Chimney") and house_changed.is_empty(), str(house_changed))
	_record("nothing else changed", changed.is_empty(), "changed: %s" % [changed])

	_record("loading again is a no-op",
		BBApply.plan(root, manifest, manifest).is_empty(), "")

	var fresh: Dictionary = BBManifest.export_scene(root)
	var crate: Dictionary = {}
	for item: Dictionary in fresh["nodes"]:
		if item.get("name") == "Crate":
			crate = item
	_record("Godot sees the source made in Blender", crate.get("tier") == "library"
		and crate.get("src_blend") == "fixtures/assets/crate.blend", "tier=%s" % crate.get("tier"))

	_verify_cutscene()

	var file: FileAccess = FileAccess.open(out.path_join("e2e_verify.json"), FileAccess.WRITE)
	file.store_string(JSON.stringify(_results, "\t"))
	file.close()
	quit(0)


func _verify_cutscene() -> void:
	_record("cutscene GLB is recognized", BBCutscene.is_cutscene(CUTSCENE_SOURCE), CUTSCENE_SOURCE)
	var result: Dictionary = BBCutscene.update(CUTSCENE_SOURCE)
	_record("cutscene imported without problems", result["problems"].is_empty(), str(result["problems"]))
	var animation: Animation = ResourceLoader.load(CUTSCENE_TARGET, "Animation", ResourceLoader.CACHE_MODE_IGNORE) as Animation
	_record("cutscene resource saved", result["animation"] == CUTSCENE_TARGET and animation != null
		and animation.get_meta("bb_cutscene_source", "") == CUTSCENE_SOURCE and result["written"] >= 3, str(result))
	if animation == null:
		return
	_record("Camera moves four metres along Godot X", _position_delta(animation, ^"Camera").is_equal_approx(Vector3(4, 0, 0)),
		str(_position_delta(animation, ^"Camera")))
	_record("House moves two metres along Godot Y", _position_delta(animation, ^"House").is_equal_approx(Vector3(0, 2, 0)),
		str(_position_delta(animation, ^"House")))
	var fov: int = animation.find_track(^"Camera:fov", Animation.TYPE_VALUE)
	var fov_keys: int = animation.track_get_key_count(fov) if fov >= 0 else 0
	_record("Camera FOV is animated", fov_keys > 1
		and not is_equal_approx(float(animation.track_get_key_value(fov, 0)), float(animation.track_get_key_value(fov, fov_keys - 1))), "")
	var method: int = animation.find_track(^"Cutscenes", Animation.TYPE_METHOD)
	var events: bool = method >= 0 and not animation.track_is_imported(method) and animation.track_get_key_count(method) == 1
	if events:
		events = is_equal_approx(animation.track_get_key_time(method, 0), 0.5) \
			and animation.method_track_get_name(method, 0) == &"cutscene_event"
	_record("Godot method track is kept", events and result["kept"] == 1, str(result))
	var imported: int = 0
	for i: int in animation.get_track_count():
		if animation.track_is_imported(i):
			imported += 1
	_record("generated tracks are flagged imported", imported == result["written"], str(imported))
	_record("cutscene lasts one second", is_equal_approx(animation.length, 1.0), str(animation.length))
	var again: Dictionary = BBCutscene.update(CUTSCENE_SOURCE)
	var refreshed: Animation = ResourceLoader.load(CUTSCENE_TARGET, "Animation", ResourceLoader.CACHE_MODE_IGNORE) as Animation
	_record("re-update replaces rather than adds tracks", again["written"] == imported
		and again["kept"] == 1 and refreshed != null and refreshed.get_track_count() == imported + 1, str(again))


func _position_delta(animation: Animation, path: NodePath) -> Vector3:
	var track: int = animation.find_track(path, Animation.TYPE_POSITION_3D)
	if track < 0 or animation.track_get_key_count(track) < 2:
		return Vector3.INF
	return animation.track_get_key_value(track, animation.track_get_key_count(track) - 1) - animation.track_get_key_value(track, 0)


func _load() -> Node:
	var root: Node = (ResourceLoader.load(SCENE, "", ResourceLoader.CACHE_MODE_IGNORE) as PackedScene).instantiate(PackedScene.GEN_EDIT_STATE_INSTANCE)
	root.scene_file_path = SCENE
	get_root().add_child(root)
	return root


func _origin(root: Node, path: String) -> Vector3:
	var node: Node3D = root.get_node_or_null(path)
	return BBManifest.global_xform(node, root).origin if node else Vector3.INF


func _basis_near(a: Basis, b: Basis) -> bool:
	return a.x.distance_to(b.x) < 0.001 and a.y.distance_to(b.y) < 0.001 and a.z.distance_to(b.z) < 0.001


func _record(name: String, passed: bool, message: String) -> void:
	_results.append({"name": "blender → godot: " + name, "status": "pass" if passed else "fail", "message": "" if passed else message})


func _arg(key: String) -> String:
	var args: PackedStringArray = OS.get_cmdline_user_args()
	var index: int = args.find(key)
	return args[index + 1] if index >= 0 else ""
