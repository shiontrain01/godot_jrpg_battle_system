# res://scripts/battle/runtime/battle_director.gd
extends Node
class_name BattleDirector

# =========================
# Signals (pra UI/áudio/log)
# =========================
signal state_changed(state_name: String)
signal log_line(text: String)
signal request_player_commands(pending_units: Array) # BattleUnit[]
signal combo_changed(side: String, points: int)
signal chaos_changed(points: int, threshold: int)
signal battle_ended(result: String) # "victory" / "defeat"

# =========================
# Export (config no Inspector)
# =========================
@export var unit_scene: PackedScene

@export var position_nodes_root: NodePath
@export var units_root: NodePath

# Party defs (arraste .tres aqui)
@export var ally_party: Array[CharacterDef] = []
@export var enemy_party: Array[CharacterDef] = []

# Pool de eventos do caos (arraste .tres)
@export var chaos_events: Array[ChaosEventDef] = []

# Config "Suikoden-like"
@export var retarget_if_dead: bool = true
@export var move_tween_time: float = 0.18

# Combo
@export var combo_gain_attack: int = 10
@export var combo_decay_end_round: int = 10
@export var combo_crescendo_threshold: int = 60
@export var combo_damage_per_50: float = 0.20 # +20% a cada 50 pts

# Link bonus (stun/debuff -> bônus)
@export var link_window_actions: int = 3
@export var link_bonus_mult: float = 0.25 # +25% dmg

# Chaos
@export var chaos_threshold: int = 100
@export var chaos_gain_attack: int = 8
@export var chaos_gain_skill: int = 10
@export var chaos_gain_move: int = 6

# RNG
var rng := RandomNumberGenerator.new()

# =========================
# Estado interno
# =========================
enum State { START, COMMAND, RESOLVE, CHAOS, END }
var state: State = State.START
var busy: bool = false

var allies: Array[BattleUnit] = []
var enemies: Array[BattleUnit] = []

# commands: BattleUnit -> Dictionary
# cmd = { "type": "attack|defend|move|skill|item|unite", "target": BattleUnit, "pos": PositionNode, "data": any }
var commands := {}

# Status mínimo (só pra stun por enquanto)
# statuses[unit] = { "stun": int_turns }
var statuses: Dictionary = {}

# Link marks (target marcado por stun/debuff)
# link_marks[target] = { "side": "ally|enemy", "expires_at": int_action_index }
var link_marks: Dictionary = {}
var action_index: int = 0

# Combo por lado
var combo_points := { "ally": 0, "enemy": 0 }
var combo_members := { "ally": [], "enemy": [] } # Array[BattleUnit]
var crescendo_used_round := { "ally": false, "enemy": false }

# Chaos
var chaos_points: int = 0

# =========================
# Lifecycle
# =========================
func _ready() -> void:
	rng.randomize()
	start_battle()

func start_battle() -> void:
	_emit_state("START")
	_spawn_units()
	_auto_place_units()
	_begin_command_phase()

# =========================
# Spawning / Placement
# =========================
func _spawn_units() -> void:
	allies.clear()
	enemies.clear()
	statuses.clear()
	commands.clear()
	link_marks.clear()
	action_index = 0

	var pos_root: Node = get_node(position_nodes_root)
	var unit_root: Node = get_node(units_root)

	# collect nodes by side
	var ally_nodes := _collect_position_nodes(pos_root, "ally")
	var enemy_nodes := _collect_position_nodes(pos_root, "enemy")

	if ally_party.size() == 0 or enemy_party.size() == 0:
		log_line.emit("⚠️ Arraste ally_party e enemy_party (.tres) no Inspector do BattleDirector.")
		return

	# spawn allies
	for i in range(min(ally_party.size(), ally_nodes.size())):
		var u := _spawn_unit(unit_root, ally_party[i], ally_nodes[i])
		allies.append(u)
		statuses[u] = {"stun": 0}

	# spawn enemies
	for j in range(min(enemy_party.size(), enemy_nodes.size())):
		var e := _spawn_unit(unit_root, enemy_party[j], enemy_nodes[j])
		enemies.append(e)
		statuses[e] = {"stun": 0}

func _spawn_unit(unit_root: Node, defn: CharacterDef, start_node: PositionNode) -> BattleUnit:
	var node: Node = unit_scene.instantiate()
	var u: BattleUnit = node as BattleUnit
	if u == null:
		push_error("Unit Scene root precisa ter o script battle_unit.gd no nó RAIZ do BattleUnit.tscn")
		node.queue_free()
		return null

	unit_root.add_child(u)
	u.setup(defn, start_node)
	u.died.connect(_on_unit_died)
	return u



func _collect_position_nodes(root: Node, side: String) -> Array[PositionNode]:
	var out: Array[PositionNode] = []
	for c in root.get_children():
		if c is PositionNode and c.side == side:
			out.append(c)
		elif c.get_child_count() > 0:
			# permitir que você agrupe PositionNodes em sub-nós
			for g in c.get_children():
				if g is PositionNode and g.side == side:
					out.append(g)
	return out

func _auto_place_units() -> void:
	# reposiciona no início usando personalidade + features do cenário
	var pos_root: Node = get_node(position_nodes_root)
	var ally_nodes := _collect_position_nodes(pos_root, "ally")
	var enemy_nodes := _collect_position_nodes(pos_root, "enemy")

	_place_side(allies, ally_nodes, "ally")
	_place_side(enemies, enemy_nodes, "enemy")

func _place_side(units: Array[BattleUnit], nodes: Array[PositionNode], side: String) -> void:
	# limpa ocupantes (só pra segurança)
	for n in nodes:
		if n.occupant != null:
			n.occupant = null

	# ordena units por "tendência": agressivos primeiro, cautelosos depois, etc.
	var sorted_units := units.duplicate()
	sorted_units.sort_custom(func(a, b):
		return _personality_priority(a) < _personality_priority(b) # menor prioridade vai atrás
	)

	for u in sorted_units:
		if not u.alive:
			continue
		var best := _pick_best_node_for(u, nodes)
		if best != null:
			u.set_position_node(best)

func _personality_priority(u: BattleUnit) -> int:
	var p := (u.defn as CharacterDef).personality
	match p:
		"aggressive": return 0
		"opportunist": return 1
		"defensive": return 2
		"cautious": return 3
		_: return 2

func _pick_best_node_for(u: BattleUnit, nodes: Array[PositionNode]) -> PositionNode:
	var cdef := u.defn as CharacterDef
	var best_score := -999999.0
	var best: PositionNode = null

	for n in nodes:
		if not n.is_free():
			continue
		var s := 0.0

		# preferências por personalidade
		match cdef.personality:
			"cautious":
				s += n.cover * 3
				s += n.elevation * 2
				if n.tags.has("bush"): s += 2
			"defensive":
				s += n.cover * 4
				if n.row_band == "front": s += 1
			"aggressive":
				if n.tags.has("flank"): s += 3
				if n.row_band == "front": s += 2
				s -= n.cover * 0.5
			"opportunist":
				if n.tags.has("flank"): s += 2
				if n.elevation > 0: s += 2
				s += n.cover * 1.0

		# range: L prefere back; S prefere front
		match cdef.weapon_range:
			"L":
				if n.row_band == "back": s += 2
			"S":
				if n.row_band == "front": s += 2

		# leve ruído pra variar
		s += rng.randf_range(-0.2, 0.2)

		if s > best_score:
			best_score = s
			best = n

	return best

# =========================
# Command Phase (batch input)
# =========================
func _begin_command_phase() -> void:
	_emit_state("COMMAND")
	commands.clear()
	crescendo_used_round["ally"] = false
	crescendo_used_round["enemy"] = false

	# inimigos escolhem já
	_build_enemy_commands()

	# pedir comandos do player (UI conecta nesse signal)
	var pending: Array = []
	for a in allies:
		if a.alive and _get_stun(a) == 0:
			pending.append(a)

	request_player_commands.emit(pending)

	# se não tem UI ainda, você pode auto-preencher aqui:
	# _auto_fill_player_commands_for_prototype()

# UI chama isso quando confirmar a ação de um aliado
func submit_player_command(unit: BattleUnit, cmd: Dictionary) -> void:
	if state != State.COMMAND:
		return
	if unit == null or not unit.alive:
		return
	if _get_stun(unit) > 0:
		return

	commands[unit] = cmd

	# quando todos os aliados aptos tiverem comando -> resolve
	if _all_player_commands_ready():
		_begin_resolve_phase()

func _all_player_commands_ready() -> bool:
	for a in allies:
		if a.alive and _get_stun(a) == 0:
			if not commands.has(a):
				return false
	return true

func _build_enemy_commands() -> void:
	for e in enemies:
		if not e.alive: continue
		if _get_stun(e) > 0: continue

		# IA simples: atacar o primeiro vivo
		var t := _pick_first_alive(allies)
		commands[e] = { "type": "attack", "target": t }

func _auto_fill_player_commands_for_prototype() -> void:
	for a in allies:
		if a.alive and _get_stun(a) == 0:
			commands[a] = { "type": "attack", "target": _pick_first_alive(enemies) }
	_begin_resolve_phase()

# =========================
# Resolve Phase (SPD order)
# =========================
func _begin_resolve_phase() -> void:
	_emit_state("RESOLVE")
	if busy: return
	busy = true
	_resolve_round()
	busy = false

	if _check_battle_end():
		_end_battle()
		return

	# chaos checagem (não é todo turno: só quando meter enche)
	if chaos_points >= chaos_threshold:
		_run_chaos_event()

	_end_round_and_next()

func _resolve_round() -> void:
	var queue: Array[BattleUnit] = []
	for u in allies + enemies:
		if u.alive:
			queue.append(u)

	# ordem por SPD (maior primeiro)
	queue.sort_custom(func(a, b):
		return _initiative(a) < _initiative(b) # true => a vai atrás de b
	)

	for actor in queue:
		if not actor.alive: continue
		if _get_stun(actor) > 0:
			log_line.emit("%s está STUN e perde a ação." % (actor.defn as CharacterDef).display_name)
			continue

		var cmd: Dictionary = commands.get(actor, {})
		if cmd.is_empty():
			continue

		action_index += 1
		_execute_command(actor, cmd)

		if _check_battle_end():
			return

func _initiative(u: BattleUnit) -> float:
	var c := u.defn as CharacterDef
	# leve ruído pra desempate (você pode trocar por regra determinística)
	return float(c.spd) + rng.randf_range(0.0, 0.05)

func _execute_command(actor: BattleUnit, cmd: Dictionary) -> void:
	var side := _side_of(actor)

	match cmd.get("type", ""):
		"attack":
			_gain_combo(side, actor, combo_gain_attack)
			_gain_chaos(chaos_gain_attack)
			_do_attack(actor, cmd.get("target", null))
		"defend":
			_gain_chaos(2)
			log_line.emit("%s defende." % (actor.defn as CharacterDef).display_name)
		"move":
			_gain_combo(side, actor, 3)
			_gain_chaos(chaos_gain_move)
			_do_move(actor, cmd.get("pos", null))
		"skill":
			_gain_combo(side, actor, 12)
			_gain_chaos(chaos_gain_skill)
			_do_skill_stub(actor, cmd)
		"item":
			_gain_chaos(4)
			_do_item_stub(actor, cmd)
		"unite":
			_gain_combo(side, actor, 20)
			_gain_chaos(12)
			_do_unite_stub(actor, cmd)
		_:
			# fallback
			_do_attack(actor, cmd.get("target", null))

func _do_move(actor: BattleUnit, dest: PositionNode) -> void:
	if dest == null or not dest.is_free():
		log_line.emit("%s tentou mover, mas posição inválida." % (actor.defn as CharacterDef).display_name)
		return
	# (opcional) validar se pode cruzar lados / distância etc.

	# animação (Godot 4: create_tween)
	var t := create_tween()
	t.tween_property(actor, "global_position", dest.global_position, move_tween_time)
	actor.set_position_node(dest)
	log_line.emit("%s mudou de posição." % (actor.defn as CharacterDef).display_name)

# =========================
# Attack (hit/evasion/counter/multi + combo/link + crescendo)
# =========================
func _do_attack(actor: BattleUnit, target: BattleUnit) -> void:
	target = _validate_or_retarget(actor, target)
	if target == null:
		return

	var a_side := _side_of(actor)
	var t_side := _side_of(target)

	var hit := _roll_hit(actor, target)
	if not hit:
		log_line.emit("%s errou %s." % [(actor.defn as CharacterDef).display_name, (target.defn as CharacterDef).display_name])
		return

	var dmg := _compute_damage(actor, target, a_side)
	target.apply_damage(dmg)
	log_line.emit("%s acertou %s por %d." % [(actor.defn as CharacterDef).display_name, (target.defn as CharacterDef).display_name, dmg])

	# multi-hit simples (inspirado nos "multi attacks")
	var extra_hits := _roll_extra_hits(actor, target)
	for i in range(extra_hits):
		if not actor.alive or not target.alive:
			break
		var dmg2 := int(_compute_damage(actor, target, a_side) * 0.75)
		target.apply_damage(dmg2)
		log_line.emit("↳ Hit extra %d: %s causa %d." % [i + 1, (actor.defn as CharacterDef).display_name, dmg2])

	# counter
	if target.alive and _get_stun(target) == 0 and _roll_counter(target, actor):
		var cdmg := int(max(1, dmg * 0.5))
		actor.apply_damage(cdmg)
		log_line.emit("⚔️ Counter! %s contra-ataca %s (%d)." % [(target.defn as CharacterDef).display_name, (actor.defn as CharacterDef).display_name, cdmg])

	# se matou: crescendo possível
	if not target.alive:
		_try_crescendo(a_side)

func _roll_hit(actor: BattleUnit, target: BattleUnit) -> bool:
	if _get_stun(target) > 0:
		return true # alvo stunado não esquiva

	var a: CharacterDef = actor.defn as CharacterDef
	var d: CharacterDef = target.defn as CharacterDef
	if a == null or d == null:
		return true # fallback seguro (ou push_error e return)

	var cover_penalty: float = 0.0
	if target.position_node != null:
		cover_penalty = float(target.position_node.cover) * 0.08

	var base: float = 0.78
	var spd_term: float = clampf(float(a.spd - d.spd) * 0.02, -0.20, 0.20)
	var chance: float = clampf(base + spd_term - cover_penalty, 0.10, 0.95)

	return rng.randf() <= chance


func _compute_damage(actor: BattleUnit, target: BattleUnit, side: String) -> int:
	var a := actor.defn as CharacterDef
	var d := target.defn as CharacterDef

	var base := 10.0 + float(a.spd) * 0.4

	# combo multiplier (não quebra com ações inimigas)
	var pts: int = int(combo_points[side])
	var mult: float = 1.0 + (floor(float(pts) / 50.0) * float(combo_damage_per_50))
	mult = clamp(mult, 1.0, 2.5)

	# link bonus (stun/debuff chain)
	if _link_active_for(target, side):
		mult += link_bonus_mult

	# cover reduz dano levemente
	if target.position_node != null:
		base *= (1.0 - float(target.position_node.cover) * 0.06)

	var dmg := int(max(1.0, base * mult))
	return dmg

func _roll_extra_hits(actor: BattleUnit, target: BattleUnit) -> int:
	var a: CharacterDef = actor.defn as CharacterDef
	var d: CharacterDef = target.defn as CharacterDef
	if a == null or d == null:
		return 0

	var diff: int = a.spd - d.spd

	# clampf (float) + maxi (int) evitam Variant/inferência ruim
	var chance: float = clampf(0.05 + float(maxi(0, diff)) * 0.02, 0.0, 0.35)

	var hits: int = 0
	if rng.randf() <= chance:
		hits += 1
	if rng.randf() <= chance * 0.5:
		hits += 1
	return hits


func _roll_counter(defender: BattleUnit, attacker: BattleUnit) -> bool:
	var d: CharacterDef = defender.defn as CharacterDef
	if d == null:
		return false

	var chance: float = clampf(0.05 + float(d.spd) * 0.003, 0.0, 0.22)

	# defensivo countera mais
	if d.personality == "defensive":
		chance = clampf(chance + 0.05, 0.0, 0.35)

	return rng.randf() <= chance


# =========================
# Link system (stun/debuff markers)
# =========================
func apply_stun(applier: BattleUnit, target: BattleUnit, turns: int = 1) -> void:
	if target == null or not target.alive:
		return
	statuses[target]["stun"] = max(statuses[target].get("stun", 0), turns)

	# marca link pro lado de quem aplicou
	var side := _side_of(applier)
	link_marks[target] = { "side": side, "expires_at": action_index + link_window_actions }
	log_line.emit("💫 %s aplica STUN em %s." % [(applier.defn as CharacterDef).display_name, (target.defn as CharacterDef).display_name])

func _link_active_for(target: BattleUnit, side: String) -> bool:
	if not link_marks.has(target):
		return false
	var m: Dictionary = link_marks[target]
	if m.get("side", "") != side:
		return false
	return action_index <= int(m.get("expires_at", -1))

# =========================
# Combo / Crescendo
# =========================
func _gain_combo(side: String, actor: BattleUnit, points: int) -> void:
	combo_points[side] = int(combo_points[side]) + points

	var members: Array = combo_members[side]
	if not members.has(actor):
		members.append(actor)
		combo_members[side] = members

	combo_changed.emit(side, combo_points[side])

func _try_crescendo(side: String) -> void:
	if crescendo_used_round[side]:
		return
	if int(combo_points[side]) < combo_crescendo_threshold:
		return

	crescendo_used_round[side] = true
	log_line.emit("🔥 Crescendo (%s)! Ataque em área do combo!" % side)

	var attackers: Array = combo_members[side]
	var victims: Array[BattleUnit] = enemies if side == "ally" else allies

	for a in attackers:
		if a == null or not a.alive:
			continue
		for v in victims:
			if v.alive:
				v.apply_damage(5)

# =========================
# Chaos (meter + 2d20 + momentum bias)
# =========================
func _gain_chaos(points: int) -> void:
	chaos_points += points
	chaos_changed.emit(chaos_points, chaos_threshold)

func _run_chaos_event() -> void:
	_emit_state("CHAOS")
	chaos_points = 0
	chaos_changed.emit(chaos_points, chaos_threshold)

	var roll := _roll_2d20()
	var momentum := _compute_momentum()

	var ev := _pick_weighted_chaos_event(roll, momentum)
	if ev == null:
		log_line.emit("⚠️ Chaos: sem eventos configurados.")
		_emit_state("RESOLVE")
		return

	log_line.emit("🎲 Chaos 2d20=%d → %s" % [roll, ev.display_name])

	# aplica efeito simples
	for a in allies:
		if a.alive and ev.hp_delta_allies != 0:
			if ev.hp_delta_allies < 0: a.apply_damage(-ev.hp_delta_allies)
			else:
				a.hp = min((a.defn as CharacterDef).max_hp, a.hp + ev.hp_delta_allies)
				a.hp_changed.emit(a, a.hp)
	for e in enemies:
		if e.alive and ev.hp_delta_enemies != 0:
			if ev.hp_delta_enemies < 0: e.apply_damage(-ev.hp_delta_enemies)
			else:
				e.hp = min((e.defn as CharacterDef).max_hp, e.hp + ev.hp_delta_enemies)
				e.hp_changed.emit(e, e.hp)

	_emit_state("RESOLVE")

func _roll_2d20() -> int:
	return rng.randi_range(1, 20) + rng.randi_range(1, 20)

func _compute_momentum() -> float:
	var ally_hp: float = 0.0
	var ally_max: float = 0.0
	for a in allies:
		ally_hp += float(a.hp)
		ally_max += float((a.defn as CharacterDef).max_hp)

	var enemy_hp: float = 0.0
	var enemy_max: float = 0.0
	for e in enemies:
		enemy_hp += float(e.hp)
		enemy_max += float((e.defn as CharacterDef).max_hp)

	var ally_denom: float = ally_max
	if ally_denom < 1.0:
		ally_denom = 1.0
	var ar: float = ally_hp / ally_denom

	var enemy_denom: float = enemy_max
	if enemy_denom < 1.0:
		enemy_denom = 1.0
	var er: float = enemy_hp / enemy_denom

	return ar - er


func _pick_weighted_chaos_event(roll: int, momentum: float) -> ChaosEventDef:
	if chaos_events.is_empty():
		return null

	var weights: Array[float] = []
	var total: float = 0.0

	for ev: ChaosEventDef in chaos_events:
		# max() genérico retorna Variant -> use maxf()
		var w: float = maxf(0.0, ev.base_weight)

		if momentum > 0.15:
			if ev.category == "help_enemy" or ev.category == "complication":
				w *= 1.6
			elif ev.category == "help_player":
				w *= 0.6
		elif momentum < -0.15:
			if ev.category == "help_player":
				w *= 1.6
			elif ev.category == "help_enemy":
				w *= 0.6

		if roll >= 30:
			w *= 1.15

		weights.append(w)
		total += w

	if total <= 0.0:
		return chaos_events[0]

	var pick: float = rng.randf() * total
	var acc: float = 0.0

	for i: int in range(chaos_events.size()):
		acc += weights[i]
		if pick <= acc:
			return chaos_events[i]

	return chaos_events[chaos_events.size() - 1]


# =========================
# End round / status tick
# =========================
func _end_round_and_next() -> void:
	# decai combo mas não zera (mantém sensação “campo vivo”)
	combo_points["ally"] = max(0, int(combo_points["ally"]) - combo_decay_end_round)
	combo_points["enemy"] = max(0, int(combo_points["enemy"]) - combo_decay_end_round)
	combo_members["ally"].clear()
	combo_members["enemy"].clear()
	combo_changed.emit("ally", combo_points["ally"])
	combo_changed.emit("enemy", combo_points["enemy"])

	_tick_statuses()
	_begin_command_phase()

func _tick_statuses() -> void:
	for u in statuses.keys():
		if u == null: continue
		var s: Dictionary = statuses[u]
		if s.get("stun", 0) > 0:
			s["stun"] = int(s["stun"]) - 1
		statuses[u] = s

func _get_stun(u: BattleUnit) -> int:
	if not statuses.has(u):
		return 0
	return int(statuses[u].get("stun", 0))

# =========================
# Helpers
# =========================
func _side_of(u: BattleUnit) -> String:
	return "ally" if allies.has(u) else "enemy"


func _pick_first_alive(arr: Array[BattleUnit]) -> BattleUnit:
	for u in arr:
		if u.alive:
			return u
	return null

func _validate_or_retarget(actor: BattleUnit, target: BattleUnit) -> BattleUnit:
	if target != null and target.alive:
		return target
	if not retarget_if_dead:
		return null

	var enemy_list: Array[BattleUnit] = enemies if allies.has(actor) else allies
	return _pick_first_alive(enemy_list)


func _on_unit_died(unit: BattleUnit) -> void:
	if unit.position_node != null:
		unit.position_node.occupant = null

func _check_battle_end() -> bool:
	var any_enemy := false
	for e in enemies:
		if e.alive: any_enemy = true
	var any_ally := false
	for a in allies:
		if a.alive: any_ally = true
	return (not any_enemy) or (not any_ally)

func _end_battle() -> void:
	_emit_state("END")
	var any_enemy := false
	for e in enemies:
		if e.alive: any_enemy = true

	if any_enemy:
		battle_ended.emit("defeat")
	else:
		battle_ended.emit("victory")

func _emit_state(name: String) -> void:
	state_changed.emit(name)
	match name:
		"START": state = State.START
		"COMMAND": state = State.COMMAND
		"RESOLVE": state = State.RESOLVE
		"CHAOS": state = State.CHAOS
		"END": state = State.END

# =========================
# Stubs (pra você plugar depois)
# =========================
func _do_skill_stub(actor: BattleUnit, cmd: Dictionary) -> void:
	# Aqui você pluga Runes/Skills, custos, efeitos e também pode chamar apply_stun(...)
	log_line.emit("%s usou SKILL (stub)." % (actor.defn as CharacterDef).display_name)

func _do_item_stub(actor: BattleUnit, cmd: Dictionary) -> void:
	log_line.emit("%s usou ITEM (stub)." % (actor.defn as CharacterDef).display_name)

func _do_unite_stub(actor: BattleUnit, cmd: Dictionary) -> void:
	log_line.emit("%s tentou UNITE (stub)." % (actor.defn as CharacterDef).display_name)
