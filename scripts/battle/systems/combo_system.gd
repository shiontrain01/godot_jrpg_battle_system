extends RefCounted
class_name ComboSystem

var combo_points: int = 0
var combo_chain: Array[BattleUnit] = []
var crescendo_used_this_round: bool = false

func reset_round() -> void:
	combo_points = max(0, combo_points - 10)
	combo_chain.clear()
	crescendo_used_this_round = false

func add_contribution(unit: BattleUnit, points: int) -> void:
	combo_points += points
	if not combo_chain.has(unit):
		combo_chain.append(unit)

func can_crescendo() -> bool:
	return (combo_points >= 50) and (not crescendo_used_this_round)

func mark_crescendo_used() -> void:
	crescendo_used_this_round = true
