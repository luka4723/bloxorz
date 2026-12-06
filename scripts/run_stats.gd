class_name RunStats
extends RefCounted

# What happened on each level during this run, shown on the end screen after the last level.
# Static, so it survives the scene reloads (restart, undo, next level). A run starts when a
# level is picked in the level select.

# level index -> { "time", "moves", "falls", "undos", "restarts", "gravity" }
static var levels := {}
# Levels in the order they were beaten
static var beaten: Array[int] = []


static func reset() -> void:
	levels.clear()
	beaten.clear()


# Numbers of level i, made the first time they are needed
static func of(i: int) -> Dictionary:
	if not levels.has(i):
		levels[i] = { "time": 0.0, "moves": 0, "falls": 0, "undos": 0, "restarts": 0, "gravity": 0 }
	return levels[i]


static func add(i: int, what: String, amount: float = 1.0) -> void:
	var s := of(i)
	if s[what] is int:
		s[what] += int(amount)
	else:
		s[what] += amount


static func level_beaten(i: int) -> void:
	if not beaten.has(i):
		beaten.append(i)
