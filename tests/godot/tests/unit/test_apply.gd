extends "res://tests/bb_test.gd"

## Writing changes from Blender back to the scene.


func _setup() -> Array:
	var root: Node = scene("basic")
	mark_props(root)
	var baseline: Dictionary = BBManifest.export_scene(root)
	return [root, baseline, baseline.duplicate(true)]


func _set_origin(manifest: Dictionary, name: String, origin: Vector3) -> void:
	var item: Dictionary = entry(manifest, name)
	item["xform"][9] = origin.x
	item["xform"][10] = origin.y
	item["xform"][11] = origin.z


func _set_basis(manifest: Dictionary, name: String, basis: Basis) -> void:
	var item: Dictionary = entry(manifest, name)
	var values: Array = [basis.x.x, basis.x.y, basis.x.z, basis.y.x, basis.y.y, basis.y.z, basis.z.x, basis.z.y, basis.z.z]
	for index: int in values.size():
		item["xform"][index] = values[index]


func _apply(root: Node, manifest: Dictionary, baseline: Dictionary) -> BBApply.Plan:
	var plan: BBApply.Plan = BBApply.plan(root, manifest, baseline)
	BBApply.new().execute(BBApply.operations(root, plan))
	return plan


func _world(root: Node, path: String) -> Transform3D:
	return BBManifest.global_xform(root.get_node(path) as Node3D, root)


func test_unchanged_manifest_is_noop() -> void:
	var setup: Array = _setup()
	check(BBApply.plan(setup[0], setup[2], setup[1]).is_empty(), "no changes")
	done()


func test_move_under_rotated_scaled_parent() -> void:
	var setup: Array = _setup()
	var root: Node = setup[0]
	_set_origin(setup[2], "InRotated", Vector3(10, 2, -5))
	var plan: BBApply.Plan = _apply(root, setup[2], setup[1])
	eq(plan.moved.size(), 1, "moved")
	near(_world(root, "Rotated/InRotated").origin, Vector3(10, 2, -5), "world position after import")
	# Locally: the parent is 2× bigger and rotated, so −3 m in the world is 1.5 m locally.
	near((root.get_node("Rotated/InRotated") as Node3D).position, Vector3(2.5, 0, 0), "local position")
	done()


func test_rotation_and_scale_survive() -> void:
	var setup: Array = _setup()
	var root: Node = setup[0]
	var target: Basis = Basis(Vector3.RIGHT, deg_to_rad(20)).scaled(Vector3(1, 3, 1))
	_set_basis(setup[2], "Crate", target)
	_apply(root, setup[2], setup[1])
	near(_world(root, "Props/Crate").basis, target, "rotation and scale")
	done()


func test_move_top_level_node() -> void:
	var setup: Array = _setup()
	var root: Node = setup[0]
	_set_origin(setup[2], "Detached", Vector3(25, 0, 20))
	_apply(root, setup[2], setup[1])
	near((root.get_node("Rotated/Detached") as Node3D).transform.origin, Vector3(25, 0, 20),
		"top_level holds the global transform directly")
	done()


func test_duplicate_from_blender_is_added_under_parent() -> void:
	var setup: Array = _setup()
	var root: Node = setup[0]
	var copy: Dictionary = entry(setup[2], "Tower").duplicate(true)
	copy["bb_id"] = "id_tower_copy"
	copy["name"] = "TowerCopy"
	copy["xform"][9] = 7.0
	setup[2]["nodes"].append(copy)
	var plan: BBApply.Plan = _apply(root, setup[2], setup[1])
	eq(plan.added.size(), 1, "added")
	var added: Node3D = root.get_node_or_null("Props/TowerCopy")
	check(added != null, "new node under Props")
	if added != null:
		eq(BBOwnership.get_id(added), "id_tower_copy", "id")
		eq(added.scene_file_path, "res://fixtures/assets/tower.glb", "instance of the same asset")
		eq(added.owner, root, "owner, so the scene saves it")
		near(_world(root, "Props/TowerCopy").origin, Vector3(7, 0, 1), "pozice")
	done()


func test_add_with_unknown_parent_goes_to_root() -> void:
	var setup: Array = _setup()
	var root: Node = setup[0]
	var copy: Dictionary = entry(setup[2], "Crate").duplicate(true)
	copy["bb_id"] = "id_orphan"
	copy["name"] = "Orphan"
	copy["parent"] = "Neexistuje"
	setup[2]["nodes"].append(copy)
	_apply(root, setup[2], setup[1])
	check(root.get_node_or_null("Orphan") != null, "node under the root")
	done()


func test_add_with_missing_asset_is_reported() -> void:
	var setup: Array = _setup()
	var copy: Dictionary = entry(setup[2], "Crate").duplicate(true)
	copy["bb_id"] = "id_broken"
	copy["src"] = "res://neexistuje.glb"
	setup[2]["nodes"].append(copy)
	var plan: BBApply.Plan = BBApply.plan(setup[0], setup[2], setup[1])
	var ops: Array[Dictionary] = BBApply.operations(setup[0], plan)
	eq(ops.size(), 0, "no operation")
	eq(plan.unresolved.size(), 1, "problem reported")
	eq(plan.summary(ops), "moved 0, reparented 0, added 0, removed 0, unresolved 1",
		"failed instances aren't counted as added")
	done()


func test_delete_in_blender_removes_node() -> void:
	var setup: Array = _setup()
	var root: Node = setup[0]
	var kept: Array = []
	for item: Dictionary in setup[2]["nodes"]:
		if item.get("name") != "Barrel":
			kept.append(item)
	setup[2]["nodes"] = kept
	var plan: BBApply.Plan = _apply(root, setup[2], setup[1])
	eq(plan.removed.size(), 1, "removed")
	check(root.get_node_or_null("Props/Barrel") == null, "Barrel is gone")
	done()


func test_move_unit_keeps_its_parts_and_collision() -> void:
	var setup: Array = _setup()
	var root: Node = setup[0]
	var house: Node = root.get_node("House")
	var keg: Node = house.get_node("Keg")
	var shape: Node = house.get_node("Shape")
	_set_origin(setup[2], "House", Vector3(12, 0, 8))
	var plan: BBApply.Plan = _apply(root, setup[2], setup[1])
	eq(plan.moved.size(), 1, "only the unit is moved")
	eq(house.get_node("Keg"), keg, "the same art part")
	eq(house.get_node("Shape"), shape, "the same collision shape")
	near(_world(root, "House/Keg").origin, Vector3(13, 0, 7), "the part moves with the unit")
	near(_world(root, "House/Shape").origin, Vector3(12, 1.5, 8), "collision moves with the unit")
	done()


func test_units_cannot_be_added_or_removed() -> void:
	var setup: Array = _setup()
	var root: Node = setup[0]
	var house: Node = root.get_node("House")
	var building: Node = root.get_node("Building")
	var copy: Dictionary = entry(setup[2], "House").duplicate(true)
	copy["bb_id"] = "id_house_copy"
	copy["name"] = "HouseCopy"
	for name: String in ["House", "Building", "Barrel"]:
		setup[2]["nodes"].erase(entry(setup[2], name))
	setup[2]["nodes"].append(copy)
	var plan: BBApply.Plan = _apply(root, setup[2], setup[1])
	check(plan.added.is_empty(), "no duplicate unit")
	eq(plan.unresolved.size(), 1, "the missing unit is reported")
	eq(root.get_node("House"), house, "instanced unit stays")
	eq(root.get_node("Building"), building, "inline unit stays")
	check(root.get_node_or_null("Props/Barrel") == null, "an omitted model is still removed")
	done()


func test_model_removal_does_not_delete_an_unmarked_socket() -> void:
	var setup: Array = _setup()
	var root: Node = setup[0]
	var socket: Node = root.get_node("Character/Socket")
	setup[2]["nodes"].erase(entry(setup[2], "Character"))
	var plan: BBApply.Plan = _apply(root, setup[2], setup[1])
	check(plan.is_empty(), "removal is blocked")
	check(plan.unresolved.size() == 1 and plan.unresolved[0].contains("Character/Socket"), "blocked descendant is named")
	eq(root.get_node_or_null("Character/Socket"), socket, "Godot-authored socket stays")
	done()


func test_model_removal_does_not_delete_a_nested_unit() -> void:
	var root: Node = scene("basic")
	mark_props(root)
	var socket: Node = root.get_node("Character/Socket")
	socket.set_meta(BBOwnership.META_ID, "id_socket")
	var baseline: Dictionary = BBManifest.export_scene(root)
	var incoming: Dictionary = baseline.duplicate(true)
	incoming["nodes"].erase(entry(incoming, "Character"))
	var plan: BBApply.Plan = _apply(root, incoming, baseline)
	check(plan.removed.is_empty(), "a model cannot be removed along with a unit")
	eq(plan.unresolved.size(), 1, "the reason is reported")
	eq(root.get_node("Character/Socket"), socket, "nested unit keeps its parent")
	done()


func test_parent_and_child_moved_together() -> void:
	var setup: Array = _setup()
	var root: Node = setup[0]
	# In Blender the parent moved and the child (its descendant) moved with it.
	_set_origin(setup[2], "Character", Vector3(7, 0, -2))
	_set_origin(setup[2], "Helmet", Vector3(7, 1.8, -2))
	_apply(root, setup[2], setup[1])
	near(_world(root, "Character").origin, Vector3(7, 0, -2), "parent")
	near(_world(root, "Character/Helmet").origin, Vector3(7, 1.8, -2), "the child doesn't move twice")
	near((root.get_node("Character/Helmet") as Node3D).position, Vector3(0, 1.8, 0), "the child's local position is unchanged")
	done()


func test_child_survives_deleted_parent() -> void:
	var root: Node = scene("basic")
	mark_props(root)
	var parent: Node = root.get_node("Character")
	var helmet: Node3D = parent.get_node("Helmet")
	var socket: Node = parent.get_node("Socket")
	socket.reparent(helmet, false)
	var parent_index: int = parent.get_index()
	var helmet_index: int = helmet.get_index()
	helmet.visible = false
	var baseline: Dictionary = BBManifest.export_scene(root)
	var incoming: Dictionary = baseline.duplicate(true)
	incoming["nodes"].erase(entry(incoming, "Character"))
	_set_origin(incoming, "Helmet", Vector3(8, 2, -2))
	var plan: BBApply.Plan = BBApply.plan(root, incoming, baseline)
	var ops: Array[Dictionary] = BBApply.operations(root, plan)
	var runner: BBApply = BBApply.new()
	runner.execute(ops)
	check(plan.unresolved.is_empty() and plan.added.is_empty(), "no fresh instance or failed operation")
	check(root.get_node_or_null("Character") == null, "parent deleted")
	eq(root.get_node_or_null("Helmet"), helmet, "the original child is under the nearest surviving ancestor")
	eq(helmet.get_node_or_null("Socket"), socket, "Godot-authored attachment stays with the surviving art")
	check(not helmet.visible and helmet.owner == root and socket.owner == root, "overrides and scene ownership survive")
	near(_world(root, "Helmet").origin, Vector3(8, 2, -2), "uses the incoming world position")
	runner.revert(ops)
	eq(root.get_node_or_null("Character"), parent, "undo restores the same removed parent")
	eq(parent.get_node_or_null("Helmet"), helmet, "undo restores the same child")
	eq(helmet.get_node_or_null("Socket"), socket, "undo keeps the attachment")
	check(parent.owner == root and helmet.owner == root and socket.owner == root, "undo restores scene ownership")
	eq(parent.get_index(), parent_index, "original parent index")
	eq(helmet.get_index(), helmet_index, "original child index")
	near(_world(root, "Character/Helmet").origin, Vector3(5, 1.8, -2), "undo restores the original world position")
	done()


func test_node_marked_after_export_is_not_deleted() -> void:
	var setup: Array = _setup()
	var root: Node = setup[0]
	# Marked in Godot only after the export: it's in neither the manifest nor the snapshot.
	root.get_node("Building/Decoration").set_meta(BBOwnership.META_ID, "id_late")
	var plan: BBApply.Plan = _apply(root, setup[2], setup[1])
	check(plan.removed.is_empty(), "nothing is removed")
	check(root.get_node_or_null("Building/Decoration") != null, "Decoration stayed")
	done()


func test_malformed_transform_is_reported_not_applied() -> void:
	var setup: Array = _setup()
	var root: Node = setup[0]
	entry(setup[2], "Crate")["xform"] = [1.0, 2.0, 3.0]
	entry(setup[2], "Tower")["xform"][11] = "not a coordinate"
	var copy: Dictionary = entry(setup[2], "Tower").duplicate(true)
	copy["bb_id"] = "id_broken"
	copy["name"] = "Broken"
	copy.erase("xform")
	setup[2]["nodes"].append(copy)
	var plan: BBApply.Plan = _apply(root, setup[2], setup[1])
	eq(plan.unresolved.size(), 3, "wrong size, wrong type and missing transforms reported")
	check(plan.is_empty(), "nothing moved, added or removed")
	near(_world(root, "Props/Crate").origin, Vector3(2, 0, 3), "Crate didn't jump to the origin")
	check(root.get_node_or_null("Props/Broken") == null, "no instance from a broken entry")
	done()


## No .last.json (deleted, or the manifest came from elsewhere): a model missing
## from the manifest can't be told from one Blender never had, so nothing is removed.
func test_missing_baseline_removes_nothing() -> void:
	var setup: Array = _setup()
	var root: Node = setup[0]
	var kept: Array = []
	for item: Dictionary in setup[2]["nodes"]:
		if item.get("name") != "Barrel":
			kept.append(item)
	setup[2]["nodes"] = kept
	_set_origin(setup[2], "Crate", Vector3(4, 0, 3))
	var plan: BBApply.Plan = _apply(root, setup[2], {})
	check(plan.removed.is_empty(), "nothing removed")
	check(root.get_node_or_null("Props/Barrel") != null, "Barrel stayed")
	near(_world(root, "Props/Crate").origin, Vector3(4, 0, 3), "moves still apply")
	done()


func test_invalid_envelopes_do_not_plan_removals_or_moves() -> void:
	var setup: Array = _setup()
	var root: Node = setup[0]
	var duplicate: Dictionary = setup[2].duplicate(true)
	duplicate["nodes"].append(entry(duplicate, "Crate").duplicate(true))
	var invalid_list: Dictionary = setup[2].duplicate(true)
	invalid_list["nodes"] = [false]
	var wrong_scene: Dictionary = setup[2].duplicate(true)
	wrong_scene["scene"] = SCENES + "second.tscn"
	_set_origin(wrong_scene, "Crate", Vector3(9, 0, 3))
	var blank_id: Dictionary = setup[2].duplicate(true)
	entry(blank_id, "Crate")["bb_id"] = ""
	for invalid: Dictionary in [{"format": 2}, duplicate, invalid_list, wrong_scene, blank_id]:
		var plan: BBApply.Plan = _apply(root, invalid, setup[1])
		check(plan.is_empty() and not plan.rejected.is_empty(), "invalid manifest is rejected")
	check(root.get_node_or_null("Props/Barrel") != null, "omitted original remains")
	near(_world(root, "Props/Crate").origin, Vector3(2, 0, 3), "wrong scene movement has no effect")
	done()


func test_valid_empty_manifest_uses_only_a_valid_baseline_for_removals() -> void:
	var setup: Array = _setup()
	var root: Node = setup[0]
	var invalid_baseline: Dictionary = setup[1].duplicate(true)
	invalid_baseline["coord_system"] = "other"
	setup[2]["nodes"] = []
	var no_baseline: BBApply.Plan = _apply(root, setup[2], invalid_baseline)
	check(no_baseline.rejected.is_empty() and no_baseline.removed.is_empty(), "invalid baseline is ignored")
	check(root.get_node_or_null("Props/Barrel") != null, "invalid baseline removed nothing")
	var with_baseline: BBApply.Plan = BBApply.plan(root, setup[2], setup[1])
	check(with_baseline.rejected.is_empty() and with_baseline.removed.has(root.get_node("Props/Barrel")),
		"the empty incoming scene is valid and plans a genuine omission")
	done()


func test_unrelated_send_preserves_godot_move_and_deletion() -> void:
	var setup: Array = _setup()
	var root: Node = setup[0]
	var crate: Node3D = root.get_node("Props/Crate")
	crate.position.x = 11
	root.get_node("Props/Barrel").free()
	_set_origin(setup[2], "Tower", Vector3(6, 0, 1))
	var plan: BBApply.Plan = _apply(root, setup[2], setup[1])
	check(plan.unresolved.is_empty(), "no conflict when Blender only moved the tower")
	eq(crate.position.x, 11.0, "Godot-only move is kept")
	check(root.get_node_or_null("Props/Barrel") == null, "Godot-only deletion is kept")
	near(_world(root, "Props/Tower").origin, Vector3(6, 0, 1), "Blender's edit was applied")
	done()


func test_divergent_moves_and_move_delete_conflicts_keep_godot() -> void:
	var setup: Array = _setup()
	var root: Node = setup[0]
	var crate: Node3D = root.get_node("Props/Crate")
	crate.position.x = 11
	var tower: Node3D = root.get_node("Props/Tower")
	tower.position.x = 12
	root.get_node("Props/Barrel").free()
	_set_origin(setup[2], "Crate", Vector3(13, 0, 3))
	_set_origin(setup[2], "Barrel", Vector3(14, 0, 3))
	setup[2]["nodes"].erase(entry(setup[2], "Tower"))
	var plan: BBApply.Plan = _apply(root, setup[2], setup[1])
	check(plan.is_empty() and plan.unresolved.size() == 3, "three conflicts were reported, without operations")
	eq(crate.position.x, 11.0, "Godot move wins")
	eq(tower.position.x, 12.0, "Blender deletion cannot erase a Godot move")
	check(root.get_node_or_null("Props/Barrel") == null, "Blender move cannot undo a Godot deletion")
	done()


## Shift+D in Blender names the copy Tower.001; '.' isn't allowed in a Godot node name.
func test_duplicate_with_blender_default_name() -> void:
	var setup: Array = _setup()
	var root: Node = setup[0]
	var copy: Dictionary = entry(setup[2], "Tower").duplicate(true)
	copy["bb_id"] = "id_tower_001"
	copy["name"] = "Tower.001"
	copy["xform"][9] = 7.0
	setup[2]["nodes"].append(copy)
	_apply(root, setup[2], setup[1])
	var added: Node = root.get_node_or_null("Props/Tower_001")
	check(added != null, "added as Tower_001 under Props")
	if added != null:
		eq(BBOwnership.get_id(added), "id_tower_001", "id")
		near(_world(root, "Props/Tower_001").origin.x, 7.0, "position")
	check(root.get_node_or_null("Props/Tower") != null, "the original is untouched")
	done()


func test_gameplay_nodes_stay_untouched() -> void:
	var setup: Array = _setup()
	var root: Node = setup[0]
	var before: Transform3D = _world(root, "Player")
	var children: int = root.get_node("Building").get_child_count()
	_set_origin(setup[2], "Player", Vector3(99, 99, 99))
	_set_origin(setup[2], "Crate", Vector3(3, 0, 3))
	_apply(root, setup[2], setup[1])
	near(_world(root, "Player"), before, "Player isn't overwritten from the manifest")
	eq(root.get_node("Building").get_child_count(), children, "Building unchanged")
	done()


func test_revert_restores_everything() -> void:
	var setup: Array = _setup()
	var root: Node = setup[0]
	var crate_before: Transform3D = _world(root, "Props/Crate")
	_set_origin(setup[2], "Crate", Vector3(9, 9, 9))
	var copy: Dictionary = entry(setup[2], "Tower").duplicate(true)
	copy["bb_id"] = "id_tmp"
	copy["name"] = "Tmp"
	setup[2]["nodes"].append(copy)
	var kept: Array = []
	for item: Dictionary in setup[2]["nodes"]:
		if item.get("name") != "Barrel":
			kept.append(item)
	var barrel: Node = root.get_node("Props/Barrel")
	var old_index: int = barrel.get_index()
	setup[2]["nodes"] = kept
	var plan: BBApply.Plan = BBApply.plan(root, setup[2], setup[1])
	var ops: Array[Dictionary] = BBApply.operations(root, plan)
	var runner: BBApply = BBApply.new()
	runner.execute(ops)
	var temporary: Node = root.get_node("Props/Tmp")
	runner.revert(ops)
	near(_world(root, "Props/Crate"), crate_before, "move undone")
	check(root.get_node_or_null("Props/Tmp") == null, "add undone")
	eq(root.get_node_or_null("Props/Barrel"), barrel, "remove undone")
	eq(barrel.get_index(), old_index, "original index restored")
	temporary.free()
	done()
