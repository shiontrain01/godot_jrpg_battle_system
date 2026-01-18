# res://scripts/battle/runtime/battle_unit.gd
extends Node2D
class_name BattleUnit

signal hp_changed(unit: BattleUnit, new_hp: int)
signal died(unit: BattleUnit)

@export var defn: CharacterDef

@onready var anim: AnimatedSprite2D = $anim

var hp: int = 0
var alive: bool = true
var position_node: PositionNode = null

var _action_locked: bool = false


func setup(character_def: CharacterDef, start_node: PositionNode) -> void:
	defn = character_def
	hp = defn.max_hp
	alive = true

	_apply_visual()
	set_position_node(start_node)
	play_idle()


func _apply_visual() -> void:
	if defn == null or anim == null:
		return

	if defn.sprite_frames != null:
		anim.sprite_frames = defn.sprite_frames  # SpriteFrames guarda animações/frames :contentReference[oaicite:1]{index=1}

	# Node2D.scale é Vector2; aqui usamos escala uniforme (float -> Vector2). :contentReference[oaicite:2]{index=2}
	anim.scale = Vector2.ONE * float(defn.sprite_scale)
	anim.position = defn.sprite_offset
	anim.flip_h = defn.flip_h


func set_position_node(node: PositionNode) -> void:
	if position_node != null:
		position_node.occupant = null
	position_node = node
	node.occupant = self
	global_position = node.global_position


func move_to_position_node(dest: PositionNode, seconds: float) -> void:
	# versão sem await (se quiser await, use move_to_position_node_and_wait)
	if dest == null:
		return
	set_position_node(dest)
	global_position = dest.global_position


func move_to_position_node_and_wait(dest: PositionNode, seconds: float) -> void:
	if dest == null:
		return
	set_position_node(dest)

	var t := create_tween()
	t.tween_property(self, "global_position", dest.global_position, seconds)
	await t.finished  # Tween.finished existe; não emite em loop infinito :contentReference[oaicite:3]{index=3}


func apply_damage(amount: int) -> void:
	if not alive:
		return

	hp = maxi(0, hp - amount)
	hp_changed.emit(self, hp)

	if hp == 0:
		alive = false
		# não await aqui pra não travar lógica; BattleDirector pode chamar versão await se quiser
		play_die()
		died.emit(self)
	else:
		play_hit()


# =========================
# Helpers base de animação
# =========================
func _has_anim(name: StringName) -> bool:
	return anim != null and anim.sprite_frames != null and anim.sprite_frames.has_animation(name)


func _play_best(preferred: StringName, fallbacks: Array[StringName]) -> StringName:
	# retorna o nome da animação realmente tocada, ou &"" se não tocou nada
	if _has_anim(preferred):
		anim.play(preferred)
		return preferred

	for f in fallbacks:
		if _has_anim(f):
			anim.play(f)
			return f

	return &""


func _estimate_anim_seconds(anim_name: StringName) -> float:
	# fallback se você deixar loop ligado e animation_finished nunca vier.
	# SpriteFrames expõe fps e contagem de frames por animação. :contentReference[oaicite:4]{index=4}
	if anim == null or anim.sprite_frames == null:
		return 0.0

	var sf := anim.sprite_frames
	var frames := sf.get_frame_count(anim_name)
	var fps := sf.get_animation_speed(anim_name)
	if fps <= 0.0:
		fps = 10.0
	return float(frames) / fps


func _wait_anim_end(anim_name: StringName) -> void:
	# IMPORTANTE: animation_finished não emite se a animação estiver em loop :contentReference[oaicite:5]{index=5}
	if anim == null or anim_name == &"":
		return

	var sf := anim.sprite_frames
	if sf != null and sf.get_animation_loop(anim_name):
		# fallback: espera 1 “ciclo” aproximado e segue (senão trava o turno)
		var sec := _estimate_anim_seconds(anim_name)
		if sec > 0.0:
			await get_tree().create_timer(sec).timeout
	else:
		await anim.animation_finished


func _play_action_and_wait(preferred: StringName, fallbacks: Array[StringName], return_to_idle: bool = true) -> void:
	if _action_locked or anim == null:
		return
	_action_locked = true

	var played := _play_best(preferred, fallbacks)
	await _wait_anim_end(played)

	if return_to_idle and alive:
		play_idle()

	_action_locked = false


# =========================
# Ações: versões instant + versões await
# =========================
func play_idle() -> void:
	if anim == null:
		return
	_play_best(defn.idle_anim, [&"idle", &"default"])


func play_attack() -> void:
	if anim == null:
		return
	_play_best(defn.attack_anim, [&"attack", &"normalAttack"])


func play_crit() -> void:
	if anim == null:
		return
	_play_best(defn.crit_anim, [&"crit", &"critical", &"attack"])


func play_attack_again() -> void:
	if anim == null:
		return
	_play_best(defn.extra_attack_anim, [&"attack2", &"attack_again", &"attack"])


func play_evade() -> void:
	if anim == null:
		return
	_play_best(defn.evade_anim, [&"evade", &"dodge"])


func play_parry() -> void:
	if anim == null:
		return
	_play_best(defn.parry_anim, [&"parry", &"guard"])


func play_counter() -> void:
	if anim == null:
		return
	_play_best(defn.counter_anim, [&"counter", &"attack"])


func play_hit() -> void:
	if anim == null:
		return
	_play_best(defn.hit_anim, [&"hit", &"hurt"])


func play_die() -> void:
	if anim == null:
		return
	_play_best(defn.die_anim, [&"die", &"dead"])


# --- versões await (pra BattleDirector usar no resolve do turno) ---
func play_attack_and_wait() -> void:
	await _play_action_and_wait(defn.attack_anim, [&"attack", &"normalAttack"], true)

func play_crit_and_wait() -> void:
	await _play_action_and_wait(defn.crit_anim, [&"crit", &"critical", &"attack"], true)

func play_attack_again_and_wait() -> void:
	await _play_action_and_wait(defn.extra_attack_anim, [&"attack2", &"attack_again", &"attack"], true)

func play_evade_and_wait() -> void:
	await _play_action_and_wait(defn.evade_anim, [&"evade", &"dodge"], true)

func play_parry_and_wait() -> void:
	await _play_action_and_wait(defn.parry_anim, [&"parry", &"guard"], true)

func play_counter_and_wait() -> void:
	await _play_action_and_wait(defn.counter_anim, [&"counter", &"attack"], true)

func play_hit_and_wait() -> void:
	await _play_action_and_wait(defn.hit_anim, [&"hit", &"hurt"], true)

func play_die_and_wait() -> void:
	await _play_action_and_wait(defn.die_anim, [&"die", &"dead"], false)
