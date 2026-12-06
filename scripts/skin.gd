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
