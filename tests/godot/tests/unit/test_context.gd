extends "res://tests/bb_test.gd"

## Context geometry (.context.glb): what Blender sees from Godot as locked surroundings.


func _load_context(path: String) -> Node:
	var document: GLTFDocument = GLTFDocument.new()
	var state: GLTFState = GLTFState.new()
	if document.append_from_file(ProjectSettings.globalize_path(path), state) != OK:
		return null
	var generated: Node = document.generate_scene(state)
	tree.root.add_child(generated)
	_fixtures.append(generated)
	return generated


func _meshes(node: Node) -> Array[MeshInstance3D]:
	var found: Array[MeshInstance3D] = []
	for child: Node in node.find_children("*", "MeshInstance3D", true, false):
		found.append(child)
	return found


func test_context_has_real_geometry_of_godot_nodes() -> void:
	clear_pipeline()
	var root: Node = scene("basic")
	mark_props(root)
	BBManifest.write(root)
	var context: Node = _load_context(BBContext.path_for(BBManifest.manifest_path(root)))
	check(context != null, "context.glb loads")
	if context == null:
		done()
		return
	for name: String in ["Player", "Building", "House", "Sphere"]:
		var unit: Node = context.find_child(name, true, false)
		check(unit != null and not _meshes(unit).is_empty(), "%s has a mesh" % name)
	check(context.find_child("Helmet", true, false) == null, "a model's gear is a model in Blender, not context")
	for name: String in ["Spawn", "Sun", "Socket"]:
		check(context.find_child(name, true, false) != null, "%s is in the context as an empty node" % name)
	done()


func test_context_has_unit_world_transform() -> void:
	clear_pipeline()
	var root: Node = scene("basic")
	mark_props(root)
	BBManifest.write(root)
	var context: Node = _load_context(BBContext.path_for(BBManifest.manifest_path(root)))
	var building: Node3D = context.find_child("Building", true, false)
	near(building.global_position, Vector3(-10, 0, -10), "pozice Building")
	done()


func test_context_excludes_models_and_unit_parts() -> void:
	clear_pipeline()
	var root: Node = scene("basic")
	mark_props(root)
	BBManifest.write(root)
	var context: Node = _load_context(BBContext.path_for(BBManifest.manifest_path(root)))
	var crates: int = 0
	for mesh: MeshInstance3D in _meshes(context):
		if mesh.mesh != null and mesh.mesh.get_aabb().size.is_equal_approx(Vector3.ONE):
			crates += 1
	eq(crates, 0, "neither free-standing models nor parts are baked into context")
	eq(_meshes(context.find_child("House", true, false)).size(), 1, "House context only contains the floor")
	eq(_meshes(context.find_child("Building", true, false)).size(), 1, "Building context only contains its own box")
	done()


func test_context_keeps_level_attachment_inside_a_unit_part() -> void:
	clear_pipeline()
	var root: Node = scene("basic")
	mark_props(root)
	var part: Node = root.get_node("Building/Decoration")
	var imported_mesh: MeshInstance3D = part.find_children("*", "MeshInstance3D", true, false).front() as MeshInstance3D
	check(imported_mesh != null, "the part has internal geometry")
	if imported_mesh == null:
		done()
		return
	var attachment: MeshInstance3D = MeshInstance3D.new()
	attachment.mesh = BoxMesh.new()
	attachment.name = "LevelAttachment"
	imported_mesh.add_child(attachment)
	attachment.owner = root
	attachment.position = Vector3(1, 2, 3)
	var world: Vector3 = attachment.global_position
	var path: String = BBManifest.write(root)
	var context: Node = _load_context(BBContext.path_for(path))
	var building: Node = context.find_child("Building", true, false)
	eq(_meshes(building).size(), 2, "keeps the Building and level attachment, not the part's internal mesh")
	var exported: MeshInstance3D = building.find_child("LevelAttachment", true, false) as MeshInstance3D
	check(exported != null, "the level attachment is baked")
	if exported != null:
		near(exported.global_position, world, "attachment stays at its authored world position")
	done()


func test_context_labels_units_with_scene_paths_and_ids() -> void:
	clear_pipeline()
	var root: Node = scene("basic")
	mark_props(root)
	BBManifest.write(root)
	var document: GLTFDocument = GLTFDocument.new()
	var state: GLTFState = GLTFState.new()
	var path: String = ProjectSettings.globalize_path(BBContext.path_for(BBManifest.manifest_path(root)))
	eq(document.append_from_file(path, state), OK, "context glTF loads")
	var extras: Dictionary = {}
	for node: Dictionary in state.json.get("nodes", []):
		var labels: Dictionary = node.get("extras", {})
		if labels.has("bb_node"):
			extras[labels["bb_node"]] = labels
	eq(extras.get("Player"), {"bb_node": "Player"}, "Godot proxy")
	eq(extras.get("Building"), {"bb_node": "Building", "bb_unit": "id_building"}, "inline Blender unit")
	eq(extras.get("House"), {"bb_node": "House", "bb_unit": "id_house"}, "instanced Blender unit")
	eq(extras.get("Logic/Floating/Sphere"), {"bb_node": "Logic/Floating/Sphere"}, "nested proxy uses its full path")
	done()


func test_nested_unit_geometry_is_not_copied_into_its_parent() -> void:
	clear_pipeline()
	var root: Node = scene("basic")
	mark_props(root)
	root.get_node("Building/Mesh").set_meta(BBOwnership.META_ID, "id_mesh")
	BBManifest.write(root)
	var context: Node = _load_context(BBContext.path_for(BBManifest.manifest_path(root)))
	var building: Node = context.find_child("Building", true, false)
	check(building != null and _meshes(building).is_empty(), "nested unit's mesh isn't in Building")
	eq(_meshes(context).size(), 4, "only Player, the nested unit, House and Sphere have meshes")
	done()


func test_terrain_is_baked_in_world_space() -> void:
	if not ClassDB.class_exists("Terrain3D"):
		skip("Terrain3D is not installed")
		return
	clear_pipeline()
	var root: Node = scene("terrain")
	await tree.process_frame
	mark_props(root)
	var manifest: Dictionary = BBManifest.export_scene(root)
	near(origin_of(entry(manifest, "Terrain3D")), Vector3.ZERO, "Terrain3D is top_level, the Nav offset doesn't count")
	near(origin_of(entry(manifest, "CrateOnHill")), Vector3(128, 20, 128), "box on the hill")

	BBManifest.write(root)
	var context: Node = _load_context(BBContext.path_for(BBManifest.manifest_path(root)))
	var meshes: Array[MeshInstance3D] = _meshes(context.find_child("Terrain3D", true, false))
	check(meshes.size() == 1, "terrain is one mesh")
	eq(_meshes(context).size(), 1, "no internal Terrain3D meshes (MouseQuad) or duplicates under Nav")
	if meshes.size() == 1:
		var aabb: AABB = meshes[0].global_transform * meshes[0].mesh.get_aabb()
		near(aabb.position.x, 0.0, "terrain starts at x=0", 0.5)
		near(aabb.end.x, 256.0, "terrain ends at x=256", 16.5)
		near(aabb.end.y, 20.0, "vrchol kopce", 1.0)
	done()


## Terrain under a NavigationRegion3D with no model in it (everything
## unmarked). Nav is a single proxy unit, but the terrain must get its own
## entry: Terrain3D's internal meshes have no owner and don't get into the Nav unit.
func test_terrain_under_unmarked_parent_is_kept() -> void:
	if not ClassDB.class_exists("Terrain3D"):
		skip("Terrain3D is not installed")
		return
	clear_pipeline()
	var root: Node = scene("terrain")
	await tree.process_frame
	var manifest: Dictionary = BBManifest.export_scene(root)
	eq(entry(manifest, "Terrain3D").get("kind"), "terrain", "terrain has an entry")
	BBManifest.write(root)
	var context: Node = _load_context(BBContext.path_for(BBManifest.manifest_path(root)))
	eq(_meshes(context.find_child("Terrain3D", true, false)).size(), 1, "terrain in the context")
	eq(_meshes(context).size(), 2, "terrain and box, nothing twice")
	done()


func test_terrain_is_baked_even_when_its_parent_is_a_unit() -> void:
	if not ClassDB.class_exists("Terrain3D"):
		skip("Terrain3D is not installed")
		return
	clear_pipeline()
	var root: Node = await _terrain_root()
	root.get_node("Nav").set_meta(BBOwnership.META_ID, "id_nav")
	var context: Node = _load_context(BBContext.path_for(BBManifest.write(root)))
	var terrain: Node = context.find_child("Terrain3D", true, false) if context != null else null
	check(terrain != null and _meshes(terrain).size() == 1, "the separate terrain entry produces one baked mesh")
	if context != null:
		eq(_meshes(context).size(), 1, "terrain isn't copied into its parent")
	done()


func _terrain_root() -> Node:
	var root: Node = scene("terrain")
	await tree.process_frame
	mark_props(root)
	return root


func _pixel(image: Image, world_x: int, world_z: int) -> Color:
	# The region is 0–256 m and the texture has 1 px per metre.
	return image.get_pixel(world_x, world_z)


func test_terrain_has_baked_material() -> void:
	if not ClassDB.class_exists("Terrain3D"):
		skip("Terrain3D is not installed")
		return
	clear_pipeline()
	var root: Node = await _terrain_root()
	BBManifest.write(root)
	var context: Node = _load_context(BBContext.path_for(BBManifest.manifest_path(root)))
	var meshes: Array[MeshInstance3D] = _meshes(context.find_child("Terrain3D", true, false))
	check(meshes.size() == 1, "terrain in the context")
	if meshes.size() == 1:
		var material: StandardMaterial3D = meshes[0].get_active_material(0) as StandardMaterial3D
		check(material != null and material.albedo_texture != null, "terrain has a material with a texture")
		var arrays: Array = meshes[0].mesh.surface_get_arrays(0)
		check(arrays[Mesh.ARRAY_TEX_UV] != null, "terrain has UVs")
	done()


func test_terrain_colors_follow_painting() -> void:
	if not ClassDB.class_exists("Terrain3D"):
		skip("Terrain3D is not installed")
		return
	clear_pipeline()
	var root: Node = await _terrain_root()
	BBManifest.write(root)
	var cache: String = BBManifest.manifest_path(root).get_basename() + ".terrain.png"
	var image: Image = Image.load_from_file(ProjectSettings.globalize_path(cache))
	check(image != null, "the baked texture is in the cache")
	if image == null:
		done()
		return
	eq(image.get_size(), Vector2i(256, 256), "1 px per metre for a small terrain")
	var sand: Color = Color(0.8, 0.7, 0.4)
	near(_vec(_pixel(image, 64, 200)), _vec(sand), "hand-painted sand", 0.03)
	near(_vec(_pixel(image, 10, 10)), _vec(sand * Color(1, 0.5, 0.5)), "colour map tints the sand", 0.03)
	var flat: Color = _pixel(image, 240, 10)
	near(_vec(flat), Vector3(0.2, 0.6, 0.2), "auto shader: flat ground is grass", 0.03)
	var slope: Color = _pixel(image, 150, 110)
	var rock: Vector3 = Vector3(0.5, 0.5, 0.5)
	check(_vec(slope).distance_to(rock) < _vec(flat).distance_to(rock) - 0.05,
		"auto shader: a slope is more rock than flat ground (%s vs %s)" % [slope, flat])
	done()


func test_terrain_bake_is_cached() -> void:
	if not ClassDB.class_exists("Terrain3D"):
		skip("Terrain3D is not installed")
		return
	clear_pipeline()
	var root: Node = await _terrain_root()
	var terrain: Node3D = root.get_node("Nav/Terrain3D")
	var aabb: AABB = (terrain.call("bake_mesh", 4, 0) as Mesh).get_aabb()
	var base: String = "res://.pipeline/cache_test"
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path("res://.pipeline"))
	BBTerrain.albedo(terrain, aabb, base)
	var signature: String = FileAccess.get_file_as_string(base + ".terrain.sig")
	# Cache: a second call with the same terrain doesn't bake again.
	var image: Image = Image.create_empty(1, 1, false, Image.FORMAT_RGB8)
	image.save_png(ProjectSettings.globalize_path(base + ".terrain.png"))
	eq(BBTerrain.albedo(terrain, aabb, base).get_size(), Vector2i(1, 1), "without a terrain change the cache is used")
	# A material change (auto shader) invalidates the cache.
	terrain.get("material").call("set_shader_param", "auto_slope", 3.0)
	eq(BBTerrain.albedo(terrain, aabb, base).get_size(), Vector2i(256, 256), "after a material change it bakes again")
	check(FileAccess.get_file_as_string(base + ".terrain.sig") != signature, "new signature")
	done()


## Vertex spacing from Project Settings; the mesh comes from the cache until
## the setting changes.
func test_terrain_resolution_follows_setting() -> void:
	if not ClassDB.class_exists("Terrain3D"):
		skip("Terrain3D is not installed")
		return
	clear_pipeline()
	var root: Node = await _terrain_root()
	var terrain: Node3D = root.get_node("Nav/Terrain3D")
	var base: String = "res://.pipeline/resolution_test"
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path("res://.pipeline"))
	ProjectSettings.set_setting(BBTerrain.SETTING_SPACING, 4)
	# 256 m terrain: every 4 m gives 65 × 65 vertices.
	eq(_vertex_count(BBTerrain.terrain_mesh(terrain, base)), 65 * 65, "a vertex every 4 m")

	var fake: ArrayMesh = ArrayMesh.new()
	var arrays: Array = []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = PackedVector3Array([Vector3.ZERO, Vector3.RIGHT, Vector3.FORWARD])
	fake.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	ResourceSaver.save(fake, base + ".terrain.res")
	eq(_vertex_count(BBTerrain.terrain_mesh(terrain, base)), 3, "without a change the mesh comes from the cache")

	ProjectSettings.set_setting(BBTerrain.SETTING_SPACING, 16)
	eq(_vertex_count(BBTerrain.terrain_mesh(terrain, base)), 17 * 17, "after a settings change it bakes again, every 16 m")
	ProjectSettings.set_setting(BBTerrain.SETTING_SPACING, 1)
	eq(_vertex_count(BBTerrain.terrain_mesh(terrain, base)), 257 * 257, "full resolution every 1 m")
	ProjectSettings.set_setting(BBTerrain.SETTING_SPACING, BBTerrain.DEFAULT_SPACING)
	done()


func _vertex_count(mesh: Mesh) -> int:
	return (mesh.surface_get_arrays(0)[Mesh.ARRAY_VERTEX] as PackedVector3Array).size() if mesh else -1



func _vec(color: Color) -> Vector3:
	return Vector3(color.r, color.g, color.b)
