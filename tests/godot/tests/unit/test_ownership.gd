extends "res://tests/bb_test.gd"

## Which nodes Blender may move.


## Parts under bodies and in subscenes move with the unit, not independently.
func test_auto_mark_picks_models_and_units() -> void:
	var root: Node = scene("basic")
	var names: PackedStringArray = []
	for node: Node in mark_props(root):
		names.append(str(node.name))
	names.sort()
	eq(names, PackedStringArray(["Barrel", "Building", "Character", "Crate", "Detached", "Helmet", "House", "InRotated", "Tower"]),
		"marked models and units")
	done()


func test_auto_mark_skips_unmarked_models_and_units() -> void:
	var root: Node = scene("basic")
	var crate: Node = root.get_node("Props/Crate")
	var building: Node = root.get_node("Building")
	crate.set_meta(BBOwnership.META_UNMARKED, true)
	building.set_meta(BBOwnership.META_UNMARKED, true)
	var marked: Array[Node] = mark_props(root)
	check(not marked.has(crate) and not marked.has(building), "explicitly unmarked nodes stay excluded")
	check(not marked.has(building.get_node("Decoration")), "the unit's parts don't become models")
	check(BBOwnership.auto_mark_candidates(root).is_empty(), "already marked nodes aren't candidates")
	var marks: Dictionary = BBOwnership.snapshot_marks(root)
	crate.remove_meta(BBOwnership.META_UNMARKED)
	BBOwnership.restore_marks(root, marks)
	eq(crate.get_meta(BBOwnership.META_UNMARKED, false), true, "unmark survives reimport")
	done()


func test_auto_mark_picks_outermost_unit() -> void:
	var root: Node = scene("basic")
	var exterior: StaticBody3D = StaticBody3D.new()
	exterior.name = "Exterior"
	root.add_child(exterior)
	exterior.owner = root
	var building: Node = root.get_node("Building")
	building.reparent(exterior)
	var marked: Array[Node] = mark_props(root)
	check(marked.has(exterior) and not marked.has(building), "only the outermost unit is marked")
	done()


func test_ids_inside_instanced_subscene_do_not_count() -> void:
	var root: Node = scene("basic")
	var keg: Node = root.get_node("House/Keg")
	keg.set_meta(BBOwnership.META_ID, "id_barrel")
	mark_props(root)
	var duplicates: Array[Node] = []
	var taken: Dictionary = BBOwnership.collect_ids(root, duplicates)
	eq(taken.get("id_barrel"), root.get_node("Props/Barrel"), "internal ids don't shadow scene-owned ids")
	check(duplicates.is_empty(), "an internal id cannot be a duplicate")
	eq(BBOwnership.get_id(keg), "id_barrel", "the subscene's mark is untouched")
	done()


func test_duplicate_ids_are_reported() -> void:
	var root: Node = scene("basic")
	mark_props(root)
	# Ctrl+D copies metadata and puts the duplicate immediately after the original.
	var original: Node = root.get_node("Props/Crate")
	var duplicate: Node = original.duplicate()
	original.get_parent().add_child(duplicate)
	duplicate.owner = root
	original.get_parent().move_child(duplicate, original.get_index() + 1)
	var duplicates: Array[Node] = []
	var taken: Dictionary = BBOwnership.collect_ids(root, duplicates)
	eq(taken.get("id_crate"), original, "the first sibling keeps the id")
	eq(duplicates, [duplicate], "the immediately following copy is reported")
	original.get_parent().move_child(duplicate, original.get_index())
	duplicates.clear()
	taken = BBOwnership.collect_ids(root, duplicates, {"id_crate": "Props/Crate"})
	eq(taken.get("id_crate"), original, "the baseline path overrides sibling order")
	eq(duplicates, [duplicate], "the reordered copy is still reported")
	done()


func test_assign_id_replaces_taken_id() -> void:
	var root: Node = scene("basic")
	var crate: Node = root.get_node("Props/Crate")
	crate.set_meta(BBOwnership.META_ID, "taken")
	check(BBOwnership.assign_id(crate, {"taken": root}), "a taken id is reassigned")
	check(BBOwnership.get_id(crate) != "taken", "the new id is different")
	done()
