"""Editing a model in its .blend with context from the scene."""

import json
import os
import shutil
import struct
import time

import bpy

import blenderang.bridge as bridge
import harness
from harness import BridgeCase, godot_to_blender_point


class ContextCleanupTest(BridgeCase):
    def test_clear_and_save_preserve_a_user_collection_named_bb_context(self):
        scene = bpy.context.scene
        named = bpy.data.collections.new(bridge.COLL_CONTEXT)
        other = bpy.data.collections.new("Other")
        for collection in (named, other):
            scene.collection.children.link(collection)
        rig = bpy.data.objects.new("UserCameraRig", None)
        shared = bpy.data.objects.new("UserSharedRig", None)
        named.objects.link(rig)
        named.objects.link(shared)
        other.objects.link(shared)

        self.assertIsNone(bridge.context_collection())
        bridge.clear_context()
        self.assertEqual(set(named.objects), {rig, shared})
        path = os.path.join(harness.PIPELINE, "unrelated.blend")
        self.addCleanup(lambda: os.path.exists(path) and os.remove(path))
        self.assertEqual(bpy.ops.wm.save_as_mainfile(filepath=path), {"FINISHED"})
        bpy.ops.wm.open_mainfile(filepath=path, load_ui=False)
        self.assertEqual({obj.name for obj in bpy.data.collections[bridge.COLL_CONTEXT].objects},
                         {"UserCameraRig", "UserSharedRig"})
        self.assertEqual({c.name for c in bpy.data.objects["UserSharedRig"].users_collection},
                         {bridge.COLL_CONTEXT, "Other"})


class EditTest(BridgeCase):
    def start_edit(self, name: str = "Tower") -> None:
        self.open_scene()
        self.assertEqual(bpy.ops.bb.promote_source(name=name), {"FINISHED"})
        self.assertEqual(bpy.ops.bb.edit_source(name=name), {"FINISHED"})

    def test_pending_moves_are_sent_before_leaving_scene(self):
        self.open_scene()
        bpy.ops.bb.promote_source(name="Tower")
        bpy.data.objects["Tower"].location.x += 2
        bpy.ops.bb.edit_source(name="Tower")
        self.assertAlmostEqual(self.entry(self.read_manifest(), "Tower")["xform"][9], -2.0, places=4)

    def test_opens_source_in_edit_mode(self):
        self.start_edit()
        self.assertTrue(bridge._same_file(bpy.data.filepath, os.path.join(harness.ASSETS, "tower.blend")))
        session = bridge.edit_session()
        self.assertIsNotNone(session)
        self.assertIn("tower", bpy.context.scene.collection.children, "the model is in the source's scene")

    def test_context_surrounds_model_in_its_local_space(self):
        self.start_edit()
        context = bpy.data.collections.get(bridge.COLL_CONTEXT)
        self.assertIsNotNone(context)
        names = {o.name for o in context.all_objects}
        for name in ("Building", "Player", "Crate", "Barrel"):
            self.assertIn(name, names)
        # In Godot, Tower stands at (-4, 0, 1), Building at (-10, 0, -10).
        offset = godot_to_blender_point(-10, 0, -10) - godot_to_blender_point(-4, 0, 1)
        self.assertVectorAlmostEqual(bpy.data.objects["Building"].matrix_world.translation, offset)
        building = bpy.data.objects["Building"]
        self.assertTrue(any(c.type == "MESH" for c in building.instance_collection.objects), "context has real geometry")

    def test_context_is_locked(self):
        self.start_edit()
        for obj in bpy.data.collections[bridge.COLL_CONTEXT].all_objects:
            self.assertEqual(tuple(obj.lock_location), (True, True, True), obj.name)

    def test_other_instances_of_same_asset_show_live_edits(self):
        self.start_edit("Crate")
        edited = bpy.data.collections["crate"]
        for name in ("InRotated", "Detached"):
            self.assertIs(bpy.data.objects[name].instance_collection, edited, name)
        self.assertIs(bpy.data.objects["Decoration"].instance_collection, edited, "parts show live edits too")

    def test_editing_a_part_uses_its_path_and_refreshed_world_transform(self):
        scene = self.open_scene()
        house = scene.objects["House"]
        chimney = scene.objects["Chimney"]
        house.location.x += 6
        bpy.context.view_layer.update()
        to_local = chimney.matrix_world.inverted()
        other = to_local @ scene.objects["Tower"].matrix_world.translation
        floor_unit = to_local @ house.matrix_world.translation
        self.assertEqual(bpy.ops.bb.promote_source(name="Chimney"), {"FINISHED"})
        self.assertEqual(bpy.ops.bb.edit_source(name="Chimney"), {"FINISHED"})
        session = bridge.edit_session()
        self.assertEqual(session["bb_id"], "")
        self.assertEqual(session["path"], "House/Chimney")
        self.assertTrue(bpy.data.filepath.endswith("tower.blend"))
        context = bpy.data.collections[bridge.COLL_CONTEXT].objects
        self.assertNotIn("Chimney", context)
        self.assertIn("Keg", context)
        self.assertIs(context["Tower"].instance_collection, bridge.session_collection(session))
        self.assertVectorAlmostEqual(context["Tower"].matrix_world.translation, other)
        self.assertVectorAlmostEqual(context["House"].matrix_world.translation, floor_unit)
        self.assertIsNotNone(context["House"].instance_collection.objects.get("Floor"))

    def test_save_regenerates_glb_and_never_stores_context(self):
        self.start_edit()
        context = bridge.context_collection()
        context.name = "Temporary Surroundings"
        generated = {obj.name for obj in context.all_objects}
        scene = bpy.context.scene
        only_in_context = bpy.data.objects.new("User reference", None)
        shared = bpy.data.objects.new("User shared reference", None)
        context.objects.link(only_in_context)
        context.objects.link(shared)
        scene.collection.objects.link(shared)
        glb = os.path.join(harness.ASSETS, "tower.glb")
        before = os.stat(glb).st_mtime_ns
        time.sleep(0.05)
        bpy.ops.wm.save_mainfile()
        self.assertGreater(os.stat(glb).st_mtime_ns, before, ".glb was not regenerated")
        self.assertIsNotNone(bpy.data.collections.get(bridge.COLL_CONTEXT), "context came back after saving")

        copy = os.path.join(harness.PIPELINE, "saved_copy.blend")
        shutil.copyfile(bpy.data.filepath, copy)
        try:
            with bpy.data.libraries.load(copy) as (data_from, _):
                collections = set(data_from.collections)
                objects = set(data_from.objects)
                meshes = set(data_from.meshes)
        finally:
            os.remove(copy)
        self.assertIn(only_in_context.name, scene.collection.objects)
        self.assertEqual(list(shared.users_collection), [scene.collection])
        self.assertTrue({only_in_context.name, shared.name} <= objects, "user references survive the save")
        self.assertNotIn("Temporary Surroundings", collections)
        self.assertNotIn(bridge.COLL_CONTEXT, collections)
        self.assertFalse({c for c in collections if c.startswith("BB_Unit_")}, "unit geometry wasn't saved")
        self.assertFalse(generated & objects, generated & objects)
        self.assertFalse({m for m in meshes if "crate" in m.lower()}, "previews of other models were saved")

    def test_return_to_scene(self):
        self.start_edit()
        self.assertEqual(bpy.ops.bb.return_to_scene(), {"FINISHED"})
        self.assertEqual(bpy.data.filepath, "")
        self.assertIsNone(bridge.edit_session())
        tower = bpy.data.objects["Tower"]
        self.assertEqual(tower.get(bridge.P_TIER), "library", "after returning the scene sees the new source")

        # Returning ends the scene context; the source stays linked by the file itself.
        source = os.path.join(harness.ASSETS, "tower.blend")
        bpy.ops.wm.open_mainfile(filepath=source, load_ui=False)
        self.assertIsNone(bridge.edit_session())
        self.assertTrue(bridge._same_file(bridge.file_root(), harness.PROJECT))
        self.assertFalse(os.path.exists(bridge._sessions_path()), "nothing about the file is kept on this machine")
        self.assertIsNone(bpy.data.collections.get(bridge.COLL_CONTEXT))
        self.assertFalse(bpy.ops.bb.return_to_scene.poll())
        glb = os.path.join(harness.ASSETS, "tower.glb")
        before = os.stat(glb).st_mtime_ns
        time.sleep(0.05)
        bpy.ops.wm.save_mainfile()
        self.assertGreater(os.stat(glb).st_mtime_ns, before, "reopening keeps export on save")

    def test_edit_requires_source(self):
        self.open_scene()
        with self.assertRaisesRegex(RuntimeError, "has no source"):
            bpy.ops.bb.edit_source(name="Tower")
        self.assertEqual(bpy.data.filepath, "", "the scene stayed open")

    def test_exporter_points_to_asset(self):
        self.start_edit()
        exporters = bpy.data.collections["tower"].exporters
        self.assertEqual(len(exporters), 1)
        self.assertTrue(bridge._same_file(bpy.path.abspath(exporters[0].export_properties.filepath),
                                          os.path.join(harness.ASSETS, "tower.glb")))

    def test_new_source_applies_modifiers_by_default(self):
        self.start_edit()
        props = bridge.gltf_exporter(bpy.data.collections["tower"]).export_properties
        self.assertTrue(props.export_apply)
        self.assertEqual(props.export_format, "GLB")

    def test_apply_modifiers_toggle_changes_exported_geometry(self):
        self.start_edit()
        collection = bpy.data.collections["tower"]
        mesh = next(o for o in collection.all_objects if o.type == "MESH")
        array = mesh.modifiers.new("Array", "ARRAY")
        array.count = 3
        props = bridge.gltf_exporter(collection).export_properties
        glb = os.path.join(harness.ASSETS, "tower.glb")

        props.export_apply = False
        bpy.ops.wm.save_mainfile()
        plain = glb_vertex_count(glb)
        props.export_apply = True
        bpy.ops.wm.save_mainfile()
        self.assertGreater(glb_vertex_count(glb), plain, "the array from the modifier is missing in the .glb")

    def test_exporter_path_follows_the_project_on_this_disk(self):
        self.start_edit()
        collection = bpy.data.collections["tower"]
        self.assertEqual(collection[bridge.C_ASSET], "res://fixtures/assets/tower.glb", "shared path in the .blend")
        # The same .blend saved on a disk where the project is elsewhere.
        bridge.gltf_exporter(collection).filepath = "/somewhere/else/fixtures/assets/tower.glb"
        bridge.localize_export_paths(harness.PROJECT)
        self.assertTrue(bridge._same_file(bpy.path.abspath(bridge.gltf_exporter(collection).filepath),
                                          os.path.join(harness.ASSETS, "tower.glb")))
        self.assertTrue(bridge.gltf_exporter(collection).filepath.startswith("//"),
                        "relative to the .blend, no path from this disk in the shared file")

    def test_changed_exporter_path_is_shared_on_save(self):
        self.start_edit()
        collection = bpy.data.collections["tower"]
        moved = os.path.join(harness.ASSETS, "tower_moved.glb")
        self.addCleanup(lambda: os.path.exists(moved) and os.remove(moved))
        bridge.gltf_exporter(collection).filepath = moved
        bpy.ops.wm.save_mainfile()
        self.assertTrue(os.path.isfile(moved), "exported where the exporter points")
        self.assertEqual(collection[bridge.C_ASSET], "res://fixtures/assets/tower_moved.glb")

    def test_auto_save_switch_off_stops_export(self):
        self.start_edit()
        glb = os.path.join(harness.ASSETS, "tower.glb")
        self.assertEqual(bpy.ops.bb.auto_export(enable=False), {"FINISHED"})
        before = os.stat(glb).st_mtime_ns
        time.sleep(0.05)
        bpy.ops.wm.save_mainfile()
        self.assertEqual(os.stat(glb).st_mtime_ns, before, "switched off: saving doesn't export")
        bpy.ops.wm.open_mainfile(filepath=bpy.data.filepath)
        self.assertFalse(bridge.auto_export(), "the switch is saved in the .blend")
        self.assertEqual(bpy.ops.bb.auto_export(enable=True), {"FINISHED"})
        bpy.ops.wm.save_mainfile()
        self.assertGreater(os.stat(glb).st_mtime_ns, before)

    def test_view_moves_into_the_model_space_with_the_surroundings(self):
        from mathutils import Euler, Matrix, Vector
        model = Matrix.LocRotScale(Vector((5, -3, 2)), Euler((0.3, -0.2, 1.1)), Vector((2, 2, 2)))
        view = Matrix.LocRotScale(Vector((1, 4, -20)), Euler((1.0, 0.1, -0.6)), None)
        local_view, distance = bridge.model_view(view, 12.0, model)
        self.assertAlmostEqual(distance, 6.0, places=5, msg="the surroundings shrink by the model's scale")
        for point in (Vector((0, 0, 0)), Vector((-10, 7, 3)), model.translation):
            # build_context places surroundings with the inverse of the model's world matrix.
            in_scene = view @ point
            in_source = local_view @ (model.inverted() @ point)
            self.assertVectorAlmostEqual(in_source, in_scene / 2.0)


def glb_vertex_count(path: str) -> int:
    with open(path, "rb") as handle:
        handle.seek(12)
        length, _ = struct.unpack("<II", handle.read(8))
        gltf = json.loads(handle.read(length))
    return sum(
        gltf["accessors"][primitive["attributes"]["POSITION"]]["count"]
        for mesh in gltf["meshes"] for primitive in mesh["primitives"]
    )


class PersonalSourceEditTest(BridgeCase):
    """Editing a model whose source is outside the project."""

    def test_edit_personal_source(self):
        from test_build import write_source
        outside = os.path.join(os.path.dirname(harness.PROJECT), "outside_sources", "tower_master.blend")
        os.makedirs(os.path.dirname(outside), exist_ok=True)
        write_source(os.path.relpath(outside, harness.ASSETS), "tower")
        self.addCleanup(lambda: os.path.exists(outside) and os.remove(outside))
        scene = self.open_scene()
        bridge.choose_source(scene, "res://fixtures/assets/tower.glb", outside)

        self.assertTrue(bridge._sessions_path().startswith(os.path.dirname(harness.PROJECT)),
                        "the edit sessions are in the tests' isolated config, not the user's")
        self.assertEqual(bpy.ops.bb.edit_source(name="Tower"), {"FINISHED"})
        self.assertTrue(bridge._same_file(bpy.data.filepath, outside))
        self.assertIsNotNone(bridge.edit_session(), "the edit is found outside the project too")
        self.assertIsNotNone(bpy.data.collections.get(bridge.COLL_CONTEXT))

        glb = os.path.join(harness.ASSETS, "tower.glb")
        before = os.stat(glb).st_mtime_ns
        time.sleep(0.05)
        bpy.ops.wm.save_mainfile()
        self.assertGreater(os.stat(glb).st_mtime_ns, before, "saving regenerates the .glb in the project")

        self.assertEqual(bpy.ops.bb.return_to_scene(), {"FINISHED"})
        self.assertIsNone(bridge.edit_session())
        self.assertEqual(bpy.data.objects["Tower"].get(bridge.P_SRC_BLEND), outside)


class SourceFromGodotTest(BridgeCase):
    """"Open source in Blender" from Godot's FileSystem: the model's .blend without a scene."""

    def open_from_godot(self) -> str:
        from test_build import write_source
        source = write_source("crate.blend", "crate")
        # The Python exactly as Godot passes it to Blender (tests/tools/export_manifests.gd).
        with open(os.path.join(harness.PIPELINE, "source_expr.py"), encoding="utf-8") as handle:
            exec(handle.read(), {})
        return source

    def test_saving_regenerates_asset(self):
        source = self.open_from_godot()
        self.assertTrue(bridge._same_file(bpy.data.filepath, source))
        self.assertIsNone(bridge.edit_session(), "no scene to return to")
        self.assertFalse(os.path.exists(bridge._sessions_path()), "the open request was taken")
        self.assertTrue(bridge._same_file(bridge.file_root(), harness.PROJECT))
        self.assertIsNone(bpy.data.collections.get(bridge.COLL_CONTEXT), "no scene around")
        self.assertFalse(bpy.ops.bb.return_to_scene.poll(), "there is no scene to return to")
        self.assertEqual(bpy.context.view_layer.active_layer_collection.collection.name, "crate")
        collection = bpy.data.collections["crate"]
        self.assertEqual(collection[bridge.C_ASSET], "res://fixtures/assets/crate.glb", "found by name, exporter added")
        self.assertTrue(bridge.gltf_exporter(collection).export_properties.export_apply,
                        "the exporter Blenderang adds applies modifiers")

        glb = os.path.join(harness.ASSETS, "crate.glb")
        before = os.stat(glb).st_mtime_ns
        time.sleep(0.05)
        bpy.ops.wm.save_mainfile()
        self.assertGreater(os.stat(glb).st_mtime_ns, before, "saving regenerates the .glb in the project")

    def test_scene_edit_elsewhere_keeps_its_session(self):
        """Two Blender windows: one edits Tower from the scene, the other opens Crate from Godot."""
        self.open_scene()
        bpy.ops.bb.promote_source(name="Tower")
        bpy.ops.bb.edit_source(name="Tower")
        tower = bpy.data.filepath
        self.open_from_godot()
        bpy.ops.wm.open_mainfile(filepath=tower)
        session = bridge.edit_session()
        self.assertIsNotNone(session, "Tower's edit survived")
        self.assertEqual(session["scene"], "res://fixtures/scenes/basic.tscn")


class SeveralModelsTest(BridgeCase):
    """One .blend with several collections, each exporting its own asset."""

    CRATE = "res://fixtures/assets/crate.glb"
    TOWER = "res://fixtures/assets/tower.glb"

    def write_props(self) -> str:
        """Box → crate.glb, Spire → tower.glb (an Array modifier on it), Cutters: a
        helper collection without an exporter."""
        path = os.path.join(harness.ASSETS, "props.blend")
        collections = set()
        for name, asset in (("Box", "crate.glb"), ("Spire", "tower.glb"), ("Cutters", "")):
            mesh = bpy.data.meshes.new(name)
            mesh.from_pydata([(0, 0, 0), (1, 0, 0), (0, 1, 0)], [], [(0, 1, 2)])
            collection = bpy.data.collections.new(name)
            body = bpy.data.objects.new(name + "_body", mesh)
            collection.objects.link(body)
            if name == "Spire":
                body.modifiers.new("Array", "ARRAY").count = 3
            if asset:
                bridge.set_export_target(collection, os.path.join(harness.ASSETS, asset), harness.PROJECT)
            collections.add(collection)
        bpy.data.libraries.write(path, collections, fake_user=True)
        for collection in collections:
            bpy.data.collections.remove(collection)
        return path

    def open_props(self) -> str:
        """The scene with crate and tower both linked from props.blend."""
        scene = self.open_scene()
        source = self.write_props()
        bridge.choose_source(scene, self.CRATE, source)
        bridge.choose_source(scene, self.TOWER, source)
        return source

    def glbs(self) -> list[str]:
        return [os.path.join(harness.ASSETS, name) for name in ("crate.glb", "tower.glb")]

    def test_each_asset_links_its_collection_and_save_exports_all(self):
        self.open_props()
        self.assertEqual(bpy.data.objects["Crate"].instance_collection.name, "Box")
        self.assertEqual(bpy.data.objects["Tower"].instance_collection.name, "Spire")

        self.assertEqual(bpy.ops.bb.edit_source(name="Crate"), {"FINISHED"})
        self.assertEqual(bpy.context.view_layer.active_layer_collection.collection.name, "Box")
        self.assertEqual(sorted(c.name for c in bridge.model_collections()), ["Box", "Spire"],
                         "a collection without an exporter is a helper, not a model")
        before = [os.stat(glb).st_mtime_ns for glb in self.glbs()]
        time.sleep(0.05)
        bpy.ops.wm.save_mainfile()
        for glb, stamp in zip(self.glbs(), before):
            self.assertGreater(os.stat(glb).st_mtime_ns, stamp, glb)

    def test_each_glb_holds_only_its_own_collection(self):
        self.open_props()
        bpy.ops.bb.edit_source(name="Crate")
        self.assertNotIn("Spire", bpy.context.scene.collection.children, "the other model isn't in the scene")
        bpy.ops.wm.save_mainfile()
        crate, tower = (glb_json(glb) for glb in self.glbs())
        self.assertEqual([n["name"] for n in crate["nodes"]], ["Box_body"])
        self.assertEqual([n["name"] for n in tower.get("nodes", [])], ["Spire_body"],
                         "no other model, helper or scene context in the .glb")
        self.assertEqual(glb_vertex_count(self.glbs()[1]), 9, "the Array modifier is applied outside the scene too")

    def test_excluded_model_exports_whole(self):
        self.open_props()
        bpy.ops.bb.edit_source(name="Tower")
        view_layer = bpy.context.view_layer
        view_layer.active_layer_collection = view_layer.layer_collection
        next(lc for lc in view_layer.layer_collection.children if lc.collection.name == "Spire").exclude = True
        bpy.ops.wm.save_mainfile()
        self.assertEqual([n["name"] for n in glb_json(self.glbs()[1]).get("nodes", [])], ["Spire_body"])
        self.assertEqual(glb_vertex_count(self.glbs()[1]), 9)

    def test_both_sources_point_godot_at_the_shared_file(self):
        self.open_props()
        for asset in (self.CRATE, self.TOWER):
            self.assertEqual(bridge.source_of({"src": asset}, harness.PROJECT), "fixtures/assets/props.blend", asset)

    def test_auto_save_off_skips_all_and_export_now_exports_all(self):
        self.open_props()
        bpy.ops.bb.edit_source(name="Crate")
        self.assertEqual(bpy.ops.bb.auto_export(enable=False), {"FINISHED"})
        before = [os.stat(glb).st_mtime_ns for glb in self.glbs()]
        time.sleep(0.05)
        bpy.ops.wm.save_mainfile()
        self.assertEqual([os.stat(glb).st_mtime_ns for glb in self.glbs()], before, "no model exports on save")
        self.assertEqual(bpy.ops.bb.export_now(), {"FINISHED"})
        for glb, stamp in zip(self.glbs(), before):
            self.assertGreater(os.stat(glb).st_mtime_ns, stamp, glb)

    def test_return_relinks_both_models_from_one_library(self):
        self.open_props()
        bpy.ops.bb.edit_source(name="Crate")
        bpy.ops.wm.save_mainfile()
        self.assertEqual(bpy.ops.bb.return_to_scene(), {"FINISHED"})
        crate, tower = bpy.data.objects["Crate"].instance_collection, bpy.data.objects["Tower"].instance_collection
        self.assertEqual((crate.name, tower.name), ("Box", "Spire"))
        self.assertIs(crate.library, tower.library)
        self.assertEqual(len(bpy.data.libraries), 1, "props.blend is linked once")

    def test_second_exporter_on_a_collection_exports_another_format(self):
        self.open_props()
        bpy.ops.bb.edit_source(name="Crate")
        box = bpy.data.collections["Box"]
        with bpy.context.temp_override(collection=box):
            bpy.ops.collection.exporter_add(name="IO_FH_fbx")
        fbx = os.path.join(harness.ASSETS, "crate_extra.fbx")
        self.addCleanup(lambda: os.path.exists(fbx) and os.remove(fbx))
        box.exporters[-1].filepath = fbx
        before = os.stat(self.glbs()[0]).st_mtime_ns
        time.sleep(0.05)
        bpy.ops.wm.save_mainfile()
        self.assertTrue(os.path.isfile(fbx), "the second exporter ran")
        self.assertGreater(os.stat(self.glbs()[0]).st_mtime_ns, before, "the glTF one too")
        self.assertEqual(box[bridge.C_ASSET], self.CRATE, "the asset is the glTF exporter's file")

    def test_exporter_added_in_blender_applies_modifiers_unless_switched_off(self):
        self.open_props()
        bpy.ops.bb.edit_source(name="Crate")
        mesh = bpy.data.meshes.new("Rail")
        mesh.from_pydata([(0, 0, 0), (1, 0, 0), (0, 1, 0)], [], [(0, 1, 2)])
        body = bpy.data.objects.new("Rail_body", mesh)
        body.modifiers.new("Array", "ARRAY").count = 3
        rail = bpy.data.collections.new("Rail")
        rail.objects.link(body)
        bpy.context.scene.collection.children.link(rail)
        # Blender's own Collection Exporters ▸ Add, not Blenderang's.
        with bpy.context.temp_override(collection=rail):
            bpy.ops.collection.exporter_add(name="IO_FH_gltf2")
        glb = os.path.join(harness.ASSETS, "rail.glb")
        self.addCleanup(lambda: os.path.exists(glb) and os.remove(glb))
        rail.exporters[0].filepath = glb
        box = bridge.gltf_exporter(bpy.data.collections["Box"]).export_properties
        box.export_apply = False   # switched off by hand, e.g. for shape keys
        bpy.ops.wm.save_mainfile()
        self.assertTrue(bridge.gltf_exporter(rail).export_properties.export_apply)
        self.assertEqual(glb_vertex_count(glb), 9, "the Array modifier is applied")
        self.assertFalse(box.export_apply, "a choice made by hand stays")
        bpy.ops.wm.open_mainfile(filepath=bpy.data.filepath)
        self.assertFalse(bridge.gltf_exporter(bpy.data.collections["Box"]).export_properties.export_apply,
                         "and survives reopening")


def glb_json(path: str) -> dict:
    with open(path, "rb") as handle:
        handle.seek(12)
        length, _ = struct.unpack("<II", handle.read(8))
        return json.loads(handle.read(length))


class AutoSaveToGodotTest(BridgeCase):
    """A .blend nobody opened from Godot, exported into the project on save."""

    def setUp(self) -> None:
        super().setUp()
        self.folder = os.path.join(os.path.dirname(harness.PROJECT), "models_library")
        os.makedirs(os.path.join(self.folder, "props"), exist_ok=True)
        self.addCleanup(shutil.rmtree, self.folder, True)
        self.glb = os.path.join(harness.ASSETS, "lamp.glb")
        self.addCleanup(lambda: os.path.exists(self.glb) and os.remove(self.glb))

    def new_lamp(self, name: str = "lamp") -> tuple[str, str]:
        """A fresh .blend with a cube in the models folder; returns (path, Godot project)."""
        scene = self.open_scene()   # opening from Godot makes the project known
        bridge.set_models_folder(scene, self.folder)
        bpy.ops.wm.read_homefile(use_empty=True)
        bpy.ops.mesh.primitive_cube_add()
        path = os.path.join(self.folder, "props", name + ".blend")
        bpy.ops.wm.save_as_mainfile(filepath=path)
        return path, bridge.project_for(path)[0]

    def test_new_file_exports_once_switched_on(self):
        path, root = self.new_lamp()
        self.assertTrue(bridge._same_file(root, harness.PROJECT))
        self.assertEqual(bridge.project_for(path)[1], "res://assets/props/lamp.glb",
                         "project + assets/ + path in the models folder")
        self.assertFalse(os.path.exists(self.glb), "nothing is exported until switched on")
        self.assertEqual(bridge.file_root(), "")

        result = bpy.ops.bb.link_to_godot(auto=True, project=root, target="res://fixtures/assets/lamp.glb")
        self.assertEqual(result, {"FINISHED"})
        collection = bpy.data.collections["lamp"]
        self.assertIn("Cube", collection.objects, "the scene's objects went into a collection named after the file")
        self.assertTrue(bridge.gltf_exporter(collection).export_properties.export_apply)
        self.assertEqual(bridge.godot_status(root, "res://fixtures/assets/lamp.glb"),
                         ("new in Godot, linked to this file", False), "Godot finds lamp.blend by name")
        bpy.ops.wm.save_mainfile()
        self.assertTrue(os.path.isfile(self.glb))
        self.assertEqual(collection[bridge.C_ASSET], "res://fixtures/assets/lamp.glb")
        self.assertFalse(bridge.godot_status(root, "res://fixtures/assets/lamp.glb")[1])

        bpy.ops.wm.open_mainfile(filepath=path)
        self.assertTrue(bridge.auto_export(), "reopening keeps exporting")
        self.assertFalse(os.path.exists(bridge._sessions_path()), "the link is in the file, not on this machine")
        self.assertEqual(bpy.data.collections["lamp"][bridge.C_PROJECT], "BlenderangTests")

    def test_link_without_auto_exports_only_on_demand(self):
        _, root = self.new_lamp()
        result = bpy.ops.bb.link_to_godot(auto=False, project=root, target="res://fixtures/assets/lamp.glb")
        self.assertEqual(result, {"FINISHED"})
        bpy.ops.wm.save_mainfile()
        self.assertFalse(os.path.exists(self.glb), "linked without auto save: saving doesn't export")
        self.assertEqual(bpy.ops.bb.export_now(), {"FINISHED"})
        self.assertTrue(os.path.isfile(self.glb))

    def test_suggested_path_follows_the_models_folder_or_guesses(self):
        path, root = self.new_lamp()
        self.assertEqual(bridge.suggested_asset(root, path), ("res://assets/props/lamp.glb", True))
        self.assertEqual(bridge.suggested_asset(root, path, ""), ("res://assets/lamp.glb", False),
                         "outside the models folder: the mirrored folder + the file's name")

    def test_link_sets_the_models_folder(self):
        _, root = self.new_lamp()
        bridge.store_models_folder(root, "")
        result = bpy.ops.bb.link_to_godot(auto=True, project=root, models=self.folder,
                                          target=os.path.join(harness.ASSETS, "lamp.glb"))
        self.assertEqual(result, {"FINISHED"})
        self.assertTrue(bridge._same_file(bridge.models_folder(root), self.folder),
                        "saved for this project, Godot reads it too")

    def test_replaced_file_without_exporter_is_unlinked(self):
        path, root = self.new_lamp()
        pristine = path + ".orig"
        shutil.copyfile(path, pristine)
        bpy.ops.bb.link_to_godot(auto=True, project=root, target="res://fixtures/assets/lamp.glb")
        bpy.ops.wm.save_mainfile()

        os.replace(pristine, path)   # a teammate's version from before it was linked
        bpy.ops.wm.open_mainfile(filepath=path)
        self.assertEqual(bridge.file_root(), "", "nothing on this machine claims the file is linked")
        result = bpy.ops.bb.link_to_godot(auto=True, project=root, target="res://fixtures/assets/lamp.glb")
        self.assertEqual(result, {"FINISHED"})
        self.assertEqual(len(bridge.linked_models()), 1, "linking again sets up the exporter")

    def test_renamed_file_stays_linked(self):
        path, root = self.new_lamp()
        bpy.ops.bb.link_to_godot(auto=True, project=root, target="res://fixtures/assets/lamp.glb")
        bpy.ops.wm.save_mainfile()
        renamed = os.path.join(self.folder, "props", "lamp_old.blend")
        bpy.ops.wm.read_homefile(use_empty=True)
        os.rename(path, renamed)   # in the file manager or with git mv
        before = os.stat(self.glb).st_mtime_ns
        time.sleep(0.05)

        bpy.ops.wm.open_mainfile(filepath=renamed)
        self.assertTrue(bridge._same_file(bridge.file_root(), harness.PROJECT))
        bpy.ops.wm.save_mainfile()
        self.assertGreater(os.stat(self.glb).st_mtime_ns, before, "exports to the same asset")
        with open(self.glb + ".bbsrc", encoding="utf-8") as handle:
            self.assertEqual(handle.read(), "models://props/lamp_old.blend",
                             "Godot no longer finds lamp.blend by name, so the export points it here")
        self.assertEqual(bridge.godot_status(root, "res://fixtures/assets/lamp.glb"),
                         ("in Godot, linked to this file; export overwrites it", False))

    def test_second_model_gets_its_own_path_and_link(self):
        _, root = self.new_lamp()
        bpy.ops.bb.link_to_godot(auto=True, project=root, target="res://fixtures/assets/lamp.glb")
        lamp = bpy.data.collections["lamp"]
        shade = lamp.copy()   # Duplicate Collection: Blender clears the exporter's path, not ours
        bpy.context.scene.collection.children.link(shade)
        self.assertEqual(bridge.gltf_exporter(shade).filepath, "", "the copy exports nowhere yet")
        self.assertEqual(bridge.linked_models(), [lamp], "nor does it take over lamp.glb")

        glb = os.path.join(harness.ASSETS, "shade.glb")
        self.addCleanup(lambda: os.path.exists(glb) and os.remove(glb))
        self.assertEqual(bpy.ops.bb.set_export_path(name=shade.name, filepath=glb), {"FINISHED"})
        self.assertEqual(shade[bridge.C_ASSET], "res://fixtures/assets/shade.glb")
        self.assertEqual(bridge.godot_status(root, "res://fixtures/assets/shade.glb"),
                         ("new in Godot; export links this file as its source", False))

        self.assertEqual(bpy.ops.bb.export_now(), {"FINISHED"})
        self.assertTrue(os.path.isfile(glb) and os.path.isfile(self.glb), "each collection its own file")
        self.assertEqual(lamp[bridge.C_ASSET], "res://fixtures/assets/lamp.glb", "the original keeps its path")
        with open(glb + ".bbsrc", encoding="utf-8") as handle:
            self.assertEqual(handle.read(), "models://props/lamp.blend")
        self.assertFalse(os.path.exists(self.glb + ".bbsrc"), "lamp.blend is found by name")
        self.assertEqual(bridge.godot_status(root, "res://fixtures/assets/shade.glb"),
                         ("in Godot, linked to this file; export overwrites it", False))

    def test_copied_collection_without_a_path_drops_the_shared_one(self):
        _, root = self.new_lamp()
        bpy.ops.bb.link_to_godot(auto=True, project=root, target="res://fixtures/assets/lamp.glb")
        copy = bpy.data.collections["lamp"].copy()
        bpy.context.scene.collection.children.link(copy)
        bpy.ops.wm.save_mainfile()
        self.assertNotIn(bridge.C_ASSET, copy, "otherwise Export now would fill in lamp.glb")
        self.assertEqual(bridge.gltf_exporter(copy).filepath, "")

    def test_excluded_collection_shows_its_export_settings(self):
        import blenderang
        _, root = self.new_lamp()
        bpy.ops.bb.link_to_godot(auto=True, project=root, target="res://fixtures/assets/lamp.glb")
        view_layer = bpy.context.view_layer
        layer = next(lc for lc in view_layer.layer_collection.children if lc.collection.name == "lamp")
        layer.exclude = True
        view_layer.active_layer_collection = view_layer.layer_collection
        self.assertEqual(bpy.ops.bb.show_model(name="lamp"), {"FINISHED"})
        self.assertEqual(view_layer.active_layer_collection, view_layer.layer_collection,
                         "Blender doesn't make an excluded collection active")
        self.assertEqual(blenderang._shown_collection(bpy.context).name, "lamp")
        other = bpy.data.collections.new("other")
        bpy.context.scene.collection.children.link(other)
        blenderang.bridge.activate_collection(view_layer, other)
        self.assertEqual(blenderang._shown_collection(bpy.context), other, "the active collection takes over")

    def test_asset_moved_in_godot_is_followed(self):
        path, root = self.new_lamp()
        bpy.ops.bb.link_to_godot(auto=True, project=root, target="res://fixtures/assets/lamp.glb")
        bpy.ops.wm.save_mainfile()
        imported = self.glb + ".import"
        self.addCleanup(lambda: os.path.exists(imported) and os.remove(imported))
        with open(imported, "w", encoding="utf-8") as handle:   # what Godot writes when it imports
            handle.write('[remap]\n\nimporter="scene"\nuid="uid://lamptest"\n')
        bpy.ops.wm.save_mainfile()
        collection = bpy.data.collections["lamp"]
        self.assertEqual(collection[bridge.C_UID], "uid://lamptest", "the uid is kept in the .blend")

        # Godot's FileSystem dock moves the file and its .import; the uid stays.
        folder = os.path.join(harness.ASSETS, "furniture")
        os.makedirs(folder)
        self.addCleanup(shutil.rmtree, folder, True)
        moved = os.path.join(folder, "standing_lamp.glb")
        os.replace(self.glb, moved)
        os.replace(imported, moved + ".import")
        before = os.stat(moved).st_mtime_ns
        time.sleep(0.05)

        bpy.ops.wm.save_mainfile()
        self.assertFalse(os.path.exists(self.glb), "not recreated at the old path")
        self.assertGreater(os.stat(moved).st_mtime_ns, before, "exported to the new one")
        self.assertEqual(collection[bridge.C_ASSET], "res://fixtures/assets/furniture/standing_lamp.glb")
        self.assertEqual(collection[bridge.C_UID], "uid://lamptest")
        self.assertEqual(bridge.godot_status(root, "res://fixtures/assets/furniture/standing_lamp.glb"),
                         ("in Godot, linked to this file; export overwrites it", False))

        bpy.ops.wm.open_mainfile(filepath=path)
        self.assertEqual(bpy.data.collections["lamp"][bridge.C_ASSET],
                         "res://fixtures/assets/furniture/standing_lamp.glb", "saved in the .blend")

    def test_new_path_drops_the_old_uid(self):
        _, root = self.new_lamp()
        bpy.ops.bb.link_to_godot(auto=True, project=root, target="res://fixtures/assets/lamp.glb")
        collection = bpy.data.collections["lamp"]
        collection[bridge.C_UID] = "uid://lamptest"
        bridge.set_export_target(collection, os.path.join(harness.ASSETS, "shade.glb"), root)
        self.assertNotIn(bridge.C_UID, collection, "it belonged to lamp.glb")

    def test_existing_asset_without_source_is_linked_by_export(self):
        _, root = self.new_lamp("desk")
        with open(self.glb, "wb"):   # in Godot already, nobody's source
            pass
        self.addCleanup(lambda: os.path.exists(self.glb + ".bbsrc") and os.remove(self.glb + ".bbsrc"))
        bpy.ops.bb.link_to_godot(auto=True, project=root, target="res://fixtures/assets/lamp.glb")
        self.assertEqual(bridge.godot_status(root, "res://fixtures/assets/lamp.glb"),
                         ("in Godot without a source; export overwrites it and links this file", False))
        bpy.ops.wm.save_mainfile()
        self.assertEqual(bridge.godot_status(root, "res://fixtures/assets/lamp.glb"),
                         ("in Godot, linked to this file; export overwrites it", False))

    def test_save_as_outside_finds_the_project_by_name(self):
        _, root = self.new_lamp()
        other = os.path.join(os.path.dirname(harness.PROJECT), "other_project")
        os.makedirs(other, exist_ok=True)
        self.addCleanup(shutil.rmtree, other, True)
        with open(os.path.join(other, "project.godot"), "w", encoding="utf-8") as handle:
            handle.write('[application]\n\nconfig/name="Other"\n')
        bridge.remember_project(other)
        bpy.ops.bb.link_to_godot(auto=True, project=root, target="res://fixtures/assets/lamp.glb")

        outside = os.path.join(os.path.dirname(harness.PROJECT), "outside_sources", "lamp.blend")
        os.makedirs(os.path.dirname(outside), exist_ok=True)
        self.addCleanup(shutil.rmtree, os.path.dirname(outside), True)
        bpy.ops.wm.save_as_mainfile(filepath=outside)
        self.assertTrue(os.path.isfile(self.glb), "the exporter path follows the file to its new folder")
        os.remove(self.glb)

        bpy.ops.wm.open_mainfile(filepath=outside)
        self.assertTrue(bridge._same_file(bridge.file_root(), harness.PROJECT),
                        "outside the project and the models folder, the project is found by name")
        bpy.ops.wm.save_mainfile()
        self.assertTrue(os.path.isfile(self.glb))
