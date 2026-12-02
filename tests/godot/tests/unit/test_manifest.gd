extends "res://tests/bb_test.gd"

## What goes from Godot into the manifest, and in which coordinates.


func test_owned_entry_has_world_transform() -> void:
	var root: Node = scene("basic")
	mark_props(root)
	var crate: Dictionary = entry(BBManifest.export_scene(root), "Crate")
	eq(crate.get("owner"), "blender", "owner")
	near(origin_of(crate), Vector3(2, 0, 3), "pozice Crate")
	var x: Array = crate["xform"]
	var expected: Basis = Basis(Vector3.UP, deg_to_rad(30))
	near(Basis(Vector3(x[0], x[1], x[2]), Vector3(x[3], x[4], x[5]), Vector3(x[6], x[7], x[8])),
		expected, "rotace Crate")
	done()


func test_transform_composes_rotated_and_scaled_parent() -> void:
	var root: Node = scene("basic")
	mark_props(root)
	# Parent (10,2,0), rotated 90° around Y, scale 2; child locally (1,0,0).
	near(origin_of(entry(BBManifest.export_scene(root), "InRotated")), Vector3(10, 2, -2), "pozice InRotated")
	done()


func test_top_level_ignores_parent() -> void:
	var root: Node = scene("basic")
	mark_props(root)
	near(origin_of(entry(BBManifest.export_scene(root), "Detached")), Vector3(20, 0, 20),
		"a top_level node must not get the parent's transform")
	done()


func test_plain_containers_are_transparent() -> void:
	var root: Node = scene("basic")
	mark_props(root)
	var manifest: Dictionary = BBManifest.export_scene(root)
	for name: String in ["Props", "Rotated", "Logic"]:
		check(entry(manifest, name).is_empty(), "%s is just an organisational container" % name)
	done()


func test_gameplay_nodes_become_locked_context() -> void:
	var root: Node = scene("basic")
	mark_props(root)
	var manifest: Dictionary = BBManifest.export_scene(root)
	for name: String in ["Player", "Spawn", "Sun", "Sphere"]:
		eq(entry(manifest, name).get("owner"), "godot", "%s as context" % name)
	check(entry(manifest, "Floating").is_empty(), "Floating is a plain Node3D, so a container")
	check(entry(manifest, "Decoration").is_empty(), "unmarked Decoration is part of Building")
	done()


func test_camera_proxy_has_optics() -> void:
	var root: Node = scene("basic")
	var camera: Camera3D = root.get_node("Camera")
	var proxy: Dictionary = entry(BBManifest.export_scene(root), "Camera")
	eq(proxy.get("type"), "Camera3D", "camera type")
	var optics: Dictionary = proxy.get("camera", {})
	near(optics.get("fov"), 60.0, "vertical field of view")
	near(optics.get("near"), camera.near, "near clip")
	near(optics.get("far"), camera.far, "far clip")
	done()


func test_units_export_parts_in_world_space() -> void:
	var root: Node = scene("basic")
	root.get_node("House/Keg").set_meta(BBOwnership.META_ID, "id_barrel")
	mark_props(root)
	var manifest: Dictionary = BBManifest.export_scene(root)
	eq(manifest.get("format"), 2, "manifest format")
	var house: Dictionary = entry(manifest, "House")
	eq(house.get("kind"), "unit", "House is a unit")
	eq(house.get("src"), SCENES + "house.tscn", "unit's scene")
	eq(house.get("type"), "StaticBody3D", "unit's node type")
	eq(house.get("parent"), ".", "unit's parent")
	near(origin_of(house), Vector3(8, 0, 8), "unit's world position")
	var keg: Dictionary = entry({"nodes": house.get("parts", [])}, "Keg")
	eq(keg.get("path"), "House/Keg", "path to part")
	eq(keg.get("src"), "res://fixtures/assets/barrel.fbx", "part's art asset")
	eq(keg.get("tier"), "none", "part shares the model source lookup")
	eq(keg.get("src_blend_missing"), "fixtures/assets/barrel.blend", "part's expected source")
	check(not keg.has("bb_id"), "internal subscene id is ignored")
	near(origin_of(keg), Vector3(9, 0, 7), "part's world position includes the House rotation")
	eq(house.get("parts", []).size(), 2, "House has two parts")
	var building: Dictionary = entry(manifest, "Building")
	eq(building.get("kind"), "unit", "Building is a unit")
	eq(building.get("src"), "", "inline unit has no source scene")
	var decoration: Dictionary = entry({"nodes": building.get("parts", [])}, "Decoration")
	near(origin_of(decoration), Vector3(-10, 3, -10), "Decoration's world position")
	for child: String in ["Keg", "Chimney", "Decoration", "Floor", "Mesh", "Shape"]:
		check(entry(manifest, child).is_empty(), "unit child %s has no top-level entry" % child)
	done()


func test_owned_node_inside_unit_is_found() -> void:
	var root: Node = scene("basic")
	mark_props(root)
	root.get_node("Building/Decoration").set_meta(BBOwnership.META_ID, "id_decoration")
	var manifest: Dictionary = BBManifest.export_scene(root)
	var decoration: Dictionary = entry(manifest, "Decoration")
	eq(decoration.get("owner"), "blender", "manually marked Decoration")
	eq(decoration.get("parent"), "Building", "parent")
	near(origin_of(decoration), Vector3(-10, 3, -10), "world position")
	eq(entry(manifest, "Building").get("parts"), [], "the model isn't also a part")
	done()


func test_children_of_model_are_exported() -> void:
	var root: Node = scene("basic")
	mark_props(root)
	var manifest: Dictionary = BBManifest.export_scene(root)
	var helmet: Dictionary = entry(manifest, "Helmet")
	eq(helmet.get("owner"), "blender", "gear on a model goes to Blender")
	eq(helmet.get("parent"), "Character", "the parent is the model")
	near(origin_of(helmet), Vector3(5, 1.8, -2), "the child's world position")
	var socket: Dictionary = entry(manifest, "Socket")
	eq(socket.get("owner"), "godot", "a marker on a model is context")
	near(origin_of(socket), Vector3(5, 1, -2), "pozice markeru")
	done()


func test_inside_of_model_asset_is_not_exported() -> void:
	var root: Node = scene("basic")
	mark_props(root)
	var manifest: Dictionary = BBManifest.export_scene(root)
	for item: Dictionary in manifest["nodes"]:
		check(not str(item["path"]).begins_with("Props/Crate/"), "inside of crate.glb: %s" % item["path"])
	done()


func test_bounds_cover_whole_subtree() -> void:
	var root: Node = scene("basic")
	mark_props(root)
	var building: Dictionary = entry(BBManifest.export_scene(root), "Building")
	# A 4×3×4 box from y=0 with a 1 m cube on top (y 3–4).
	near(Vector3(building["bounds"]["size"][0], building["bounds"]["size"][1], building["bounds"]["size"][2]),
		Vector3(4, 4, 4), "bounding box size")
	near(Vector3(building["bounds"]["position"][0], building["bounds"]["position"][1], building["bounds"]["position"][2]),
		Vector3(-2, 0, -2), "bounding box origin")
	done()


func test_missing_source_reports_expected_path() -> void:
	var root: Node = scene("basic")
	mark_props(root)
	var crate: Dictionary = entry(BBManifest.export_scene(root), "Crate")
	eq(crate.get("tier"), "none", "tier")
	eq(crate.get("src_blend_missing"), "fixtures/assets/crate.blend", "expected source next to the asset")
	done()


func test_top_level_entries_and_parts_carry_inheritance_boundary() -> void:
	var root: Node = scene("basic")
	mark_props(root)
	var keg: Node3D = root.get_node("House/Keg")
	keg.top_level = true
	keg.position = Vector3(4, 5, 6)
	var manifest: Dictionary = BBManifest.export_scene(root)
	eq(entry(manifest, "Detached").get("top_level"), true, "art entry records top_level")
	check(not entry(manifest, "InRotated").has("top_level"), "inheriting art needs no flag")
	var part: Dictionary = entry({"nodes": entry(manifest, "House")["parts"]}, "Keg")
	eq(part.get("top_level"), true, "art part records top_level")
	near(origin_of(part), Vector3(4, 5, 6), "detached part ignores the unit's transform")
	done()


func test_personal_source_does_not_leave_local_settings() -> void:
	var root: Node = scene("basic")
	mark_props(root)
	var asset: String = "res://fixtures/assets/crate.glb"
	var absolute: String = ProjectSettings.globalize_path("res://").path_join("../private_manifest_source.blend").simplify_path()
	write_file(absolute, "")
	eq(BBPaths.choose_source(asset, absolute), BBPaths.SourceChoice.PERSONAL, "only stored locally")
	eq(BBPaths.source_for(asset), absolute, "Godot still resolves the personal source")
	var crate: Dictionary = entry(BBManifest.export_scene(root), "Crate")
	check(not crate.has("src_blend"), "no personal absolute path in the manifest")
	eq(crate.get("tier"), "none", "tier comes from shared resolution")
	var sibling: String = "res://fixtures/assets/crate.blend"
	write_file(sibling, "")
	crate = entry(BBManifest.export_scene(root), "Crate")
	eq(crate.get("src_blend"), "fixtures/assets/crate.blend", "shared source wins in the manifest only")
	eq(crate.get("tier"), "library", "shared tier")
	BBPaths.write_local(asset, "")
	remove_file(absolute)
	remove_file(sibling)
	done()


func test_scene_keys_use_full_utf8_paths() -> void:
	var cases: Dictionary = {
		"res://fixtures/scenes/basic.tscn": "basic-98ede406",
		"res://levels/a/main.tscn": "main-5149175d",
		"res://levels/b/main.tscn": "main-f9a78def",
		"res://úrovně/hrad.tscn": "hrad-5fa54ad2",
	}
	for path: String in cases:
		eq(BBManifest.scene_key(path), cases[path], "scene key for " + path)
	done()


func test_same_named_scenes_publish_to_independent_paths() -> void:
	clear_pipeline()
	var a: Node = scene("basic")
	var b: Node = scene("second")
	a.scene_file_path = "res://levels/a/main.tscn"
	b.scene_file_path = "res://levels/b/main.tscn"
	var a_path: String = BBManifest.write(a)
	var b_path: String = BBManifest.write(b)
	eq(a_path, "res://.pipeline/main-5149175d.json", "first scene channel")
	eq(b_path, "res://.pipeline/main-f9a78def.json", "second scene channel")
	eq(BBApply.read_json(a_path).get("scene"), a.scene_file_path, "first still belongs to scene A after writing B")
	eq(BBApply.read_json(b_path).get("scene"), b.scene_file_path, "second belongs to scene B")
	check(FileAccess.file_exists(BBManifest.baseline_path(a)) and FileAccess.file_exists(BBManifest.baseline_path(b)),
		"separate baselines")
	done()


func test_terrain_under_blender_unit_has_its_own_entry() -> void:
	if not ClassDB.class_exists("Terrain3D"):
		skip("Terrain3D is not installed")
		return
	var root: Node = scene("terrain")
	root.get_node("Nav").set_meta(BBOwnership.META_ID, "id_nav")
	var manifest: Dictionary = BBManifest.export_scene(root)
	eq(entry(manifest, "Nav").get("kind"), "unit", "parent is a Blender unit")
	var terrain: Dictionary = entry(manifest, "Terrain3D")
	eq(terrain.get("kind"), "terrain", "terrain is exported separately")
	eq(terrain.get("owner"), "godot", "terrain is locked")
	eq(terrain.get("top_level"), true, "terrain does not inherit the Nav transform")
	done()


func test_write_creates_manifest_baseline_and_context() -> void:
	clear_pipeline()
	var root: Node = scene("basic")
	mark_props(root)
	var path: String = BBManifest.write(root)
	eq(path, "res://.pipeline/basic-98ede406.json", "manifest path")
	check(FileAccess.file_exists("res://.pipeline/basic-98ede406.last.json"), "snapshot for the diff")
	check(FileAccess.file_exists("res://.pipeline/basic-98ede406.context.glb"), "context geometry")
	var manifest: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(path))
	eq(manifest.get("context_glb"), ".pipeline/basic-98ede406.context.glb", "context link in the manifest")
	check(FileAccess.file_exists("res://.pipeline/.gdignore"), ".gdignore v .pipeline")
	done()
