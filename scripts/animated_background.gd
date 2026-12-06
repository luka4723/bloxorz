extends CanvasLayer

const BLOCK_MATERIAL := preload("res://assets/materials/background_blocks.tres")
const DRIFT_DIRECTION := Vector2(1.0, -0.6)

## World units per second in the background camera's plane. Zero pauses the stream.
@export_range(0.0, 2.0, 0.05, "or_greater") var drift_speed := 0.45
@export_group("Bobbing")
## Maximum vertical displacement in world units. Zero disables bobbing.
@export_range(0.0, 4.0, 0.05, "or_greater") var bob_amplitude := 0.6:
	set(value):
		bob_amplitude = value
		if is_node_ready():
			_on_viewport_size_changed()
## Sine-wave cycles per second. Zero freezes bobbing without stopping drift.
@export_range(0.0, 1.0, 0.01, "or_greater") var bob_speed := 0.12
@export_group("")
## X/Z control the footprint; Y controls the top elevation. Bodies extend below the view.
@export var minimum_block_size := Vector3(4.0, 2.0, 4.0)
@export var maximum_block_size := Vector3(9.0, 12.0, 9.0)
@export_range(0.0, 4.0, 0.1, "or_greater") var minimum_gap := 2.5
## Shared step for footprint edges and top elevations, not just cuboid centers.
@export_range(0.1, 8.0, 0.1, "or_greater") var placement_step := 4.0
@export_range(1.0, 40.0, 0.5, "or_greater") var background_size := 18.0

var _blocks: Dictionary[Vector2i, MeshInstance3D] = {}
var _random := RandomNumberGenerator.new()
var _minimum_size_steps := Vector3i.ZERO
var _maximum_size_steps := Vector3i.ZERO
var _cell_pitch := Vector2.ZERO
var _cell_rect := Rect2i()
var _scroll := Vector3.ZERO
var _ground_direction := Vector3.ZERO
var _bob_phase := 0.0

# The skin's background picture, shown instead of the animated one (see _apply_skin)
var _skin_picture := TextureRect.new()
# True while a window covers the whole screen (see freeze)
var _frozen := false

@onready var _camera: Camera3D = $View/Viewport/Stage/Camera
@onready var _stage: Node3D = $View/Viewport/Stage


func _ready() -> void:
	_skin_picture.set_anchors_preset(Control.PRESET_FULL_RECT)
	_skin_picture.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	_skin_picture.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_COVERED
	_skin_picture.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_skin_picture.visible = false
	add_child(_skin_picture)
	Skins.changed.connect(_apply_skin)
	# Deferred: Skins is loaded after this autoload, it reads the saved choice in its own _ready
	_apply_skin.call_deferred()
	if minimum_block_size.x <= 0.0 or minimum_block_size.y <= 0.0 or minimum_block_size.z <= 0.0 \
			or maximum_block_size.x < minimum_block_size.x \
			or maximum_block_size.y < minimum_block_size.y \
			or maximum_block_size.z < minimum_block_size.z or minimum_gap < 0.0 or placement_step <= 0.0:
		push_error("Background block sizes and placement step must be positive, maximum at least minimum, and gap nonnegative")
		set_process(false)
		return
	_minimum_size_steps = Vector3i((minimum_block_size / placement_step).ceil())
	_maximum_size_steps = Vector3i((maximum_block_size / placement_step).floor())
	if _minimum_size_steps.x > _maximum_size_steps.x or _minimum_size_steps.y > _maximum_size_steps.y \
			or _minimum_size_steps.z > _maximum_size_steps.z:
		push_error("Background size ranges must each contain a multiple of the placement step")
		set_process(false)
		return
	# Match gameplay's starting view before any foreground scene exists.
	var reference_camera := FollowCamera.new()
	_camera.transform = reference_camera._transform_at(Vector3.ZERO, Quaternion.IDENTITY)
	_camera.position = _camera.basis.z * 32.0
	_camera.size = background_size
	_camera.keep_aspect = reference_camera.keep_aspect
	reference_camera.free()
	var drift := DRIFT_DIRECTION.normalized()
	var screen_direction := _camera.basis * Vector3(drift.x, drift.y, 0.0)
	# Slide on the common XZ plane without changing the projected drift direction.
	_ground_direction = screen_direction - _camera.basis.z * (screen_direction.y / _camera.basis.z.y)
	_ground_direction.y = 0.0
	var gap_steps := ceili(minimum_gap / placement_step)
	_cell_pitch = Vector2(_maximum_size_steps.x + gap_steps, _maximum_size_steps.z + gap_steps) * placement_step
	_random.randomize()
	_camera.get_viewport().size_changed.connect(_on_viewport_size_changed)
	_on_viewport_size_changed()


func _process(delta: float) -> void:
	var displacement := _ground_direction * drift_speed * delta
	_scroll += displacement
	_bob_phase = fposmod(_bob_phase + TAU * bob_speed * delta, TAU)
	for block: MeshInstance3D in _blocks.values():
		var grid_center: Vector2 = block.get_meta("grid_center")
		block.position.x = grid_center.x + _scroll.x
		block.position.z = grid_center.y + _scroll.z
		block.position.y = float(block.get_meta("base_y")) + _bob_offset(block)
	_fill_view()
	_update_haze()


func _on_viewport_size_changed() -> void:
	_fill_view()
	for block: MeshInstance3D in _blocks.values():
		_extend_below_view(block)
	_update_haze()


func _view_ground_bounds() -> Rect2:
	var viewport_size := _camera.get_viewport().get_visible_rect().size
	var bounds := Rect2()
	var first := true
	# Include both bases and tallest tops so no visible column can be missing at an edge.
	for corner: Vector2 in [Vector2.ZERO, Vector2(viewport_size.x, 0.0), viewport_size, Vector2(0.0, viewport_size.y)]:
		var point := _camera.project_position(corner, 32.0)
		for height: float in [-bob_amplitude, maximum_block_size.y + bob_amplitude]:
			var on_plane := point - _camera.basis.z * ((point.y - height) / _camera.basis.z.y)
			var ground := Vector2(on_plane.x, on_plane.z)
			if first:
				bounds = Rect2(ground, Vector2.ZERO)
				first = false
			else:
				bounds = bounds.expand(ground)
	return bounds


func _fill_view() -> void:
	var bounds := _view_ground_bounds()
	var offset := Vector2(_scroll.x, _scroll.z)
	var first := Vector2i(((bounds.position - offset) / _cell_pitch).floor()) - Vector2i.ONE
	var last := Vector2i(((bounds.end - offset) / _cell_pitch).floor()) + Vector2i.ONE
	var needed := Rect2i(first, last - first + Vector2i.ONE)
	if needed == _cell_rect:
		return
	_cell_rect = needed
	var available: Array[MeshInstance3D] = []
	for cell: Vector2i in _blocks.keys():
		if not needed.has_point(cell):
			available.append(_blocks[cell])
			_blocks.erase(cell)
	for z in range(needed.position.y, needed.end.y):
		for x in range(needed.position.x, needed.end.x):
			var cell := Vector2i(x, z)
			if _blocks.has(cell):
				continue
			var block: MeshInstance3D
			if not available.is_empty():
				block = available.pop_back()
			else:
				block = MeshInstance3D.new()
				block.mesh = BoxMesh.new()
				block.material_override = BLOCK_MATERIAL
				block.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
				block.gi_mode = GeometryInstance3D.GI_MODE_DISABLED
				_stage.add_child(block)
			_blocks[cell] = block
			_spawn_block(block, cell)
	for block in available:
		block.queue_free()


func _spawn_block(block: MeshInstance3D, cell: Vector2i) -> void:
	var mesh := block.mesh as BoxMesh
	var size_steps := Vector3i(
		_random.randi_range(_minimum_size_steps.x, _maximum_size_steps.x),
		_random.randi_range(_minimum_size_steps.y, _maximum_size_steps.y),
		_random.randi_range(_minimum_size_steps.z, _maximum_size_steps.z)
	)
	mesh.size = Vector3(size_steps) * placement_step
	var offset := Vector2(
		_random.randi_range(0, _maximum_size_steps.x - size_steps.x),
		_random.randi_range(0, _maximum_size_steps.z - size_steps.z)
	) * placement_step
	var corner := Vector2(cell) * _cell_pitch + offset
	var grid_center := corner + Vector2(mesh.size.x, mesh.size.z) * 0.5
	block.position = _scroll + Vector3(
		grid_center.x,
		mesh.size.y * 0.5,
		grid_center.y
	)
	block.set_meta("grid_center", grid_center)
	block.set_meta("top_height", mesh.size.y)
	block.set_meta("base_haze", _random.randf_range(0.02, 0.25))
	block.set_meta("bob_phase", _random.randf_range(0.0, TAU))
	_extend_below_view(block)


func _bob_offset(block: MeshInstance3D) -> float:
	return sin(_bob_phase + float(block.get_meta("bob_phase"))) * bob_amplitude


func _extend_below_view(block: MeshInstance3D) -> void:
	var mesh := block.mesh as BoxMesh
	var top: float = block.get_meta("top_height")
	var viewport_size := _camera.get_viewport().get_visible_rect().size
	var below_view := _camera.project_position(Vector2(0.0, viewport_size.y * 1.05), 32.0)
	var up := _camera.basis.y
	var footprint := Vector3(block.position.x, 0.0, block.position.z)
	var half_span := (absf(up.x) * mesh.size.x + absf(up.z) * mesh.size.z) * 0.5
	var bottom := minf(0.0, (below_view.dot(up) - footprint.dot(up) - half_span) / up.y) - bob_amplitude
	mesh.size = Vector3(mesh.size.x, top - bottom, mesh.size.z)
	block.position.y = (top + bottom) * 0.5
	block.set_meta("base_y", block.position.y)
	var farthest := (_camera.position - block.position).dot(_camera.basis.z) + _camera.basis.z.abs().dot(mesh.size) * 0.5
	_camera.far = maxf(_camera.far, farthest + bob_amplitude * absf(_camera.basis.z.y) + 1.0)
	block.position.y += _bob_offset(block)


func _update_haze() -> void:
	var bounds := _view_ground_bounds()
	for block: MeshInstance3D in _blocks.values():
		var center := Vector2(block.position.x, block.position.z)
		var from_first := (center - bounds.position) / _cell_pitch
		var from_last := (bounds.end - center) / _cell_pitch
		var edge := minf(minf(from_first.x, from_first.y), minf(from_last.x, from_last.y))
		# Long columns blend in at the distant field boundary before their tops enter.
		var visibility := smoothstep(-0.5, 0.5, edge)
		var base_haze: float = block.get_meta("base_haze")
		block.set_instance_shader_parameter("haze", lerpf(1.0, base_haze, visibility))



# Stops drawing the background while a window covers the whole screen (the shop),
# so the GPU does not draw what nobody sees. The last picture stays.
func freeze(on: bool) -> void:
	_frozen = on
	_update_drawing()


# With a skin that has its own background, its picture covers the screen and the animated
# background is hidden and not drawn at all
func _apply_skin() -> void:
	var skin := Skins.current()
	var picture: Texture2D = skin.background if skin != null else null
	_skin_picture.texture = picture
	_skin_picture.visible = picture != null
	$View.visible = picture == null
	_update_drawing()


# The animated background is drawn only when it is visible and no window covers it
func _update_drawing() -> void:
	var viewport: SubViewport = $View/Viewport
	var drawn: bool = $View.visible and not _frozen
	viewport.render_target_update_mode = SubViewport.UPDATE_ALWAYS if drawn else SubViewport.UPDATE_DISABLED
