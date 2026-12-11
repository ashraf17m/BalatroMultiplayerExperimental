-- Contains game hooks and monkey-patches for multiplayer flow.
-- Overrides Game methods like update_draw_to_hand, update_hand_played, update_new_round, etc.

local trace_runtime_event = (MP.UTILS and MP.UTILS.trace_runtime_event) or function() end
local match_domain = MP.DOMAIN and MP.DOMAIN.MATCH or {}
local teams_domain = MP.DOMAIN and MP.DOMAIN.TEAMS or {}

local function transition_to_state(state, state_complete)
	if state_complete ~= nil then
		G.STATE_COMPLETE = state_complete
	end
	G.STATE = state
end

local function is_coop_run_active()
	return MP.is_coop_run and MP.is_coop_run()
end

local function is_team_cooperative_blind()
	return not is_coop_run_active()
		and not not (teams_domain.is_cooperative_blind and teams_domain.is_cooperative_blind())
end

local function is_cooperative_server_blind()
	return is_coop_run_active()
		or is_team_cooperative_blind()
		or (MP.is_coop_blind and MP.is_coop_blind())
end

local function to_insane_score(value)
	if not (MP.INSANE_INT and MP.INSANE_INT.from_string) then
		return nil
	end
	if type(value) == "table" then
		if value.coefficient ~= nil or value.coeffiocient ~= nil or value.exponent ~= nil or value.e_count ~= nil then
			return value
		end
	end

	local ok, score = pcall(MP.INSANE_INT.from_string, tostring(value or "0"))
	if not ok then
		return nil
	end
	return score
end

local function is_cooperative_blind_already_cleared_locally()
	if not (
		teams_domain.get_cooperative_blind_score
		and teams_domain.get_cooperative_blind_target
		and MP.INSANE_INT
		and MP.INSANE_INT.greater_than
	) then
		return false
	end

	local score = teams_domain.get_cooperative_blind_score()
	if not score then
		return false
	end

	local target = teams_domain.get_cooperative_blind_target()

	target = to_insane_score(target)
	if not target then
		return false
	end

	local ok_compare, target_is_greater = pcall(MP.INSANE_INT.greater_than, target, score)
	return ok_compare and not target_is_greater
end

local is_offline_replay = MP.is_offline_replay

local function is_cooperative_round_ended()
	if not MP.GAME then
		return false
	end
	if MP.GAME.end_coop_blind then
		return true
	end
	-- Offline replay has no server to raise end_coop_blind, so resolve cooperative
	-- blinds from the reconstructed shared score (local chips + teammate ENEMY_INFO).
	-- The local-clear check self-guards to cooperative contexts, so other modes are unaffected.
	if (is_team_cooperative_blind() or is_offline_replay())
		and is_cooperative_blind_already_cleared_locally() then
		return true
	end
	return false
end

-- Presentation-only journal entries may interleave between round end and CASH_OUT.
local REPLAY_COSMETIC_BYPRODUCTS = {
	ENEMY_LOCATION = true,
	SOLD_JOKER = true,
	SPENT_LAST_SHOP = true,
}

local function replay_find_cash_out_ahead(immediate_only)
	if not is_offline_replay() then
		return false
	end
	local actions = MP.REPLAY.data and MP.REPLAY.data.actions
	if type(actions) ~= "table" then
		return false
	end
	local spec = MP.SPECTATOR
	local exec = MP.REPLAY_EXECUTOR
	local floor_step = math.max(
		tonumber(spec and spec.current_step) or 0,
		tonumber(exec and exec.executing_step) or 0
	)
	local start_index = math.max(1, tonumber(MP.REPLAY.next_action_index) or 1)
	for index = start_index, #actions do
		local action = actions[index]
		local seq = tonumber(action and action.sequence) or index
		if seq > floor_step then
			local action_type = action and action.type
			if action_type == "CASH_OUT" then
				return action.settled ~= false
			elseif action_type == "SELECT_BLIND" or action_type == "SKIP_BLIND" then
				return false
			elseif immediate_only and action_type and not REPLAY_COSMETIC_BYPRODUCTS[action_type] then
				return false
			end
		end
	end
	return false
end

local function replay_round_has_cash_out_ahead()
	return replay_find_cash_out_ahead(false)
end

local function replay_round_should_enter_new_round()
	if not is_offline_replay() then
		return false
	end
	if is_cooperative_server_blind() and is_cooperative_round_ended() then
		return true
	end
	local exec = MP.REPLAY_EXECUTOR
	local queue = exec and exec.queue
	if type(queue) == "table" and #queue > 0 then
		local draining_head = exec.executing_step ~= nil and queue[1] and queue[1].step == exec.executing_step
		if #queue > (draining_head and 1 or 0) then
			return false
		end
	end
	return replay_find_cash_out_ahead(true)
end

-- Offline replay has no server to decide the round, so resolve win/loss locally:
-- co-op checks shared score, PvP compares opponent's recorded score, and any
-- recorded CASH_OUT ahead proves the live match survived this blind (extra life
-- or death_on_round_loss == false) rather than ending in terminal game over.
function MP.replay_end_round_game_over()
	local coop = is_cooperative_server_blind()
	local pvp = MP.is_pvp_boss and MP.is_pvp_boss() or false
	local game_over
	if coop and is_cooperative_blind_already_cleared_locally() then
		game_over = false
	elseif pvp and MP.UI and MP.UI.get_pvp_score_to_beat then
		local pvp_int = MP.UI.get_pvp_score_to_beat()
		if pvp_int and MP.INSANE_INT and MP.INSANE_INT.greater_than then
			local local_score = to_insane_score(G.GAME.chips) or MP.INSANE_INT.empty()
			game_over = MP.INSANE_INT.greater_than(pvp_int, local_score)
		else
			game_over = to_big(G.GAME.chips) < to_big(G.GAME.blind.chips)
		end
	else
		game_over = to_big(G.GAME.chips) < to_big(G.GAME.blind.chips)
	end
	if game_over and replay_round_has_cash_out_ahead() then
		if MP.GAME then
			MP.GAME.round_failed = true
		end
		game_over = false
	end
	if MP.UTILS and MP.UTILS.trace_gameplay then
		MP.UTILS.trace_gameplay("replay", "end_round_decision", {
			game_over = game_over, chips = G.GAME.chips,
			blind_chips = G.GAME.blind and G.GAME.blind.chips, coop = coop, pvp = pvp,
		})
	end
	return game_over
end

local function enter_coop_new_round(options)
	options = options or {}

	if options.unhighlight_hand and G.hand then
		G.hand:unhighlight_all()
	end

	-- Leave hand and discard in place. Vanilla evaluate_round pays gold cards,
	-- blue seals, and other end-of-round effects from those areas.
	local state_complete = (options.state_complete ~= nil) and options.state_complete or false
	transition_to_state(G.STATES.NEW_ROUND, state_complete)
	trace_runtime_event("run_flow.enter_coop_new_round", {
		lost = not not (MP.GAME and MP.GAME.end_coop_lost),
		hands_left = G.GAME and G.GAME.current_round and G.GAME.current_round.hands_left,
	})

	if match_domain.clear_end_coop_blind then
		match_domain.clear_end_coop_blind()
	end
	if MP.GAME then
		MP.GAME.end_coop_blind = false
		MP.GAME.end_coop_lost = false
	end
end

MP.enter_coop_new_round = enter_coop_new_round

local function enter_pvp_new_round(options)
	options = options or {}

	if options.unhighlight_hand and G.hand then
		G.hand:unhighlight_all()
	end

	if options.draw_to_deck and G.STATE ~= G.STATES.NEW_ROUND then
		if G.FUNCS and G.FUNCS.draw_from_hand_to_deck then
			G.FUNCS.draw_from_hand_to_deck()
		end
		if G.FUNCS and G.FUNCS.draw_from_discard_to_deck then
			G.FUNCS.draw_from_discard_to_deck()
		end
	end

	if G.GAME and G.GAME.blind and (G.GAME.blind.pvp or (MP.is_pvp_boss and MP.is_pvp_boss())) and MP.UI and MP.UI.get_pvp_score_to_beat then
		local pvp_int, pvp_text = MP.UI.get_pvp_score_to_beat()
		if pvp_text and pvp_text ~= "" and pvp_text ~= "0" then
			G.GAME.blind.chip_text = pvp_text
			if pvp_int and MP.INSANE_INT then
				G.GAME.blind.chips = MP.INSANE_INT.to_safe_number(pvp_int) or G.GAME.blind.chips
			else
				local num = tonumber((string.gsub(tostring(pvp_text), ",", "")))
				if num then G.GAME.blind.chips = num end
			end
		end
	end

	transition_to_state(G.STATES.NEW_ROUND, options.state_complete)
	trace_runtime_event("run_flow.enter_pvp_new_round", { draw_to_deck = options.draw_to_deck == true, end_pvp = not not MP.GAME.end_pvp, hands_left = G.GAME.current_round.hands_left, state_complete = G.STATE_COMPLETE, unhighlight_hand = options.unhighlight_hand == true })

	if match_domain.clear_end_pvp then
		match_domain.clear_end_pvp()
	end
	if MP.GAME then
		MP.GAME.end_pvp = false
		MP.GAME.pvp_deck_out_waiting = false
	end
end

MP.enter_pvp_new_round = enter_pvp_new_round

local function is_first_blind_draw_to_hand()
	return not G.STATE_COMPLETE
		and G.GAME.current_round.hands_played == 0
		and G.GAME.current_round.discards_used == 0
		and G.GAME.facing_blind
end

local function should_prepare_first_blind_draw_to_hand()
	return MP.in_match_context and MP.in_match_context() and is_first_blind_draw_to_hand()
end

local function update_pvp_blind_hud_after_intro(target_hud)
	local hud_blind = G and G.HUD_blind or nil
	if not (hud_blind and (not target_hud or hud_blind == target_hud) and MP.is_pvp_boss and MP.is_pvp_boss()) then
		return
	end
	if not (MP.UI and MP.UI.using_standings_blind_hud and MP.UI.using_standings_blind_hud()) then
		local name = hud_blind.get_UIE_by_ID and hud_blind:get_UIE_by_ID("HUD_blind_name")
		if name and name.config and name.config.object and name.config.object.pop_out then
			name.config.object:pop_out(0)
		end
	end
	if MP.UI and MP.UI.update_blind_HUD then
		MP.UI.update_blind_HUD()
	end
	G.E_MANAGER:add_event(Event({
		trigger = "after",
		delay = 0.45,
		blockable = false,
		func = function()
			if G and G.HUD_blind == hud_blind and MP.is_pvp_boss and MP.is_pvp_boss()
				and MP.UI and MP.UI.update_primary_opponent_blind_name then
				MP.UI.update_primary_opponent_blind_name(true)
			end
			return true
		end,
	}))
end

local function queue_pvp_blind_intro_hud_update()
	local target_hud = G and G.HUD_blind or nil
	G.E_MANAGER:add_event(Event({
		trigger = "after",
		delay = 1,
		blockable = false,
		func = function()
			update_pvp_blind_hud_after_intro(target_hud)
			return true
		end,
	}))
end

local function unlock_pincher_for_pvp_blind()
	if match_domain.set_pincher_unlocked then
		match_domain.set_pincher_unlocked()
	end
end

local function play_asteroid_send_sequence(asteroid_count)
	delay(0.8)
	update_hand_text({ sound = "button", volume = 0.7, pitch = 0.8, delay = 0.3 }, {
		handname = localize("k_asteroids"),
		chips = localize("k_amount_short"),
		mult = asteroid_count,
	})
	delay(0.6)
	local send = 0
	for i = 1, asteroid_count do
		local perc = asteroid_count - send
		G.E_MANAGER:add_event(Event({
			func = function()
				play_sound("tarot1", 0.9 + (perc / 10), 1)
				return true
			end,
		}))
		send = send + 1
		update_hand_text({ delay = 0 }, { mult = asteroid_count - send })
		delay(0.2)
	end
	G.E_MANAGER:add_event(Event({
		func = function()
			for i = 1, asteroid_count do
				MP.ACTIONS.asteroid()
			end
			return true
		end,
	}))
	delay(0.7)
	update_hand_text(
		{ sound = "button", volume = 0.7, pitch = 1.1, delay = 0 },
		{ mult = 0, chips = 0, handname = "", level = "" }
	)
end

local function consume_and_send_match_asteroids()
	if MP.GAME.asteroids <= 0 then
		return
	end

	local asteroid_count = match_domain.consume_asteroids and match_domain.consume_asteroids() or MP.GAME.asteroids
	play_asteroid_send_sequence(asteroid_count)
end

local function prepare_first_pvp_blind_draw_to_hand()
	G.GAME.blind.pvp = not not G.GAME.round_resets.pvp_blind_choices[G.GAME.blind_on_deck]
	trace_runtime_event("run_flow.prepare_first_blind_draw_to_hand", { blind_on_deck = G.GAME.blind_on_deck, is_pvp_boss = MP.is_pvp_boss(), pvp_flag = G.GAME.blind.pvp })
	if not MP.is_pvp_boss() then
		return
	end

	queue_pvp_blind_intro_hud_update()
	unlock_pincher_for_pvp_blind()
	G.after_pvp = true
	consume_and_send_match_asteroids()
end

local update_draw_to_hand_ref = Game.update_draw_to_hand
function Game:update_draw_to_hand(dt)
	if should_prepare_first_blind_draw_to_hand() then
		prepare_first_pvp_blind_draw_to_hand()
	end
	update_draw_to_hand_ref(self, dt)
end

local function eval_hand_and_jokers()
	if SMODS and SMODS.calculate_end_of_round_effects and G and G.hand then
		SMODS.calculate_end_of_round_effects({
			cardarea = G.hand,
			end_of_round = true,
			beat_boss = G.GAME and G.GAME.blind and G.GAME.blind.boss,
		})
	end
end

local function is_connected_multiplayer_run()
	return MP.LOBBY and MP.LOBBY.client and MP.LOBBY.client.connected and MP.LOBBY.code
end

local function is_spectating_action_sim()
	return MP.SPECTATOR and MP.SPECTATOR.is_spectating
end

local function should_use_server_resolved_hand_played_flow()
	return (is_connected_multiplayer_run() or is_offline_replay()) and MP.is_server_resolved_blind()
end

local function remove_run_buttons_and_shop(game)
	if game.buttons then
		game.buttons:remove()
		game.buttons = nil
	end
	if game.shop then
		game.shop:remove()
		game.shop = nil
	end
end


local function show_wait_for_enemy_hand_text()
	if is_offline_replay() then
		return
	end
	attention_text({
		scale = 0.8,
		text = is_cooperative_server_blind() and "Waiting for players..." or localize("k_wait_enemy"),
		hold = 5,
		align = "cm",
		offset = { x = 0, y = -1.5 },
		major = G.play,
	})
end

local function should_eval_waiting_hand()
	return G.hand.cards[1] and G.STATE == G.STATES.HAND_PLAYED
end

local function should_draw_next_hand_after_play()
	if is_offline_replay() and replay_round_should_enter_new_round() then
		return false
	end
	if is_cooperative_server_blind() then
		return not is_cooperative_round_ended() and G.STATE == G.STATES.HAND_PLAYED
	end
	return not MP.GAME.end_pvp and G.STATE == G.STATES.HAND_PLAYED
end

local function get_current_blind_target()
	if MP.is_pvp_boss and MP.is_pvp_boss() and MP.UI and MP.UI.get_pvp_score_to_beat then
		local score_int, score_text = MP.UI.get_pvp_score_to_beat()
		if score_text and score_text ~= "" and score_text ~= "0" then
			return score_text
		elseif score_int and MP.INSANE_INT and MP.INSANE_INT.to_string then
			return MP.INSANE_INT.to_string(score_int)
		end
	end
	local blind = G.GAME and G.GAME.blind or nil
	return blind and blind.chips or nil
end

local function is_duel_bye_blind()
	return MP.is_duel_bye_blind and MP.is_duel_bye_blind()
end

function MP.handle_duel_bye_round_complete()
	if not is_duel_bye_blind() then
		return false
	end

	if match_domain.mark_duel_bye_waiting then
		match_domain.mark_duel_bye_waiting()
	end

	MP.ACTIONS.play_hand(G.GAME.chips, 0, { blind_target = get_current_blind_target() })

	return true
end

local function should_wait_after_server_resolved_hand()
	return G.GAME.current_round.hands_left < 1
end

local function wait_for_deck_out_resolution(is_coop)
	trace_runtime_event(is_coop and "run_flow.coop_deck_out_wait" or "run_flow.server_resolved_deck_out_wait", {
		blind_chips = G.GAME.blind and G.GAME.blind.chips or nil,
		chips = G.GAME.chips,
	})

	if is_coop then
		MP.GAME.coop_deck_out_waiting = true
	else
		MP.GAME.pvp_deck_out_waiting = true
	end
	MP.GAME.round_ended = false
	MP.GAME.duplicate_end = false
	G.GAME.current_round.hands_left = 0
	G.STATE_COMPLETE = true
	show_wait_for_enemy_hand_text()
	MP.ACTIONS.play_hand(G.GAME.chips or 0, 0, { blind_target = get_current_blind_target() })
	return true
end

local function wait_for_server_resolved_deck_out()
	return wait_for_deck_out_resolution(false)
end

local function resolve_server_hand_played_event()
	trace_runtime_event("run_flow.server_resolved_hand_start", {
		chips = G.GAME.chips,
		end_pvp = not not MP.GAME.end_pvp,
		hands_left = G.GAME.current_round.hands_left,
	})

	MP.ACTIONS.play_hand(G.GAME.chips, G.GAME.current_round.hands_left)
	if should_wait_after_server_resolved_hand() then
		show_wait_for_enemy_hand_text()
		if should_eval_waiting_hand() and not is_cooperative_server_blind() then
			eval_hand_and_jokers()
			G.FUNCS.draw_from_hand_to_discard()
		end
	elseif should_draw_next_hand_after_play() then
		transition_to_state(G.STATES.DRAW_TO_HAND, false)
	end
	return true
end

local function queue_server_hand_played_event()
	G.E_MANAGER:add_event(Event({
		trigger = "immediate",
		func = resolve_server_hand_played_event,
	}))
end

local function should_enter_new_round_from_resolved_hand()
	if not (G.GAME.STOP_USE and G.GAME.STOP_USE > 0) then
		if is_offline_replay() and MP.is_server_resolved_blind() and replay_round_should_enter_new_round() then
			return true
		end
		if is_cooperative_server_blind() then
			return is_cooperative_round_ended()
		end
		return MP.GAME.end_pvp and MP.is_server_resolved_blind()
	end
	return false
end

function MP.check_replay_server_round_end()
	if not (is_offline_replay() and MP.is_server_resolved_blind and MP.is_server_resolved_blind()) then
		return false
	end
	if not (G and G.STATES and (G.STATE == G.STATES.HAND_PLAYED or G.STATE == G.STATES.SELECTING_HAND)) then
		return false
	end
	if not should_enter_new_round_from_resolved_hand() then
		return false
	end
	local unhighlight = G.STATE == G.STATES.SELECTING_HAND
	if is_cooperative_server_blind() then
		enter_coop_new_round({ unhighlight_hand = unhighlight, state_complete = false })
	else
		enter_pvp_new_round({ unhighlight_hand = unhighlight, state_complete = false })
	end
	return true
end

local update_hand_played_ref = Game.update_hand_played
---@diagnostic disable-next-line: duplicate-set-field
function Game:update_hand_played(dt)
	if is_offline_replay() and MP.GAME then
		MP.GAME.force_zero_round_score = false
	end
	if not should_use_server_resolved_hand_played_flow() then
		update_hand_played_ref(self, dt)
		return
	end

	remove_run_buttons_and_shop(self)

	if not G.STATE_COMPLETE then
		G.STATE_COMPLETE = true
		queue_server_hand_played_event()
	end

	if should_enter_new_round_from_resolved_hand() then
		if is_cooperative_server_blind() then
			enter_coop_new_round({ state_complete = false })
		else
			enter_pvp_new_round({ state_complete = false })
		end
	end
end

local function should_force_current_round_failure()
	return not MP.GAME.round_failed
		and to_big(G.GAME.chips) < to_big(G.GAME.blind.chips)
		and not MP.is_server_resolved_blind()
end

local function is_survival_final_life()
	return (MP.is_survival_gamemode and MP.is_survival_gamemode()) and (tonumber(MP.GAME.lives) == 1)
end

local function mark_wait_for_enemy_furthest_blind_if_available()
	if match_domain.set_wait_for_enemy_furthest_blind then
		match_domain.set_wait_for_enemy_furthest_blind(is_survival_final_life())
	end
end

local function fail_current_round_if_needed()
	if not should_force_current_round_failure() then
		return
	end

	trace_runtime_event("run_flow.fail_round_send", { blind_chips = G.GAME.blind.chips, chips = G.GAME.chips, hands_played = G.GAME.current_round.hands_played, survival_final_life = is_survival_final_life() })

	MP.GAME.round_failed = true

	mark_wait_for_enemy_furthest_blind_if_available()
	MP.ACTIONS.fail_round(G.GAME.current_round.hands_played)
end

local function should_wait_for_enemy_furthest_blind()
	return MP.is_survival_gamemode and MP.is_survival_gamemode() and MP.GAME.wait_for_enemys_furthest_blind
end

local function wait_for_enemy_to_reach_blind()
	trace_runtime_event("run_flow.wait_for_enemy_furthest_blind", { furthest_blind = MP.GAME.furthest_blind, lives = MP.GAME.lives })

	G.STATE_COMPLETE = true
	G.FUNCS.draw_from_hand_to_discard()
	attention_text({
		scale = 0.8,
		text = localize("k_wait_enemy_reach_this_blind"),
		hold = 5,
		align = "cm",
		offset = { x = 0, y = -1.5 },
		major = G.play,
	})
end

local function should_handle_zero_hand_deck_out()
	return MP.in_match_context and MP.in_match_context()
		and G.GAME.current_round.hands_played == 0
		and G.GAME.current_round.discards_used > 0
		and MP.LOBBY.config.gamemode ~= "gamemode_mp_survival"
end

local function should_wait_for_cooperative_deck_out_resolution()
	return should_handle_zero_hand_deck_out()
		and is_cooperative_server_blind()
		and not MP.GAME.coop_deck_out_waiting
		and not MP.GAME.coop_deck_out_resolved
end

local function wait_for_cooperative_deck_out_resolution()
	return wait_for_deck_out_resolution(true)
end

local function should_release_cooperative_deck_out_resolution()
	return (is_cooperative_round_ended() or replay_round_should_enter_new_round())
		and MP.GAME.coop_deck_out_waiting
end

local function release_cooperative_deck_out_resolution()
	MP.GAME.coop_deck_out_waiting = false
	MP.GAME.coop_deck_out_resolved = true
	MP.GAME.round_ended = false
	MP.GAME.duplicate_end = false
	G.STATE_COMPLETE = false
end

local function finish_resolved_cooperative_deck_out()
	release_cooperative_deck_out_resolution()
	transition_to_state(G.STATES.NEW_ROUND, false)
	return true
end

local function finish_locally_cleared_cooperative_deck_out()
	trace_runtime_event("run_flow.coop_deck_out_locally_cleared", {
		chips = G.GAME.chips,
		blind_chips = G.GAME.blind and G.GAME.blind.chips or nil,
	})

	MP.ACTIONS.play_hand(G.GAME.chips or 0, 0, { blind_target = get_current_blind_target() })
	return finish_resolved_cooperative_deck_out()
end

local function should_finish_locally_cleared_cooperative_deck_out()
	return should_wait_for_cooperative_deck_out_resolution()
		and is_cooperative_blind_already_cleared_locally()
end

function MP.release_cooperative_deck_out_resolution()
	if not (MP.GAME and MP.GAME.coop_deck_out_waiting) then
		return false
	end

	return finish_resolved_cooperative_deck_out()
end

local function should_use_multiplayer_new_round_flow()
	return MP.in_match_context and MP.in_match_context() and not G.STATE_COMPLETE
end

local update_new_round_ref = Game.update_new_round
function Game:update_new_round(dt)
	local releasing_coop_deck_out = should_release_cooperative_deck_out_resolution()
	if releasing_coop_deck_out then
		release_cooperative_deck_out_resolution()
	end

	if MP.GAME and MP.GAME.end_coop_blind and is_cooperative_server_blind() then
		enter_coop_new_round({
			state_complete = false,
		})
	elseif (MP.GAME.end_pvp or (is_offline_replay() and MP.GAME.pvp_deck_out_waiting and replay_round_should_enter_new_round()))
		and MP.is_server_resolved_blind() and not is_coop_run_active() then
		enter_pvp_new_round({
			draw_to_deck = true,
			state_complete = false,
		})
	end
	if should_use_multiplayer_new_round_flow() then
		fail_current_round_if_needed()

		-- Spectator and replay simulate this client's round-end, not a wait for
		-- another player. Survival / coop "wait for enemy" would freeze
		-- playback; a lost round still uses the MP failed-blind payout.
		if is_spectating_action_sim() or (MP.REPLAY and MP.REPLAY.is_playing) then
			update_new_round_ref(self, dt)
			return
		end
		if should_wait_for_enemy_furthest_blind() then
			wait_for_enemy_to_reach_blind()
		elseif should_finish_locally_cleared_cooperative_deck_out() then
			finish_locally_cleared_cooperative_deck_out()
		elseif should_wait_for_cooperative_deck_out_resolution() then
			wait_for_cooperative_deck_out_resolution()
		else
			update_new_round_ref(self, dt)
		end
		return
	end
	update_new_round_ref(self, dt)
end

local function release_duel_bye_round_eval_wait_if_ready()
	if not (MP.GAME and MP.GAME.duel_bye_waiting and MP.GAME.end_pvp) then
		return false
	end

	if match_domain.clear_duel_bye_waiting then
		match_domain.clear_duel_bye_waiting()
	end
	if match_domain.clear_end_pvp then
		match_domain.clear_end_pvp()
	end
	G.STATE_COMPLETE = false
	return true
end

local function should_wait_for_duel_bye_round_result()
	return MP.GAME
		and MP.GAME.duel_bye_waiting
		and not MP.GAME.end_pvp
end

local function show_wait_for_duel_round_text()
	attention_text({
		scale = 0.8,
		text = "Waiting for duel...",
		hold = 5,
		align = "cm",
		offset = { x = 0, y = -1.5 },
		major = G.play,
	})
end

local update_round_eval_ref = Game.update_round_eval
function Game:update_round_eval(dt)
	release_duel_bye_round_eval_wait_if_ready()
	if should_wait_for_duel_bye_round_result() then
		if not G.STATE_COMPLETE then
			G.STATE_COMPLETE = true
			show_wait_for_duel_round_text()
		end
		return
	end

	update_round_eval_ref(self, dt)
end

local function should_handle_empty_deck_selecting_hand()
	local hands_played = G.GAME and G.GAME.current_round and G.GAME.current_round.hands_played or 0
	return hands_played > 0
		and #G.hand.cards < 1
		and #G.deck.cards < 1
		and #(G.play and G.play.cards or {}) < 1
		and MP.in_match_context and MP.in_match_context()
end

local function handle_empty_deck_selecting_hand()
	trace_runtime_event("run_flow.empty_deck_selecting_hand", { chips = G.GAME.chips, server_resolved_blind = MP.is_server_resolved_blind() })

	G.GAME.current_round.hands_left = 0
	if not MP.is_server_resolved_blind() then
		transition_to_state(G.STATES.NEW_ROUND, false)
	elseif should_use_server_resolved_hand_played_flow() then
		-- Game:update_hand_played dispatches play_hand once on entry to HAND_PLAYED.
		transition_to_state(G.STATES.HAND_PLAYED, false)
	else
		MP.ACTIONS.play_hand(G.GAME.chips, 0)
		transition_to_state(G.STATES.HAND_PLAYED, false)
	end
end

local function should_enter_new_round_after_selecting_hand()
	if is_offline_replay() and MP.is_server_resolved_blind() and replay_round_should_enter_new_round() then
		return true
	end
	if is_cooperative_server_blind() then
		return is_cooperative_round_ended()
	end
	return MP.GAME.end_pvp and MP.is_server_resolved_blind()
end

local update_selecting_hand_ref = Game.update_selecting_hand
function Game:update_selecting_hand(dt)
	if should_handle_empty_deck_selecting_hand() then
		handle_empty_deck_selecting_hand()
		return
	end
	update_selecting_hand_ref(self, dt)

	if should_enter_new_round_after_selecting_hand() then
		if is_cooperative_server_blind() then
			enter_coop_new_round({ unhighlight_hand = true, state_complete = false })
		else
			enter_pvp_new_round({ unhighlight_hand = true, state_complete = false })
		end
	end
end

function MP.handle_duplicate_end()
	if MP.SPECTATOR and MP.SPECTATOR.is_spectating then
		-- round_ended is a local-client latch. Spectators keep it after the
		-- previous target (or previous blind) cashes out, which then aborts
		-- this target's end_round and leaves NEW_ROUND with no cash-out screen.
		-- Do not also abort because leftover round_eval UI exists — that
		-- deadlock skips the button and the spectator retries CASH_OUT forever.
		if MP.GAME then
			MP.GAME.round_ended = false
			MP.GAME.prevent_eval = false
		end
		return false
	end
	if MP.in_match_context and MP.in_match_context() then
		if MP.GAME.round_ended then
			if match_domain.mark_duplicate_end and match_domain.mark_duplicate_end() then
				sendDebugMessage("Duplicate end_round calls prevented.", "MULTIPLAYER")
			end
			return true
		end
	end
	return false
end

function MP.handle_deck_out()
	if should_handle_zero_hand_deck_out() then
		if is_cooperative_server_blind() then
			if is_cooperative_round_ended() then
				return finish_resolved_cooperative_deck_out()
			end
			if MP.GAME.coop_deck_out_resolved then
				return false
			end
			if should_finish_locally_cleared_cooperative_deck_out() then
				return finish_locally_cleared_cooperative_deck_out()
			end
			if should_wait_for_cooperative_deck_out_resolution() then
				return wait_for_cooperative_deck_out_resolution()
			end
			return true
		elseif MP.is_server_resolved_blind() then
			return wait_for_server_resolved_deck_out()
		else
			MP.GAME.round_failed = true
			MP.ACTIONS.fail_round(math.max(1, G.GAME.current_round and G.GAME.current_round.hands_played or 0))
		end
	end
	return false
end
