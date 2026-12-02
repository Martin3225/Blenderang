extends "res://tests/bb_test.gd"


func test_albedo_cache_invalidates_when_texture_is_replaced() -> void:
	if not ClassDB.class_exists("Terrain3D"):
		skip("Terrain3D is not installed")
		return
	var root: Node = scene("terrain")
	await tree.process_frame
	var terrain: Node3D = root.get_node("Nav/Terrain3D")
	var assets: Object = terrain.get("assets")
	var texture_asset: Object = assets.call("get_texture", 2)
	var extent := AABB(Vector3(45, 0, 45), Vector3(1, 0, 1))
	var texture_path: String = "user://test_terrain_albedo.res"
	var cache: String = "user://test_terrain_albedo"
	remove_file(cache + ".terrain.sig")

	_replace_albedo(texture_asset, texture_path, Color.RED)
	var before: Image = BBTerrain.albedo(terrain, extent, cache)
	check(before.get_pixel(0, 0).is_equal_approx(Color.RED), "the bake uses the original sand texture")
	var modified: int = FileAccess.get_modified_time(texture_path)
	# Godot exposes file modification times at one-second resolution.
	await tree.create_timer(1.1).timeout
	_replace_albedo(texture_asset, texture_path, Color.BLUE)
	check(FileAccess.get_modified_time(texture_path) != modified, "same-path replacement changes the timestamp")
	var after: Image = BBTerrain.albedo(terrain, extent, cache)
	check(after.get_pixel(0, 0).is_equal_approx(Color.BLUE), "the bake uses the new texture instead of the stale PNG")

	remove_file(texture_path)
	remove_file(cache + ".terrain.sig")
	remove_file(cache + ".terrain.png")
	done()


func _replace_albedo(texture_asset: Object, path: String, color: Color) -> void:
	var image: Image = Image.create_empty(8, 8, true, Image.FORMAT_RGBA8)
	image.fill(color)
	image.generate_mipmaps()
	eq(ResourceSaver.save(ImageTexture.create_from_image(image), path), OK, "write the albedo texture")
	var texture: Texture2D = ResourceLoader.load(path, "ImageTexture", ResourceLoader.CACHE_MODE_IGNORE)
	eq(texture.resource_path, path, "the albedo texture is loaded from the same path")
	eq(texture.get_image().get_pixel(0, 0), color, "the texture resource reflects the file contents")
	texture_asset.call("set_albedo_texture", texture)
