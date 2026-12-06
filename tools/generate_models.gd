extends SceneTree

const OUTPUT := "res://assets/models/"
const PREVIEW_SIZE := Vector2i(1600, 1000)
const PALETTE := {
	"Tile": "#e6ebbd",
	"Underside": "#96ac99",
	"Accent": "#ed187d",
	"AccentShadow": "#85264f",
	"Mechanism": "#59677a",
	"Background": "#34468e",
}
# The hollow squares floating over a portal are this see-through
const PORTAL_ALPHA := 0.8
const PORTAL_SQUARE := 0.65  # width of the squares, the standing block is 0.96
const PORTAL_SPACING := 0.32 # height between two squares
const PORTAL_MIDDLE := 0.8   # height of the middle square over the pad top

var materials: Dictionary = {}
var models: Dictionary = {}
var specifications: Dictionary = {}
var errors: Array[String] = []


func _initialize() -> void:
	run.call_deferred()


func run() -> void:
	for key: String in PALETTE:
		var material := StandardMaterial3D.new()
		material.resource_name = key
		material.albedo_color = Color(PALETTE[key])
		material.roughness = 0.88
		material.metallic = 0.0
		materials[key] = material
	# See-through glowing accent for the portal squares
	var portal := (materials["Accent"] as StandardMaterial3D).duplicate() as StandardMaterial3D
	portal.resource_name = "PortalGlow"
	portal.albedo_color.a = PORTAL_ALPHA
	portal.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	portal.emission_enabled = true
	portal.emission = Color(PALETTE["Accent"])
	portal.emission_energy_multiplier = 0.3
	materials["PortalGlow"] = portal
	build_models()
	if "--bootstrap" not in OS.get_cmdline_user_args():
		verify_exports()
		if errors.is_empty():
			await build_showcase()
	else:
		export_models()
	for message in errors:
		push_error(message)
	for model: Node3D in models.values():
		model.free()
	print("Model pipeline: %d models, %d errors" % [models.size(), errors.size()])
	quit(0 if errors.is_empty() else 1)


func model_node(key: String, description: String) -> Node3D:
	var node := Node3D.new()
	node.name = key.to_pascal_case()
	models[key] = node
	specifications[key] = {"description": description}
	return node


func attach_mesh(parent: Node3D, label: String, mesh: Mesh, position := Vector3.ZERO) -> MeshInstance3D:
	var node := MeshInstance3D.new()
	node.name = label
	node.mesh = mesh
	node.position = position
	parent.add_child(node)
	node.owner = parent
	return node


func box(parent: Node3D, label: String, size: Vector3, position: Vector3,
		material_name := "Tile", underside := false) -> MeshInstance3D:
	var primitive := BoxMesh.new()
	primitive.size = size
	var source := primitive.get_mesh_arrays()
	var vertices: PackedVector3Array = source[Mesh.ARRAY_VERTEX]
	var normals: PackedVector3Array = source[Mesh.ARRAY_NORMAL]
	var uvs: PackedVector2Array = source[Mesh.ARRAY_TEX_UV]
	var indices: PackedInt32Array = source[Mesh.ARRAY_INDEX]
	var mesh := ArrayMesh.new()
	mesh.resource_name = label
	var surface_count := 2 if underside else 1
	for surface in range(surface_count):
		var builder := SurfaceTool.new()
		builder.begin(Mesh.PRIMITIVE_TRIANGLES)
		for triangle in range(0, indices.size(), 3):
			var is_bottom := normals[indices[triangle]].y < -0.5
			if underside and is_bottom != (surface == 1):
				continue
			for corner in range(3):
				var index := indices[triangle + corner]
				builder.set_normal(normals[index])
				builder.set_uv(uvs[index])
				builder.add_vertex(vertices[index])
		builder.set_material(materials["Underside" if underside and surface == 1 else material_name])
		builder.index()
		builder.generate_tangents()
		builder.commit(mesh)
	return attach_mesh(parent, label, mesh, position)


func cylinder(parent: Node3D, label: String, radius: float, height: float,
		y: float, material_name: String, top_radius := -1.0) -> MeshInstance3D:
	var mesh := CylinderMesh.new()
	mesh.resource_name = label
	mesh.radial_segments = 24
	mesh.rings = 1
	mesh.bottom_radius = radius
	mesh.top_radius = radius if top_radius < 0.0 else top_radius
	mesh.height = height
	mesh.material = materials[material_name]
	var node := attach_mesh(parent, label, mesh, Vector3(0, y, 0))
	return node


func extrude(parent: Node3D, label: String, polygon: PackedVector2Array,
		bottom: float, top: float, material_name: String) -> MeshInstance3D:
	var builder := SurfaceTool.new()
	builder.begin(Mesh.PRIMITIVE_TRIANGLES)
	var indices := Geometry2D.triangulate_polygon(polygon)
	if indices.is_empty():
		errors.append("Could not triangulate " + label)
	var ccw := not Geometry2D.is_polygon_clockwise(polygon)
	for triangle in range(0, indices.size(), 3):
		var a := polygon[indices[triangle]]
		var b := polygon[indices[triangle + 1]]
		var c := polygon[indices[triangle + 2]]
		var area := (b - a).cross(c - a)
		for upper in [true, false]:
			var reverse := area < 0.0 if upper else area > 0.0
			for corner in range(3):
				var index := indices[triangle + (2 - corner if reverse else corner)]
				var point := polygon[index]
				builder.set_normal(Vector3.UP if upper else Vector3.DOWN)
				builder.set_uv(point + Vector2(0.5, 0.5))
				builder.add_vertex(Vector3(point.x, top if upper else bottom, point.y))
	for edge in range(polygon.size()):
		var a := polygon[edge]
		var b := polygon[(edge + 1) % polygon.size()]
		var direction := b - a
		var normal := Vector3(direction.y, 0, -direction.x).normalized()
		if not ccw:
			normal = -normal
		var corners := [
			Vector3(a.x, bottom, a.y), Vector3(b.x, bottom, b.y),
			Vector3(b.x, top, b.y), Vector3(a.x, top, a.y),
		]
		var order := [0, 1, 2, 0, 2, 3] if ccw else [2, 1, 0, 3, 2, 0]
		for index: int in order:
			builder.set_normal(normal)
			builder.set_uv(Vector2(0 if index in [0, 3] else direction.length(),
				0 if index < 2 else top - bottom))
			builder.add_vertex(corners[index])
	builder.set_material(materials[material_name])
	builder.index()
	builder.generate_tangents()
	return attach_mesh(parent, label, builder.commit())


func ring(parent: Node3D, label: String, inner: float, outer: float,
		bottom: float, top: float, material_name: String) -> void:
	var mesh := TorusMesh.new()
	mesh.resource_name = label
	mesh.inner_radius = inner
	mesh.outer_radius = outer
	mesh.rings = 24
	mesh.ring_segments = 8
	mesh.material = materials[material_name]
	var node := attach_mesh(parent, label, mesh, Vector3(0, (bottom + top) * 0.5, 0))
	node.scale.y = (top - bottom) / (outer - inner)


# A hollow square lying flat at height y: four bars around a square hole, one mesh
func hollow_square(parent: Node3D, label: String, outer: float, border: float,
		thickness: float, y: float, material_name: String) -> MeshInstance3D:
	var builder := SurfaceTool.new()
	builder.begin(Mesh.PRIMITIVE_TRIANGLES)
	var middle := (outer - border) * 0.5
	for side in [-1, 1]:
		# Bars along X cover the corners, bars along Z fit between them
		var along_x := BoxMesh.new()
		along_x.size = Vector3(outer, thickness, border)
		builder.append_from(along_x, 0, Transform3D(Basis.IDENTITY, Vector3(0, y, side * middle)))
		var along_z := BoxMesh.new()
		along_z.size = Vector3(border, thickness, outer - border * 2.0)
		builder.append_from(along_z, 0, Transform3D(Basis.IDENTITY, Vector3(side * middle, y, 0)))
	builder.set_material(materials[material_name])
	builder.index()
	builder.generate_tangents()
	var mesh := builder.commit()
	mesh.resource_name = label
	return attach_mesh(parent, label, mesh)


func pad(parent: Node3D, fragile := false) -> void:
	var size := Vector3(0.90, 0.10, 0.90) if fragile else Vector3(1.0, 0.20, 1.0)
	box(parent, "Pad", size, Vector3.ZERO, "Tile", true)


func button_base(parent: Node3D) -> void:
	cylinder(parent, "Socket", 0.35, 0.045, 0.0225, "AccentShadow")
	cylinder(parent, "Bezel", 0.32, 0.04, 0.065, "AccentShadow")


func marker(parent: Node3D, kind: String, surface_y: float) -> void:
	match kind:
		"start":
			for side in [-1, 1]:
				box(parent, "StartBar%d" % (side + 1), Vector3(0.10, 0.006, 0.34),
					Vector3(side * 0.22, surface_y + 0.003, 0), "Accent")
		"goal":
			ring(parent, "GoalRing", 0.25, 0.31, surface_y + 0.002, surface_y + 0.018, "Accent")
		"a", "b":
			var count := 1 if kind == "a" else 2
			for index in range(count):
				var dot := cylinder(parent, "Destination%d" % index, 0.075, 0.008,
					surface_y + 0.004, "Accent")
				dot.position.x = (index - (count - 1) * 0.5) * 0.23


func build_models() -> void:
	pad(model_node("floor_pad", "Continuous 1-cell pad; cream front, muted green underside."))
	pad(model_node("fragile_pad", "0.9-cell footprint and half-thickness; gaps indicate low weight capacity."), true)
	for key in ["solid_block", "moving_block", "lift_base"]:
		var node := model_node(key, "Exact unit block, centered on its grid cell.")
		box(node, "Block", Vector3.ONE, Vector3.ZERO)
	for key in ["moving_pad"]:
		pad(model_node(key, "Same footprint and mounting as the static pad."))
	for key in ["start_pad", "goal_pad", "split_target_a", "split_target_b"]:
		var node := model_node(key, "Pad with a low-profile accent marker.")
		pad(node)
		var kind: String = key.trim_suffix("_pad") if key.ends_with("_pad") else key.right(1)
		marker(node, kind, 0.1)
	for key in ["start_block"]:
		var node := model_node(key, "Unit block with a marker on the positive-Y face.")
		box(node, "Block", Vector3.ONE, Vector3.ZERO)
		marker(node, key.trim_suffix("_block"), 0.5)
	for key in ["player", "player_half"]:
		var node := model_node(key, "Centered accent-colored player; dimensions preserve gameplay clearance.")
		box(node, "Body", Vector3(0.96, 1.96 if key == "player" else 0.96, 0.96),
			Vector3.ZERO, "Accent")
	var portal_node := model_node("portal_pad", "Pad with three equal narrow see-through hollow squares stacked over it, in the lower half of a standing block.")
	specifications["portal_pad"]["support_y"] = 0.1
	pad(portal_node)
	for index in range(3):
		hollow_square(portal_node, "PortalSquare%d" % index, PORTAL_SQUARE, 0.08, 0.03,
			0.1 + PORTAL_MIDDLE + (index - 1) * PORTAL_SPACING, "PortalGlow")
	var round_button := model_node("button_round", "Normal switch. Origin is its mounting plane, positive Y is outward.")
	button_base(round_button)
	cylinder(round_button, "PressCap", 0.30, 0.045, 0.0975, "Accent", 0.28)
	var heavy := model_node("button_heavy", "Upright-only switch with a raised cross on its circular socket.")
	button_base(heavy)
	cylinder(heavy, "PressCap", 0.29, 0.025, 0.0875, "AccentShadow")
	extrude(heavy, "Cross", PackedVector2Array([
		Vector2(-0.085, -0.29), Vector2(0.085, -0.29), Vector2(0.085, -0.085),
		Vector2(0.29, -0.085), Vector2(0.29, 0.085), Vector2(0.085, 0.085),
		Vector2(0.085, 0.29), Vector2(-0.085, 0.29), Vector2(-0.085, 0.085),
		Vector2(-0.29, 0.085), Vector2(-0.29, -0.085), Vector2(-0.085, -0.085),
	]), 0.10, 0.18, "Accent")
	var split := model_node("button_split", "Recessed split/teleport switch; circular ring reads from floor or wall.")
	button_base(split)
	cylinder(split, "Recess", 0.245, 0.008, 0.086, "AccentShadow")
	ring(split, "PressRing", 0.20, 0.31, 0.085, 0.155, "Accent")
	for side in [-1, 1]:
		box(split, "SplitGlyph%d" % (side + 1), Vector3(0.035, 0.016, 0.18),
			Vector3(side * 0.065, 0.098, 0), "Accent")
	var signal_button := model_node("button_signal", "Hold switch; raised diamond distinguishes it from the other buttons.")
	button_base(signal_button)
	extrude(signal_button, "Diamond", PackedVector2Array([
		Vector2(0, -0.27), Vector2(0.21, 0), Vector2(0, 0.27), Vector2(-0.21, 0),
	]), 0.085, 0.145, "Accent")
	var bridge := model_node("bridge", "Closed bridge module. Animate Slider +1 along local X, then +0.17 in Y to align its top with the pad.")
	pad(bridge)
	box(bridge, "Slider", Vector3(0.96, 0.12, 0.96), Vector3(0, -0.13, 0), "Accent")
	var pillar := model_node("lift_pillar", "Unit-height shaft. Scale along local Y; centered origin.")
	box(pillar, "Shaft", Vector3(0.5, 1.0, 0.5), Vector3.ZERO, "Underside")
	var endpoint := model_node("path_end", "Editor-only path marker, not intended for gameplay rendering.")
	var sphere := SphereMesh.new()
	sphere.radius = 0.12
	sphere.height = 0.24
	sphere.radial_segments = 12
	sphere.rings = 6
	sphere.material = materials["Accent"]
	attach_mesh(endpoint, "Marker", sphere)


func bounds(node: Node3D, transform := Transform3D.IDENTITY) -> AABB:
	var total := AABB()
	var initialized := false
	for child in node.get_children():
		if not child is Node3D:
			continue
		var child_transform: Transform3D = transform * child.transform
		if child is MeshInstance3D:
			var aabb: AABB = child_transform * child.mesh.get_aabb()
			total = total.merge(aabb) if initialized else aabb
			initialized = true
		if child.get_child_count() > 0:
			var nested := bounds(child, child_transform)
			total = total.merge(nested) if initialized else nested
			initialized = true
	return total


func export_models() -> void:
	var directory_error := DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(OUTPUT))
	if directory_error != OK:
		errors.append("Cannot create asset directory: " + error_string(directory_error))
		return
	# With --models=a,b only those are exported, the others keep their files and manifest entries
	# (most models were edited in Blender after the first export, see tools/make_blender_sources.py)
	var selected := PackedStringArray()
	for argument in OS.get_cmdline_user_args():
		if argument.begins_with("--models="):
			selected = argument.trim_prefix("--models=").split(",")
	var entries := {}
	var old_manifest: Variant = null
	if not selected.is_empty():
		old_manifest = JSON.parse_string(FileAccess.get_file_as_string(OUTPUT + "models.json"))
		if not old_manifest is Dictionary:
			errors.append("Cannot read the existing model manifest")
			return
		entries = old_manifest["models"]
	for key: String in models:
		if not selected.is_empty() and not selected.has(key):
			continue
		var node: Node3D = models[key]
		verify_meshes(node)
		var state := GLTFState.new()
		var document := GLTFDocument.new()
		var result := document.append_from_scene(node, state)
		if result == OK:
			result = document.write_to_filesystem(state, OUTPUT + key + ".glb")
		if result != OK:
			errors.append("Export failed for %s: %s" % [key, error_string(result)])
			continue
		var aabb := bounds(node)
		var spec: Dictionary = specifications[key].duplicate()
		spec["file"] = key + ".glb"
		spec["size_xyz"] = [aabb.size.x, aabb.size.y, aabb.size.z]
		spec["minimum_xyz"] = [aabb.position.x, aabb.position.y, aabb.position.z]
		spec["maximum_xyz"] = [aabb.end.x, aabb.end.y, aabb.end.z]
		spec["parts"] = []
		for child in node.get_children():
			spec["parts"].append(str(child.name))
		entries[key] = spec
		print("EXPORTED ", key, " ", aabb.size)
	var manifest: Dictionary = old_manifest if old_manifest != null else {
		"units": "meters; 1 unit = 1 gameplay grid cell",
		"axes": "glTF/Godot: Y up; Blender glTF import converts to Z up",
		"origins": "Centered solids, pads and player. Buttons start at their mounting plane, face +Y.",
		"pad_mount": "floor_pad center Y=-0.6 gives top Y=-0.5. fragile_pad center Y=-0.55 gives the same top Y=-0.5.",
		"button_mount": "Origin Y=-0.5 puts button socket on the logical pad support plane.",
		"bridge_motion": "Slider closed center (0,-0.13,0); extended center (1,0.04,0). Its top then equals pad top Y=0.1.",
		"materials": PALETTE,
		"models": entries,
	}
	manifest["models"] = entries
	var file := FileAccess.open(OUTPUT + "models.json", FileAccess.WRITE)
	if file == null:
		errors.append("Cannot write model manifest: " + error_string(FileAccess.get_open_error()))
	else:
		# Sorted and at full precision like the manifest make_blender_sources.py writes
		file.store_string(JSON.stringify(manifest, "\t", true, true) + "\n")


func verify_exports() -> void:
	var measured := {}
	var manifest: Variant = JSON.parse_string(FileAccess.get_file_as_string(OUTPUT + "models.json"))
	if not manifest is Dictionary or not manifest.get("models") is Dictionary:
		errors.append("Invalid model manifest")
		return
	for key: String in models:
		var state := GLTFState.new()
		var document := GLTFDocument.new()
		var result := document.append_from_file(OUTPUT + key + ".glb", state)
		if result != OK:
			errors.append("Cannot reimport %s: %s" % [key, error_string(result)])
			continue
		var imported := document.generate_scene(state)
		if imported == null:
			errors.append("No imported scene for " + key)
			continue
		var actual := bounds(imported)
		measured[key] = actual.size
		var spec: Dictionary = manifest["models"][key]
		var minimum: Array = spec["minimum_xyz"]
		var size: Array = spec["size_xyz"]
		var expected := AABB(Vector3(minimum[0], minimum[1], minimum[2]), Vector3(size[0], size[1], size[2]))
		if actual.position.distance_to(expected.position) > 0.0001 or actual.size.distance_to(expected.size) > 0.0001:
			errors.append("Bounds changed during GLB round-trip for %s: %s vs %s" % [key, actual, expected])
		else:
			print("VERIFIED ", key, " ", actual.size)
		verify_meshes(imported)
		imported.free()
	var exact := {
		"floor_pad": Vector3(1, 0.2, 1),
		"solid_block": Vector3.ONE,
		"player": Vector3(0.96, 1.96, 0.96),
		"player_half": Vector3(0.96, 0.96, 0.96),
	}
	for key: String in exact:
		if not measured.has(key) or not (measured[key] as Vector3).is_equal_approx(exact[key]):
			errors.append("Incorrect gameplay dimensions for " + key)


func verify_meshes(node: Node) -> void:
	if node is MeshInstance3D:
		for surface in range(node.mesh.get_surface_count()):
			var arrays: Array = node.mesh.surface_get_arrays(surface)
			var vertices: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
			var normals: PackedVector3Array = arrays[Mesh.ARRAY_NORMAL]
			var indices: PackedInt32Array = arrays[Mesh.ARRAY_INDEX]
			for triangle in range(0, indices.size(), 3):
				var a := indices[triangle]
				var b := indices[triangle + 1]
				var c := indices[triangle + 2]
				var cross := (vertices[b] - vertices[a]).cross(vertices[c] - vertices[a])
				if cross.length_squared() < 0.000000000001:
					continue
				if cross.dot(normals[a] + normals[b] + normals[c]) > 0.000001:
					errors.append("Inward triangle winding: %s surface %d triangle %d normal %s cross %s" %
						[node.name, surface, triangle / 3, normals[a], cross])
					break
	for child in node.get_children():
		verify_meshes(child)


func build_showcase() -> void:
	var showcase := Node3D.new()
	showcase.name = "ModelShowcase"
	root.add_child(showcase)
	var environment_node := WorldEnvironment.new()
	environment_node.name = "Environment"
	var environment := Environment.new()
	environment.background_mode = Environment.BG_COLOR
	environment.background_color = Color(PALETTE["Background"])
	environment.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	environment.ambient_light_color = Color("#b7c8e3")
	environment.ambient_light_energy = 0.45
	environment.tonemap_mode = Environment.TONE_MAPPER_FILMIC
	environment.ssao_enabled = true
	environment.ssao_radius = 0.5
	environment.ssao_intensity = 1.3
	environment_node.environment = environment
	showcase.add_child(environment_node)
	environment_node.owner = showcase
	var sun := DirectionalLight3D.new()
	sun.name = "Sun"
	sun.rotation_degrees = Vector3(-48, -32, 0)
	sun.light_color = Color("#fff4d5")
	sun.light_energy = 1.3
	sun.shadow_enabled = true
	showcase.add_child(sun)
	sun.owner = showcase
	var camera := Camera3D.new()
	camera.name = "Camera"
	camera.projection = Camera3D.PROJECTION_ORTHOGONAL
	camera.size = 16
	showcase.add_child(camera)
	camera.owner = showcase
	camera.position = Vector3(12, 16, 20)
	camera.look_at(Vector3(0, 0, 0))
	camera.current = true
	var index := 0
	for key: String in models:
		var packed := load(OUTPUT + key + ".glb") as PackedScene
		if packed == null:
			errors.append("Godot asset import missing: " + key)
			continue
		var instance := packed.instantiate() as Node3D
		instance.name = key.to_pascal_case()
		showcase.add_child(instance)
		instance.owner = showcase
		instance.position = Vector3((index % 6 - 2.5) * 2.8, 0, (index / 6 - 1.5) * 3.2)
		if key in ["player", "player_half", "solid_block", "moving_block", "lift_base", "start_block", "lift_pillar"]:
			instance.position.y = bounds(models[key]).size.y * 0.5
		if key.begins_with("button_"):
			var support := load(OUTPUT + "floor_pad.glb") as PackedScene
			var base := support.instantiate() as Node3D
			base.name = key.to_pascal_case() + "Support"
			showcase.add_child(base)
			base.owner = showcase
			base.position = instance.position - Vector3(0, 0.1, 0)
		var label := Label3D.new()
		label.name = key.to_pascal_case() + "Label"
		label.text = key.replace("_", " ")
		label.font_size = 32
		label.pixel_size = 0.005
		label.billboard = BaseMaterial3D.BILLBOARD_ENABLED
		label.no_depth_test = false
		label.modulate = Color("#eff2d4")
		label.outline_modulate = Color("#25315d")
		label.outline_size = 6
		showcase.add_child(label)
		label.owner = showcase
		label.position = Vector3(instance.position.x, -0.25, instance.position.z + 0.8)
		index += 1
	var packed_showcase := PackedScene.new()
	var pack_result := packed_showcase.pack(showcase)
	if pack_result == OK:
		pack_result = ResourceSaver.save(packed_showcase, OUTPUT + "model_showcase.tscn")
	if pack_result != OK:
		errors.append("Cannot save showcase: " + error_string(pack_result))
	var screenshot_path := ""
	for argument in OS.get_cmdline_user_args():
		if argument.begins_with("--screenshot="):
			screenshot_path = argument.trim_prefix("--screenshot=")
	if not screenshot_path.is_empty():
		root.size = PREVIEW_SIZE
		root.scaling_3d_scale = 1.0
		root.msaa_3d = Viewport.MSAA_4X
		await process_frame
		await RenderingServer.frame_post_draw
		var image := root.get_texture().get_image()
		var image_result := image.save_png(screenshot_path)
		if image_result != OK:
			errors.append("Cannot save preview: " + error_string(image_result))
	showcase.queue_free()
	await process_frame
