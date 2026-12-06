class_name LinkGroup
extends GridMap

# A link group is a GridMap whose switches, bridges and split tiles work together.
# All soft and heavy switches painted in this GridMap control all bridges painted in it,
# signal switches flip the bridges while a small cube rests on them,
# and a split switch sends the two halves to the Split A and Split B tiles of this GridMap.
# Keep the node at (-0.5, -0.5, -0.5) like every other GridMap, duplicate an existing group (Ctrl+D) to get it right.
enum Mode { TOGGLE, ON, OFF }

# TOGGLE flips the bridges on every press, ON only builds them, OFF only removes them
@export var mode := Mode.TOGGLE
@export var bridges_start_active := false
# When closed, every bridge plate lies hidden under the land plate next to it. When the
# bridge opens the plates slide out under the gap until they meet, then rise into place together
@export var fold_bridges := false
# Soft and heavy switches of this group also press that group, so one switch can flip
# bridges that start in different states (one appears while the other disappears)
@export_node_path("GridMap") var also_press: NodePath
