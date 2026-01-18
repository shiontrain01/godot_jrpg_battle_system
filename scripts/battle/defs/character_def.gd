# res://scripts/battle/defs/character_def.gd
extends Resource
class_name CharacterDef

@export var id: String = ""
@export var display_name: String = ""

# ===== Stats base (Suikoden-like) =====
@export var max_hp: int = 100
@export var atk: int = 10
@export var def: int = 10
@export var matk: int = 10
@export var mdef: int = 10
@export var spd: int = 10

# Chances (0.0 a 1.0)
@export var acc: float = 0.85
@export var eva: float = 0.10
@export var crit: float = 0.10
@export var extra_attack: float = 0.08
@export var counter: float = 0.08
@export var parry: float = 0.06

# "S", "M", "L"
@export var weapon_range: String = "S"
@export var personality: String = "cautious"

# ===== Visual =====
@export var sprite_frames: SpriteFrames
@export var sprite_scale: float = 1.0
@export var sprite_offset: Vector2 = Vector2.ZERO
@export var flip_h: bool = false

# ===== Anim names (StringName = melhor/performance e evita typo) =====
@export var idle_anim: StringName = &"idle"
@export var attack_anim: StringName = &"attack"
@export var crit_anim: StringName = &"crit"
@export var extra_attack_anim: StringName = &"attack2"
@export var evade_anim: StringName = &"evade"
@export var parry_anim: StringName = &"parry"
@export var counter_anim: StringName = &"counter"
@export var hit_anim: StringName = &"hit"
@export var die_anim: StringName = &"die"
