extends Marker2D
class_name PositionNode

@export var node_id: String = ""
@export var side: String = "ally" # "ally" / "enemy"
@export var row_band: String = "front" # front/back
@export var cover: int = 0 # 0 none, 1 low, 2 high
@export var elevation: int = 0 # 0 low, 1 high
@export var tags: Array[String] = []

var occupant: Node = null

func is_free() -> bool:
	return occupant == null
