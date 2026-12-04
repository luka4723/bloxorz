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


# Separating axis test between a rotated box (transform t, half size half) and an AABB.
# Boxes that only touch do not count as overlapping.
static func box_overlaps_aabb(t: Transform3D, half: Vector3, box: AABB) -> bool:
	var a_axes: Array[Vector3] = [t.basis.x.normalized(), t.basis.y.normalized(), t.basis.z.normalized()]
	var a_half: Array[float] = [half.x, half.y, half.z]
	var b_axes: Array[Vector3] = [Vector3.RIGHT, Vector3.UP, Vector3.BACK]
	var bh := box.size * 0.5
	var b_half: Array[float] = [bh.x, bh.y, bh.z]
	var offset := box.get_center() - t.origin
	var axes: Array[Vector3] = []
	axes.append_array(a_axes)
	axes.append_array(b_axes)
	for i in 3:
		for j in 3:
			var c := a_axes[i].cross(b_axes[j])
			if c.length_squared() > 0.000001:
				axes.append(c.normalized())
	for l in axes:
		var ra := 0.0
		var rb := 0.0
		for i in 3:
			ra += a_half[i] * absf(a_axes[i].dot(l))
			rb += b_half[i] * absf(b_axes[i].dot(l))
		if absf(offset.dot(l)) >= ra + rb:
			return false
	return true
