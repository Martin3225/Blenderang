@tool
class_name BBApply
extends RefCounted

## Writes a manifest edited in Blender back into the Godot scene.
##
## Blender may move scene-owned nodes with [code]bb_id[/code]. Only art
## instances may be added or removed; gameplay units keep their composition.

class Plan extends RefCounted:
	var moved: Array[Dictionary] = []
	var added: Array[Dictionary] = []
	var removed: Array[Node] = []
	var rescued: Dictionary = {}
	var held: Dictionary = {}
	var rejected: String = ""
	var unresolved: Array[String] = []

	func is_empty() -> bool:
		return moved.is_empty() and added.is_empty() and removed.is_empty() and rescued.is_empty()

	func summary(ops: Array[Dictionary]) -> String:
		var counts: Dictionary = {"transform": 0, "reparent": 0, "add": 0, "remove": 0}
		for op: Dictionary in ops:
			counts[op["kind"]] += 1
		return "moved %d, reparented %d, added %d, removed %d, unresolved %d" % [
			counts["transform"], counts["reparent"], counts["add"], counts["remove"], unresolved.size(),
		]


static func read_json(path: String) -> Dictionary:
	if not FileAccess.file_exists(path):
		return {}
	var file: FileAccess = FileAccess.open(path, FileAccess.READ)
	if file == null:
		return {}
	var parsed: Variant = JSON.parse_string(file.get_as_text())
	file.close()
	return parsed if parsed is Dictionary else {}


static func _validate(root: Node, manifest: Dictionary) -> String:
	var version: Variant = manifest.get("format")
	if (not version is int and not version is float) or version != BBManifest.FORMAT_VERSION:
		return "expected manifest format %d." % BBManifest.FORMAT_VERSION
	var coords: Variant = manifest.get("coord_system")
	if not coords is String or coords != BBManifest.COORD_SYSTEM:
		return "expected manifest coordinate system %s." % BBManifest.COORD_SYSTEM
	var scene: Variant = manifest.get("scene")
	if not scene is String or scene != root.scene_file_path:
		return "manifest scene %s does not match %s." % [scene, root.scene_file_path]
	var entries: Variant = manifest.get("nodes")
	if not entries is Array:
		return "manifest nodes must be an array."
	var seen: Dictionary = {}
	for entry: Variant in entries:
		if not entry is Dictionary:
			return "manifest nodes must contain only objects."
		if entry.get("owner") != "blender":
			continue
		var id: Variant = entry.get("bb_id")
		if not id is String or id.strip_edges().is_empty():
			return "each Blender-owned manifest node must have a non-empty string bb_id."
		if seen.has(id):
			return "duplicate Blender-owned manifest id %s." % id
		seen[id] = true
	return ""


static func baseline_paths(root: Node) -> Dictionary:
	return _paths(_baseline_index(root, read_json(BBManifest.baseline_path(root))))


static func _paths(index: Dictionary) -> Dictionary:
	var paths: Dictionary = {}
	for id: String in index:
		var path: Variant = index[id].get("path")
		if path is String:
			paths[id] = path
	return paths


static func _baseline_index(root: Node, baseline: Dictionary) -> Dictionary:
	return _index(baseline) if _validate(root, baseline).is_empty() else {}


## Plans Blender's edits relative to the last layout both sides received.
static func plan(root: Node, manifest: Dictionary, baseline: Dictionary) -> Plan:
	var result: Plan = Plan.new()
	result.rejected = _validate(root, manifest)
	if not result.rejected.is_empty():
		return result
	var before: Dictionary = _baseline_index(root, baseline)
	var duplicates: Array[Node] = []
	var by_id: Dictionary = BBOwnership.collect_ids(root, duplicates, _paths(before))
	var incoming: Dictionary = _index(manifest)

	for id: String in incoming:
		var entry: Dictionary = incoming[id]
		var label: String = str(entry.get("name", id))
		if not _has_xform(entry):
			result.unresolved.append("%s has a malformed transform" % label)
			continue
		var node: Node = by_id.get(id)
		var target: Transform3D = _deserialize(entry["xform"])
		var previous: Dictionary = before.get(id, {})
		var comparable: bool = _has_xform(previous)
		var old: Transform3D = _deserialize(previous["xform"]) if comparable else Transform3D.IDENTITY
		if node == null:
			if not previous.is_empty():
				if not comparable or not old.is_equal_approx(target):
					result.unresolved.append("%s conflict: Blender moved it but it was deleted in Godot" % label)
			elif _can_add(entry):
				result.added.append(entry)
			else:
				result.unresolved.append("%s is missing; only art instances can be added" % label)
			continue
		var spatial: Node3D = node as Node3D
		if spatial == null:
			result.unresolved.append("%s is not a Node3D" % node.name)
			continue
		var current: Transform3D = BBManifest.global_xform(spatial, root)
		if comparable and not current.is_equal_approx(old):
			# Keep Godot's world transform even if a parent will move during this import.
			result.held[spatial] = current
			if not target.is_equal_approx(old) and not target.is_equal_approx(current):
				result.unresolved.append("%s conflict: moved in both Godot and Blender" % label)
		elif (not comparable or not target.is_equal_approx(old)) and not current.is_equal_approx(target):
			result.moved.append({"node": spatial, "xform": target})

	var candidates: Dictionary = {}
	for id: String in before:
		if incoming.has(id) or not by_id.has(id):
			continue
		var node: Node3D = by_id[id] as Node3D
		if not BBOwnership.looks_like_prop(node):
			continue
		if not _has_xform(before[id]) \
				or not BBManifest.global_xform(node, root).is_equal_approx(_deserialize(before[id]["xform"])):
			result.unresolved.append("%s conflict: removed in Blender but its Godot transform differs from the baseline" % node.name)
			continue
		candidates[node] = true
	_plan_removals(root, result, incoming, by_id, candidates)
	return result


static func _can_add(entry: Dictionary) -> bool:
	return entry.get("kind") != "unit" and BBOwnership.is_art_source(str(entry.get("src", "")))


static func _plan_removals(root: Node, result: Plan, incoming: Dictionary, by_id: Dictionary, candidates: Dictionary) -> void:
	var rescues: Dictionary = {}
	var removed: Dictionary = {}
	for node: Node in candidates:
		var kept: Dictionary = {}
		var blocker: Node = _inspect_removal(node, root, incoming, by_id, candidates, kept)
		if blocker != null:
			result.unresolved.append("%s cannot be removed without deleting %s" % [node.name, root.get_path_to(blocker)])
			continue
		removed[node] = root.get_path_to(node).get_name_count()
		result.removed.append(node)
		rescues.merge(kept)
	# Detach descendants before ancestors so undo can restore them in reverse order.
	result.removed.sort_custom(func(a: Node, b: Node) -> bool: return removed[a] > removed[b])
	for node: Node3D in rescues:
		result.rescued[node] = {
			"parent": _surviving_parent(node.get_parent(), root, removed, rescues),
			"xform": result.held.get(node, rescues[node]),
		}


## A surviving art node protects its entire subtree; an independent removal below it
## is assessed separately. Never discard any other level-owned descendant.
static func _inspect_removal(node: Node, root: Node, incoming: Dictionary, by_id: Dictionary,
		candidates: Dictionary, kept: Dictionary) -> Node:
	var stack: Array[Node] = node.get_children()
	while not stack.is_empty():
		var child: Node = stack.pop_back()
		if child.owner == root and not candidates.has(child):
			var id: String = BBOwnership.get_id(child)
			var entry: Dictionary = incoming.get(id, {})
			if not BBOwnership.looks_like_prop(child) or by_id.get(id) != child or not _has_xform(entry):
				return child
			kept[child] = _deserialize(entry["xform"])
			continue
		stack.append_array(child.get_children())
	return null


## Unowned asset internals below a deleted instance disappear with it too.
static func _surviving_parent(parent: Node, root: Node, removed: Dictionary, rescued: Dictionary) -> Node:
	var keeper: Node = parent
	var current: Node = parent
	while current != root and not rescued.has(current):
		if removed.has(current):
			keeper = current.get_parent()
		current = current.get_parent()
	return keeper


## Turns the plan into a list of concrete operations on the scene. Changes
## nothing; the actual write is done by [method commit].
static func operations(root: Node, plan_data: Plan) -> Array[Dictionary]:
	var ops: Array[Dictionary] = []
	var targets: Dictionary = plan_data.held.duplicate()
	var removed: Dictionary = {}
	for node: Node in plan_data.removed:
		removed[node] = true
	for move: Dictionary in plan_data.moved:
		targets[move["node"]] = move["xform"]
	for node: Node3D in plan_data.rescued:
		targets[node] = plan_data.rescued[node]["xform"]
	for node: Node3D in plan_data.rescued:
		var rescue: Dictionary = plan_data.rescued[node]
		var parent: Node = rescue["parent"]
		var world: Transform3D = rescue["xform"]
		ops.append({"kind": "reparent", "node": node, "parent": parent,
			"previous_parent": node.get_parent(), "index": node.get_index(), "name": node.name,
			"to": world if node.top_level else _to_local_under(parent, root, world, targets),
			"from": node.transform})
	if not plan_data.moved.is_empty() or not plan_data.rescued.is_empty():
		for node: Node3D in targets:
			if plan_data.rescued.has(node):
				continue
			var local: Transform3D = _to_local(node, root, targets[node], targets)
			if not local.is_equal_approx(node.transform):
				ops.append({"kind": "transform", "node": node, "to": local, "from": node.transform})
	for entry: Dictionary in plan_data.added:
		var op: Dictionary = _build_add(root, entry, plan_data, targets, removed)
		if not op.is_empty():
			ops.append(op)
	for node: Node in plan_data.removed:
		ops.append({"kind": "remove", "node": node, "parent": node.get_parent(), "owner": root, "index": node.get_index()})
	return ops


## Runs the operations. An instance method so it can be hooked into undo history.
func execute(ops: Array[Dictionary]) -> void:
	for op: Dictionary in ops:
		match op["kind"]:
			"transform":
				op["node"].transform = op["to"]
			"reparent":
				op["node"].reparent(op["parent"], false)
				op["node"].transform = op["to"]
			"add":
				op["parent"].add_child(op["node"])
				op["node"].owner = op["owner"]
			"remove":
				op["parent"].remove_child(op["node"])


func revert(ops: Array[Dictionary]) -> void:
	var reorder: Array[Dictionary] = []
	for offset: int in range(ops.size() - 1, -1, -1):
		var op: Dictionary = ops[offset]
		match op["kind"]:
			"transform":
				op["node"].transform = op["from"]
			"reparent":
				op["node"].reparent(op["previous_parent"], false)
				op["node"].name = op["name"]
				op["node"].transform = op["from"]
				reorder.append(op)
			"add":
				op["parent"].remove_child(op["node"])
			"remove":
				op["parent"].add_child(op["node"])
				op["node"].owner = op["owner"]
				reorder.append(op)
	reorder.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return a["index"] < b["index"])
	for op: Dictionary in reorder:
		var node: Node = op["node"]
		node.get_parent().move_child(node, op["index"])


## Hooks the operations into the scene's undo history as a single action.
##
## The history context is the scene root: the operations are called on a
## helper object, by which the editor would put the action into the global
## history and Ctrl+Z in the scene wouldn't undo it. This also marks the scene as unsaved.
static func commit(root: Node, ops: Array[Dictionary], undo: EditorUndoRedoManager) -> void:
	if ops.is_empty():
		return
	var runner: BBApply = BBApply.new()
	undo.create_action("Blenderang: import from Blender", UndoRedo.MERGE_DISABLE, root)
	undo.add_do_method(runner, &"execute", ops)
	undo.add_undo_method(runner, &"revert", ops)
	undo.add_do_reference(runner)
	# Detached nodes are held only by the operations; without a reference the GC would free them.
	for op: Dictionary in ops:
		if op["kind"] == "add":
			undo.add_do_reference(op["node"])
		elif op["kind"] == "remove":
			undo.add_undo_reference(op["node"])
	undo.commit_action()


static func _build_add(root: Node, entry: Dictionary, plan_data: Plan, targets: Dictionary, removed: Dictionary) -> Dictionary:
	var source: String = str(entry.get("src", ""))
	var packed: PackedScene = load(source) as PackedScene if ResourceLoader.exists(source, "PackedScene") else null
	var node: Node = packed.instantiate() if packed != null else null
	if not node is Node3D:
		if node != null:
			node.free()
		plan_data.unresolved.append("cannot instantiate %s as a Node3D" % source)
		return {}
	var parent: Node = root.get_node_or_null(NodePath(str(entry.get("parent", "."))))
	if parent == null or (parent != root and not root.is_ancestor_of(parent)):
		parent = root
	parent = _surviving_parent(parent, root, removed, plan_data.rescued)
	node.name = str(entry.get("name", "BlenderProp"))
	node.set_meta(BBOwnership.META_ID, entry["bb_id"])
	var spatial: Node3D = node as Node3D
	spatial.top_level = entry.get("top_level", false) == true
	var world: Transform3D = _deserialize(entry["xform"])
	spatial.transform = world if spatial.top_level else _to_local_under(parent, root, world, targets)
	return {"kind": "add", "node": node, "parent": parent, "owner": root}


static func _index(manifest: Dictionary) -> Dictionary:
	var result: Dictionary = {}
	for entry: Dictionary in manifest["nodes"]:
		if entry.get("owner") == "blender":
			result[entry["bb_id"]] = entry
	return result


static func _has_xform(entry: Dictionary) -> bool:
	var xform: Variant = entry.get("xform")
	if not xform is Array or xform.size() != 12:
		return false
	for component: Variant in xform:
		if (not component is float and not component is int) or not is_finite(float(component)):
			return false
	return true


static func _deserialize(xform: Array) -> Transform3D:
	return Transform3D(
		Vector3(xform[0], xform[1], xform[2]),
		Vector3(xform[3], xform[4], xform[5]),
		Vector3(xform[6], xform[7], xform[8]),
		Vector3(xform[9], xform[10], xform[11]),
	)


## The manifest carries the transform relative to the scene root, but a node
## holds a local one, so the parent chain's transform must be removed, except
## for a node with [code]top_level[/code], whose transform is already global.
static func _to_local(node: Node3D, root: Node, world: Transform3D, targets: Dictionary) -> Transform3D:
	if node.top_level:
		return world
	return _to_local_under(node.get_parent(), root, world, targets)


static func _to_local_under(parent: Node, root: Node, world: Transform3D, targets: Dictionary) -> Transform3D:
	return _planned_global(parent, root, targets).affine_inverse() * world


## A node's world transform after the plan runs: moved nodes have the new
## one, others compose their parents (including moved ones).
static func _planned_global(node: Node, root: Node, targets: Dictionary) -> Transform3D:
	if node == null or node == root:
		return Transform3D.IDENTITY
	if targets.has(node):
		return targets[node]
	var spatial: Node3D = node as Node3D
	if spatial == null:
		return _planned_global(node.get_parent(), root, targets)
	if spatial.top_level:
		return spatial.transform
	return _planned_global(node.get_parent(), root, targets) * spatial.transform
