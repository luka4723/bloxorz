class_name FollowCamera
extends Camera3D

# Follows the target piece from behind and above, relative to the piece's own gravity

@export var distance := 7.0
@export var height := 6.0
@export var smoothing := 6.0

var target: Piece


func _process(delta: float) -> void:
		if not is_instance_valid(target):
				return
		var k := 1.0 - exp(-smoothing * delta)
		global_transform = global_transform.interpolate_with(_target_transform(), k)


# Jumps straight behind the target, used when the level starts
func snap_to_target() -> void:
		if is_instance_valid(target):
				global_transform = _target_transform()


func _target_transform() -> Transform3D:
		var up := Vector3(-target.gravity)
		var f := Vector3(target.forward)
		var pos := target.global_position - f * distance + up * height
		return Transform3D(Basis.looking_at(target.global_position - pos, up), pos)
