"""Export edited .blend sources with Blender --background --python this_file.py.

Initial construction only: first run Godot's generate_models.gd with --bootstrap,
then run this script with -- --bootstrap. This overwrites the native sources.
"""

import argparse
import json
import sys
from pathlib import Path

import bmesh
import bpy
from mathutils import Vector


ROOT = Path(__file__).resolve().parents[1]
MODELS = ROOT / "assets" / "models"
SOURCES = MODELS / "source"
MANIFEST = json.loads((MODELS / "models.json").read_text(encoding="utf-8"))


def configure_scene():
    scene = bpy.context.scene
    scene.unit_settings.system = "METRIC"
    scene.unit_settings.scale_length = 1.0
    scene.unit_settings.length_unit = "METERS"
    scene.render.engine = "BLENDER_EEVEE"
    scene.view_settings.view_transform = "AgX"
    scene.world = bpy.data.worlds.new("BlueEnvironment")
    scene.world.use_nodes = True
    scene.world.node_tree.nodes["Background"].inputs["Color"].default_value = (
        0.034, 0.061, 0.27, 1.0
    )
    scene.world.node_tree.nodes["Background"].inputs["Strength"].default_value = 0.5
    scene["grid_cell_meters"] = 1.0
    scene["model_axes"] = "Blender Z-up. glTF export converts to Godot Y-up."
    for screen in bpy.data.screens:
        for area in screen.areas:
            if area.type == "VIEW_3D":
                area.spaces.active.shading.type = "MATERIAL"
                area.spaces.active.region_3d.view_distance = 4.0
                area.spaces.active.region_3d.view_perspective = "ORTHO"


def clean_meshes():
    for obj in bpy.context.scene.objects:
        if obj.type != "MESH":
            continue
        bpy.context.view_layer.objects.active = obj
        obj.select_set(True)
        bpy.ops.object.transform_apply(location=False, rotation=False, scale=True)
        mesh = bmesh.new()
        mesh.from_mesh(obj.data)
        bmesh.ops.remove_doubles(mesh, verts=list(mesh.verts), dist=0.000001)
        bmesh.ops.dissolve_limit(
            mesh,
            angle_limit=0.0001,
            use_dissolve_boundaries=False,
            verts=list(mesh.verts),
            edges=list(mesh.edges),
            delimit={"MATERIAL", "SEAM", "SHARP"},
        )
        bmesh.ops.recalc_face_normals(mesh, faces=list(mesh.faces))
        mesh.to_mesh(obj.data)
        mesh.free()
        obj.data.update()
        for polygon in obj.data.polygons:
            polygon.use_smooth = False
        obj.select_set(False)


def scene_bounds():
    points = [
        obj.matrix_world @ Vector(corner)
        for obj in bpy.context.scene.objects
        if obj.type == "MESH"
        for corner in obj.bound_box
    ]
    return (
        Vector(tuple(min(point[i] for point in points) for i in range(3))),
        Vector(tuple(max(point[i] for point in points) for i in range(3))),
    )


def validate(key, spec):
    minimum, maximum = scene_bounds()
    # glTF (x, y, z) maps to Blender (x, -z, y).
    gltf_min = spec["minimum_xyz"]
    gltf_max = spec["maximum_xyz"]
    expected_min = Vector((gltf_min[0], -gltf_max[2], gltf_min[1]))
    expected_max = Vector((gltf_max[0], -gltf_min[2], gltf_max[1]))
    if (minimum - expected_min).length > 0.00001:
        raise ValueError(f"{key}: minimum bounds changed: {minimum} != {expected_min}")
    if (maximum - expected_max).length > 0.00001:
        raise ValueError(f"{key}: maximum bounds changed: {maximum} != {expected_max}")
    if not any(obj.type == "MESH" for obj in bpy.context.scene.objects):
        raise ValueError(f"{key}: missing editable mesh")
    for obj in bpy.context.scene.objects:
        if obj.type == "MESH":
            if not all(abs(value - 1.0) < 0.00001 for value in obj.scale):
                raise ValueError(f"{key}: unapplied scale on {obj.name}")
            if not obj.data.materials:
                raise ValueError(f"{key}: missing material on {obj.name}")
            mesh = bmesh.new()
            mesh.from_mesh(obj.data)
            if any(not edge.is_manifold for edge in mesh.edges):
                mesh.free()
                raise ValueError(f"{key}: non-manifold geometry in {obj.name}")
            if mesh.calc_volume(signed=True) <= 0:
                mesh.free()
                raise ValueError(f"{key}: inverted or zero-volume geometry in {obj.name}")
            mesh.free()
    print(f"BLEND VERIFIED {key}: {tuple(round(v, 6) for v in maximum - minimum)}")


def make_sources():
    SOURCES.mkdir(parents=True, exist_ok=True)
    for key, spec in MANIFEST["models"].items():
        bpy.ops.wm.read_factory_settings(use_empty=True)
        configure_scene()
        bpy.ops.import_scene.gltf(filepath=str(MODELS / spec["file"]))
        clean_meshes()
        bpy.context.scene["asset_name"] = key
        bpy.context.scene["description"] = spec["description"]
        bpy.context.scene["godot_size_xyz"] = spec["size_xyz"]
        if "pad" in key:
            bpy.context.scene["mounting"] = MANIFEST["pad_mount"]
        elif key.startswith("button_"):
            bpy.context.scene["mounting"] = MANIFEST["button_mount"]
        elif key == "bridge":
            bpy.context.scene["animation"] = (
                "Slider: translate local X +1m below the pad, "
                "then Blender Z +0.17m to match pad top."
            )
        bpy.context.preferences.filepaths.save_version = 0
        bpy.ops.wm.save_as_mainfile(filepath=str(SOURCES / f"{key}.blend"))
        bpy.ops.wm.open_mainfile(filepath=str(SOURCES / f"{key}.blend"))
        validate(key, spec)
        export_current(key)
    make_collection()


def export_current(key):
    bpy.ops.export_scene.gltf(
        filepath=str(MODELS / f"{key}.glb"),
        export_format="GLB",
        export_yup=True,
        export_materials="EXPORT",
        export_normals=True,
        export_tangents=True,
        export_cameras=False,
        export_lights=False,
        export_apply=True,
    )


def prepare_export():
    bpy.ops.object.select_all(action="DESELECT")
    for obj in list(bpy.context.scene.objects):
        if obj.type != "MESH":
            continue
        previous_mesh = obj.data
        previous_name = previous_mesh.name
        evaluated = obj.evaluated_get(bpy.context.evaluated_depsgraph_get())
        mesh = bpy.data.meshes.new_from_object(evaluated)
        obj.modifiers.clear()
        obj.data = mesh
        if previous_mesh.users == 0:
            bpy.data.meshes.remove(previous_mesh)
            mesh.name = previous_name
        bpy.context.view_layer.objects.active = obj
        obj.select_set(True)
        bpy.ops.object.transform_apply(location=False, rotation=False, scale=True)
        obj.select_set(False)
        editable = bmesh.new()
        editable.from_mesh(obj.data)
        bmesh.ops.recalc_face_normals(editable, faces=list(editable.faces))
        editable.to_mesh(obj.data)
        editable.free()
        for material in obj.data.materials:
            if not material or not material.use_nodes:
                continue
            for node in material.node_tree.nodes:
                if node.type == "BSDF_PRINCIPLED":
                    color = list(node.inputs["Base Color"].default_value)
                    color[3] = 1.0
                    node.inputs["Base Color"].default_value = color
                    node.inputs["Alpha"].default_value = 1.0
    bpy.context.view_layer.update()


def updated_spec(key, previous):
    minimum, maximum = scene_bounds()
    spec = dict(previous)
    spec["minimum_xyz"] = [minimum.x, minimum.z, -maximum.y]
    spec["maximum_xyz"] = [maximum.x, maximum.z, -minimum.y]
    spec["size_xyz"] = [
        maximum.x - minimum.x, maximum.z - minimum.z, maximum.y - minimum.y
    ]
    spec["parts"] = [obj.name for obj in bpy.context.scene.objects if obj.type == "MESH"]
    if key in {"start_pad", "goal_pad"}:
        pad = bpy.context.scene.objects.get("Pad")
        spec["support_y"] = (
            max((pad.matrix_world @ Vector(corner)).z for corner in pad.bound_box)
            if pad is not None
            else MANIFEST["models"]["floor_pad"]["maximum_xyz"][1]
        )
    if key not in {"path_end", "start_block", "start_pad", "goal_pad"}:
        if minimum.x < -0.50001 or maximum.x > 0.50001:
            raise ValueError(f"{key}: model extends outside its grid cell on X")
        if minimum.y < -0.50001 or maximum.y > 0.50001:
            raise ValueError(f"{key}: model extends outside its grid cell on Blender Y")
    return spec


def export_sources(keys=None):
    for key in MANIFEST["models"] if keys is None else keys:
        if keys is None and not (SOURCES / f"{key}.blend").exists():
            # Made only by generate_models.gd (portal_pad), it has no Blender source yet
            print(f"NO BLEND SOURCE for {key}, its .glb is kept")
            continue
        previous = MANIFEST["models"][key]
        bpy.ops.wm.open_mainfile(filepath=str(SOURCES / f"{key}.blend"))
        prepare_export()
        spec = updated_spec(key, previous)
        validate(key, spec)
        export_current(key)
        MANIFEST["models"][key] = spec
    (MODELS / "models.json").write_text(
        json.dumps(MANIFEST, indent="\t", sort_keys=True) + "\n", encoding="utf-8"
    )


def make_collection():
    bpy.ops.wm.read_factory_settings(use_empty=True)
    configure_scene()
    keys = [key for key in MANIFEST["models"] if (SOURCES / f"{key}.blend").exists()]
    for index, key in enumerate(keys):
        with bpy.data.libraries.load(str(SOURCES / f"{key}.blend")) as (data_from, data_to):
            data_to.objects = list(data_from.objects)
        collection = bpy.data.collections.new(key)
        bpy.context.scene.collection.children.link(collection)
        for obj in data_to.objects:
            collection.objects.link(obj)
        offset = Vector(((index % 6 - 2.5) * 2.8, (index // 6 - 1.5) * 3.2, 0))
        for obj in data_to.objects:
            if obj.parent is None:
                obj.location += offset
    bpy.ops.object.select_all(action="DESELECT")
    for screen in bpy.data.screens:
        for area in screen.areas:
            if area.type == "VIEW_3D":
                area.spaces.active.region_3d.view_distance = 22.0
    bpy.context.preferences.filepaths.save_version = 0
    bpy.ops.wm.save_as_mainfile(filepath=str(SOURCES / "all_models.blend"))
    bpy.ops.wm.open_mainfile(filepath=str(SOURCES / "all_models.blend"))
    if len(bpy.context.scene.collection.children) != len(keys):
        raise ValueError("Combined blend is missing model collections")
    print(f"BLEND COLLECTION VERIFIED: {len(keys)} collections")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--bootstrap", action="store_true")
    parser.add_argument("--refresh-overview", action="store_true")
    parser.add_argument("--models", nargs="+", choices=list(MANIFEST["models"]))
    args = parser.parse_args(sys.argv[sys.argv.index("--") + 1:] if "--" in sys.argv else [])
    if args.bootstrap:
        make_sources()
    else:
        export_sources(args.models)
        if args.refresh_overview:
            make_collection()
    print("All Blender sources validated and exported successfully.")
