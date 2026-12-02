extends "res://tests/bb_test.gd"

const PATH: String = "res://cutscene_unit.tres"
const INFO: Dictionary = {"scene": "res://level.tscn", "fps": 2.0, "frame_start": 1, "frame_end": 3, "time_offset": 0.25}
const Export = preload("res://tests/cutscene_fixture.gd")


func test_bindings_and_world_to_local() -> void:
	var level: Node3D = Node3D.new()
	var parent: Node3D = _spatial(level, "Static", Vector3(10, 0, 0))
	parent.basis = Basis(Vector3.UP, PI / 2.0).scaled(Vector3(2, 2, 2))
	var renamed: Node3D = _spatial(parent, "Renamed", Vector3(1, 0, 0))
	renamed.owner = level
	renamed.set_meta(BBOwnership.META_ID, "original_id")
	_spatial(parent, "OldName")
	var moving: Node3D = _spatial(level, "Moving")
	_spatial(moving, "Child", Vector3(2, 0, 0))
	var top: Node3D = _spatial(moving, "Top", Vector3(0, 0, 1))
	top.top_level = true
	var prop: Node3D = _spatial(level, "Prop")

	var imported: Node3D = Node3D.new()
	var helper: Node3D = _spatial(imported, "Dolly", Vector3(10, 0, 0))
	_bind(helper, "OnDolly", "Static/OldName", Vector3(0, 0, -2), "original_id")
	var moving_source: Node3D = _bind(imported, "MovingSource", "Moving")
	var child: Node3D = _bind(imported, "ChildSource", "Moving/Child")
	var top_source: Node3D = _bind(imported, "TopSource", "Moving/Top")
	var prop_source: Node3D = _bind(imported, "Fallback", "Prop", prop.position, "gone_id")
	_bind(imported, "Gone", "Missing")
	var take: Animation = _take(imported)
	_position(take, imported.get_path_to(helper), helper.position, Vector3(10, 0, -4))
	_position(take, imported.get_path_to(moving_source), Vector3.ZERO, Vector3(4, 0, 0))
	_position(take, imported.get_path_to(child), Vector3(2, 0, 0), Vector3(7, 0, 0))
	_position(take, imported.get_path_to(top_source), Vector3(0, 0, 1), Vector3(0, 0, 5))
	_position(take, imported.get_path_to(prop_source), Vector3.ZERO, Vector3.UP)

	var animation: Animation = Animation.new()
	var result: Dictionary = BBCutscene.merge(imported, INFO, level, animation, PATH)
	near(_position_key(animation, ^"Static/Renamed", 0), Vector3(1, 0, 0), "ID wins over still-existing old path")
	near(_position_key(animation, ^"Static/Renamed", 1), Vector3(2, 0, 0), "helper is sampled at the middle frame")
	near(_position_key(animation, ^"Static/Renamed", 2), Vector3(3, 0, 0), "helper world converted through static parent")
	eq(animation.find_track(^"Static/OldName", Animation.TYPE_POSITION_3D), -1, "old path untouched")
	near(_position_key(animation, ^"Moving/Child", 2), Vector3(3, 0, 0), "animated parent world is removed")
	near(_position_key(animation, ^"Moving/Top", 2), Vector3(0, 0, 5), "top_level ignores animated parent")
	near(_position_key(animation, ^"Prop", 2), Vector3.UP, "path used if ID no longer resolves")
	eq(animation.find_track(^"Moving/Child", Animation.TYPE_SCALE_3D), -1, "rest scale omitted")
	eq(animation.find_track(^"Moving/Child", Animation.TYPE_ROTATION_3D), -1, "rest rotation omitted")
	check(_has_problem(result, "Missing"), "unresolved binding reported")
	check(_has_problem(result, "AnimationPlayer"), "missing player reported")
	near(animation.length, 1.0, "frame range converted to seconds")
	imported.free()
	level.free()
	done()


func test_playback_through_unbound_parents() -> void:
	var level: Node3D = Node3D.new()
	var grandparent: Node3D = _spatial(level, "Grandparent")
	var parent: Node3D = _spatial(grandparent, "Parent", Vector3.RIGHT)
	var child: Node3D = _spatial(parent, "Child", Vector3.RIGHT * 2)
	var top: Node3D = _spatial(grandparent, "TopParent", Vector3.RIGHT * 4)
	top.top_level = true
	var leaf: Node3D = _spatial(top, "Leaf", Vector3.RIGHT)

	var imported: Node3D = Node3D.new()
	_bind(imported, "Grandparent", "Grandparent")
	_bind(imported, "Child", "Grandparent/Parent/Child")
	_bind(imported, "Leaf", "Grandparent/TopParent/Leaf")
	var take: Animation = _take(imported)
	_position(take, ^"Grandparent", Vector3.ZERO, Vector3.RIGHT * 10)
	_position(take, ^"Child", Vector3.RIGHT * 2, Vector3.RIGHT * 13)
	_position(take, ^"Leaf", Vector3.RIGHT * 5, Vector3.RIGHT * 9)

	var animation: Animation = Animation.new()
	_player(level, animation)
	var player: AnimationPlayer = level.get_child(-1)
	BBCutscene.merge(imported, INFO, level, animation, PATH)
	tree.root.add_child(level)
	_fixtures.append(level)
	player.play(&"take")
	for time: float in [0.0, 0.25, 0.5, 1.0]:
		player.seek(time, true)
		near(child.global_position, Vector3.RIGHT * lerpf(2, 13, time), "child world at %.2fs" % time)
		near(leaf.global_position, Vector3.RIGHT * lerpf(5, 9, time), "unbound top_level stops inheritance at %.2fs" % time)
	imported.free()
	done()


func test_duplicate_ids_keep_the_stored_path_or_report_ambiguity() -> void:
	var level: Node3D = Node3D.new()
	var original: Node3D = _spatial(level, "Original")
	original.owner = level
	original.set_meta(BBOwnership.META_ID, "shared")
	var copy: Node3D = original.duplicate()
	copy.name = "Copy"
	level.add_child(copy)
	copy.owner = level

	var imported: Node3D = Node3D.new()
	_bind(imported, "Control", "Original", Vector3.ZERO, "shared")
	_position(_take(imported), ^"Control", Vector3.ZERO, Vector3.RIGHT)
	var animation: Animation = Animation.new()
	for duplicate_first: bool in [false, true]:
		if duplicate_first:
			level.move_child(copy, 0)
		var result: Dictionary = BBCutscene.merge(imported, INFO, level, animation, PATH)
		eq(result["written"], 1, "one target gets motion")
		near(_position_key(animation, ^"Original", 2), Vector3.RIGHT, "stored path keeps the binding regardless of sibling order")
		eq(animation.find_track(^"Copy", Animation.TYPE_POSITION_3D), -1, "duplicate has no track")

	original.name = "Renamed"
	var ambiguous: Dictionary = BBCutscene.merge(imported, INFO, level, animation, PATH)
	check(_has_problem(ambiguous, "multiple nodes have ID shared"), "duplicates without a path match are reported")
	eq(ambiguous["written"], 0, "do not bind a guess when there is no path match")
	imported.free()
	level.free()
	done()


func test_fov_merge_and_animation_root() -> void:
	var level: Node3D = Node3D.new()
	var stage: Node3D = _spatial(level, "Stage")
	var camera: Camera3D = Camera3D.new()
	camera.name = "Camera"
	stage.add_child(camera)
	var imported: Node3D = Node3D.new()
	var source: Camera3D = Camera3D.new()
	source.name = "Lens"
	imported.add_child(source)
	source.set_meta("extras", {"bb_node": "Stage/Camera"})
	var take: Animation = Animation.new()
	take.length = 1.25
	var library: AnimationLibrary = _player(imported, take)
	_position(take, ^"Lens", Vector3.ZERO, Vector3.RIGHT)
	var lens_take: Animation = Animation.new()
	lens_take.length = take.length
	library.add_animation(&"visible_lens", lens_take)
	var fov: int = lens_take.add_track(Animation.TYPE_VALUE)
	lens_take.track_set_path(fov, ^"Lens:fov")
	lens_take.track_insert_key(fov, 0.25, 60.0)
	lens_take.track_insert_key(fov, 1.25, 72.0)
	var duplicate: Animation = Animation.new()
	duplicate.length = take.length
	library.add_animation(&"z_duplicate_lens", duplicate)
	var duplicate_fov: int = duplicate.add_track(Animation.TYPE_VALUE)
	duplicate.track_set_path(duplicate_fov, ^"Lens:fov")
	duplicate.track_insert_key(duplicate_fov, 0.25, 99.0)
	var rotation: int = take.add_track(Animation.TYPE_ROTATION_3D)
	take.track_set_path(rotation, ^"Lens")
	take.rotation_track_insert_key(rotation, 0.25, Quaternion.IDENTITY)
	take.rotation_track_insert_key(rotation, 1.25, Quaternion(Vector3.UP, 0.3))
	var scale: int = take.add_track(Animation.TYPE_SCALE_3D)
	take.track_set_path(scale, ^"Lens")
	take.scale_track_insert_key(scale, 0.25, Vector3.ONE * 2)
	take.scale_track_insert_key(scale, 1.25, Vector3.ONE * 2)
	for property: String in ["near", "far"]:
		var unsupported: int = take.add_track(Animation.TYPE_VALUE)
		take.track_set_path(unsupported, NodePath("Lens:" + property))
		take.track_insert_key(unsupported, 0.25, 1.0)
	for bone: String in ["Hip", "Arm"]:
		_position(take, NodePath("Lens:" + bone), Vector3.ZERO, Vector3.UP)

	var animation: Animation = Animation.new()
	animation.resource_path = PATH
	_player(stage, animation)
	animation.length = 10.0
	animation.step = 0.15
	animation.loop_mode = Animation.LOOP_PINGPONG
	var event: int = animation.add_track(Animation.TYPE_METHOD)
	animation.track_set_path(event, ^"Camera")
	animation.track_insert_key(event, 2.0, {"method": &"start_dialogue", "args": ["hello"]})
	var custom: int = animation.add_track(Animation.TYPE_POSITION_3D)
	animation.track_set_path(custom, ^"Camera")
	animation.position_track_insert_key(custom, 0.7, Vector3(4, 5, 6))
	var old: int = animation.add_track(Animation.TYPE_SCALE_3D)
	animation.track_set_path(old, ^"Removed")
	animation.track_set_imported(old, true)
	animation.scale_track_insert_key(old, 8.0, Vector3.ONE)

	var result: Dictionary = BBCutscene.merge(imported, INFO, level, animation, PATH)
	eq(result["kept"], 2, "two Godot tracks kept")
	eq(result["written"], 3, "FOV, rotation and constant non-rest scale generated")
	eq(result["problems"].size(), 4, "one message per unsupported kind, Godot conflict and duplicate channel")
	check(_has_problem(result, "Ignoring duplicate glTF channel Lens:fov"), "duplicate FOV reported")
	check(_has_problem(result, "Keeping the Godot track"), "transform conflict reported")
	check(_has_problem(result, "Skeleton") and _has_problem(result, "Only transform"), "unsupported kinds reported")
	eq(animation.find_track(^"Removed", Animation.TYPE_SCALE_3D), -1, "stale imported track removed")
	eq(animation.method_track_get_name(event, 0), &"start_dialogue", "Godot method kept")
	eq(animation.method_track_get_params(event, 0), ["hello"], "method args kept")
	check(not animation.track_is_imported(event) and not animation.track_is_imported(custom), "Godot tracks still not imported")
	near(animation.track_get_key_value(custom, 0), Vector3(4, 5, 6), "competing Godot transform kept")
	near(animation.length, 2.0, "Godot key extends length, removed Blender key does not")
	eq(animation.loop_mode, Animation.LOOP_PINGPONG, "loop mode kept")
	near(animation.step, 0.15, "step kept")
	var lens: int = animation.find_track(^"Camera:fov", Animation.TYPE_VALUE)
	if lens >= 0:
		near(animation.track_get_key_time(lens, 0), 0.0, "FOV starts at cutscene zero")
		near(animation.track_get_key_time(lens, 1), 1.0, "FOV end time shifted")
		near(animation.track_get_key_value(lens, 1), 72.0, "FOV value")
	for i: int in range(2, animation.get_track_count()):
		check(animation.track_is_imported(i), "generated track flagged imported")
		eq(animation.track_get_interpolation_type(i), Animation.INTERPOLATION_LINEAR, "generated track is linear")
	check(lens >= 0, "track path is relative to player's root")
	var again: Dictionary = BBCutscene.merge(imported, INFO, level, animation, PATH)
	eq(again["written"], 3, "all generated tracks replaced")
	eq(animation.get_track_count(), 5, "same track count after re-update")
	var bezier: int = animation.add_track(Animation.TYPE_BEZIER)
	animation.track_set_path(bezier, ^"./Camera:fov")
	animation.bezier_track_insert_key(bezier, 0.5, 55.0)
	var with_bezier: Dictionary = BBCutscene.merge(imported, INFO, level, animation, PATH)
	eq(with_bezier["written"], 2, "a Godot Bézier FOV blocks a generated value FOV")
	eq(animation.find_track(^"Camera:fov", Animation.TYPE_VALUE), -1, "no competing FOV value track")
	var kept_bezier: int = animation.find_track(^"./Camera:fov", Animation.TYPE_BEZIER)
	check(kept_bezier >= 0, "Godot Bézier kept")
	if kept_bezier >= 0:
		near(animation.bezier_track_get_key_value(kept_bezier, 0), 55.0, "Godot FOV key unchanged")
	imported.free()
	level.free()
	done()


func test_authored_transform_properties_block_only_overlapping_3d_tracks() -> void:
	var level: Node3D = Node3D.new()
	_spatial(level, "Prop")
	var imported: Node3D = Node3D.new()
	_bind(imported, "Control", "Prop")
	var take: Animation = _take(imported)
	_position(take, ^"Control", Vector3.ZERO, Vector3.RIGHT)
	var rotation: int = take.add_track(Animation.TYPE_ROTATION_3D)
	take.track_set_path(rotation, ^"Control")
	take.rotation_track_insert_key(rotation, 0.25, Quaternion(Vector3.UP, 0.3))
	var scale: int = take.add_track(Animation.TYPE_SCALE_3D)
	take.track_set_path(scale, ^"Control")
	take.scale_track_insert_key(scale, 0.25, Vector3.ONE * 2.0)

	var authored: Dictionary = {
		"position": [Vector3.LEFT, [Animation.TYPE_POSITION_3D]],
		"rotation": [Vector3.UP, [Animation.TYPE_ROTATION_3D]],
		"quaternion": [Quaternion.IDENTITY, [Animation.TYPE_ROTATION_3D]],
		"scale": [Vector3.ONE, [Animation.TYPE_SCALE_3D]],
		"transform:origin": [Vector3.LEFT, [Animation.TYPE_POSITION_3D]],
		"transform": [Transform3D.IDENTITY, [Animation.TYPE_POSITION_3D, Animation.TYPE_ROTATION_3D, Animation.TYPE_SCALE_3D]],
	}
	for property: String in authored:
		var animation: Animation = Animation.new()
		var value: int = animation.add_track(Animation.TYPE_VALUE)
		animation.track_set_path(value, NodePath("Prop:" + property))
		animation.track_insert_key(value, 0.5, authored[property][0])
		var result: Dictionary = BBCutscene.merge(imported, INFO, level, animation, PATH)
		var blocked: Array = authored[property][1]
		eq(result["written"], 3 - blocked.size(), "%s blocks only overlapping tracks" % property)
		for type: Animation.TrackType in blocked:
			eq(animation.find_track(^"Prop", type), -1, "%s blocks 3D track %d" % [property, type])
		eq(animation.track_get_key_value(value, 0), authored[property][0], "%s keeps its Godot key" % property)
	imported.free()
	level.free()
	done()


func test_update_from_real_glb() -> void:
	var glb: String = PATH.get_basename() + ".glb"
	eq(Export.write_glb(glb, SCENES + "basic.tscn", 4.0, true), OK, "export real GLB")
	check(BBCutscene.is_cutscene(glb), "scene extras recognized in GLB JSON chunk")
	check(not BBCutscene.is_cutscene("res://fixtures/assets/crate.glb"), "ordinary GLB ignored")
	eq(BBCutscene.target_path(glb), PATH, "target derives from source")
	var result: Dictionary = BBCutscene.update(glb)
	eq(result["written"], 2, "both animations contribute tracks")
	check(_has_problem(result, "A_Duplicate"), "duplicate from later glTF animation reported")
	check(_has_problem(result, "AnimationPlayer"), "fresh resource is not yet used in the level")
	var animation: Animation = load(PATH) as Animation if FileAccess.file_exists(PATH) else null
	if animation != null:
		near(_position_key(animation, ^"Camera", 24), Vector3(4, 5, 10), "real imported end pose")
		var scale: int = animation.find_track(^"Camera", Animation.TYPE_SCALE_3D)
		check(scale >= 0, "scale from separate glTF animation")
		if scale >= 0:
			near(animation.track_get_key_value(scale, 24), Vector3.ONE * 1.5, "first in glTF file wins, not alphabetical first")
		eq(animation.get_meta("bb_cutscene_source"), glb, "source metadata saved")
		eq(Export.write_glb(glb, SCENES + "basic.tscn", 7.0), OK, "rewrite GLB")
		BBCutscene.update(glb)
		near(_position_key(animation, ^"Camera", 24), Vector3(7, 5, 10), "cached Animation updated in place")
	check(animation != null, "target resource saved")
	remove_file(glb)
	remove_file(PATH)
	done()


func test_update_does_not_overwrite_an_animation_owned_by_another_source() -> void:
	var glb: String = "res://cutscene_collision.glb"
	var output: String = BBCutscene.target_path(glb)
	eq(Export.write_glb(glb, SCENES + "basic.tscn", 4.0), OK, "export real cutscene GLB")
	var animation: Animation = Animation.new()
	animation.length = 3.0
	_position(animation, ^"Camera", Vector3.UP, Vector3.DOWN)
	for source: String in ["", "res://other.glb"]:
		if not source.is_empty():
			animation.set_meta("bb_cutscene_source", source)
		eq(ResourceSaver.save(animation, output), OK, "save existing Godot animation")
		var before: PackedByteArray = FileAccess.get_file_as_bytes(output)
		var result: Dictionary = BBCutscene.update(glb)
		check(_has_problem(result, "not a Blenderang cutscene for"), "unrelated Animation is reported")
		eq(result["written"], 0, "no tracks written to the unrelated resource")
		eq(FileAccess.get_file_as_bytes(output), before, "unrelated Animation is byte-for-byte unchanged")
	remove_file(glb)
	remove_file(output)
	done()


func _spatial(parent: Node, name: String, position: Vector3 = Vector3.ZERO) -> Node3D:
	var node: Node3D = Node3D.new()
	node.name = name
	node.position = position
	parent.add_child(node)
	return node


func _bind(parent: Node, name: String, path: String, position: Vector3 = Vector3.ZERO, id: String = "") -> Node3D:
	var node: Node3D = _spatial(parent, name, position)
	node.set_meta("extras", {"bb_node": path, "bb_id": id})
	return node


func _take(root: Node) -> Animation:
	var take: Animation = Animation.new()
	take.length = 1.25
	_player(root, take)
	return take


func _player(root: Node, animation: Animation) -> AnimationLibrary:
	var player: AnimationPlayer = AnimationPlayer.new()
	root.add_child(player)
	var library: AnimationLibrary = AnimationLibrary.new()
	library.add_animation(&"take", animation)
	player.add_animation_library(&"", library)
	return library


func _position(take: Animation, path: NodePath, first: Vector3, last: Vector3) -> void:
	var track: int = take.add_track(Animation.TYPE_POSITION_3D)
	take.track_set_path(track, path)
	take.position_track_insert_key(track, 0.25, first)
	take.position_track_insert_key(track, 0.75, first.lerp(last, 0.5))
	take.position_track_insert_key(track, 1.25, last)


func _position_key(animation: Animation, path: NodePath, key: int) -> Vector3:
	var track: int = animation.find_track(path, Animation.TYPE_POSITION_3D)
	if track < 0 or key >= animation.track_get_key_count(track):
		return Vector3.INF
	return animation.track_get_key_value(track, key)


func _has_problem(result: Dictionary, fragment: String) -> bool:
	for problem: String in result["problems"]:
		if fragment in problem:
			return true
	return false
