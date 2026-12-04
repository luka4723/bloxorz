class_name GridMath
extends RefCounted

# Cista matematika za grid, bez stanja. Poziva se kao GridMath.face_key(c, n).
#
# Pieces occupy unit cells (cell c is the cube centered at c).
# A face is keyed by its doubled center 2 * c + n, where n is the unit normal
# pointing from cell c to the face. The same face seen from the neighbor cell
# gives the same key, so plates are two sided.

const DIRS: Array[Vector3i] = [
		Vector3i(1, 0, 0), Vector3i(-1, 0, 0),
		Vector3i(0, 1, 0), Vector3i(0, -1, 0),
		Vector3i(0, 0, 1), Vector3i(0, 0, -1)]


static func face_key(c: Vector3i, n: Vector3i) -> Vector3i:
		return c * 2 + n


static func cells_center(cs: Array[Vector3i]) -> Vector3:
		var sum := Vector3.ZERO
		for c in cs:
				sum += Vector3(c)
		return sum / cs.size()


# Standing means the full block's long axis is parallel to gravity
static func is_standing(cs: Array[Vector3i], g: Vector3i) -> bool:
		return cs.size() == 2 and absf(Vector3(cs[1] - cs[0]).dot(Vector3(g))) > 0.5


static func bottom_cell(cs: Array[Vector3i], g: Vector3i) -> Vector3i:
		if cs.size() == 2 and Vector3(cs[1]).dot(Vector3(g)) > Vector3(cs[0]).dot(Vector3(g)):
				return cs[1]
		return cs[0]


# The piece's bottom edge on the side it is rolling toward
static func roll_pivot(cs: Array[Vector3i], g: Vector3i, d: Vector3i) -> Vector3:
		var span := Vector3.ZERO
		if cs.size() == 2:
				span = Vector3(cs[1] - cs[0])
		var dv := Vector3(d)
		var gv := Vector3(g)
		var half_d := 0.5 + absf(span.dot(dv)) * 0.5
		var half_g := 0.5 + absf(span.dot(gv)) * 0.5
		return cells_center(cs) + dv * half_d + gv * half_g


static func rotate_cells(cs: Array[Vector3i], pivot: Vector3, axis: Vector3, angle: float) -> Array[Vector3i]:
		var b := Basis(axis.normalized(), angle)
		var out: Array[Vector3i] = []
		for c in cs:
				var p := b * (Vector3(c) - pivot) + pivot
				out.append(Vector3i(p.round()))
		return out


# Model rotation whose local Y (the long axis of the mesh) matches the cells
static func basis_for_cells(cs: Array[Vector3i]) -> Basis:
		if cs.size() < 2:
				return Basis.IDENTITY
		var axis := Vector3(cs[1] - cs[0])
		if absf(axis.dot(Vector3.UP)) > 0.5:
				return Basis.IDENTITY
		return Basis(Vector3.UP.cross(axis).normalized(), PI / 2)


# Keeps the preferred forward if it is perpendicular to gravity, otherwise picks one that is
static func pick_forward(preferred: Vector3i, g: Vector3i) -> Vector3i:
		if Vector3(preferred).dot(Vector3(g)) == 0.0:
				return preferred
		for d in DIRS:
				if Vector3(d).dot(Vector3(g)) == 0.0:
						return d
		return preferred
