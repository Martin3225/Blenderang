@tool
class_name BBCutscene
extends RefCounted

## Transfers only Blender-owned motion into a Godot-owned Animation resource.

const GLB_MAGIC: int = 0x46546c67
const GLB_JSON: int = 0x4e4f534a
const EPSILON: float = 0.0001
const POSITION_CHANNEL: int = 1 << Animation.TYPE_POSITION_3D
const ROTATION_CHANNEL: int = 1 << Animation.TYPE_ROTATION_3D
const SCALE_CHANNEL: int = 1 << Animation.TYPE_SCALE_3D
const FOV_CHANNEL: int = 1 << Animation.TYPE_VALUE


class SourceTrack:
	var animation: Animation
	var index: int

	func _init(take: Animation, track: int) -> void:
		animation = take
		index = track


static func is_cutscene(glb_path: String) -> bool:
	return not _read_info(glb_path).is_empty()


static func target_path(glb_path: String) -> String:
	return glb_path.get_basename() + ".tres"


static func update(glb_path: String) -> Dictionary:
	var path: String = target_path(glb_path)
	var result: Dictionary = _result(path)
	var info: Dictionary = _read_info(glb_path)
	var fps: float = float(info.get("fps", 0.0))
	if fps <= 0.0 or int(info.get("frame_end", -1)) < int(info.get("frame_start", 0)):
		result["problems"].append("Missing or invalid bb_cutscene timing in %s." % glb_path)
		return result
	var scene: String = str(info.get("scene", ""))
	var level: PackedScene = load(scene) as PackedScene if ResourceLoader.exists(scene, "PackedScene") else null
	if level == null:
		result["problems"].append("Cannot load cutscene level %s." % scene)
		return result
	# Reuse the cached Animation so the open editor sees the same resource change.
	var animation: Animation
	var cached: bool = ResourceLoader.has_cached(path)
	var exists: bool = FileAccess.file_exists(path)
	if exists or cached:
		animation = load(path) as Animation
		# The disk file may have changed while the editor still holds an older resource.
		var saved: Animation = ResourceLoader.load(path, "Animation", ResourceLoader.CACHE_MODE_IGNORE) as Animation if exists and cached else animation
		if not _owns_animation(animation, glb_path) or not _owns_animation(saved, glb_path):
			result["problems"].append("Cannot update %s: it is not a Blenderang cutscene for %s." % [path, glb_path])
			return result
	else:
		animation = Animation.new()

	var document: GLTFDocument = GLTFDocument.new()
	var state: GLTFState = GLTFState.new()
	var error: Error = document.append_from_file(glb_path, state, GLTFDocument.IMPORT_FLAG_DISCARD_MESHES_AND_MATERIALS)
	if error != OK:
		result["problems"].append("Cannot load %s: %s." % [glb_path, error_string(error)])
		return result
	# AnimationPlayer lists names in sorted order, not glTF file order. Keep
	# the latter for deterministic duplicate handling, including unnamed takes.
	var takes: Array[GLTFAnimation] = state.get_animations()
	var names: Dictionary[StringName, bool] = {}
	for take: GLTFAnimation in takes:
		if not take.resource_name.is_empty():
			names[take.resource_name] = true
	var order: PackedStringArray = []
	for take: GLTFAnimation in takes:
		if take.resource_name.is_empty():
			var candidate: String = "Animation"
			while names.has(candidate):
				candidate += "_"
			take.resource_name = candidate
			names[candidate] = true
		order.append(take.resource_name)
	# Don't trim the import time domain. Constant channels may differ from the
	# level's rest pose, so decide which ones to drop after converting spaces.
	var imported: Node = document.generate_scene(state, fps, false, false)
	var level_root: Node = level.instantiate()
	if imported == null or level_root == null:
		if imported != null:
			imported.free()
		if level_root != null:
			level_root.free()
		result["problems"].append("Cannot instantiate cutscene source or level.")
		return result

	result = merge(imported, info, level_root, animation, path, order)
	imported.free()
	level_root.free()
	animation.set_meta("bb_cutscene_source", glb_path)
	error = ResourceSaver.save(animation, path)
	if error != OK:
		result["problems"].append("Cannot save %s: %s." % [path, error_string(error)])
	elif animation.resource_path != path:
		# A new Animation: cache it under its file so AnimationPlayers that load
		# it later share this instance. FLAG_CHANGE_PATH doesn't set the path (4.7).
		animation.take_over_path(path)
	return result


static func _owns_animation(animation: Animation, source: String) -> bool:
	return animation != null and animation.get_meta("bb_cutscene_source", "") == source


## glTF JSON is enough to distinguish cutscenes from model assets; skip the
## binary chunk entirely, since this also runs over ordinary project assets.
static func _read_info(path: String) -> Dictionary:
	var file: FileAccess = FileAccess.open(path, FileAccess.READ)
	if file == null:
		return {}
	var text: String
	match path.get_extension().to_lower():
		"glb":
			if file.get_length() < 20 or file.get_32() != GLB_MAGIC or file.get_32() != 2:
				return {}
			file.get_32() # Total file length.
			var size: int = file.get_32()
			if file.get_32() != GLB_JSON or size > file.get_length() - 20:
				return {}
			text = file.get_buffer(size).get_string_from_utf8()
		"gltf":
			text = file.get_as_text()
		_:
			return {}
	if not text.contains('"bb_cutscene"'):
		return {}
	var json: Variant = JSON.parse_string(text)
	if not json is Dictionary:
		return {}
	var scenes: Array = json.get("scenes", [])
	var index: int = int(json.get("scene", 0))
	if index < 0 or index >= scenes.size():
		return {}
	var extras: Variant = scenes[index].get("extras", {})
	if extras is Dictionary and extras.get("bb_cutscene") is Dictionary:
		return extras["bb_cutscene"]
	return {}


static func _result(path: String) -> Dictionary:
	return {"animation": path, "written": 0, "kept": 0, "problems": PackedStringArray()}


## Merge from the detached scene produced by GLTFDocument. Sample source worlds
## independently of the Godot hierarchy, then convert them into Godot locals.
static func merge(imported: Node, info: Dictionary, level_root: Node, animation: Animation, path: String,
		order: PackedStringArray = []) -> Dictionary:
	var result: Dictionary = _result(path)
	var fps: float = float(info["fps"])
	var frames: int = int(info["frame_end"]) - int(info["frame_start"])
	var offset: float = float(info["time_offset"])
	var target_root: Node = _animation_root(level_root, path)
	if target_root == null:
		result["problems"].append("Add %s to an AnimationPlayer in %s with a valid root_node." % [path, info["scene"]])
		target_root = level_root
	var bindings: Dictionary[Node3D, Node3D] = _bindings(imported, level_root, result)
	var tracks: Dictionary[Node3D, Dictionary] = _source_tracks(imported, order, result)

	var length: float = frames / fps
	var authored: Dictionary[Node3D, int] = {}
	for i: int in range(animation.get_track_count() - 1, -1, -1):
		if animation.track_is_imported(i):
			animation.remove_track(i)
		else:
			result["kept"] += 1
			var track_path: NodePath = animation.track_get_path(i)
			var names: StringName = track_path.get_concatenated_names()
			var node: Node3D = (target_root if names.is_empty() else target_root.get_node_or_null(NodePath(names))) as Node3D
			if node != null:
				authored[node] = int(authored.get(node, 0)) | _track_channels(track_path, animation.track_get_type(i))
			var count: int = animation.track_get_key_count(i)
			if count > 0:
				length = maxf(length, animation.track_get_key_time(i, count - 1))
	animation.length = length

	# One cache per frame lets bound children and siblings share sampled worlds.
	var worlds: Array[Dictionary] = []
	worlds.resize(frames + 1)
	for frame: int in range(frames + 1):
		worlds[frame] = {}
	for target: Node3D in bindings:
		var source: Node3D = bindings[target]
		var node_path: NodePath = target_root.get_path_to(target)
		var ancestor: Node3D = target.get_parent() as Node3D if not target.top_level else null
		var ancestor_source: Node3D
		var rest_parent: Transform3D = Transform3D.IDENTITY
		while ancestor != null and ancestor != level_root:
			ancestor_source = bindings.get(ancestor)
			if ancestor_source != null:
				break
			rest_parent = ancestor.transform * rest_parent
			if ancestor.top_level:
				break
			ancestor = ancestor.get_parent() as Node3D
		var rest_inverse: Transform3D = rest_parent.affine_inverse()
		var samples: Array[Transform3D] = []
		samples.resize(frames + 1)
		for frame: int in range(frames + 1):
			var time: float = offset + frame / fps
			var world: Transform3D = _world(source, tracks, time, worlds[frame])
			var inverse: Transform3D = rest_inverse
			if ancestor_source != null:
				inverse *= _world(ancestor_source, tracks, time, worlds[frame]).affine_inverse()
			samples[frame] = inverse * world
		var godot_channels: int = authored.get(target, 0)
		_write_transforms(animation, node_path, target.transform, samples, fps, godot_channels, result)
		if target is Camera3D:
			var fov: SourceTrack = tracks.get(source, {}).get(Animation.TYPE_VALUE)
			if fov != null:
				_write_fov(animation, NodePath(str(node_path) + ":fov"), fov, offset, godot_channels, result)
	return result


static func _animation_root(level: Node, path: String) -> Node:
	for player: AnimationPlayer in level.find_children("*", "AnimationPlayer", true, false):
		for name: StringName in player.get_animation_list():
			if player.get_animation(name).resource_path == path:
				var root: Node = player.get_node_or_null(player.root_node)
				if root != null:
					return root
	return null


static func _bindings(imported: Node, level_root: Node, result: Dictionary) -> Dictionary[Node3D, Node3D]:
	var bound: Dictionary[Node3D, Node3D] = {}
	var known_paths: Dictionary[String, String] = {}
	var sources: Dictionary[Node, Dictionary] = {}
	var stack: Array[Node] = [imported]
	while not stack.is_empty():
		var node: Node = stack.pop_back()
		stack.append_array(node.get_children())
		var extras: Variant = node.get_meta("extras", {})
		if not extras is Dictionary or not extras.has("bb_node"):
			continue
		sources[node] = extras
		var id: String = str(extras.get("bb_id", ""))
		if not id.is_empty() and not known_paths.has(id):
			known_paths[id] = str(extras["bb_node"])
	var duplicates: Array[Node] = []
	var ids: Dictionary = BBOwnership.collect_ids(level_root, duplicates, known_paths)
	var ambiguous: Dictionary[String, bool] = {}
	for node: Node in duplicates:
		var id: String = BBOwnership.get_id(node)
		if not known_paths.has(id) or ambiguous.has(id):
			continue
		if str(level_root.get_path_to(ids[id])) != known_paths[id]:
			ambiguous[id] = true
			result["problems"].append("Cannot bind %s: multiple nodes have ID %s and none matches that path." % [known_paths[id], id])
	for node: Node in sources:
		var extras: Dictionary = sources[node]
		var id: String = str(extras.get("bb_id", ""))
		if ambiguous.has(id):
			continue
		var path: NodePath = NodePath(str(extras["bb_node"]))
		var target: Node = ids.get(id)
		if target == null:
			target = level_root.get_node_or_null(path)
		if not target is Node3D or not node is Node3D:
			result["problems"].append("Cannot bind %s to %s: expected a Node3D in both scenes." % [node.name, path])
		elif bound.has(target):
			result["problems"].append("More than one glTF node binds to %s." % level_root.get_path_to(target))
		else:
			bound[target as Node3D] = node as Node3D
	return bound


## Blender can export one animation per object and another for camera lens
## animation. They all use the same cutscene time base, not separate clips.
static func _source_tracks(imported: Node, order: PackedStringArray, result: Dictionary) -> Dictionary[Node3D, Dictionary]:
	var tracks: Dictionary[Node3D, Dictionary] = {}
	var skeleton: bool = false
	var properties: bool = false
	for player: AnimationPlayer in imported.find_children("*", "AnimationPlayer", true, false):
		var source_root: Node = player.get_node_or_null(player.root_node)
		if source_root == null:
			continue
		var names: PackedStringArray = order if not order.is_empty() else player.get_animation_list()
		for take_name: StringName in names:
			if not player.has_animation(take_name):
				continue
			var take: Animation = player.get_animation(take_name)
			for i: int in range(take.get_track_count()):
				if take.track_get_key_count(i) == 0:
					continue
				var path: NodePath = take.track_get_path(i)
				var node: Node3D = source_root.get_node_or_null(NodePath(path.get_concatenated_names())) as Node3D
				var type: Animation.TrackType = take.track_get_type(i)
				match type:
					Animation.TYPE_POSITION_3D, Animation.TYPE_ROTATION_3D, Animation.TYPE_SCALE_3D:
						if path.get_subname_count() != 0 or node is Skeleton3D:
							skeleton = true
							continue
					Animation.TYPE_VALUE:
						if node is Skeleton3D:
							skeleton = true
							continue
						if not node is Camera3D or path.get_concatenated_subnames() != &"fov":
							properties = true
							continue
					_:
						properties = true
						continue
				if node == null:
					continue
				if not tracks.has(node):
					tracks[node] = {}
				var channels: Dictionary = tracks[node]
				if channels.has(type):
					result["problems"].append("Ignoring duplicate glTF channel %s (type %d) in animation %s; keeping the first." %
						[path, type, take_name])
				else:
					channels[type] = SourceTrack.new(take, i)
	if skeleton:
		result["problems"].append("Skeleton and bone tracks are not supported in cutscenes.")
	if properties:
		result["problems"].append("Only transform and camera FOV tracks are supported in cutscenes.")
	return tracks


static func _world(node: Node3D, tracks: Dictionary[Node3D, Dictionary], time: float, cache: Dictionary) -> Transform3D:
	if cache.has(node):
		return cache[node]
	var local: Transform3D = node.transform
	if tracks.has(node):
		var channels: Dictionary = tracks[node]
		var pos: SourceTrack = channels.get(Animation.TYPE_POSITION_3D)
		var rot: SourceTrack = channels.get(Animation.TYPE_ROTATION_3D)
		var scl: SourceTrack = channels.get(Animation.TYPE_SCALE_3D)
		if pos != null:
			local.origin = pos.animation.position_track_interpolate(pos.index, time)
		if rot != null or scl != null:
			var rotation: Quaternion = rot.animation.rotation_track_interpolate(rot.index, time) if rot != null else local.basis.get_rotation_quaternion()
			var scale: Vector3 = scl.animation.scale_track_interpolate(scl.index, time) if scl != null else local.basis.get_scale()
			local.basis = Basis(rotation).scaled_local(scale)
	var parent: Node3D = node.get_parent() as Node3D if not node.top_level else null
	var world: Transform3D = _world(parent, tracks, time, cache) * local if parent != null else local
	cache[node] = world
	return world


static func _write_transforms(animation: Animation, path: NodePath, rest: Transform3D,
		samples: Array[Transform3D], fps: float, authored: int, result: Dictionary) -> void:
	var positions: PackedVector3Array = []
	var rotations: PackedVector4Array = []
	var scales: PackedVector3Array = []
	var rest_rotation: Quaternion = rest.basis.get_rotation_quaternion()
	var rest_scale: Vector3 = rest.basis.get_scale()
	var previous: Quaternion = rest_rotation
	var moved: bool = false
	var rotated: bool = false
	var scaled: bool = false
	for local: Transform3D in samples:
		var rotation: Quaternion = local.basis.get_rotation_quaternion()
		var scale: Vector3 = local.basis.get_scale()
		moved = moved or local.origin.distance_squared_to(rest.origin) > EPSILON * EPSILON
		rotated = rotated or minf((rotation - rest_rotation).length_squared(), (rotation + rest_rotation).length_squared()) > EPSILON * EPSILON
		scaled = scaled or scale.distance_squared_to(rest_scale) > EPSILON * EPSILON
		# Keep quaternion signs continuous across the sampled keys.
		if rotation.dot(previous) < 0.0:
			rotation = -rotation
		previous = rotation
		positions.append(local.origin)
		rotations.append(Vector4(rotation.x, rotation.y, rotation.z, rotation.w))
		scales.append(scale)
	if moved:
		var track: int = _append_track(animation, path, Animation.TYPE_POSITION_3D, authored, result)
		if track >= 0:
			for i: int in positions.size():
				animation.position_track_insert_key(track, i / fps, positions[i])
	if rotated:
		var track: int = _append_track(animation, path, Animation.TYPE_ROTATION_3D, authored, result)
		if track >= 0:
			for i: int in rotations.size():
				var q: Vector4 = rotations[i]
				animation.rotation_track_insert_key(track, i / fps, Quaternion(q.x, q.y, q.z, q.w))
	if scaled:
		var track: int = _append_track(animation, path, Animation.TYPE_SCALE_3D, authored, result)
		if track >= 0:
			for i: int in scales.size():
				animation.scale_track_insert_key(track, i / fps, scales[i])


static func _write_fov(animation: Animation, path: NodePath, source: SourceTrack, offset: float,
		authored: int, result: Dictionary) -> void:
	var track: int = _append_track(animation, path, Animation.TYPE_VALUE, authored, result)
	if track < 0:
		return
	for i: int in source.animation.track_get_key_count(source.index):
		var time: float = source.animation.track_get_key_time(source.index, i) - offset
		animation.track_insert_key(track, time, source.animation.track_get_key_value(source.index, i))


static func _track_channels(path: NodePath, type: Animation.TrackType) -> int:
	if path.get_subname_count() == 0:
		match type:
			Animation.TYPE_POSITION_3D, Animation.TYPE_ROTATION_3D, Animation.TYPE_SCALE_3D:
				return 1 << type
		return 0
	if type != Animation.TYPE_VALUE and type != Animation.TYPE_BEZIER:
		return 0
	match path.get_subname(0):
		&"fov":
			return FOV_CHANNEL
		&"position", &"global_position":
			return POSITION_CHANNEL
		&"rotation", &"rotation_degrees", &"global_rotation", &"global_rotation_degrees", &"quaternion":
			return ROTATION_CHANNEL
		&"scale":
			return SCALE_CHANNEL
		&"basis", &"global_basis":
			return ROTATION_CHANNEL | SCALE_CHANNEL
		&"transform", &"global_transform":
			if path.get_subname_count() == 1:
				return POSITION_CHANNEL | ROTATION_CHANNEL | SCALE_CHANNEL
			match path.get_subname(1):
				&"origin":
					return POSITION_CHANNEL
				&"basis":
					return ROTATION_CHANNEL | SCALE_CHANNEL
	return 0


static func _append_track(animation: Animation, path: NodePath, type: Animation.TrackType,
		authored: int, result: Dictionary) -> int:
	if authored & (1 << type):
		result["problems"].append("Keeping the Godot track at %s (type %d) instead of the Blender track." % [path, type])
		return -1
	var track: int = animation.add_track(type)
	animation.track_set_path(track, path)
	animation.track_set_interpolation_type(track, Animation.INTERPOLATION_LINEAR)
	animation.track_set_imported(track, true)
	result["written"] += 1
	return track
