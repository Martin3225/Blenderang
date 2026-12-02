"""Cutscene authoring, disposable level context, and the real glTF collection exporter."""

import json
import math
import os
from pathlib import Path
import struct
import tempfile

import bpy

import blenderang
from blenderang import bridge, cutscene
import harness
from harness import BridgeCase


def _read_glb(path):
    with open(path, "rb") as handle:
        assert handle.read(4) == b"glTF"
        handle.read(8)  # version and total length
        length, chunk_type = struct.unpack("<I4s", handle.read(8))
        assert chunk_type == b"JSON"
        document = json.loads(handle.read(length))
        header = handle.read(8)
        if not header:
            return document, b""
        length, chunk_type = struct.unpack("<I4s", header)
        assert chunk_type == b"BIN\0"
        return document, handle.read(length)


def _samples(document, binary, index, width=1):
    accessor = document["accessors"][index]
    assert accessor["componentType"] == 5126  # FLOAT
    view = document["bufferViews"][accessor["bufferView"]]
    offset = view.get("byteOffset", 0) + accessor.get("byteOffset", 0)
    return list(struct.iter_unpack("<" + "f" * width, binary[offset:offset + accessor["count"] * 4 * width]))


class CutsceneTest(BridgeCase):
    def setUp(self):
        super().setUp()
        self.folder = self.enterContext(tempfile.TemporaryDirectory(dir=harness.PROJECT))
        self.filepath = os.path.join(self.folder, "intro.blend")
        self.glb = os.path.join(self.folder, "intro.glb")
        self.asset = bridge.res_path(harness.PROJECT, self.glb)
        manifest = self.read_manifest()
        camera = self.entry(manifest, "Camera")
        camera["camera"] = {"fov": 63.0, "near": 0.15, "far": 275.0}
        self.level = manifest["scene"]
        self.write_manifest(manifest)

    def create_cutscene(self):
        self.open_scene()
        self.assertEqual(bpy.ops.bb.new_cutscene(name="intro", filepath=self.filepath, asset=self.asset), {"FINISHED"})
        return cutscene.collection_for(bpy.context.scene)

    def test_new_cutscene_refuses_unrelated_animation_without_leaving_the_level(self):
        scene = self.open_scene()
        animation = Path(self.glb).with_suffix(".tres")
        content = b'[gd_resource type="Animation" format=3]\n\n[resource]\nlength = 3.0\n'
        for extra in (b"", b'metadata/bb_cutscene_source = "res://other.glb"\n'):
            animation.write_bytes(content + extra)
            with self.assertRaisesRegex(RuntimeError, "not a Blenderang cutscene"):
                bpy.ops.bb.new_cutscene(name="intro", filepath=self.filepath, asset=self.asset)
            self.assertEqual(bpy.context.scene, scene)
            self.assertFalse(os.path.exists(self.filepath))
            self.assertFalse(os.path.exists(self.glb))
            self.assertEqual(animation.read_bytes(), content + extra)

        # The animation may survive deletion of its GLB and remain eligible.
        owned = content + ("metadata/bb_cutscene_source = %s\n" % json.dumps(self.asset)).encode()
        animation.write_bytes(owned)
        self.assertEqual(bpy.ops.bb.new_cutscene(name="intro", filepath=self.filepath, asset=self.asset), {"FINISHED"})
        self.assertEqual(animation.read_bytes(), owned)

    def animate(self, path):
        bpy.context.view_layer.objects.active = cutscene.context_nodes()[path]
        self.assertEqual(bpy.ops.bb.animate(), {"FINISHED"})
        return bpy.context.active_object

    def test_new_file_has_one_export_collection_and_expected_settings(self):
        collection = self.create_cutscene()
        scene = bpy.context.scene
        self.assertEqual(bpy.data.filepath, self.filepath)
        self.assertFalse(scene.get(bridge.S_SCENE))
        self.assertEqual((scene.render.fps, scene.frame_start, scene.frame_end), (24, 1, 120))
        self.assertEqual(bridge.model_collections(), [collection])
        self.assertEqual(collection[bridge.C_CUTSCENE], self.level)
        self.assertEqual(collection[bridge.C_ASSET], self.asset)
        self.assertTrue(scene.get(bridge.C_AUTO, True))
        self.assertEqual(list(collection.all_objects), [])
        exporter = bridge.gltf_exporter(collection)
        self.assertEqual(exporter.filepath, "//intro.glb")
        props = exporter.export_properties
        self.assertTrue(props.export_extras and props.export_cameras and props.export_force_sampling
                        and props.export_pointer_animation and props.export_yup and props.export_animations)
        self.assertEqual((props.export_animation_mode, props.export_frame_step), ("SCENE", 1))
        self.assertFalse(props.export_anim_slide_to_zero or props.export_optimize_animation_size
                         or props.export_anim_scene_split_object)

    def test_cutscene_defaults_use_the_team_models_folder(self):
        folder = self.enterContext(tempfile.TemporaryDirectory(dir=os.path.dirname(harness.PROJECT)))
        bridge.store_models_folder(harness.PROJECT, folder)
        scene = self.open_scene()
        name = scene.name + "_cutscene"
        self.addCleanup(self._remove_default_export, name)
        self.assertEqual(bpy.ops.bb.new_cutscene(), {"FINISHED"})
        collection = cutscene.collection_for(bpy.context.scene)
        self.assertEqual(bpy.data.filepath, os.path.join(folder, "cutscenes", name + ".blend"))
        self.assertEqual(collection[bridge.C_ASSET], "res://cutscenes/" + name + ".glb")
        self.assertEqual(bridge.file_root(), harness.PROJECT)
        self.assertIn("Camera", cutscene.context_nodes())

    def _remove_default_export(self, name):
        path = os.path.join(harness.PROJECT, "cutscenes", name + ".glb")
        if os.path.isfile(path):
            os.remove(path)

    def test_context_contains_models_units_parts_and_real_geometry_but_is_never_saved(self):
        collection = self.create_cutscene()
        context = bridge.context_collection()
        context.name = "Renamed preview"
        context_name = context.name
        objects = cutscene.context_nodes()
        crate = objects[self.entry(self.read_manifest(), "Crate")["path"]]
        house = objects["House"]
        part = next(obj for path, obj in objects.items() if path.endswith("/Keg"))
        self.assertIsNotNone(crate.instance_collection)
        self.assertIsNotNone(house.instance_collection)
        self.assertEqual(part.parent, house)
        self.assertIsNotNone(part.instance_collection)
        preview_objects = list(context.all_objects)
        self.assertTrue(any(obj.type == "MESH" for obj in preview_objects))
        self.assertTrue(all(all(obj.lock_location) and all(obj.lock_rotation) and all(obj.lock_scale)
                            for obj in preview_objects))
        self.animate("House")
        self.assertEqual(bpy.ops.wm.save_mainfile(), {"FINISHED"})
        self.assertTrue(cutscene.context_nodes())
        collection_name = collection.name
        bpy.ops.wm.read_homefile(use_empty=True)
        with bpy.data.libraries.load(self.filepath) as (stored, _):
            self.assertNotIn(context_name, stored.collections)
            self.assertEqual(stored.collections, [collection_name])
            self.assertEqual(stored.objects, ["House"])
        bpy.ops.wm.open_mainfile(filepath=self.filepath)
        collection = cutscene.collection_for(bpy.context.scene)
        house = cutscene.context_nodes()["House"]
        self.assertEqual(house.constraints[0].target, collection.objects["House"])

    def test_top_level_part_stays_in_place_when_its_unit_is_animated(self):
        manifest = self.read_manifest()
        part = next(entry for entry in self.entry(manifest, "House")["parts"] if entry["name"] == "Keg")
        part["top_level"] = True
        self.write_manifest(manifest)
        self.create_cutscene()
        preview = cutscene.context_nodes()[part["path"]]
        self.assertIsNone(preview.parent)
        before = preview.matrix_world.translation.copy()
        self.animate("House").location.x += 3
        bpy.context.view_layer.update()
        self.assertVectorAlmostEqual(preview.matrix_world.translation, before)

    def test_animate_makes_a_camera_or_empty_and_selects_existing_binding(self):
        collection = self.create_cutscene()
        objects = cutscene.context_nodes()
        part = next(obj for path, obj in objects.items() if path.endswith("/Keg"))
        start = part.matrix_world.translation.copy()
        house = self.animate("House")
        self.assertEqual(house.type, "EMPTY")
        self.assertEqual(house[bridge.P_ID], self.entry(self.read_manifest(), "House")["bb_id"])
        self.assertEqual(self.animate("House"), house)
        house.location.x += 3
        bpy.context.view_layer.update()
        self.assertVectorAlmostEqual(part.matrix_world.translation - start, (3, 0, 0))
        camera = self.animate("Camera")
        self.assertEqual(camera.type, "CAMERA")
        self.assertEqual(bpy.context.scene.camera, camera)
        self.assertEqual(camera.data.sensor_fit, "VERTICAL")
        self.assertAlmostEqual(camera.data.angle, math.radians(63.0))
        self.assertAlmostEqual(camera.data.clip_start, 0.15)
        self.assertAlmostEqual(camera.data.clip_end, 275.0)
        self.assertVectorAlmostEqual(camera.location, (0, -10, 5))
        self.assertNotIn(bridge.P_ID, camera)
        self.assertEqual(len(cutscene.bindings(collection)), 2)

    def test_bound_camera_does_not_rotate_preview_or_child_geometry_at_rest(self):
        manifest = self.read_manifest()
        child = {**self.entry(manifest, "Camera"), "type": "MeshInstance3D",
                 "path": "Camera/Accessory", "name": "Accessory",
                 "bounds": {"position": [0, 0, 0], "size": [1, 1, 1]}}
        child["xform"] = [*child["xform"][:9], 0, 8, 10]
        manifest["nodes"].append(child)
        self.write_manifest(manifest)
        self.create_cutscene()
        objects = cutscene.context_nodes()
        camera_proxy, geometry = objects["Camera"], objects[child["path"]]
        self.assertEqual(geometry.type, "MESH")
        self.assertEqual(geometry.parent, camera_proxy)
        bpy.context.view_layer.update()
        before = [obj.matrix_world.copy() for obj in (camera_proxy, geometry)]

        camera = self.animate("Camera")
        self.assertIsNone(camera.animation_data)
        bpy.context.view_layer.update()
        for obj, unchanged in zip((camera_proxy, geometry), before):
            for actual, expected in zip(obj.matrix_world, unchanged):
                self.assertVectorAlmostEqual(actual, expected)

    def test_reused_path_can_be_bound_independently_after_rename(self):
        collection = self.create_cutscene()
        original = self.animate("House")
        manifest = self.read_manifest()
        house = self.entry(manifest, "House")
        house["name"] = house["path"] = "GrandHall"
        for part in house["parts"]:
            part["path"] = "GrandHall/" + part["path"].split("/", 1)[1]
        manifest["nodes"].append({"name": "House", "path": "House", "owner": "godot",
                                  "type": "Node3D", "xform": house["xform"]})
        self.write_manifest(manifest)
        cutscene.build_context(bpy.context.scene, harness.PROJECT, collection)
        previews = cutscene.context_nodes()
        self.assertEqual(cutscene.binding_path(original, previews), "GrandHall")
        self.assertEqual(previews["GrandHall"].constraints[0].target, original)
        self.assertEqual(self.animate("GrandHall"), original)

        rig = bpy.data.objects.new("New house rig", None)
        collection.objects.link(rig)
        bpy.context.view_layer.objects.active = rig
        with self.assertRaisesRegex(RuntimeError, "GrandHall is already bound"):
            bpy.ops.bb.bind_cutscene(path="GrandHall")
        self.assertEqual(bpy.ops.bb.bind_cutscene(path="House"), {"FINISHED"})
        self.assertEqual(previews["House"].constraints[0].target, rig)
        self.assertEqual(bpy.ops.bb.unbind_cutscene(), {"FINISHED"})
        replacement = self.animate("House")
        self.assertNotEqual(replacement, original)
        self.assertEqual(previews["House"].constraints[0].target, replacement)

    def test_bind_and_unbind_keep_the_authored_object(self):
        collection = self.create_cutscene()
        rig = bpy.data.objects.new("Own rig", None)
        bpy.context.scene.collection.objects.link(rig)
        bpy.context.view_layer.objects.active = rig
        self.assertEqual(bpy.ops.bb.bind_cutscene(path="House"), {"FINISHED"})
        self.assertIn(rig.name, collection.all_objects)
        self.assertEqual(rig[cutscene.P_NODE], "House")
        self.assertIn(bridge.P_ID, rig)
        self.assertEqual(cutscene.context_nodes()["House"].constraints[0].target, rig)
        self.assertEqual(bpy.ops.bb.bind_cutscene(path="Camera"), {"FINISHED"})
        self.assertEqual(rig[cutscene.P_NODE], "Camera")
        self.assertNotIn(bridge.P_ID, rig)
        self.assertFalse(cutscene.context_nodes()["House"].constraints)
        self.assertEqual(bpy.ops.bb.unbind_cutscene(), {"FINISHED"})
        self.assertNotIn(cutscene.P_NODE, rig)
        self.assertFalse(cutscene.context_nodes()["Camera"].constraints)
        self.assertIn(rig.name, collection.all_objects)

    def test_load_level_from_godot_without_a_manifest_keeps_the_cutscene_open(self):
        self.create_cutscene()
        self.animate("House")
        bpy.ops.wm.save_mainfile()
        path = cutscene.manifest_path(harness.PROJECT, self.level)
        self.assertEqual(os.path.basename(path), "basic-98ede406.json")
        manifest = self.read_manifest()
        os.remove(path)
        bpy.ops.wm.open_mainfile(filepath=self.filepath)
        self.assertFalse(cutscene.context_nodes())
        house = bpy.context.scene.objects["House"]
        self.assertEqual(bpy.ops.bb.rebuild(), {"FINISHED"})
        reload_path = blenderang._RELOAD_REQUEST[0]
        key = bridge.scene_key(self.level)
        self.assertRegex(os.path.basename(reload_path), rf"^{key}\.[0-9a-f]{{16}}\.reload$")
        request = os.path.basename(reload_path).split(".")[1]
        with open(reload_path, encoding="utf-8") as handle:
            self.assertEqual(json.load(handle), {"scene": self.level, "request": request})
        self.write_manifest(manifest)  # Godot writes the manifest, then removes the request.
        os.remove(reload_path)
        self.assertIsNone(blenderang._poll_reload())
        self.assertEqual(bpy.data.filepath, self.filepath)
        self.assertEqual(cutscene.context_nodes()["House"].constraints[0].target, house)

    def test_manual_collection_export_bakes_every_frame_and_camera_fov(self):
        self.create_cutscene()
        camera, house = self.animate("Camera"), self.animate("House")
        scene = bpy.context.scene
        scene.frame_start, scene.frame_end = 7, 13
        scene.render.fps_base = 1.25
        camera.keyframe_insert(data_path="location", frame=7)
        camera.rotation_euler.x = math.pi / 2
        camera.keyframe_insert(data_path="rotation_euler", frame=7)
        camera.data.keyframe_insert(data_path="lens", frame=7)
        house.keyframe_insert(data_path="location", frame=4)  # outside the scene range
        camera.location.x += 4
        camera.keyframe_insert(data_path="location", frame=13)
        camera.rotation_euler.x += math.pi / 4
        camera.keyframe_insert(data_path="rotation_euler", frame=13)
        camera.data.lens *= 1.5
        camera.data.keyframe_insert(data_path="lens", frame=13)
        house.location.z += 2
        house.keyframe_insert(data_path="location", frame=13)
        self.assertEqual(bpy.ops.bb.export_now(), {"FINISHED"})
        self.assertAlmostEqual(scene.render.fps_base, 1.25)
        document, binary = _read_glb(self.glb)
        metadata = document["scenes"][0]["extras"][cutscene.S_CUTSCENE]
        fps = 24 / 1.25
        self.assertEqual(metadata, {"scene": self.level, "fps": fps, "frame_start": 7, "frame_end": 13,
                                    "time_offset": 7 / fps})
        self.assertEqual(scene[cutscene.S_CUTSCENE].to_dict(), metadata)
        nodes = document["nodes"]
        self.assertEqual(len(nodes), 2, "the preview geometry must not be exported")
        by_path = {node["extras"][cutscene.P_NODE]: index for index, node in enumerate(nodes)}
        self.assertEqual(nodes[by_path["House"]]["extras"][bridge.P_ID], house[bridge.P_ID])
        self.assertIn("KHR_animation_pointer", document["extensionsUsed"])
        animation, = document["animations"]
        checked = set()
        for channel in animation["channels"]:
            target = channel["target"]
            sampler = animation["samplers"][channel["sampler"]]
            times = [time for time, in _samples(document, binary, sampler["input"])]
            self.assertEqual(len(times), 7)
            self.assertVectorAlmostEqual(times, [frame / fps for frame in range(7, 14)], places=6)
            match target:
                case {"node": node, "path": "translation"} if node == by_path["Camera"]:
                    first, *_, last = _samples(document, binary, sampler["output"], 3)
                    self.assertVectorAlmostEqual(first, (0, 5, 10))
                    self.assertVectorAlmostEqual(last, (4, 5, 10))
                    checked.add("position")
                case {"node": node, "path": "rotation"} if node == by_path["Camera"]:
                    first = _samples(document, binary, sampler["output"], 4)[0]
                    self.assertVectorAlmostEqual(first, (0, 0, 0, 1))
                    checked.add("rotation")
                case {"path": "pointer", "extensions": {"KHR_animation_pointer": {"pointer": pointer}}}:
                    self.assertEqual(pointer, "/cameras/0/perspective/yfov")
                    first, *_, last = _samples(document, binary, sampler["output"])
                    self.assertAlmostEqual(first[0], math.radians(63), places=5)
                    self.assertLess(last[0], first[0])
                    checked.add("fov")
        self.assertEqual(checked, {"position", "rotation", "fov"})

    def test_excluded_cutscene_refuses_export_without_replacing_glb(self):
        collection = self.create_cutscene()
        house = self.animate("House")
        scene = bpy.context.scene
        scene.frame_start, scene.frame_end = 7, 13
        scene.render.fps_base = 1.25
        house.keyframe_insert(data_path="location", frame=7)
        house.location.x += 4
        house.keyframe_insert(data_path="location", frame=13)
        self.assertEqual(bpy.ops.bb.export_now(), {"FINISHED"})
        before = Path(self.glb).read_bytes()

        bpy.context.view_layer.layer_collection.children[collection.name].exclude = True
        with self.assertRaisesRegex(RuntimeError, "Include the cutscene collection in the active view layer"):
            bpy.ops.bb.export_now()
        self.assertEqual(Path(self.glb).read_bytes(), before)
        self.assertAlmostEqual(scene.render.fps_base, 1.25)

    def test_auto_save_can_be_toggled_and_refreshes_the_export_metadata(self):
        self.create_cutscene()
        self.animate("House")
        self.assertEqual(bpy.ops.bb.auto_export(enable=False), {"FINISHED"})
        if os.path.exists(self.glb):
            os.remove(self.glb)
        self.assertEqual(bpy.ops.wm.save_mainfile(), {"FINISHED"})
        self.assertFalse(os.path.exists(self.glb))
        self.assertEqual(bpy.ops.bb.auto_export(enable=True), {"FINISHED"})
        bpy.context.scene.frame_end = 12
        self.assertEqual(bpy.ops.wm.save_mainfile(), {"FINISHED"})
        document, _ = _read_glb(self.glb)
        self.assertEqual(document["scenes"][0]["extras"][cutscene.S_CUTSCENE]["frame_end"], 12)
