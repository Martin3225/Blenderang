"""Author motion in an export collection; the level is disposable display context."""

from __future__ import annotations

from collections.abc import Mapping
import math
import os
from typing import Any

import bpy
from mathutils import Matrix

from . import bridge

P_NODE = "bb_node"
S_CUTSCENE = "bb_cutscene"
_P_CONTEXT_NODE = "bb_cutscene_context_node"
_P_CAMERA_FOLLOW = "bb_cutscene_camera_follow"
_FOLLOW = "Blenderang cutscene binding"
# Blender cameras and Godot cameras both look along local -Z, with local Y up.
# Undo the local-axis half of the transform conversion for a real camera.
_CAMERA_AXES = Matrix.Rotation(math.pi / 2.0, 4, "X")


def collection_for(scene: bpy.types.Scene) -> bpy.types.Collection | None:
    return next((collection for collection in scene.collection.children_recursive
                 if collection.library is None and collection.get(bridge.C_CUTSCENE)), None)


def manifest_path(root: str, level: str) -> str:
    return bridge.manifest_path_for(root, level)


def _load_level(path: str, level: str) -> dict[str, Any]:
    manifest = bridge.load_manifest(path)
    if manifest.get("scene") != level:
        raise bridge.BridgeError("The cached manifest is for a different scene. Reload %s from Godot." % level)
    return manifest


def setup_export(scene: bpy.types.Scene, collection: bpy.types.Collection) -> None:
    props = bridge.gltf_exporter(collection).export_properties
    props.export_extras = True
    props.export_cameras = True
    props.export_yup = True
    props.export_animations = True
    props.export_animation_mode = "SCENE"
    props.export_force_sampling = True
    props.export_pointer_animation = True
    props.export_frame_step = 1
    props.export_anim_scene_split_object = False
    props.export_optimize_animation_size = False
    props.export_anim_slide_to_zero = False
    fps = scene.render.fps / scene.render.fps_base
    metadata = {
        "scene": str(collection[bridge.C_CUTSCENE]),
        "fps": fps,
        "frame_start": scene.frame_start,
        "frame_end": scene.frame_end,
        "time_offset": scene.frame_start / fps,
    }
    scene[S_CUTSCENE] = metadata
    # Blender's collection exporter uses collection properties as scene extras.
    collection[S_CUTSCENE] = metadata


def export(scene: bpy.types.Scene, collection: bpy.types.Collection, on_save: bool = False) -> None:
    if on_save and not scene.get(bridge.C_AUTO, True):
        return
    exporter = bridge.gltf_exporter(collection)
    if exporter is None or not exporter.filepath:
        raise bridge.BridgeError("The cutscene has no glTF export path.")
    view_layer = bpy.context.view_layer
    pending = [view_layer.layer_collection]
    while pending:
        layer = pending.pop()
        if layer.exclude:
            continue
        if layer.collection == collection:
            break
        pending.extend(layer.children)
    else:
        raise bridge.BridgeError("Include the cutscene collection in the active view layer before exporting.")
    if any(obj.name not in view_layer.objects for obj in collection.all_objects):
        raise bridge.BridgeError("Include all cutscene objects in the active view layer before exporting.")

    setup_export(scene, collection)
    os.makedirs(os.path.dirname(bpy.path.abspath(exporter.filepath)), exist_ok=True)
    base = scene.render.fps_base
    try:
        # Blender 5.3's glTF sampler multiplies by fps_base instead of dividing.
        # Make its seconds agree with Blender playback without changing the file.
        scene.render.fps_base = 1.0 / base
        context = bridge.ui_context()
        context.update(scene=scene, view_layer=view_layer, collection=collection)
        with bpy.context.temp_override(**context):
            bpy.ops.collection.export_all()
    finally:
        scene.render.fps_base = base


def build_context(scene: bpy.types.Scene, root: str, collection: bpy.types.Collection) -> None:
    """Build locked scenery in level coordinates, never in the export collection."""
    bridge.clear_context()
    bridge.WARNINGS.clear()
    level = str(collection[bridge.C_CUTSCENE])
    path = manifest_path(root, level)
    if not os.path.isfile(path):
        return
    manifest = _load_level(path, level)
    view_layer = bpy.context.view_layer
    active = view_layer.objects.active
    selected = tuple(bpy.context.selected_objects)
    context = bridge.new_context_collection(scene)
    try:
        bridge.build_level(root, manifest, context, context)
        candidates = {str(obj[bridge.P_PATH]): obj for obj in context.objects
                      if bridge.P_PATH in obj
                      and (obj.parent is None or obj.parent.get(bridge.P_PATH) != obj[bridge.P_PATH])}
        objects = {}
        top_level = set()
        for node in manifest["nodes"]:
            for entry in (node, *node.get("parts", [])):
                path = entry["path"]
                obj = candidates.get(path)
                if obj is None:
                    obj = bridge._build_box(entry, Matrix.Identity(4))
                    context.objects.link(obj)
                if entry.get(bridge.P_ID):
                    obj[bridge.P_ID] = entry[bridge.P_ID]
                if entry.get("top_level"):
                    top_level.add(path)
                obj[_P_CONTEXT_NODE] = True
                objects[path] = obj
        view_layer.update()
        for path, obj in objects.items():
            # Godot context GLBs flatten proxy roots. Restore their level
            # hierarchy too, so animating an ancestor moves the whole preview.
            parent_path = "" if path in top_level else path.rpartition("/")[0]
            while parent_path and parent_path not in objects:
                parent_path = parent_path.rpartition("/")[0]
            parent = objects.get(parent_path)
            if path in top_level and obj.parent is not None:
                world = obj.matrix_world.copy()
                obj.parent = None
                obj.matrix_parent_inverse = Matrix.Identity(4)
                obj.matrix_world = world
            elif parent is not None and parent != obj.parent:
                old_parent_world = obj.parent.matrix_world if obj.parent else Matrix.Identity(4)
                parent_inverse = parent.matrix_world.inverted_safe() @ old_parent_world @ obj.matrix_parent_inverse
                obj.parent = parent
                obj.matrix_parent_inverse = parent_inverse
            obj.name = "Context: " + path.rsplit("/", 1)[-1]
        for obj in context.all_objects:
            bridge.lock(obj)
        refresh_display(collection)
    finally:
        for obj in bpy.context.selected_objects:
            obj.select_set(False)
        for obj in selected:
            obj.select_set(True)
        view_layer.objects.active = active
        bridge.activate_collection(view_layer, collection)


def context_nodes() -> dict[str, bpy.types.Object]:
    context = bridge.context_collection()
    if context is None:
        return {}
    return {str(obj[bridge.P_PATH]): obj for obj in context.objects if obj.get(_P_CONTEXT_NODE)}


def preview_for(obj: bpy.types.Object | None) -> bpy.types.Object | None:
    """Map a clicked proxy mesh back to its selectable Godot node root."""
    if obj is None or bridge.P_PATH not in obj:
        return None
    path = obj[bridge.P_PATH]
    while obj is not None and obj.get(bridge.P_PATH) == path:
        if obj.get(_P_CONTEXT_NODE):
            return obj
        obj = obj.parent
    return None


def bindings(collection: bpy.types.Collection) -> list[bpy.types.Object]:
    return [obj for obj in collection.all_objects if obj.get(P_NODE)]


def binding_path(
    obj: bpy.types.Object, candidates: Mapping[str, bpy.types.Object | dict[str, Any]],
) -> str:
    bb_id = obj.get(bridge.P_ID)
    if bb_id:
        for path, candidate in candidates.items():
            if candidate.get(bridge.P_ID) == bb_id:
                return path
    return str(obj[P_NODE])


def refresh_display(collection: bpy.types.Collection) -> None:
    """Use world-space followers on the transient previews, never on authoring objects."""
    context = bridge.context_collection()
    if context is None:
        return
    objects = context_nodes()
    targets = {binding_path(obj, objects): obj for obj in bindings(collection)}
    for path, obj in objects.items():
        constraint = obj.constraints.get(_FOLLOW)
        target = targets.get(path)
        previous = constraint.target if constraint is not None else None
        axes = previous if previous is not None and previous.get(_P_CAMERA_FOLLOW) else None
        if axes is not None and (target is None or target.type != "CAMERA"):
            bpy.data.objects.remove(axes, do_unlink=True)
            axes = None
        if target is None:
            if constraint is not None:
                obj.constraints.remove(constraint)
            continue
        # A camera control carries the glTF camera correction. Its preview
        # follows a child in ordinary Godot axes instead of copying that basis.
        if target.type == "CAMERA":
            if axes is None:
                axes = bpy.data.objects.new("Context: camera axes", None)
                axes[_P_CAMERA_FOLLOW] = True
                axes.empty_display_size = 0.001
                axes.hide_select = True
                bridge.lock(axes)
                context.objects.link(axes)
            axes.parent = target
            axes.matrix_basis = _CAMERA_AXES.transposed()
            target = axes
        if constraint is None:
            constraint = obj.constraints.new("COPY_TRANSFORMS")
            constraint.name = _FOLLOW
        constraint.target = target


def manifest_entries(collection: bpy.types.Collection) -> list[dict[str, Any]]:
    root = bridge.file_root()
    if not root:
        raise bridge.BridgeError("Could not locate the Godot project for this cutscene.")
    level = str(collection[bridge.C_CUTSCENE])
    manifest = _load_level(manifest_path(root, level), level)
    return [entry for node in manifest["nodes"] for entry in (node, *node.get("parts", []))]


def _existing(
    collection: bpy.types.Collection, path: str, entries: dict[str, dict[str, Any]],
) -> bpy.types.Object | None:
    return next((obj for obj in bindings(collection) if binding_path(obj, entries) == path), None)


def animate(collection: bpy.types.Collection, preview: bpy.types.Object) -> bpy.types.Object:
    path = preview.get(bridge.P_PATH)
    entries = {entry["path"]: entry for entry in manifest_entries(collection)}
    entry = entries.get(path)
    if entry is None:
        raise bridge.BridgeError("Select a level object with a Godot node path.")
    existing = _existing(collection, path, entries)
    if existing is not None:
        return existing
    camera = None
    bpy.context.view_layer.update()
    matrix = preview.matrix_world.copy()
    if entry.get("type") == "Camera3D":
        settings = entry.get("camera", {})
        camera = bpy.data.cameras.new(entry["name"])
        camera.sensor_fit = "VERTICAL"
        camera.angle = math.radians(settings.get("fov", 60.0))
        camera.clip_start = settings.get("near", camera.clip_start)
        camera.clip_end = settings.get("far", camera.clip_end)
        matrix = matrix @ _CAMERA_AXES
    obj = bpy.data.objects.new(entry["name"], camera)
    collection.objects.link(obj)
    obj.matrix_world = matrix
    if camera is not None and bpy.context.scene.camera is None:
        bpy.context.scene.camera = obj
    _bind(collection, obj, entry)
    return obj


def _bind(collection: bpy.types.Collection, obj: bpy.types.Object, entry: dict[str, Any]) -> None:
    if obj.name not in collection.all_objects:
        collection.objects.link(obj)
    obj[P_NODE] = entry["path"]
    if entry.get(bridge.P_ID):
        obj[bridge.P_ID] = entry[bridge.P_ID]
    elif bridge.P_ID in obj:
        del obj[bridge.P_ID]
    refresh_display(collection)


def bind(collection: bpy.types.Collection, obj: bpy.types.Object, path: str) -> None:
    entries = {entry["path"]: entry for entry in manifest_entries(collection)}
    entry = entries.get(path)
    if entry is None:
        raise bridge.BridgeError("Godot node not in the manifest: %s" % path)
    existing = _existing(collection, path, entries)
    if existing is not None and existing != obj:
        raise bridge.BridgeError("%s is already bound to %s." % (path, existing.name))
    _bind(collection, obj, entry)


def unbind(collection: bpy.types.Collection, obj: bpy.types.Object) -> None:
    del obj[P_NODE]
    if bridge.P_ID in obj:
        del obj[bridge.P_ID]
    refresh_display(collection)
