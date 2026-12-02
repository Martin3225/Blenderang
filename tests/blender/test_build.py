"""Building the scene in Blender from the manifest (Godot → Blender)."""

import base64
import json
import math
import os
import re
import shutil
import struct

import bpy

import blenderang
import blenderang.bridge as bridge
from harness import ASSETS, BridgeCase, godot_to_blender_point
import harness

MODELS = ("Barrel", "Character", "Crate", "Detached", "Helmet", "InRotated", "Tower")
PARTS = ("Chimney", "Decoration", "Keg")
UNITS = ("Building", "House")


def write_source(asset: str, collection_name: str) -> str:
    """A source .blend with one collection, as an artist would make it."""
    mesh = bpy.data.meshes.new(collection_name + "_src")
    mesh.from_pydata([(0, 0, 0), (1, 0, 0), (0, 1, 0)], [], [(0, 1, 2)])
    collection = bpy.data.collections.new(collection_name)
    collection.objects.link(bpy.data.objects.new(collection_name + "_body", mesh))
    path = os.path.join(harness.ASSETS, asset)
    bpy.data.libraries.write(path, {collection}, fake_user=True)
    bpy.data.collections.remove(collection)
    return path


class BuildSceneTest(BridgeCase):
    def test_scene_is_named_and_never_saved(self):
        scene = self.open_scene()
        self.assertEqual(scene.name, "basic")
        self.assertEqual(bpy.data.filepath, "")

    def test_scene_keys_match_godot(self):
        for level, key in (
            ("res://fixtures/scenes/basic.tscn", "basic-98ede406"),
            ("res://levels/a/main.tscn", "main-5149175d"),
            ("res://levels/b/main.tscn", "main-f9a78def"),
            ("res://úrovně/hrad.tscn", "hrad-5fa54ad2"),
        ):
            with self.subTest(level=level):
                self.assertEqual(bridge.scene_key(level), key)
                self.assertEqual(bridge.manifest_path_for(harness.PROJECT, level),
                                 os.path.join(harness.PIPELINE, key + ".json"))

    def test_models_units_and_parts_are_in_layout(self):
        self.open_scene()
        names = sorted(o.name for o in bpy.data.collections[bridge.COLL_LAYOUT].objects)
        self.assertEqual(names, sorted(MODELS + UNITS + PARTS))

    def test_models_at_godot_world_positions(self):
        self.open_scene()
        expected = {
            "Crate": (2, 0, 3),
            "InRotated": (10, 2, -2),      # under a rotated and scaled parent
            "Detached": (20, 0, 20),       # top_level
            "Character": (5, 0, -2),
        }
        for name, godot in expected.items():
            self.assertVectorAlmostEqual(bpy.data.objects[name].matrix_world.translation,
                                         godot_to_blender_point(*godot), msg=name)

    def test_rotation_about_up_axis(self):
        self.open_scene()
        self.assertAlmostEqual(bpy.data.objects["Crate"].matrix_world.to_euler().z, math.radians(30), places=4)

    def test_each_asset_is_visible_exactly_once(self):
        scene = self.open_scene()
        scene_objects = set(scene.objects)
        for name in MODELS + PARTS:
            source = bpy.data.objects[name].instance_collection
            self.assertIsNotNone(source, "%s has no geometry" % name)
            meshes = [o for o in source.all_objects if o.type == "MESH"]
            self.assertTrue(meshes, "%s: preview without a mesh" % name)
            leaked = scene_objects & set(source.all_objects)
            self.assertFalse(leaked, "%s: the preview's source is also in the scene (at the origin): %s" % (name, leaked))

    def test_no_stray_objects_outside_bridge_collections(self):
        scene = self.open_scene()
        allowed = {bridge.COLL_LAYOUT, bridge.COLL_LOCKED}
        for obj in scene.objects:
            owners = {c.name for c in obj.users_collection}
            self.assertTrue(owners & allowed, "%s is outside the bridge collections: %s" % (obj.name, owners))

    def test_bone_shape_helpers_stay_out_of_model(self):
        self.open_scene()
        source = bpy.data.objects["Character"].instance_collection
        shapes = {
            bone.custom_shape
            for obj in source.all_objects if obj.type == "ARMATURE"
            for bone in obj.pose.bones if bone.custom_shape
        }
        self.assertTrue(any(o.type == "ARMATURE" for o in source.all_objects), "rig without an armature")
        self.assertFalse(shapes & set(source.all_objects), "bone shapes are drawn as part of the model")

    def test_fbx_asset_has_preview(self):
        self.open_scene()
        source = bpy.data.objects["Barrel"].instance_collection
        self.assertTrue(any(o.type == "MESH" for o in source.all_objects))

    def test_context_has_real_godot_geometry(self):
        self.open_scene()
        locked = self.collection_objects(bridge.COLL_LOCKED)
        names = {o.name for o in locked}
        for name in ("Player", "Spawn", "Sun", "Sphere"):
            self.assertIn(name, names)
        self.assertTrue(any(obj.type == "MESH" for obj in locked))

    def test_unit_owns_only_its_geometry_and_instances_it(self):
        scene = self.open_scene()
        for name, mesh, position in (("Building", "Mesh", (-10, 0, -10)),
                                     ("House", "Floor", (8, 0, 8))):
            unit = scene.objects[name]
            self.assertEqual(unit.get(bridge.P_KIND), "unit")
            self.assertEqual(unit.instance_type, "COLLECTION")
            self.assertVectorAlmostEqual(unit.matrix_world.translation, godot_to_blender_point(*position))
            geometry = unit.instance_collection
            self.assertNotIn(geometry, scene.collection.children_recursive)
            self.assertFalse(set(geometry.objects) & set(scene.objects))
            self.assertEqual([o.name for o in geometry.objects if o.type == "MESH"], [mesh])
            top = next(o for o in geometry.objects if o.parent is None)
            self.assertTrue(top.matrix_basis.is_identity)
            # Only the unit shows axes; the importer's empties would be huge.
            self.assertTrue(all(o.hide_viewport for o in geometry.objects if o.type == "EMPTY"), name)
            self.assertNotIn(name, bpy.data.collections[bridge.COLL_LOCKED].objects)

    def test_selecting_a_part_selects_its_unit_so_moving_it_moves_the_unit(self):
        scene = self.open_scene()
        view_layer = bpy.context.view_layer
        house, keg, chimney = (scene.objects[name] for name in ("House", "Keg", "Chimney"))
        for obj in scene.objects:
            obj.select_set(False)
        keg.select_set(True)
        view_layer.objects.active = keg
        view_layer.update()
        self.assertTrue(house.select_get(), "the unit is selected with its part")
        self.assertIs(view_layer.objects.active, keg, "the part stays active for its Tab menu")
        house_start = house.matrix_world.translation.copy()
        keg_start = keg.matrix_world.translation.copy()
        chimney_start = chimney.matrix_world.translation.copy()
        bpy.ops.transform.translate(value=(1, 0, 0))
        view_layer.update()
        for obj, start in ((house, house_start), (keg, keg_start), (chimney, chimney_start)):
            self.assertVectorAlmostEqual(obj.matrix_world.translation - start, (1, 0, 0), msg=obj.name)

    def test_parts_are_locked_and_parented_at_their_manifest_positions(self):
        scene = self.open_scene()
        for name, unit, position in (("Decoration", "Building", (-10, 3, -10)),
                                      ("Keg", "House", (9, 0, 7)), ("Chimney", "House", (8, 2, 8))):
            part = scene.objects[name]
            self.assertEqual(part.get(bridge.P_KIND), "part")
            self.assertNotIn(bridge.P_ID, part)
            self.assertEqual(part.get(bridge.P_UNIT), scene.objects[unit][bridge.P_ID])
            self.assertEqual(part.parent, scene.objects[unit])
            for channel in (part.lock_location, part.lock_rotation, part.lock_scale):
                self.assertEqual(tuple(channel), (True, True, True), name)
            self.assertVectorAlmostEqual(part.matrix_world.translation, godot_to_blender_point(*position), msg=name)

    def test_top_level_model_and_part_do_not_follow_a_moved_unit(self):
        manifest = self.read_manifest()
        detached = self.entry(manifest, "Detached")
        detached.update(path="House/Detached", parent="House", top_level=True)
        next(part for part in self.entry(manifest, "House")["parts"] if part["name"] == "Keg")["top_level"] = True
        self.write_manifest(manifest)
        scene = self.open_scene()
        detached, keg, chimney = (scene.objects[name] for name in ("Detached", "Keg", "Chimney"))
        for obj in (detached, keg):
            self.assertIsNone(obj.parent)
        scene.objects["House"].select_set(False)
        keg.select_set(True)
        bpy.context.view_layer.update()
        self.assertFalse(scene.objects["House"].select_get(), "selecting a detached part must not select the unit")
        start = {obj.name: obj.matrix_world.translation.copy() for obj in (detached, keg, chimney)}

        scene.objects["House"].location.x += 3
        bpy.context.view_layer.update()
        for obj in (detached, keg, chimney):
            self.assertVectorAlmostEqual(obj.matrix_world.translation - start[obj.name],
                                         (3 if obj == chimney else 0, 0, 0), msg=obj.name)

    def test_in_place_build_replaces_unit_geometry(self):
        scene = self.open_scene()
        for _ in range(2):
            bridge.build(scene, self.manifest_path())
        self.assertEqual(sorted(c.name for c in bpy.data.collections if c.name.startswith("BB_Unit_")),
                         ["BB_Unit_id_building", "BB_Unit_id_house"])

    def test_context_is_selectable_but_locked(self):
        self.open_scene()
        self.assertFalse(bpy.data.collections[bridge.COLL_LOCKED].hide_select)
        for obj in self.collection_objects(bridge.COLL_LOCKED):
            self.assertFalse(obj.hide_select, obj.name)
            self.assertEqual(tuple(obj.lock_location), (True, True, True), obj.name)
            self.assertEqual(tuple(obj.lock_rotation), (True, True, True), obj.name)
            self.assertEqual(tuple(obj.lock_scale), (True, True, True), obj.name)

    def test_context_falls_back_to_boxes_without_glb(self):
        manifest = self.read_manifest()
        del manifest["context_glb"]
        self.write_manifest(manifest)
        self.open_scene()
        building = bpy.data.objects["Building"]
        box, = building.instance_collection.objects
        self.assertEqual(box.type, "MESH")
        self.assertEqual(len(box.data.vertices), 8)
        self.assertEqual(box.display_type, "WIRE")
        self.assertEqual(tuple(building.lock_location), (False, False, False))

    def test_library_source_is_linked_for_all_instances(self):
        source = write_source("crate.blend", "crate")
        bpy.ops.wm.read_homefile(use_empty=True)
        self.open_scene()
        linked = {bpy.data.objects[n].instance_collection for n in ("Crate", "InRotated", "Detached")}
        self.assertEqual(len(linked), 1, "all instances share one linked collection")
        collection = linked.pop()
        self.assertIsNotNone(collection.library)
        self.assertTrue(bridge._same_file(bpy.path.abspath(collection.library.filepath), source))
        self.assertEqual(bpy.data.objects["Crate"].get(bridge.P_TIER), "library")

    def test_instances_show_only_what_the_glb_contains(self):
        # A source keeping a character next to the crate it exports; crate.glb has
        # a single node named "crate", like Blender names it after the object.
        collection = bpy.data.collections.new("crate")
        for name in ("crate", "character_body"):
            mesh = bpy.data.meshes.new(name)
            mesh.from_pydata([(0, 0, 0), (1, 0, 0), (0, 1, 0)], [], [(0, 1, 2)])
            collection.objects.link(bpy.data.objects.new(name, mesh))
        bpy.data.libraries.write(os.path.join(harness.ASSETS, "crate.blend"), {collection}, fake_user=True)
        bpy.ops.wm.read_homefile(use_empty=True)
        scene = self.open_scene()
        shown = {bpy.data.objects[n].instance_collection for n in ("Crate", "InRotated", "Decoration")}
        self.assertEqual(len(shown), 1, "one view shared by all instances, parts included")
        view = shown.pop()
        self.assertEqual([o.name for o in view.objects], ["crate"])
        self.assertTrue(all(o.library is not None for o in view.objects), "the source's own objects, linked")
        self.assertNotIn(view, scene.collection.children_recursive)
        self.assertEqual(bpy.data.objects["Crate"].get(bridge.P_TIER), "library")
        with self.assertRaisesRegex(bridge.BridgeError, "already has a source"):
            bridge.promote_to_library(bpy.data.objects["Crate"], harness.PROJECT)
        bridge.build(scene, self.manifest_path())
        self.assertEqual(len([c for c in bpy.data.collections if c.name.startswith("BB_View_")]), 1,
                         "a rebuild doesn't leave old views behind")

    def test_terrain_is_real_mesh_in_world_space(self):
        if not os.path.exists(self.manifest_path("terrain")):
            self.skipTest("Terrain3D is not installed")
        self.open_scene("terrain")
        meshes = [o for o in self.collection_objects(bridge.COLL_LOCKED) if o.type == "MESH"]
        self.assertEqual([o.name for o in meshes], ["TerrainMesh"], "only the terrain, no internal Terrain3D meshes")
        terrain = meshes[0]
        self.assertGreater(len(terrain.data.vertices), 100)
        heights = [(terrain.matrix_world @ v.co).z for v in terrain.data.vertices]
        self.assertAlmostEqual(max(heights), 20.0, delta=1.0)
        self.assertVectorAlmostEqual(bpy.data.objects["CrateOnHill"].matrix_world.translation,
                                     godot_to_blender_point(128, 20, 128))

    def test_panel_lists_models_and_parts_but_not_units(self):
        scene = self.open_scene()
        self.assertEqual([o.name for o in bridge.scene_assets(scene)], sorted(MODELS + PARTS))


class ReloadTest(BridgeCase):
    def request_reload(self):
        scene = self.open_scene()
        scene.objects["Crate"].location.x += 50
        bpy.context.view_layer.update()
        self.assertEqual(bpy.ops.bb.rebuild(), {"FINISHED"})
        self.assertFalse(bpy.ops.bb.rebuild.poll(), "cannot start a second reload while waiting")
        path, _, _ = blenderang._RELOAD_REQUEST
        self.assertEqual(os.path.dirname(path), harness.PIPELINE)
        match = re.fullmatch(r"basic-98ede406\.([0-9a-f]{16})\.reload", os.path.basename(path))
        self.assertIsNotNone(match)
        with open(path, encoding="utf-8") as handle:
            self.assertEqual(json.load(handle), {"scene": self.read_manifest()["scene"], "request": match.group(1)})
        self.assertEqual(blenderang._poll_reload(), 0.25)
        self.assertAlmostEqual(scene.objects["Crate"].matrix_world.translation.x, 52.0)
        return path

    def test_reload_rebuilds_when_godot_removes_request(self):
        path = self.request_reload()
        manifest = self.read_manifest()
        self.entry(manifest, "Crate")["xform"][9] = 3
        self.write_manifest(manifest)
        os.remove(path)
        self.assertIsNone(blenderang._poll_reload())
        self.assertTrue(bpy.ops.bb.rebuild.poll())
        self.assertVectorAlmostEqual(bpy.data.objects["Crate"].matrix_world.translation,
                                     godot_to_blender_point(3, 0, 3))

    def test_reload_error_is_shown_and_removed_without_rebuilding(self):
        path = self.request_reload()
        with open(path, encoding="utf-8") as handle:
            response = json.load(handle)
        response["error"] = "Cannot save the scene"
        bridge.save_manifest(path, response)
        self.assertIsNone(blenderang._poll_reload())
        self.assertFalse(os.path.exists(path))
        self.assertEqual(blenderang._OPEN_ERROR["message"], "Cannot save the scene")
        self.assertAlmostEqual(bpy.context.scene.objects["Crate"].matrix_world.translation.x, 52.0)
        self.open_scene()
        self.assertEqual(blenderang._OPEN_ERROR["message"], "")

    def test_reload_times_out_and_removes_the_request(self):
        path = self.request_reload()
        self.assertIsNone(blenderang._poll_reload(now=float("inf")))
        self.assertFalse(os.path.exists(path))
        self.assertIn("Godot didn't answer within 30 s", blenderang._OPEN_ERROR["message"])
        self.assertAlmostEqual(bpy.context.scene.objects["Crate"].matrix_world.translation.x, 52.0)

    def test_cancelling_one_request_does_not_complete_another_clients_reload(self):
        first_path = self.request_reload()
        first = blenderang._RELOAD_REQUEST
        # A different Blender process has independent pending state. Both publish
        # to the same project directory for the same scene.
        blenderang._RELOAD_REQUEST = None
        blenderang._start_reload(bpy.context.scene)
        second = blenderang._RELOAD_REQUEST
        try:
            self.assertNotEqual(first_path, second[0])
            blenderang._RELOAD_REQUEST = first
            blenderang._cancel_reload()
            self.assertFalse(os.path.exists(first_path))
            self.assertTrue(os.path.isfile(second[0]))
            blenderang._RELOAD_REQUEST = second
            self.assertEqual(blenderang._poll_reload(), 0.25)
            self.assertAlmostEqual(bpy.context.scene.objects["Crate"].matrix_world.translation.x, 52.0)
        finally:
            for pending in (first, second):
                blenderang._RELOAD_REQUEST = pending
                blenderang._cancel_reload()


class SourceResolutionTest(BridgeCase):
    """The same order as BBPaths in Godot (tests/godot/tests/unit/test_paths.gd):
    personal → .bbsrc → .blend next to the asset → models folder."""

    CRATE = "res://fixtures/assets/crate.glb"

    def write_marker(self, stored: str) -> None:
        with open(os.path.join(harness.ASSETS, "crate.glb.bbsrc"), "w", encoding="utf-8") as handle:
            handle.write(stored)

    def test_bbsrc_wins_over_sibling(self):
        write_source("crate.blend", "crate")
        elsewhere = write_source("../elsewhere.blend", "crate")
        self.addCleanup(os.remove, elsewhere)
        self.write_marker("fixtures/elsewhere.blend")
        self.open_scene()
        self.assertEqual(bpy.data.objects["Crate"].get(bridge.P_SRC_BLEND), "fixtures/elsewhere.blend")

    def test_bbsrc_to_missing_file_is_none(self):
        write_source("crate.blend", "crate")
        self.write_marker("fixtures/missing.blend")
        self.open_scene()
        crate = bpy.data.objects["Crate"]
        self.assertEqual(crate.get(bridge.P_TIER), "none", "a missing picked source isn't replaced by the convention")
        self.assertIsNone(crate.instance_collection.library, ".glb preview")

    def test_missing_personal_source_falls_back(self):
        write_source("crate.blend", "crate")
        bridge._write_local(harness.PROJECT, self.CRATE, "/nonexistent/crate.blend")
        self.open_scene()
        self.assertEqual(bpy.data.objects["Crate"].get(bridge.P_SRC_BLEND), "fixtures/assets/crate.blend")

    def test_blender_ignores_a_manifest_source_hint_and_resolves_the_personal_choice(self):
        reported = write_source("../other.blend", "crate")
        self.addCleanup(os.remove, reported)
        manifest = self.read_manifest()
        self.entry(manifest, "Crate").update(src_blend="fixtures/other.blend", tier="library")
        self.write_manifest(manifest)
        crate = self.open_scene().objects["Crate"]
        self.assertIsNone(crate.instance_collection.library, "a manifest hint alone cannot link a source")

        personal = write_source("../personal.blend", "crate")
        self.addCleanup(os.remove, personal)
        bridge._write_local(harness.PROJECT, self.CRATE, personal)
        crate = self.open_scene().objects["Crate"]
        self.assertTrue(bridge._same_file(crate.instance_collection.library.filepath, personal))

    def test_send_does_not_publish_a_personal_source_without_a_shared_entry(self):
        personal = write_source("../personal.blend", "crate")
        self.addCleanup(os.remove, personal)
        bridge._write_local(harness.PROJECT, self.CRATE, personal)
        manifest = self.read_manifest()
        scene = self.open_scene()
        self.assertEqual(scene.objects["Crate"].get(bridge.P_TIER), "library")
        manifest["nodes"].remove(self.entry(manifest, "Crate"))
        self.write_manifest(manifest)

        self.assertEqual(bridge.export(scene)["added"], 1)
        added = self.entry(self.read_manifest(), "Crate")
        self.assertNotIn("src_blend", added)
        self.assertNotEqual(added.get("tier"), "library")


class ResilienceTest(BridgeCase):
    """One broken file must not crash building the whole scene."""

    def test_corrupt_context_falls_back_to_boxes(self):
        manifest = self.read_manifest()
        with open(os.path.join(harness.PROJECT, manifest["context_glb"]), "wb") as handle:
            handle.write(b"glTF\x02\x00\x00\x00\x10\x01\x00\x00")   # like an empty export from the editor
        scene = self.open_scene()
        self.assertTrue(scene.get(bridge.S_SCENE), "the scene finished building")
        self.assertEqual(bpy.data.objects["Building"].instance_collection.objects[0].display_type, "WIRE")
        self.assertTrue(any("context" in w for w in scene[bridge.S_WARNINGS]), list(scene[bridge.S_WARNINGS]))
        self.assertFalse([o for o in scene.objects if not o.users_collection or
                          not {c.name for c in o.users_collection} & {bridge.COLL_LAYOUT, bridge.COLL_LOCKED}],
                         "nothing was left half-done after a failed import")

    def test_corrupt_asset_does_not_break_other_models(self):
        with open(os.path.join(harness.ASSETS, "tower.glb"), "wb") as handle:
            handle.write(b"not a glb")
        scene = self.open_scene()
        self.assertTrue(scene.get(bridge.S_SCENE))
        self.assertIsNone(bpy.data.objects["Tower"].instance_collection, "a broken asset stays an empty axis")
        self.assertIsNotNone(bpy.data.objects["Crate"].instance_collection, "the other models are fine")
        self.assertTrue(any("Tower" in w for w in scene[bridge.S_WARNINGS]), list(scene[bridge.S_WARNINGS]))

    def test_malformed_glb_node_table_shows_the_full_linked_collection(self):
        write_source("crate.blend", "crate")
        glb = os.path.join(harness.ASSETS, "crate.glb")
        asset = "res://fixtures/assets/crate.glb"
        for payload in ([], {"nodes": None}, {"nodes": {"crate_body": {}}}, {"asset": {"version": "2.0"}}):
            with self.subTest(payload=payload):
                data = json.dumps(payload).encode("utf-8")
                data += b" " * (-len(data) % 4)
                with open(glb, "wb") as handle:
                    handle.write(struct.pack("<4sIII4s", b"glTF", 2, 20 + len(data), len(data), b"JSON") + data)
                self.assertIsNone(bridge.glb_node_names(glb))
                scene = self.open_scene()
                collection = scene.objects["Crate"].instance_collection
                self.assertIsNotNone(collection.library)
                self.assertEqual({obj.name for obj in collection.all_objects}, {"crate_body"})
                self.assertTrue(any(asset in warning and "full source collection" in warning
                                    for warning in scene[bridge.S_WARNINGS]))

    def test_clean_build_has_no_warnings(self):
        scene = self.open_scene()
        self.assertEqual(list(scene[bridge.S_WARNINGS]), [])


class OpenFailureTest(BridgeCase):
    """A scene that can't be opened from Godot says why, not only in the console."""

    def startup_python(self) -> str:
        """The Python Godot passes to Blender, decoded from its base64 wrapper."""
        with open(os.path.join(harness.PIPELINE, "startup_expr.py"), encoding="utf-8") as handle:
            encoded = re.search(r"b64decode\('([A-Za-z0-9+/=]*)'\)", handle.read()).group(1)
        return base64.b64decode(encoded).decode("utf-8")

    def test_unreadable_manifest_is_reported_and_kept_for_the_panel(self):
        with open(self.manifest_path(), "w", encoding="utf-8") as handle:
            handle.write("{")
        with self.assertRaisesRegex(RuntimeError, r"basic-98ede406\.json is not valid JSON"):
            bpy.ops.bb.open_from_godot(filepath=self.manifest_path())
        self.assertIn("not valid JSON", blenderang._OPEN_ERROR["message"], "the panel shows it")
        self._restore()
        self.open_scene()
        self.assertEqual(blenderang._OPEN_ERROR["message"], "", "a successful open clears it")

    def test_old_manifest_requires_updating_both_integrations(self):
        manifest = self.read_manifest()
        manifest["format"] = 1
        self.write_manifest(manifest)
        with self.assertRaisesRegex(bridge.BridgeError, "Godot plugin and Blender extension together"):
            bridge.load_manifest(self.manifest_path())

    def status(self) -> str:
        """Where the startup Python reports to Godot (export_manifests.gd); the
        harness removes the personal folder before each test."""
        path = os.path.join(harness.PIPELINE, "local", "launch.startup.json")
        os.makedirs(os.path.dirname(path), exist_ok=True)
        return path

    def read_status(self) -> dict:
        with open(self.status(), encoding="utf-8") as handle:
            return json.load(handle)

    def test_startup_python_reports_a_missing_manifest(self):
        self.status()
        startup = self.startup_python().replace(os.path.basename(self.manifest_path()), "missing.json")
        with self.assertRaisesRegex(RuntimeError, "Blenderang: manifest does not exist: .*missing.json"):
            exec(startup, {})
        status = self.read_status()
        self.assertEqual(status["state"], "error")
        self.assertIn("manifest does not exist", status["phase"], "Godot shows why")

    def test_startup_python_reports_progress_to_godot(self):
        path = self.status()
        written = []
        publish = bridge.write_status
        self.addCleanup(setattr, bridge, "write_status", publish)
        bridge.write_status = lambda target, status: (written.append(dict(status)), publish(target, status))
        prefs = bpy.context.preferences
        before = (prefs.view.show_splash, prefs.is_dirty)
        exec(self.startup_python(), {})
        self.assertEqual((prefs.view.show_splash, prefs.is_dirty), before, "the splash setting is put back")
        models = sum(1 for entry in self.read_manifest()["nodes"] if entry.get("owner") == "blender")
        phases = [status["phase"] for status in written]
        self.assertEqual(phases[:2], ["Opening the scene", "Loading the level"])
        self.assertEqual({(s["phase"], s["total"]) for s in written[2:]}, {("Placing models", models)})
        self.assertEqual(self.read_status(), {"state": "done", "phase": ""})
        self.assertFalse([name for name in os.listdir(os.path.dirname(path)) if name.endswith(".tmp")])
        bpy.ops.bb.open_from_godot(filepath=self.manifest_path())
        self.assertEqual(len(written), len(phases), "opening without Godot reports nothing")

    def test_startup_python_without_the_extension(self):
        startup = self.startup_python()
        blenderang.unregister()
        try:
            with self.assertRaisesRegex(RuntimeError, "Blenderang extension is not installed or enabled"):
                exec(startup, {})
        finally:
            blenderang.register()


class DetailTest(BridgeCase):
    def test_model_detail(self):
        self.open_scene()
        kind, rows = bridge.describe(bpy.data.objects["InRotated"])
        values = dict(rows)
        self.assertEqual(kind, "model")
        self.assertEqual(values["Godot node"], "Rotated/InRotated")
        self.assertEqual(values["Parent"], "Rotated")
        self.assertEqual(values["Asset"], "fixtures/assets/crate.glb")
        self.assertIn("fixtures/assets/crate.blend", values["Source"])

    def test_godot_context_detail_names_the_godot_node(self):
        self.open_scene()
        kind, rows = bridge.describe(bpy.data.objects["Sphere"])
        self.assertEqual(kind, "godot")
        self.assertEqual(dict(rows)["Godot node"], "Logic/Floating/Sphere")

    def test_unit_and_part_details(self):
        scene = self.open_scene()
        kind, rows = bridge.describe(scene.objects["House"])
        self.assertEqual(kind, "unit")
        self.assertEqual(dict(rows), {"Godot node": "House", "Scene": "fixtures/scenes/house.tscn", "Type": "StaticBody3D"})
        kind, rows = bridge.describe(scene.objects["Keg"])
        self.assertEqual(kind, "part")
        self.assertEqual(dict(rows)["Godot node"], "House/Keg")
        self.assertEqual(dict(rows)["Asset"], "fixtures/assets/barrel.fbx")
        self.assertEqual(bridge.unit_of(scene, scene.objects["Keg"]), scene.objects["House"])
        for name, has_pie in (("Keg", True), ("House", False)):
            bpy.context.view_layer.objects.active = scene.objects[name]
            self.assertEqual(bpy.ops.bb.model_pie.poll(), has_pie)

    def test_helper_detail(self):
        self.open_scene()
        helper = bpy.data.objects.new("Helper", None)
        bpy.context.scene.collection.objects.link(helper)
        self.assertEqual(bridge.describe(helper)[0], "helper")


class HierarchyTest(BridgeCase):
    def test_child_model_is_parented_and_follows(self):
        self.open_scene()
        helmet = bpy.data.objects["Helmet"]
        character = bpy.data.objects["Character"]
        self.assertIs(helmet.parent, character)
        self.assertVectorAlmostEqual(helmet.matrix_world.translation, godot_to_blender_point(5, 1.8, -2))
        character.location.x += 2
        bridge.export(bpy.context.scene)
        sent = self.entry(self.read_manifest(), "Helmet")["xform"]
        self.assertAlmostEqual(sent[9], 7.0, places=4, msg="moving the parent is sent for the child too")

    def test_layout_parent_can_be_across_unmarked_ancestors(self):
        manifest = self.read_manifest()
        helmet = self.entry(manifest, "Helmet")
        helmet["parent"] = "Character/Socket/Nested"
        helmet["path"] = helmet["parent"] + "/Helmet"
        self.write_manifest(manifest)
        scene = self.open_scene()
        self.assertEqual(scene.objects["Helmet"].parent, scene.objects["Character"])
        self.assertVectorAlmostEqual(scene.objects["Helmet"].matrix_world.translation,
                                     godot_to_blender_point(5, 1.8, -2))

    def test_empties_are_about_one_metre(self):
        self.open_scene()
        empties = [o for o in self.collection_objects(bridge.COLL_LOCKED) if o.type == "EMPTY"]
        self.assertTrue(empties)
        for obj in empties:
            world = obj.empty_display_size * max(abs(v) for v in obj.matrix_world.to_scale())
            self.assertAlmostEqual(world, 1.0, places=3, msg=obj.name)


class ChooseSourceTest(BridgeCase):
    CRATE = "res://fixtures/assets/crate.glb"

    def shared(self) -> str:
        write_source("../shared_props.blend", "props_library")
        return os.path.join(harness.PROJECT, "fixtures", "shared_props.blend")

    def outside(self) -> str:
        """Source outside the project, e.g. an artist's personal folder."""
        path = os.path.join(os.path.dirname(harness.PROJECT), "outside_sources", "crate_master.blend")
        os.makedirs(os.path.dirname(path), exist_ok=True)
        write_source(os.path.relpath(path, harness.ASSETS), "crate_master")
        self.addCleanup(lambda: os.path.exists(path) and os.remove(path))
        return path

    def test_source_in_project_is_shared(self):
        source = self.shared()
        self.addCleanup(os.remove, source)
        scene = self.open_scene()
        self.assertEqual(bpy.ops.bb.choose_source(name="Decoration", filepath=source), {"FINISHED"})
        with open(os.path.join(harness.ASSETS, "crate.glb.bbsrc"), encoding="utf-8") as handle:
            self.assertEqual(handle.read(), "fixtures/shared_props.blend", "Godot reads the same file")
        for name in ("Crate", "InRotated", "Detached", "Decoration"):
            obj = bpy.data.objects[name]
            self.assertEqual(obj.get(bridge.P_TIER), "library", name)
            self.assertIsNotNone(obj.instance_collection.library, name)
        self.assertEqual(bridge.source_choice(harness.PROJECT, self.CRATE), "shared")
        self.assertEqual(bpy.ops.bb.clear_source(name="Decoration"), {"FINISHED"})
        self.assertEqual(scene.objects["Decoration"].get(bridge.P_TIER), "none")
        self.assertEqual(scene.objects["Crate"].get(bridge.P_TIER), "none")

    def test_source_outside_project_is_personal(self):
        source = self.outside()
        scene = self.open_scene()
        path, personal = bridge.choose_source(scene, self.CRATE, source)
        self.assertTrue(personal)
        self.assertEqual(path, source)
        self.assertFalse(os.path.exists(os.path.join(harness.ASSETS, "crate.glb.bbsrc")), "nothing shared is written to the project")
        self.assertEqual(bridge.local_sources(harness.PROJECT), {self.CRATE: source})
        with open(os.path.join(harness.PIPELINE, "local", ".gitignore"), encoding="utf-8") as handle:
            self.assertEqual(handle.read().strip(), "*", "a personal choice is never committed")
        self.assertIsNotNone(bpy.data.objects["Crate"].instance_collection.library)
        self.assertEqual(bridge.source_choice(harness.PROJECT, self.CRATE), "personal")
        self.assertIn("only for you", dict(bridge.describe(bpy.data.objects["Crate"])[1])["Source"])

    def test_personal_source_wins_and_survives_reload(self):
        shared = self.shared()
        self.addCleanup(os.remove, shared)
        personal = self.outside()
        scene = self.open_scene()
        bridge.choose_source(scene, self.CRATE, shared)
        bridge.choose_source(scene, self.CRATE, personal)
        self.assertEqual(bpy.ops.bb.rebuild(), {"FINISHED"})
        os.remove(blenderang._RELOAD_REQUEST[0])
        self.assertIsNone(blenderang._poll_reload())
        self.assertEqual(bpy.data.objects["Crate"].get(bridge.P_SRC_BLEND), personal)
        self.assertTrue(os.path.exists(os.path.join(harness.ASSETS, "crate.glb.bbsrc")), "the others' shared choice stays")

    def test_clear_personal_falls_back_to_shared(self):
        shared = self.shared()
        self.addCleanup(os.remove, shared)
        personal = self.outside()
        scene = self.open_scene()
        bridge.choose_source(scene, self.CRATE, shared)
        bridge.choose_source(scene, self.CRATE, personal)
        bridge.clear_source(scene, self.CRATE)
        self.assertEqual(bpy.data.objects["Crate"].get(bridge.P_SRC_BLEND), "fixtures/shared_props.blend")
        self.assertEqual(bridge.local_sources(harness.PROJECT), {})

    def test_choosing_inside_project_drops_personal_choice(self):
        shared = self.shared()
        self.addCleanup(os.remove, shared)
        personal = self.outside()
        scene = self.open_scene()
        bridge.choose_source(scene, self.CRATE, personal)
        bridge.choose_source(scene, self.CRATE, shared)
        self.assertEqual(bridge.local_sources(harness.PROJECT), {})
        self.assertEqual(bridge.source_choice(harness.PROJECT, self.CRATE), "shared")

    def test_choosing_sibling_needs_no_marker(self):
        source = write_source("crate.blend", "crate")
        scene = self.open_scene()
        self.assertEqual(bridge.choose_source(scene, self.CRATE, source), ("fixtures/assets/crate.blend", False))
        self.assertFalse(os.path.exists(os.path.join(harness.ASSETS, "crate.glb.bbsrc")))

    def test_clear_source_returns_to_preview(self):
        source = self.shared()
        self.addCleanup(os.remove, source)
        scene = self.open_scene()
        bridge.choose_source(scene, self.CRATE, source)
        bridge.clear_source(scene, self.CRATE)
        self.assertFalse(os.path.exists(os.path.join(harness.ASSETS, "crate.glb.bbsrc")))
        crate = bpy.data.objects["Crate"]
        self.assertEqual(crate.get(bridge.P_TIER), "none")
        self.assertIsNotNone(crate.instance_collection)
        self.assertIsNone(crate.instance_collection.library)

    def test_rejects_non_blend(self):
        scene = self.open_scene()
        with self.assertRaises(bridge.BridgeError):
            bridge.choose_source(scene, self.CRATE, os.path.join(harness.ASSETS, "crate.glb"))


class ModelsFolderTest(BridgeCase):
    """Sources in a shared folder outside the project, at a different place on every disk."""

    CRATE = "res://fixtures/assets/crate.glb"

    def library(self) -> str:
        folder = os.path.join(os.path.dirname(harness.PROJECT), "models_library")
        os.makedirs(folder, exist_ok=True)
        self.addCleanup(shutil.rmtree, folder, True)
        return folder

    def library_source(self, folder: str, relative: str, collection: str = "crate") -> str:
        path = os.path.join(folder, *relative.split("/"))
        os.makedirs(os.path.dirname(path), exist_ok=True)
        write_source(os.path.relpath(path, harness.ASSETS), collection)
        return path

    def test_source_is_found_by_name(self):
        folder = self.library()
        self.library_source(folder, "props/Crate.blend")
        self.library_source(folder, ".git/crate.blend")
        scene = self.open_scene()
        self.assertEqual(bpy.data.objects["Crate"].get(bridge.P_TIER), "none", "no folder set yet")
        bridge.set_models_folder(scene, folder)
        crate = bpy.data.objects["Crate"]
        self.assertEqual(crate.get(bridge.P_SRC_BLEND), "models://props/Crate.blend")
        self.assertIsNotNone(crate.instance_collection.library)
        self.assertEqual(bpy.data.objects["Tower"].get(bridge.P_TIER), "none", "no tower.blend in the folder")
        self.assertEqual(dict(bridge.describe(crate)[1])["Source"], "props/Crate.blend (models folder)")
        self.assertIs(bpy.data.objects["Decoration"].instance_collection, crate.instance_collection)
        self.open_scene()
        self.assertEqual(bpy.data.objects["Crate"].get(bridge.P_SRC_BLEND), "models://props/Crate.blend", "kept after rebuild")
        self.assertEqual(list(bpy.context.scene[bridge.S_WARNINGS]), [])

    def test_sibling_wins_and_mirrored_path_breaks_ties(self):
        folder = self.library()
        self.library_source(folder, "a/crate.blend")
        self.library_source(folder, "fixtures/assets/crate.blend")
        scene = self.open_scene()
        bridge.set_models_folder(scene, folder)
        self.assertEqual(bpy.data.objects["Crate"].get(bridge.P_SRC_BLEND), "models://fixtures/assets/crate.blend")
        write_source("crate.blend", "crate")
        self.open_scene()
        self.assertEqual(bpy.data.objects["Crate"].get(bridge.P_SRC_BLEND), "fixtures/assets/crate.blend")

    def test_ambiguous_name_warns(self):
        folder = self.library()
        self.library_source(folder, "b/crate.blend")
        self.library_source(folder, "a/crate.blend")
        scene = self.open_scene()
        bridge.set_models_folder(scene, folder)
        self.open_scene()
        self.assertEqual(bpy.data.objects["Crate"].get(bridge.P_SRC_BLEND), "models://a/crate.blend")
        warnings = list(bpy.context.scene[bridge.S_WARNINGS])
        self.assertEqual(len(warnings), 1, warnings)
        self.assertIn("a/crate.blend", warnings[0])

    def test_picked_source_in_folder_is_shared_relative(self):
        folder = self.library()
        source = self.library_source(folder, "props/crate_v2.blend")
        scene = self.open_scene()
        bridge.set_models_folder(scene, folder)
        self.assertEqual(bridge.choose_source(scene, self.CRATE, source), ("models://props/crate_v2.blend", False))
        with open(os.path.join(harness.ASSETS, "crate.glb.bbsrc"), encoding="utf-8") as handle:
            self.assertEqual(handle.read(), "models://props/crate_v2.blend", "no absolute path in the shared file")
        self.assertEqual(bridge.local_sources(harness.PROJECT), {})

        # Someone else keeps the folder elsewhere: the same .bbsrc works for them.
        moved = os.path.join(os.path.dirname(harness.PROJECT), "models_elsewhere")
        shutil.move(folder, moved)
        self.addCleanup(shutil.rmtree, moved, True)
        bridge.set_models_folder(scene, moved)
        crate = bpy.data.objects["Crate"]
        self.assertEqual(crate.get(bridge.P_SRC_BLEND), "models://props/crate_v2.blend")
        self.assertTrue(bridge._same_file(bpy.path.abspath(crate.instance_collection.library.filepath),
                                          os.path.join(moved, "props", "crate_v2.blend")))

        # Without the folder set the model falls back to the .glb preview.
        bridge.set_models_folder(scene, "")
        self.assertEqual(bpy.data.objects["Crate"].get(bridge.P_TIER), "none")

    def test_make_source_goes_to_folder_and_edits_there(self):
        folder = self.library()
        scene = self.open_scene()
        bridge.set_models_folder(scene, folder)
        self.assertEqual(bpy.ops.bb.promote_source(name="Tower"), {"FINISHED"})
        created = os.path.join(folder, "fixtures", "assets", "tower.blend")
        self.assertTrue(os.path.isfile(created))
        self.assertFalse(os.path.exists(os.path.join(harness.ASSETS, "tower.blend")), "nothing new in the game project")
        self.assertEqual(bpy.data.objects["Tower"].get(bridge.P_SRC_BLEND), "models://fixtures/assets/tower.blend")
        self.assertEqual(bpy.ops.bb.edit_source(name="Tower"), {"FINISHED"})
        self.assertTrue(bridge._same_file(bpy.data.filepath, created))

    def test_models_folder_mirrors_a_project_folder(self):
        root = os.path.join(os.path.dirname(harness.PROJECT), "mirror_project")
        os.makedirs(root, exist_ok=True)
        self.addCleanup(shutil.rmtree, root, True)
        godot = os.path.join(root, "project.godot")
        with open(godot, "w", encoding="utf-8") as handle:
            handle.write('config_version=5\n\n[application]\n\nconfig/name="x"\n')
        self.assertEqual(bridge.models_relative(root, "res://assets/levels/castle.glb"), "levels/castle.blend",
                         "by default assets/ is mirrored, same as Godot")
        self.assertEqual(bridge.models_relative(root, "res://props/crate.glb"), "props/crate.blend",
                         "an asset outside it keeps its whole path")
        with open(godot, "a", encoding="utf-8") as handle:
            handle.write('\n[blenderang]\n\nmodels/project_folder="/art/"\n')
        self.assertEqual(bridge.models_relative(root, "res://art/levels/castle.glb"), "levels/castle.blend")
        self.assertEqual(bridge.models_asset(root, "levels/castle.blend"), "res://art/levels/castle.glb")


class TerrainMaterialTest(BridgeCase):
    def test_terrain_has_textured_material(self):
        if not os.path.exists(self.manifest_path("terrain")):
            self.skipTest("Terrain3D is not installed")
        self.open_scene("terrain")
        terrain = bpy.data.objects["TerrainMesh"]
        self.assertTrue(terrain.data.uv_layers, "terrain has UVs")
        material = terrain.active_material
        self.assertIsNotNone(material, "terrain has a material")
        images = [n.image for n in material.node_tree.nodes if n.type == "TEX_IMAGE" and n.image]
        self.assertEqual(len(images), 1, "the material has a baked texture")
        self.assertEqual(tuple(images[0].size), (256, 256))


class FilterTest(BridgeCase):
    def test_filter_by_name_path_and_asset(self):
        scene = self.open_scene()
        assets = bridge.scene_assets(scene)
        names = lambda text: [o.name for o in bridge.filter_assets(assets, text)]
        self.assertEqual(names(""), sorted(MODELS + PARTS))
        self.assertEqual(names("chim"), ["Chimney"], "part of the name")
        self.assertEqual(names("tow"), ["Chimney", "Tower"], "both occurrences of tower.glb")
        self.assertEqual(names("ROTATED"), ["Detached", "InRotated"], "Godot path, case-insensitive")
        self.assertEqual(names("crate.glb"), ["Crate", "Decoration", "Detached", "Helmet", "InRotated"], "asset name")
        self.assertEqual(names("crate rotated"), ["Detached", "InRotated"], "several words = all of them")
        self.assertEqual(names("house"), ["Chimney", "Keg"], "parts match the unit's Godot path")
        self.assertEqual(names("nothing like this"), [])
