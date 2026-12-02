"""Sending changes from Blender to the manifest (Blender → Godot)."""

import json
import math
import os

import bpy

import blenderang.bridge as bridge
from harness import BridgeCase


class ExportTest(BridgeCase):
    def send(self) -> dict:
        return bridge.export(bpy.context.scene)

    def test_untouched_scene_roundtrips_exactly(self):
        original = self.read_manifest()
        self.open_scene()
        counts = self.send()
        self.assertEqual((counts["moved"], counts["added"], counts["removed"]), (0, 0, 0))
        after = self.read_manifest()
        self.assertEqual(
            [e for e in after["nodes"] if e.get("owner") != "blender"],
            [e for e in original["nodes"] if e.get("owner") != "blender"],
            "the Godot part of the manifest must not change",
        )
        self.assertEqual(after["context_glb"], original["context_glb"])

    def test_sheared_model_unit_and_part_roundtrip_without_changes(self):
        manifest = self.read_manifest()
        crate = self.entry(manifest, "Crate")
        house = self.entry(manifest, "House")
        keg = next(part for part in house["parts"] if part["name"] == "Keg")
        shear = [1.234567890123, 0, 0, 0, 1, 0, 0.625, 0, 0.75]
        for entry in (crate, house, keg):
            entry["xform"][:9] = shear
        self.write_manifest(manifest)

        scene = self.open_scene()
        self.assertNotEqual(bridge.blender_to_godot(scene.objects["Crate"].matrix_world)[:9], shear,
                            "the fixture must lose shear in Blender TRS")
        self.assertEqual(self.send()["moved"], 0)
        after = self.read_manifest()
        after_house = self.entry(after, "House")
        after_keg = next(part for part in after_house["parts"] if part["name"] == "Keg")
        for actual, original in ((self.entry(after, "Crate"), crate), (after_house, house), (after_keg, keg)):
            self.assertEqual(json.dumps(actual["xform"]), json.dumps(original["xform"]))

        obj = scene.objects["Crate"]
        start = obj.location.copy()
        obj.location.x += 3
        self.assertEqual(self.send()["moved"], 1)
        moved = self.entry(self.read_manifest(), "Crate")["xform"]
        self.assertEqual(moved, bridge.blender_to_godot(obj.matrix_world))
        self.assertAlmostEqual(moved[9], crate["xform"][9] + 3)

        obj.location = start
        self.assertEqual(self.send()["moved"], 1)
        self.assertEqual(json.dumps(self.entry(self.read_manifest(), "Crate")["xform"]),
                         json.dumps(crate["xform"]))

    def test_send_refuses_a_manifest_for_another_scene(self):
        scene = self.open_scene()
        scene.objects["Crate"].location.x += 3
        incoming = self.read_manifest()
        incoming["scene"] = "res://another/basic.tscn"
        self.write_manifest(incoming)

        with self.assertRaisesRegex(bridge.BridgeError, "refusing to send"):
            self.send()
        self.assertEqual(self.read_manifest(), incoming, "another scene's manifest must not be modified")

    def test_failed_manifest_write_does_not_truncate_the_previous_manifest(self):
        original = self.read_manifest()
        path = self.manifest_path()
        names = set(os.listdir(os.path.dirname(path)))
        with self.assertRaises(TypeError):
            bridge.save_manifest(path, {**original, "invalid": object()})
        self.assertEqual(self.read_manifest(), original)
        self.assertEqual(set(os.listdir(os.path.dirname(path))), names, "failed write left a temporary file")

    def test_unit_move_updates_only_the_unit_and_part_transforms(self):
        before = self.read_manifest()
        scene = self.open_scene()
        scene.objects["House"].location.x += 6
        self.assertEqual(self.send(), {"kept": 8, "moved": 1, "added": 0, "removed": 0})
        after = self.read_manifest()
        house = self.entry(after, "House")
        original_house = self.entry(before, "House")
        self.assertAlmostEqual(house["xform"][9], original_house["xform"][9] + 6)
        for new, old in zip(house["parts"], original_house["parts"], strict=True):
            self.assertAlmostEqual(new["xform"][9], old["xform"][9] + 6, msg=new["path"])
            self.assertVectorAlmostEqual(new["xform"][:9] + new["xform"][10:], old["xform"][:9] + old["xform"][10:])
            self.assertEqual({k: v for k, v in new.items() if k != "xform"},
                             {k: v for k, v in old.items() if k != "xform"})
        self.assertVectorAlmostEqual(house["xform"][:9] + house["xform"][10:],
                                     original_house["xform"][:9] + original_house["xform"][10:])
        self.assertEqual({k: v for k, v in house.items() if k not in ("xform", "parts")},
                         {k: v for k, v in original_house.items() if k not in ("xform", "parts")})
        for old in before["nodes"]:
            if old["name"] == "House":
                continue
            new = self.entry(after, old["name"])
            self.assertVectorAlmostEqual(new["xform"], old["xform"], msg=old["name"])
            self.assertEqual({k: v for k, v in new.items() if k not in ("xform", "parts")},
                             {k: v for k, v in old.items() if k not in ("xform", "parts")})

    def test_a_unit_copy_never_replaces_the_original_even_after_deletion(self):
        scene = self.open_scene()
        house = scene.objects["House"]
        clone = house.copy()
        bpy.data.collections[bridge.COLL_LAYOUT].objects.link(clone)
        clone.location.x += 20
        self.assertEqual(self.send(), {"kept": 9, "moved": 0, "added": 0, "removed": 0})
        before = self.read_manifest()
        bpy.data.objects.remove(house, do_unlink=True)
        clone.name = "House"
        self.assertEqual(self.send(), {"kept": 9, "moved": 0, "added": 0, "removed": 0})
        after = self.read_manifest()
        self.assertEqual(len(after["nodes"]), len(before["nodes"]))
        self.assertEqual(self.entry(after, "House"), self.entry(before, "House"))

    def test_move_is_sent_in_godot_axes(self):
        self.open_scene()
        crate = bpy.data.objects["Crate"]
        crate.location.x += 3     # Godot +X
        crate.location.z += 2     # Godot +Y
        crate.location.y += 1     # Godot −Z
        counts = self.send()
        self.assertEqual(counts["moved"], 1)
        x = self.entry(self.read_manifest(), "Crate")["xform"]
        self.assertAlmostEqual(x[9], 5.0, places=4)
        self.assertAlmostEqual(x[10], 2.0, places=4)
        self.assertAlmostEqual(x[11], 2.0, places=4)

    def test_rotation_and_scale_are_sent(self):
        self.open_scene()
        tower = bpy.data.objects["Tower"]
        tower.rotation_euler = (0, 0, math.radians(90))
        tower.scale = (1, 1, 3)
        self.send()
        x = self.entry(self.read_manifest(), "Tower")["xform"]
        # After a 90° turn around the vertical axis, Basis.x points to −Z in Godot.
        self.assertAlmostEqual(x[0], 0.0, places=4)
        self.assertAlmostEqual(x[2], -1.0, places=4)
        # Scale 3 on Z in Blender is on Y in Godot.
        self.assertAlmostEqual(x[4], 3.0, places=4)

    def test_duplicate_gets_new_id_and_same_parent(self):
        self.open_scene()
        tower = bpy.data.objects["Tower"]
        copy = tower.copy()   # Shift+D copies custom properties too
        copy.name = "TowerCopy"
        bpy.data.collections[bridge.COLL_LAYOUT].objects.link(copy)
        copy.location.x += 5
        counts = self.send()
        self.assertEqual(counts["added"], 1)
        manifest = self.read_manifest()
        ids = [e["bb_id"] for e in manifest["nodes"] if e.get("owner") == "blender"]
        self.assertEqual(len(ids), len(set(ids)), "ids must be unique")
        added = self.entry(manifest, "TowerCopy")
        original = self.entry(manifest, "Tower")
        self.assertNotEqual(added["bb_id"], original["bb_id"])
        self.assertEqual(added["parent"], "Props")
        self.assertEqual(added["src"], original["src"])
        self.assertEqual(copy.get(bridge.P_ID), added["bb_id"], "the object remembers its new id")
        # A second send must not add it again.
        self.assertEqual(self.send()["added"], 0)

    def test_duplicate_with_default_name(self):
        self.open_scene()
        copy = bpy.data.objects["Tower"].copy()
        bpy.data.collections[bridge.COLL_LAYOUT].objects.link(copy)
        self.assertEqual(copy.name, "Tower.001")
        self.assertEqual(self.send()["added"], 1)
        manifest = self.read_manifest()
        self.assertEqual(self.entry(manifest, "Tower")["bb_id"], "id_tower")
        self.assertNotEqual(self.entry(manifest, "Tower.001")["bb_id"], "id_tower")

    def test_copy_named_before_the_original_gets_the_new_id(self):
        self.open_scene()
        copy = bpy.data.objects["Tower"].copy()
        copy.name = "ATower"   # sorts before Tower
        bpy.data.collections[bridge.COLL_LAYOUT].objects.link(copy)
        copy.location.x += 5
        counts = self.send()
        self.assertEqual((counts["moved"], counts["added"]), (0, 1))
        manifest = self.read_manifest()
        original = self.entry(manifest, "Tower")
        self.assertEqual(original["bb_id"], "id_tower", "the original keeps its Godot node")
        self.assertAlmostEqual(original["xform"][9], -4.0, places=4)
        self.assertNotEqual(self.entry(manifest, "ATower")["bb_id"], "id_tower")

    def test_delete_is_sent(self):
        self.open_scene()
        bpy.data.objects.remove(bpy.data.objects["Barrel"], do_unlink=True)
        counts = self.send()
        self.assertEqual(counts["removed"], 1)
        with self.assertRaises(KeyError):
            self.entry(self.read_manifest(), "Barrel")

    def test_helper_objects_are_not_sent(self):
        self.open_scene()
        helper = bpy.data.objects.new("Helper", bpy.data.meshes.new("helper"))
        bpy.context.scene.collection.objects.link(helper)
        before = len(self.read_manifest()["nodes"])
        self.send()
        self.assertEqual(len(self.read_manifest()["nodes"]), before)

    def test_send_without_loaded_manifest_fails_cleanly(self):
        with self.assertRaises(bridge.BridgeError):
            bridge.export(bpy.context.scene)
