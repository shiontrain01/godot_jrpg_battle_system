extends Resource
class_name ChaosEventDef

@export var id: String = ""
@export var display_name: String = ""
@export var base_weight: float = 1.0

# "help_player", "help_enemy", "neutral", "complication"
@export var category: String = "neutral"

@export var hp_delta_allies: int = 0
@export var hp_delta_enemies: int = 0
