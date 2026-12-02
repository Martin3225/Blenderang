@tool
class_name BBOwnership
extends RefCounted

## Decides who owns a node's position. Blender may write only to nodes
## marked with the [code]bb_id[/code] metadata; everything else is a locked
## reference for it.

const META_ID: StringName = &"bb_id"
const META_ROOT: StringName = &"bb_root"
const META_UNMARKED: StringName = &"bb_unmarked"
## All the bridge's metadata on a node.
const MARKS: Array[StringName] = [META_ID, META_ROOT, META_UNMARKED]

## Extensions of sources typically authored in Blender. Only a hint for
## bulk marking, not a criterion of ownership.
const ART_EXTENSIONS: PackedStringArray = ["glb", "gltf", "fbx", "blend", "obj"]


static func is_blender_owned(node: Node, root: Node) -> bool:
	return node.owner == root and node.has_meta(META_ID)


static func is_layout_root(node: Node) -> bool:
	return node.get_meta(META_ROOT, false)


static func get_id(node: Node) -> String:
	return str(node.get_meta(META_ID, ""))


static func generate_id() -> String:
	return "%08x%08x" % [randi(), randi()]


## Gives the node a new id. Returns [code]false[/code] if it already has one.
static func assign_id(node: Node, taken: Dictionary) -> bool:
	if node.has_meta(META_ID) and not taken.has(get_id(node)):
		return false
	var id: String = generate_id()
	while taken.has(id):
		id = generate_id()
	node.set_meta(META_ID, id)
	return true


## A node is a candidate for management from Blender if it's a Node3D instanced
## from an external scene whose source is an art asset.
static func looks_like_prop(node: Node) -> bool:
	return node is Node3D and is_art_source(node.scene_file_path)


static func is_art_source(path: String) -> bool:
	return ART_EXTENSIONS.has(path.get_extension().to_lower())


static func is_unit(node: Node, root: Node) -> bool:
	return node is Node3D and is_blender_owned(node, root) and not looks_like_prop(node)


## Art instances outside other scenes and physics bodies can be managed individually.
static func is_auto_markable(node: Node, root: Node) -> bool:
	if not looks_like_prop(node):
		return false
	if node.owner != root:
		return false
	var parent: Node = node.get_parent()
	while parent != null and parent != root:
		if parent is CollisionObject3D:
			return false
		parent = parent.get_parent()
	return true



## Other art instances move with their outermost scene-owned gameplay ancestor.
static func auto_mark_candidates(root: Node) -> Array[Node]:
	var candidates: Dictionary[Node, bool] = {}
	var stack: Array[Node] = [root]
	while not stack.is_empty():
		var node: Node = stack.pop_back()
		for child: Node in node.get_children():
			stack.push_back(child)
		if node == root or not looks_like_prop(node) or node.get_meta(META_UNMARKED, false) \
				or is_blender_owned(node, root):
			continue
		var candidate: Node = node if is_auto_markable(node, root) else _outermost_unit(node, root)
		if candidate != null and not is_blender_owned(candidate, root) and not candidate.get_meta(META_UNMARKED, false):
			candidates[candidate] = true
	var found: Array[Node] = []
	found.assign(candidates.keys())
	return found


static func _outermost_unit(node: Node, root: Node) -> Node:
	var candidate: Node = null
	var parent: Node = node.get_parent()
	while parent != null and parent != root:
		if parent.owner == root and parent is Node3D and not looks_like_prop(parent) \
				and (parent is CollisionObject3D or not parent.scene_file_path.is_empty()):
			candidate = parent
		parent = parent.get_parent()
	return candidate


## Uses the known path to break duplicate-id ties, falling back to pre-order.
static func collect_ids(root: Node, duplicates: Array[Node], known_paths: Dictionary = {}) -> Dictionary:
	var taken: Dictionary = {}
	var stack: Array[Node] = [root]
	while not stack.is_empty():
		var node: Node = stack.pop_back()
		if is_blender_owned(node, root):
			var id: String = get_id(node)
			if id.is_empty():
				duplicates.append(node)
			elif not taken.has(id):
				taken[id] = node
			elif str(root.get_path_to(node)) == known_paths.get(id):
				duplicates.append(taken[id])
				taken[id] = node
			else:
				duplicates.append(node)
		for index: int in range(node.get_child_count() - 1, -1, -1):
			stack.push_back(node.get_child(index))
	return taken


## Marks of this scene's own nodes by path from the root. When reimporting an asset,
## Godot replaces its instances in the open scene with new nodes and drops the
## instance metadata; these let you put them back, see [method restore_marks].
static func snapshot_marks(root: Node) -> Dictionary:
	var marks: Dictionary = {}
	var stack: Array[Node] = [root]
	while not stack.is_empty():
		var node: Node = stack.pop_back()
		for child: Node in node.get_children():
			stack.push_back(child)
		if node != root and node.owner != root:
			continue
		var meta: Dictionary = {}
		for key: StringName in MARKS:
			if node.has_meta(key):
				meta[key] = node.get_meta(key)
		if not meta.is_empty():
			marks[root.get_path_to(node)] = {"src": node.scene_file_path, "meta": meta}
	return marks


## Gives marks back to nodes that lost them. A node must match by path and by
## asset; a node that has any mark is left untouched. Returns the number of fixed nodes.
static func restore_marks(root: Node, marks: Dictionary) -> int:
	var restored: int = 0
	for path: NodePath in marks:
		var node: Node = root.get_node_or_null(path)
		var record: Dictionary = marks[path]
		if node == null or (node != root and node.owner != root) or node.scene_file_path != record["src"]:
			continue
		if MARKS.any(func(key: StringName) -> bool: return node.has_meta(key)):
			continue
		for key: StringName in record["meta"]:
			node.set_meta(key, record["meta"][key])
		restored += 1
	return restored
