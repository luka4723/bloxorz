class_name GameSkin
extends Resource

# Another look for the game. Every field is optional: an empty one keeps the
# default look for that part, so a skin can be filled in step by step.

# Replaces levels/tiles.tres in every level. It must have the same item ids
# (see scripts/tiles.gd), only the meshes and materials may differ.
@export var tiles: MeshLibrary
# The full block, two cells long along its Y axis, like assets/models/baked/player.res
@export var block_mesh: Mesh
# The small cube after a split, like assets/models/baked/player_half.res
@export var half_block_mesh: Mesh
# Drawn over the block like Piece.piece_texture, so the block keeps its model and gets
# this texture (see Piece._make_textured_materials)
@export var block_texture: Texture2D
# Shown behind the levels instead of the animated background (see AnimatedBackground)
@export var background: Texture2D
# The outline around everything (assets/materials/outline.tres) in this color instead of the dark blue
@export var use_outline_color := false
@export var outline_color := Color(0.13, 0.13, 0.14)
# How much of block_texture one cell face shows: 1 = the whole picture on every face,
# 0.5 = a quarter, so different faces show different parts and it doesn't repeat
@export_range(0.1, 1.0, 0.05) var block_texture_scale := 1.0

# Textures for the tiles, each drawn once over its tile's top part (see textured_tiles).
# An empty one keeps that tile's own look.
@export_group("Tile textures")
# Off: the tiles and the lift pillar keep the default look, the textures below stay set
@export var use_tile_textures := true
@export var floor_texture: Texture2D
@export var start_texture: Texture2D
@export var goal_texture: Texture2D
@export var fragile_texture: Texture2D
@export var bridge_texture: Texture2D
@export var soft_switch_texture: Texture2D
@export var heavy_switch_texture: Texture2D
@export var signal_switch_texture: Texture2D
@export var split_switch_texture: Texture2D

@export var cube_texture: Texture2D
@export var moving_texture: Texture2D
@export var lift_base_texture: Texture2D
@export var portal_texture: Texture2D
@export var split_target_texture: Texture2D

@export var lift_pillar_texture: Texture2D

# Which texture goes on which tile, and on which part of its model:
# the parts whose material name starts with the given text
const _TEXTURED_PARTS := {
	Tiles.FLOOR: ["floor_texture", "Tile"],
	Tiles.START: ["start_texture", "Tile"],
	Tiles.GOAL: ["goal_texture", "Accent"],
	Tiles.FRAGILE: ["fragile_texture", "Tile"],
	Tiles.BRIDGE: ["bridge_texture", "Tile"],
	Tiles.SOFT: ["soft_switch_texture", "Accent"],
	Tiles.HEAVY: ["heavy_switch_texture", "Accent"],
	Tiles.SIGNAL: ["signal_switch_texture", "Accent"],
	Tiles.SPLIT: ["split_switch_texture", "Accent"],
	Tiles.CUBE: ["cube_texture", "Tile"],
	Tiles.START_CUBE: ["cube_texture", "Tile"],
	Tiles.GOAL_CUBE: ["goal_texture", "Accent"],
	Tiles.MOVER_CUBE: ["moving_texture", "Tile"],
	Tiles.MOVER_SLAB: ["moving_texture", "Tile"],
	Tiles.LIFT_BASE: ["lift_base_texture", "Tile"],
	Tiles.PORTAL: ["portal_texture", "Tile"],
	Tiles.TARGET_A: ["split_target_texture", "Tile"],
	Tiles.TARGET_B: ["split_target_texture", "Tile"],
}

var _textured := {} # tile library -> its copy with the textures, made once


# A copy of base with the tile textures on, base itself is not changed
func textured_tiles(base: MeshLibrary) -> MeshLibrary:
	if not use_tile_textures:
		return base
	if _textured.has(base):
		return _textured[base]
	var lib := base.duplicate() as MeshLibrary
	for id in _TEXTURED_PARTS:
		var part: Array = _TEXTURED_PARTS[id]
		var tex := get(part[0]) as Texture2D
		if tex == null or not id in lib.get_item_list():
			continue
		var mesh := lib.get_item_mesh(id).duplicate() as Mesh
		for i in mesh.get_surface_count():
			var mat := mesh.surface_get_material(i) as StandardMaterial3D
			if mat != null and mat.resource_name.begins_with(part[1]):
				mesh.surface_set_material(i, _tile_material(mat, tex, _surface_width(mesh, i)))
		lib.set_item_mesh(id, mesh)
	_textured[base] = lib
	return lib


# How wide a part is, so its texture is stretched over exactly that (parts are centered)
static func _surface_width(mesh: Mesh, surface: int) -> float:
	var verts: PackedVector3Array = mesh.surface_get_arrays(surface)[Mesh.ARRAY_VERTEX]
	var half := 0.0
	for v in verts:
		half = maxf(half, maxf(absf(v.x), absf(v.z)))
	return half * 2.0


# Like the piece (see Piece._with_texture): triplanar in the model's own space, so every
# tile shows the whole picture once. A glowing part glows in the texture's colors.
static func _tile_material(base: StandardMaterial3D, tex: Texture2D, width: float) -> StandardMaterial3D:
	var m := base.duplicate() as StandardMaterial3D
	m.albedo_texture = tex
	m.albedo_color = Color.WHITE
	if m.emission_enabled:
		m.emission = Color.WHITE
		m.emission_texture = tex
		m.emission_operator = BaseMaterial3D.EMISSION_OP_MULTIPLY
	m.uv1_triplanar = true
	m.uv1_world_triplanar = false
	m.uv1_scale = Vector3.ONE / width
	m.uv1_offset = Vector3(0.5, 0.5, 0.5)
	return m

# The lift pillar's material with lift_pillar_texture on, null without it. Triplanar in world
# space: the pillar is stretched to its length, so the texture repeats along it instead of
# stretching. The pillar is half a cell wide, x and z are scaled so it shows the whole width.
func pillar_material(base: Material) -> StandardMaterial3D:
	if not use_tile_textures or lift_pillar_texture == null or not base is StandardMaterial3D:
		return null
	var m := base.duplicate() as StandardMaterial3D
	m.albedo_texture = lift_pillar_texture
	m.albedo_color = Color.WHITE
	m.uv1_triplanar = true
	m.uv1_world_triplanar = true
	m.uv1_scale = Vector3(2.0, 1.0, 2.0)
	m.uv1_offset = Vector3(0.5, 0.5, 0.5)
	return m
