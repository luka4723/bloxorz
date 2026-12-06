extends Node

# The player's progress: which levels are completed. Saved in user://save.cfg,
# apart from the settings (settings.cfg), so progress can be reset without
# losing settings or purchases.
# Autoloaded as SaveGame.

const SAVE_PATH := "user://save.cfg"

# Indexes of the completed levels (0 = first level)
var _completed: Array = []


func _ready() -> void:
	var cfg := ConfigFile.new()
	cfg.load(SAVE_PATH) # a missing file is fine, the game starts with no progress
	_completed = cfg.get_value("progress", "completed", [])


func complete_level(i: int) -> void:
	if i in _completed:
		return
	_completed.append(i)
	_save()


func is_completed(i: int) -> bool:
	return i in _completed


# The first level, every completed level and the level after a completed one can be played.
# Every level can be once All Levels is bought (see Shop).
func is_unlocked(i: int) -> bool:
	return i == 0 or is_completed(i) or is_completed(i - 1) or Shop.owns(Shop.ALL_LEVELS)


# The first level that is not completed yet, count when all of them are
func first_unfinished(count: int) -> int:
	for i in count:
		if not is_completed(i):
			return i
	return count


func reset() -> void:
	_completed.clear()
	_save()


func _save() -> void:
	var cfg := ConfigFile.new()
	cfg.set_value("progress", "completed", _completed)
	cfg.save(SAVE_PATH)
