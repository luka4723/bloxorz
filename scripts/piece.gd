class_name Piece
extends Node3D

# One piece: the full block (two cells) or a small cube after a split (one cell).
# The game sets cells, gravity and forward, this node only draws and animates them.

@export var active_material: StandardMaterial3D
@export var idle_material: StandardMaterial3D

var cells: Array[Vector3i] = []
var gravity := Vector3i(0, -1, 0)
var forward := Vector3i(-1, 0, 0) # camera forward, always perpendicular to gravity

@onready var model: MeshInstance3D = $Model

# Animation state ("" means idle)
var _anim := ""
var _t := 0.0
var _dur := 0.0
var _from: Transform3D
var _pivot := Vector3.ZERO
var _axis := Vector3.UP
var _angle := 0.0
var _to_pos := Vector3.ZERO
var _on_done: Callable


# Call before add_child, _ready uses these values
func setup(cs: Array[Vector3i], g: Vector3i, f: Vector3i) -> void:
		cells = cs.duplicate()
		gravity = g
		forward = f


func _ready() -> void:
		# Slightly smaller than the cells, plates and cubes end exactly at the cell faces
		var box := model.mesh as BoxMesh
		box.size = Vector3(0.96, 0.96, 0.96) if is_small() else Vector3(0.96, 1.96, 0.96)
		global_transform = Transform3D(GridMath.basis_for_cells(cells), GridMath.cells_center(cells))
		set_highlighted(false)


func is_small() -> bool:
		return cells.size() == 1


func is_animating() -> bool:
		return _anim != ""


func set_highlighted(on: bool) -> void:
		model.material_override = active_material if on else idle_material


# Rotates around pivot, then calls on_done
func play_roll(pivot: Vector3, axis: Vector3, angle: float, duration: float, on_done: Callable) -> void:
		_start("roll", duration, on_done)
		_pivot = pivot
		_axis = axis.normalized()
		_angle = angle


# Falls in a straight line to to_pos, then calls on_done
func play_fall(to_pos: Vector3, duration: float, on_done: Callable) -> void:
		_start("fall", duration, on_done)
		_to_pos = to_pos


func _start(kind: String, duration: float, on_done: Callable) -> void:
		_anim = kind
		_t = 0.0
		_dur = duration
		_from = global_transform
		_on_done = on_done


func _process(delta: float) -> void:
		if _anim == "":
				return
		_t = minf(_t + delta / _dur, 1.0)
		if _anim == "roll":
				var e := _t * _t * (3.0 - 2.0 * _t) # ease in out
				global_transform = _from.translated(-_pivot).rotated(_axis, _angle * e).translated(_pivot)
		else:
				global_position = _from.origin.lerp(_to_pos, _t * _t)
		if _t >= 1.0:
				if _anim == "roll":
						_snap()
				# Cleared before the callback, it may start the next animation right away
				_anim = ""
				_on_done.call()


# Removes float drift after a rotation
func _snap() -> void:
		var b := global_transform.basis
		global_transform = Transform3D(Basis(b.x.round(), b.y.round(), b.z.round()), GridMath.cells_center(cells))
