class_name Tiles
extends RefCounted

# ID-jevi stavki u levels/tiles.tres (redosled stavki u MeshLibrary-ju)
const FLOOR := 0
const GOAL := 1
const START := 2
const CUBE := 3
const FRAGILE := 4
const FRAGILE_CUBE := 5
const SOFT := 6
const HEAVY := 7
const SIGNAL := 8
const BRIDGE := 9
const SPLIT := 10
const TARGET_A := 11
const TARGET_B := 12
# Full cubes whose top face is the start or the goal, the other faces are a normal cube
const START_CUBE := 13
const GOAL_CUBE := 14
# Moving parts, linked by their link group (see World): a moving cube or slab travels
# back and forth between where it is painted and the Path End tile of its group.
# With a Lift Base in the group it is a lift, and a pillar grows between the base and it.
const MOVER_CUBE := 15
const MOVER_SLAB := 16
const PATH_END := 17
const LIFT_BASE := 18
# Sends the full block standing upright on it to the other portal of its link group
const PORTAL := 19
