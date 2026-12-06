extends SceneTree

const MODEL_PATH := "res://assets/models/"
const BAKED_PATH := MODEL_PATH + "baked/"
const LIBRARY_PATH := "res://levels/tiles.tres"
const SURFACE_FINISH := preload("res://assets/materials/satin_finish.tres")
const ACCENT_EMISSION := preload("res://assets/materials/accent_emission.tres")
const TILE_FINISH := preload("res://assets/materials/tile_finish.tres")
const ITEMS := {
	0: "floor_pad",
	1: "start_pad", # the goal looks like the old start
	2: "start_outline_pad",
	3: "solid_block",
	4: "fragile_pad",
	6: "button_round",
	7: "button_heavy",
	8: "button_signal",
	9: "bridge",
	10: "button_split",
	11: "split_target_a",
	12: "split_target_b",
	13: "start_outline_block",
	14: "start_block", # the goal cube looks like the old start cube, see World
	15: "moving_block",
	16: "moving_pad",
	17: "path_end",
	18: "lift_base",
	19: "portal_pad",
}
# The start is a plain pad or cube outlined by the goal frame turned upside down: its top is
# flush with the surface (FRAME_LIFT above it, so the two never flicker) and it hangs down
# around the edges instead of sticking out. Built from the baked models, not from a .glb.
# key -> [base model, height of its top surface]
const OUTLINES := {
	"start_outline_pad": ["floor_pad", 0.1],
	"start_outline_block": ["solid_block", 0.5],
}
const OUTLINE_FRAME := "goal_pad"
# Names of library items this script adds when they are missing
const NEW_ITEM_NAMES := {
	14: "Goal Cube",
	19: "Portal",
}
const FRAME_LIFT := 0.003
# The hollow squares of the portal (material PortalGlow) are see-through and glow a little.
# Set here too, the Blender export makes every material opaque (see make_blender_sources.py)
const PORTAL_MATERIAL := "PortalGlow"
const PORTAL_ALPHA := 0.8
const PORTAL_GLOW := 0.3

var failed := false
var meshes: Dictionary = {}
var selected_models := PackedStringArray()
var palette: Dictionary = {}


func _initialize() -> void:
	run.call_deferred()


func run() -> void:
	var result := DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(BAKED_PATH))
	if result != OK:
		fail("Cannot create baked mesh directory: " + error_string(result))
		quit(1)
		return
	var manifest: Variant = JSON.parse_string(FileAccess.get_file_as_string(MODEL_PATH + "models.json"))
	if not manifest is Dictionary:
		fail("Invalid model manifest")
		quit(1)
		return
	palette = manifest["materials"]
	for argument in OS.get_cmdline_user_args():
		if argument.begins_with("--models="):
			selected_models = argument.trim_prefix("--models=").split(",")
	for key in selected_models:
		if not manifest["models"].has(key):
			fail("Unknown model selected for installation: " + key)
	if failed:
		quit(1)
		return
	for key: String in manifest["models"]:
		if not selected_models.is_empty() and not selected_models.has(key):
			var existing := load(BAKED_PATH + key + ".res") as Mesh
			if existing == null:
				fail("Missing existing baked mesh: " + key)
			else:
				meshes[key] = existing
			continue
		var document := GLTFDocument.new()
		var state := GLTFState.new()
		result = document.append_from_file(MODEL_PATH + key + ".glb", state)
		if result != OK:
			fail("Cannot import %s: %s" % [key, error_string(result)])
			continue
		var scene := document.generate_scene(state)
		if scene == null:
			fail("No mesh scene for " + key)
			continue
		var mesh := ArrayMesh.new()
		mesh.resource_name = key.to_pascal_case()
		append_meshes(scene, Transform3D.IDENTITY, mesh)
		scene.free()
		if mesh.get_surface_count() == 0:
			fail("No mesh surfaces for " + key)
			continue
		result = ResourceSaver.save(mesh, BAKED_PATH + key + ".res", ResourceSaver.FLAG_COMPRESS)
		if result != OK:
			fail("Cannot save baked mesh %s: %s" % [key, error_string(result)])
			continue
		mesh.take_over_path(BAKED_PATH + key + ".res")
		meshes[key] = mesh
	if failed:
		quit(1)
		return
	for key: String in OUTLINES:
		var outline := build_outline(OUTLINES[key][0], OUTLINES[key][1])
		outline.resource_name = key.to_pascal_case()
		result = ResourceSaver.save(outline, BAKED_PATH + key + ".res", ResourceSaver.FLAG_COMPRESS)
		if result != OK:
			fail("Cannot save baked mesh %s: %s" % [key, error_string(result)])
			continue
		outline.take_over_path(BAKED_PATH + key + ".res")
		meshes[key] = outline
	if failed:
		quit(1)
		return
	if "--migrate-fragile" in OS.get_cmdline_user_args():
		migrate_levels()
	if "--migrate-goals" in OS.get_cmdline_user_args():
		migrate_goals()
	if failed:
		quit(1)
		return
	var library := load(LIBRARY_PATH) as MeshLibrary
	if library == null:
		fail("Cannot load existing MeshLibrary")
		quit(1)
		return
	for obsolete_id in [5]:
		if library.get_item_list().has(obsolete_id):
			library.remove_item(obsolete_id)
	for id: int in NEW_ITEM_NAMES:
		if not library.get_item_list().has(id):
			library.create_item(id)
			library.set_item_name(id, NEW_ITEM_NAMES[id])
	var catalog := (load("res://levels/tiles/tile_library.tscn") as PackedScene).instantiate()
	var item_names: Array[String] = []
	for id: int in ITEMS:
		var key: String = ITEMS[id]
		var mesh: Mesh = meshes[key]
		var offset := 0.0
		if id in [0, 1, 2, 4, 9, 11, 12, 16, 19]:
			offset = -0.5 - support_of(manifest, key)
		elif id in [6, 7, 8, 10]:
			offset = -0.5
		var transform := Transform3D(Basis.IDENTITY, Vector3(0, offset, 0))
		library.set_item_mesh(id, mesh)
		library.set_item_mesh_transform(id, transform)
		var item_name := library.get_item_name(id)
		item_names.append(item_name)
		var node := catalog.get_node_or_null(NodePath(item_name)) as MeshInstance3D
		if node == null:
			node = MeshInstance3D.new()
			node.name = item_name
			catalog.add_child(node)
			node.owner = catalog
		node.mesh = mesh
		node.transform = transform
		if "--previews" in OS.get_cmdline_user_args() and is_selected(key):
			library.set_item_preview(id, await make_preview(mesh))
	for child in catalog.get_children():
		if not item_names.has(child.name):
			child.free()
	save_resource(library, LIBRARY_PATH)
	result = ResourceSaver.set_uid(LIBRARY_PATH, ResourceUID.text_to_id("uid://cbg4mpb0pnmg7"))
	if result != OK:
		fail("Cannot preserve MeshLibrary UID")
	save_scene(catalog, "res://levels/tiles/tile_library.tscn")
	catalog.free()
	if selected_models.is_empty() or selected_models.has("floor_pad"):
		save_mesh_scene("Tile", meshes["floor_pad"], "res://levels/tiles/tile.tscn")
	if selected_models.is_empty() or selected_models.has("solid_block"):
		save_mesh_scene("Block", meshes["solid_block"], "res://levels/tiles/block.tscn")
	if selected_models.is_empty() or selected_models.has("player"):
		var player_mesh: Mesh = meshes["player"]
		var idle := player_mesh.surface_get_material(0).duplicate() as StandardMaterial3D
		idle.resource_name = "InactivePlayer"
		idle.albedo_color = idle.albedo_color.darkened(0.35)
		idle.emission = idle.emission.darkened(0.35)
		save_resource(idle, BAKED_PATH + "player_idle.tres")
	print("Installed %d models and %d stable GridMap IDs" % [meshes.size(), ITEMS.size()])
	quit(1 if failed else 0)


func fail(message: String) -> void:
	failed = true
	push_error(message)


# An outlined start (see OUTLINES): the base model and the goal frame turned half a turn around
# X, so the frame's bottom (where it stood on its surface) becomes its top, at the base's top
func build_outline(base: String, top: float) -> ArrayMesh:
	var combined := ArrayMesh.new()
	append_mesh(meshes[base], Transform3D.IDENTITY, combined)
	var frame: Mesh = meshes[OUTLINE_FRAME]
	var bottom := frame.get_aabb().position.y
	append_mesh(frame, Transform3D(Basis(Vector3.RIGHT, PI), Vector3(0, top + FRAME_LIFT + bottom, 0)), combined)
	return combined


# Adds every surface of a baked mesh, its materials already have the surface finish
func append_mesh(mesh: Mesh, transform: Transform3D, combined: ArrayMesh) -> void:
	for surface in range(mesh.get_surface_count()):
		var builder := SurfaceTool.new()
		builder.begin(Mesh.PRIMITIVE_TRIANGLES)
		builder.append_from(mesh, surface, transform)
		builder.set_material(mesh.surface_get_material(surface))
		builder.commit(combined, 0)


# Height a pad stands on, an outlined start uses its base model's
func support_of(manifest: Dictionary, key: String) -> float:
	var model: String = OUTLINES[key][0] if OUTLINES.has(key) else key
	return float(manifest["models"][model].get("support_y", (meshes[model] as Mesh).get_aabb().end.y))


# Was this model chosen with --models (all are when none is), an outline when its base or frame was
func is_selected(key: String) -> bool:
	if selected_models.is_empty() or selected_models.has(key):
		return true
	return OUTLINES.has(key) and (selected_models.has(OUTLINES[key][0]) or selected_models.has(OUTLINE_FRAME))


func append_meshes(node: Node, parent_transform: Transform3D, combined: ArrayMesh) -> void:
	var transform := parent_transform
	if node is Node3D:
		transform *= node.transform
	if node is MeshInstance3D:
		for surface in range(node.mesh.get_surface_count()):
			var builder := SurfaceTool.new()
			builder.begin(Mesh.PRIMITIVE_TRIANGLES)
			builder.append_from(node.mesh, surface, transform)
			builder.set_material(with_surface_finish(node.get_active_material(surface)))
			builder.commit(combined, 0)
	for child in node.get_children():
		append_meshes(child, transform, combined)


func with_surface_finish(source: Material) -> Material:
	if not source is StandardMaterial3D:
		fail("Expected a StandardMaterial3D for the model surface finish")
		return source
	var material := source.duplicate() as StandardMaterial3D
	material.roughness = SURFACE_FINISH.roughness
	material.metallic_specular = SURFACE_FINISH.metallic_specular
	# World-space normals keep the broad sheen continuous across GridMap cells.
	material.normal_enabled = SURFACE_FINISH.normal_enabled
	material.normal_texture = SURFACE_FINISH.normal_texture
	material.normal_scale = SURFACE_FINISH.normal_scale
	material.uv1_triplanar = SURFACE_FINISH.uv1_triplanar
	material.uv1_world_triplanar = SURFACE_FINISH.uv1_world_triplanar
	material.uv1_scale = SURFACE_FINISH.uv1_scale
	# Edited Blender surfaces can keep old names, so match authored palette colors.
	if source.resource_name == PORTAL_MATERIAL:
		material.albedo_color = Color(palette["Accent"], PORTAL_ALPHA)
		material.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		material.emission_enabled = true
		material.emission = Color(palette["Accent"])
		material.emission_energy_multiplier = PORTAL_GLOW
		# A see-through surface casts no shadow anyway, the bars should not darken the pad
		material.normal_enabled = false
	elif material.albedo_color.is_equal_approx(Color(palette["Tile"])):
		material.albedo_color = TILE_FINISH.albedo_color
	elif material.albedo_color.is_equal_approx(Color(palette["Accent"])):
		material.emission_enabled = ACCENT_EMISSION.emission_enabled
		material.emission = ACCENT_EMISSION.emission
		material.emission_energy_multiplier = ACCENT_EMISSION.emission_energy_multiplier
	return material


func save_resource(resource: Resource, path: String) -> void:
	var result := ResourceSaver.save(resource, path)
	if result != OK:
		fail("Cannot save %s: %s" % [path, error_string(result)])


func save_scene(node: Node, path: String) -> void:
	var uid := ResourceLoader.get_resource_uid(path) if FileAccess.file_exists(path) else -1
	var scene := PackedScene.new()
	var result := scene.pack(node)
	if result != OK:
		fail("Cannot pack %s: %s" % [path, error_string(result)])
		return
	save_resource(scene, path)
	if uid != -1:
		result = ResourceSaver.set_uid(path, uid)
		if result != OK:
			fail("Cannot preserve UID for " + path)


func save_mesh_scene(label: String, mesh: Mesh, path: String) -> void:
	var node := MeshInstance3D.new()
	node.name = label
	node.mesh = mesh
	save_scene(node, path)
	node.free()


func migrate_levels() -> void:
	for path in ["res://levels/level_01.tscn", "res://levels/level_02.tscn"]:
		var level := (load(path) as PackedScene).instantiate()
		var changed := false
		for grid: GridMap in level.find_children("*", "GridMap"):
			for cell in grid.get_used_cells():
				var item := grid.get_cell_item(cell)
				var orientation := grid.get_cell_item_orientation(cell)
				if item == Tiles.FRAGILE_CUBE:
					var basis := grid.get_basis_with_orthogonal_index(orientation)
					var normal := Vector3i((basis * Vector3.DOWN).round())
					if path.ends_with("level_02.tscn"):
						# This crossing approaches along the cubes' positive-Z faces.
						normal = Vector3i.FORWARD
						orientation = grid.get_orthogonal_index_from_basis(Basis(Vector3.RIGHT, PI / 2))
					var replacement := cell - normal
					if grid.get_cell_item(replacement) != GridMap.INVALID_CELL_ITEM:
						fail("Fragile pad replacement would overwrite %s at %s" % [grid.name, replacement])
						continue
					grid.set_cell_item(cell, GridMap.INVALID_CELL_ITEM)
					grid.set_cell_item(replacement, Tiles.FRAGILE, orientation)
					print("FRAGILE PAD ", path, " ", cell, " -> ", replacement, " normal ", normal)
					changed = true
				elif item == Tiles.START_CUBE and orientation != 0:
					# World treats the upper face as special regardless of painted cube rotation.
					# A goal cube keeps its rotation, it says which face is the goal.
					grid.set_cell_item(cell, item, 0)
					changed = true
		if changed and not failed:
			save_scene(level, path)
		level.free()


func migrate_goals() -> void:
	for path in ["res://levels/level_01.tscn", "res://levels/level_02.tscn"]:
		var level := (load(path) as PackedScene).instantiate()
		var changed := false
		for grid: GridMap in level.find_children("*", "GridMap"):
			for cell in grid.get_used_cells():
				if grid.get_cell_item(cell) != Tiles.GOAL_CUBE:
					continue
				var replacement := cell + Vector3i.UP
				if grid.get_cell_item(replacement) != GridMap.INVALID_CELL_ITEM:
					fail("Goal arch would overwrite %s at %s" % [grid.name, replacement])
					continue
				grid.set_cell_item(cell, GridMap.INVALID_CELL_ITEM)
				grid.set_cell_item(replacement, Tiles.GOAL)
				changed = true
		if changed and not failed:
			save_scene(level, path)
		level.free()


func make_preview(mesh: Mesh) -> Texture2D:
	var viewport := SubViewport.new()
	viewport.size = Vector2i(128, 128)
	viewport.own_world_3d = true
	viewport.transparent_bg = true
	viewport.msaa_3d = Viewport.MSAA_4X
	root.add_child(viewport)
	var node := MeshInstance3D.new()
	node.mesh = mesh
	viewport.add_child(node)
	var environment_node := WorldEnvironment.new()
	var environment := Environment.new()
	environment.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	environment.ambient_light_color = Color.WHITE
	environment.ambient_light_energy = 0.5
	environment_node.environment = environment
	viewport.add_child(environment_node)
	var light := DirectionalLight3D.new()
	light.rotation_degrees = Vector3(-45, -35, 0)
	viewport.add_child(light)
	var camera := Camera3D.new()
	camera.projection = Camera3D.PROJECTION_ORTHOGONAL
	var aabb := mesh.get_aabb()
	camera.size = maxf(aabb.size.length() * 0.9, 0.5)
	viewport.add_child(camera)
	camera.position = aabb.get_center() + Vector3(2, 2, 3)
	camera.look_at(aabb.get_center())
	camera.current = true
	viewport.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	await process_frame
	await RenderingServer.frame_post_draw
	var texture := ImageTexture.create_from_image(viewport.get_texture().get_image())
	viewport.queue_free()
	return texture
