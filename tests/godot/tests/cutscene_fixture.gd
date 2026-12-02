@tool
extends RefCounted

## Build a real animated GLB without Blender. Godot exports the animation and
## buffers; add Blender's extras to its emitted JSON, leaving the BIN untouched.
static func write_glb(path: String, level: String, distance: float, duplicate_scale: bool = false) -> Error:
	var source: Node3D = Node3D.new()
	source.name = "Cutscene"
	var actor: Node3D = Node3D.new()
	actor.name = "Actor"
	source.add_child(actor)
	actor.owner = source
	var player: AnimationPlayer = AnimationPlayer.new()
	source.add_child(player)
	player.owner = source
	var take: Animation = Animation.new()
	var pos: int = take.add_track(Animation.TYPE_POSITION_3D)
	take.track_set_path(pos, ^"Actor")
	take.position_track_insert_key(pos, 0.0, Vector3(0, 5, 10))
	take.position_track_insert_key(pos, 1.0, Vector3(distance, 5, 10))
	var library: AnimationLibrary = AnimationLibrary.new()
	var size: Animation = Animation.new()
	var scale: int = size.add_track(Animation.TYPE_SCALE_3D)
	size.track_set_path(scale, ^"Actor")
	size.scale_track_insert_key(scale, 0.0, Vector3.ONE)
	size.scale_track_insert_key(scale, 1.0, Vector3.ONE * 1.5)
	library.add_animation(&"Motion", take)
	library.add_animation(&"Size", size)
	player.add_animation_library(&"", library)
	var document: GLTFDocument = GLTFDocument.new()
	document.root_node_mode = GLTFDocument.ROOT_NODE_MODE_MULTI_ROOT
	var state: GLTFState = GLTFState.new()
	var error: Error = document.append_from_scene(source, state)
	if error != OK:
		source.free()
		return error
	var data: PackedByteArray = document.generate_buffer(state)
	source.free()
	if data.size() < 20:
		return ERR_FILE_CORRUPT
	var end: int = 20 + data.decode_u32(12)
	var json: Dictionary = JSON.parse_string(data.slice(20, end).get_string_from_utf8())
	if duplicate_scale:
		for clip: Dictionary in json["animations"]:
			if clip["name"] == "Motion":
				var duplicate: Dictionary = clip.duplicate(true)
				duplicate["name"] = "A_Duplicate"
				duplicate["channels"][0]["target"]["path"] = "scale"
				json["animations"].append(duplicate)
				break
	json["scenes"][0]["extras"] = {"bb_cutscene": {
		"scene": level, "fps": 24.0, "frame_start": 1, "frame_end": 25, "time_offset": 0.0,
	}}
	for node: Dictionary in json["nodes"]:
		if node.get("name") == "Actor":
			node["extras"] = {"bb_node": "Camera"}
	var chunk: PackedByteArray = JSON.stringify(json).to_utf8_buffer()
	while chunk.size() % 4 != 0:
		chunk.append(32)
	var output: FileAccess = FileAccess.open(path, FileAccess.WRITE)
	if output == null:
		return FileAccess.get_open_error()
	output.store_32(data.decode_u32(0))
	output.store_32(data.decode_u32(4))
	output.store_32(data.size() - end + 20 + chunk.size())
	output.store_32(chunk.size())
	output.store_32(data.decode_u32(16))
	output.store_buffer(chunk)
	output.store_buffer(data.slice(end))
	return output.get_error()
