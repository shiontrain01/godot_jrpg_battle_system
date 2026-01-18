extends RefCounted
class_name ChaosSystem

var chaos_points: int = 0
var chaos_threshold: int = 100

var rng := RandomNumberGenerator.new()

func add_chaos(points: int) -> void:
	chaos_points += points

func should_trigger() -> bool:
	return chaos_points >= chaos_threshold

func consume_trigger() -> void:
	chaos_points = 0

func roll_2d20() -> int:
	return rng.randi_range(1, 20) + rng.randi_range(1, 20)
