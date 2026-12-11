MP.SPECTATOR = MP.SPECTATOR or {}

local json = require("json")
local SPECTATOR = MP.SPECTATOR
local BALATRO = MP.PLATFORM and MP.PLATFORM.BALATRO or {}

-- Vanilla calls save_run() while building the round-eval screen. A spectator
-- has no run of their own, so persisting the spectated board into the local
-- profile is wrong at best and can error mid-event (which kills the queued
-- chain that materializes the eval screen, leaving a blank board).
local save_run_ref = save_run
function save_run(...)
	if SPECTATOR.is_spectating then
		return nil
	end
	return save_run_ref(...)
end

SPECTATOR.is_spectating = false
SPECTATOR.is_spectator_role = false
SPECTATOR.target_player_id = nil
SPECTATOR.target_username = "Player"
SPECTATOR.current_step = 0
SPECTATOR.is_catching_up = false
SPECTATOR.is_executing_action = false
SPECTATOR.pending_actions = {}

function SPECTATOR.set_lobby_role(role)
	local is_spec = (role == "spectator")
	SPECTATOR.is_spectator_role = is_spec
	if not is_spec and SPECTATOR.is_spectating then
		SPECTATOR.stop_spectating()
	end
	if MP.LOBBY and MP.LOBBY.client then
		MP.LOBBY.client.role = role
		MP.LOBBY.client.is_spectator = is_spec
	end
	local self_id = (G and G.MP_ID or nil)
	if self_id and MP.LOBBY and MP.LOBBY.players then
		for _, p in ipairs(MP.LOBBY.players) do
			if p.id == self_id then
				p.role = role
				p.is_spectator = is_spec
				if is_spec then
					p.is_ready = false
				end
				break
			end
		end
	end
end

-- Canonical definition of "who can be spectated": another lobby member that is
-- not a spectator and still has lives (nil lives counts as alive).
function SPECTATOR.get_spectatable_players()
	local spectatable = {}
	local players = MP.LOBBY and MP.LOBBY.players or {}
	local self_id = G and G.MP_ID or nil

	for _, player in ipairs(players) do
		local is_spec = MP.is_spectator_player(player)
		local enemy = MP.GAME and MP.GAME.enemies and MP.GAME.enemies[player.id]
		local lives = (enemy and enemy.lives ~= nil and enemy.lives) or player.lives
		if player.id ~= self_id and not is_spec and (lives == nil or tonumber(lives) > 0) then
			spectatable[#spectatable + 1] = player
		end
	end

	if #spectatable == 0 and MP.GAME and MP.GAME.enemies then
		for enemy_id, enemy in pairs(MP.GAME.enemies) do
			if enemy_id ~= self_id and (enemy.lives == nil or tonumber(enemy.lives) > 0) then
				spectatable[#spectatable + 1] = {
					id = enemy_id,
					username = enemy.username or "Player",
					lives = enemy.lives,
				}
			end
		end
	end

	return spectatable
end

local SAFE_REMOVED_BOOSTER = {
	REMOVED = true,
	remove = function() end,
	alignment = { offset = {} },
}

local function safe_remove(obj)
	if obj and obj.remove then
		pcall(obj.remove, obj)
	end
end

local function safe_call(fn, ...)
	if fn then
		pcall(fn, ...)
	end
end

local function remove_ui_box_safely(box_field)
	if G and G[box_field] then
		safe_remove(G[box_field])
		if box_field == "booster_pack" then
			G.booster_pack = SAFE_REMOVED_BOOSTER
			if G.E_MANAGER and G.E_MANAGER.add_event and Event then
				G.E_MANAGER:add_event(Event({
					trigger = "after",
					delay = 0.3,
					blocking = false,
					blockable = false,
					func = function()
						if G and G.booster_pack == SAFE_REMOVED_BOOSTER then
							G.booster_pack = nil
						end
						return true
					end,
				}))
			end
		else
			G[box_field] = nil
		end
	end
end

local function remove_named(name)
	if G and G[name] then
		safe_remove(G[name])
		G[name] = nil
	end
end

local function is_booster_pack_state(state)
	return MP.CANONICAL_STATE and MP.CANONICAL_STATE.is_pack_state and MP.CANONICAL_STATE.is_pack_state(state) or false
end

-- Pack sparkles/stars keep easing after the UIBox is gone; skip_booster
-- is what vanilla uses to fade them. A switch never runs that.
local function teardown_pack_fx()
	remove_ui_box_safely("booster_pack")
	remove_named("booster_pack_sparkles")
	remove_named("booster_pack_stars")
	remove_named("booster_pack_meteors")
	if G then
		G.TAROT_INTERRUPT = nil
	end
	booster_obj = nil
end

local function remove_attention_texts()
	if not (G and G.I and G.I.UIBOX) then
		return
	end
	for i = #G.I.UIBOX, 1, -1 do
		local box = G.I.UIBOX[i]
		if box and box.attention_text then
			safe_remove(box)
		end
	end
end

local function opened_booster_center()
	return SMODS and SMODS.OPENED_BOOSTER and SMODS.OPENED_BOOSTER.config and SMODS.OPENED_BOOSTER.config.center
end

-- Vanilla pack colour is not ease_background_colour_blind(G.STATE). SMODS
-- packs live in SMODS_BOOSTER_OPENED, which that helper treats as a blind
-- (shop-like). Arcana/Celestial/etc. call the center's ease, which maps to
-- TAROT_PACK / PLANET_PACK / ...

local function ease_spectated_pack_background(state)
	local center = opened_booster_center()
	if center and type(center.ease_background_colour) == "function" then
		pcall(center.ease_background_colour, center)
		return
	end
	safe_call(ease_background_colour_blind, state or (G and G.STATE))
end

-- Must run after the last clear_queue on a switch. Vanilla eases from
-- G.GAME.blind.name; parking with set_blind(nil) is what drops the old boss.
local function refresh_spectated_blind_backdrop(state)
	remove_attention_texts()
	state = tonumber(state) or state or (G and G.STATE)
	if is_booster_pack_state(state) then
		ease_spectated_pack_background(state)
		return
	end
	safe_call(ease_background_colour_blind, state)
end

-- Pack-return is per snapshot/target. G.GAME.PACK_INTERRUPT survives a
-- switch even after SPECTATOR.pack_interrupt is cleared, and the viewport
-- tick then rebuilds a shop onto whoever we switched to.
local function clear_pack_return_latch()
	SPECTATOR.pack_interrupt = nil
	SPECTATOR._handling_pack_exit = nil
	if G and G.GAME then
		G.GAME.PACK_INTERRUPT = nil
	end
end

-- Removes overlay surfaces on a target switch. A pack snapshot keeps an
-- already-open shop so vanilla can park/unpark it instead of rolling a new one.
local function teardown_spectated_overlays(opts)
	if not G then
		return
	end
	opts = opts or {}
	remove_attention_texts()
	teardown_pack_fx()
	if SMODS then
		SMODS.OPENED_BOOSTER = nil
	end
	remove_ui_box_safely("deck_preview")
	remove_ui_box_safely("round_eval")
	if not opts.keep_shop then
		remove_ui_box_safely("shop")
		remove_ui_box_safely("SHOP_SIGN")
	end
	remove_ui_box_safely("blind_select")
	remove_ui_box_safely("blind_prompt_box")
	if G.OVERLAY_MENU and G.OVERLAY_MENU.is_mp_end_game_overlay then
		safe_remove(G.OVERLAY_MENU)
		G.OVERLAY_MENU = nil
	end
end

-- Vanilla parks the plaque with set_blind(nil), which also clears the
-- previous boss name so the room colour is no longer that blind.
local function park_blind_hud()
	local blind = G and G.GAME and G.GAME.blind
	safe_call(blind and blind.set_blind, blind, nil, nil, true)
end

local function wipe_card_area(area)
	if not (area and area.cards) then
		return
	end
	for i = #area.cards, 1, -1 do
		local card = area.cards[i]
		safe_remove(card)
	end
	area.cards = {}
	if area.highlighted then
		area.highlighted = {}
	end
end

local DEFAULT_HANDS = {
	["Flush Five"] = { level = 1, order = 1, mult = 14, chips = 160, s_mult = 3, s_chips = 50, l_mult = 3, l_chips = 50, played = 0, played_this_round = 0, visible = false },
	["Flush House"] = { level = 1, order = 2, mult = 14, chips = 140, s_mult = 4, s_chips = 40, l_mult = 4, l_chips = 40, played = 0, played_this_round = 0, visible = false },
	["Five of a Kind"] = { level = 1, order = 3, mult = 12, chips = 120, s_mult = 3, s_chips = 35, l_mult = 3, l_chips = 35, played = 0, played_this_round = 0, visible = false },
	["Straight Flush"] = { level = 1, order = 4, mult = 8, chips = 100, s_mult = 4, s_chips = 40, l_mult = 4, l_chips = 40, played = 0, played_this_round = 0, visible = false },
	["Four of a Kind"] = { level = 1, order = 5, mult = 7, chips = 60, s_mult = 3, s_chips = 30, l_mult = 3, l_chips = 30, played = 0, played_this_round = 0, visible = true },
	["Full House"] = { level = 1, order = 6, mult = 4, chips = 40, s_mult = 2, s_chips = 25, l_mult = 2, l_chips = 25, played = 0, played_this_round = 0, visible = true },
	["Flush"] = { level = 1, order = 7, mult = 4, chips = 35, s_mult = 2, s_chips = 15, l_mult = 2, l_chips = 15, played = 0, played_this_round = 0, visible = true },
	["Straight"] = { level = 1, order = 8, mult = 4, chips = 30, s_mult = 3, s_chips = 30, l_mult = 3, l_chips = 30, played = 0, played_this_round = 0, visible = true },
	["Three of a Kind"] = { level = 1, order = 9, mult = 3, chips = 30, s_mult = 2, s_chips = 20, l_mult = 2, l_chips = 20, played = 0, played_this_round = 0, visible = true },
	["Two Pair"] = { level = 1, order = 10, mult = 2, chips = 20, s_mult = 1, s_chips = 20, l_mult = 1, l_chips = 20, played = 0, played_this_round = 0, visible = true },
	["Pair"] = { level = 1, order = 11, mult = 2, chips = 10, s_mult = 1, s_chips = 15, l_mult = 1, l_chips = 15, played = 0, played_this_round = 0, visible = true },
	["High Card"] = { level = 1, order = 12, mult = 1, chips = 5, s_mult = 1, s_chips = 10, l_mult = 1, l_chips = 10, played = 0, played_this_round = 0, visible = true },
}

local function get_default_hands()
	if G and G.init_game_object then
		local ok, obj = pcall(function() return G:init_game_object() end)
		if ok and type(obj) == "table" and type(obj.hands) == "table" then
			return obj.hands
		end
	end
	return DEFAULT_HANDS
end

local function reset_hands_to_base()
	if not (G and G.GAME) then
		return
	end
	local base_hands = get_default_hands()
	G.GAME.hands = G.GAME.hands or {}
	for k in pairs(G.GAME.hands) do
		if not base_hands[k] then
			G.GAME.hands[k] = nil
		end
	end
	for name, data in pairs(base_hands) do
		G.GAME.hands[name] = G.GAME.hands[name] or {}
		for k, v in pairs(data) do
			G.GAME.hands[name][k] = v
		end
	end
end

local function reset_draw_and_interrupt_state()
	if SMODS then
		SMODS.cards_to_draw = nil
		SMODS.draw_queued = nil
		SMODS.drawn_cards = nil
	end
	if G then
		G.TAROT_INTERRUPT = nil
		G.STATE_COMPLETE = false
		if G.CONTROLLER and G.CONTROLLER.interrupt then
			G.CONTROLLER.interrupt.focus = false
		end
	end
end

local function reset_spectator_game_state()
	if not (G and G.STAGE == G.STAGES.RUN) then
		return
	end

	-- 1. Wipe all active card areas
	if G.play then wipe_card_area(G.play) end
	if G.hand then wipe_card_area(G.hand) end
	if G.jokers then wipe_card_area(G.jokers) end
	if G.consumeables then wipe_card_area(G.consumeables) end
	if G.discard then wipe_card_area(G.discard) end
	if G.deck then wipe_card_area(G.deck) end

	-- 2. Reset poker hands to clean baseline
	reset_hands_to_base()

	-- 3. Reset card slot limits
	if G.consumeables and G.consumeables.config then
		G.consumeables.config.card_limit = 2
		if G.consumeables.config.card_limits then
			G.consumeables.config.card_limits.total_slots = 2
			G.consumeables.config.card_limits.old_slots = 2
		end
	end
	if G.jokers and G.jokers.config then
		G.jokers.config.card_limit = 5
		if G.jokers.config.card_limits then
			G.jokers.config.card_limits.total_slots = 5
			G.jokers.config.card_limits.old_slots = 5
		end
	end
	if G.hand and G.hand.config then
		G.hand.config.card_limit = 8
		if G.hand.config.card_limits then
			G.hand.config.card_limits.total_slots = 8
			G.hand.config.card_limits.old_slots = 8
			G.hand.config.card_limits.base = 8
			G.hand.config.card_limits.mod = 0
		end
	end

	-- 4. Reset round resets, probabilities, discounts, interest cap, vouchers, tags
	if G.GAME then
		if G.GAME.round_resets then
			G.GAME.round_resets.hands = 4
			G.GAME.round_resets.discards = 3
			G.GAME.round_resets.temp_handsize = nil
		end
		if G.GAME.probabilities then
			G.GAME.probabilities.normal = 1
		end
		G.GAME.discount_percent = 0
		G.GAME.interest_cap = 25
		G.GAME.used_vouchers = {}
		if G.GAME.tags then
			for i = #G.GAME.tags, 1, -1 do
				local t = G.GAME.tags[i]
				safe_remove(t)
			end
		end
		G.GAME.tags = {}
		G.GAME.last_tarot_planet = nil
		if G.GAME.current_round then
			G.GAME.current_round.discards_used = 0
			G.GAME.current_round.hands_played = 0
			G.GAME.current_round.discards_left = G.GAME.round_resets and G.GAME.round_resets.discards or 3
			G.GAME.current_round.hands_left = G.GAME.round_resets and G.GAME.round_resets.hands or 4
			G.GAME.current_round.ancient_card = nil
			G.GAME.current_round.idol_card = nil
			G.GAME.current_round.mail_card = nil
			G.GAME.current_round.castle_card = nil
			G.GAME.current_round.used_packs = {}
		end
	end

	-- 5. Clear pending team hand level syncs
	local team_hand_sync = MP.SYNC and MP.SYNC.TEAM_HAND_LEVEL
	safe_call(team_hand_sync and team_hand_sync.clear_pending_syncs)

	-- 6. Clean SMODS draw globals & engine interrupts
	reset_draw_and_interrupt_state()
	clear_pack_return_latch()

	-- 7. Unstick animation / state and reset hand text HUD
	if G.STATES and (G.STATE == G.STATES.HAND_PLAYED or G.STATE == G.STATES.DRAW_TO_HAND) then
		G.STATE = G.STATES.SELECTING_HAND
		G.STATE_COMPLETE = false
	end
	safe_call(update_hand_text, { delay = 0 }, { mult = 0, StatusText = true, chips = 0, handname = "", level = "" })
end

-- Skip-tag / shop packs can still be on screen when the stream already
-- selected a blind. Leaving the overlay up hides the PvP score table.
local function dismiss_leftover_pack()
	if not (G and G.booster_pack and not G.booster_pack.REMOVED) then
		return false
	end
	teardown_pack_fx()
	if SMODS then
		SMODS.OPENED_BOOSTER = nil
	end
	local interrupt = G.GAME and G.GAME.PACK_INTERRUPT
	if G.STATES and interrupt then
		G.STATE = interrupt
	elseif G.STATES then
		G.STATE = G.STATES.BLIND_SELECT
	end
	G.STATE_COMPLETE = false
	return true
end

-- Mid-round draws/scores live in G.E_MANAGER. Switching targets without
-- clearing it lets the previous player's draw events keep firing into the
-- new board (wrong cards, RNG looking "broken").
local function clear_pending_game_events()
	if G and G.E_MANAGER and G.E_MANAGER.clear_queue then
		G.E_MANAGER:clear_queue()
	end
	if G and G.booster_pack == SAFE_REMOVED_BOOSTER then
		G.booster_pack = nil
	end
	if G and G.GAME then
		G.GAME.STOP_USE = 0
	end
	reset_draw_and_interrupt_state()
end

local function reset_inherited_round_latch()
	if not MP.GAME then
		return
	end
	MP.GAME.round_ended = false
	MP.GAME.duplicate_end = false
	MP.GAME.prevent_eval = false
	if MP.DOMAIN and MP.DOMAIN.MATCH and MP.DOMAIN.MATCH.begin_new_round then
		MP.DOMAIN.MATCH.begin_new_round()
	end
end

function SPECTATOR.clear_pending_replay_state()
	MP.REPLAY_EXECUTOR.clear()
	SPECTATOR.pending_actions = {}
	SPECTATOR.is_catching_up = false
	SPECTATOR.last_applied_snapshot = nil
	SPECTATOR.eval_hold = false
end
local clear_pending_replay_state = SPECTATOR.clear_pending_replay_state

local CATCH_UP_TIMEOUT = 8

local function schedule_catch_up_timeout_check()
	if not (BALATRO and BALATRO.queue_event) then
		return
	end
	BALATRO.queue_event({
		trigger = "after",
		delay = 1,
		func = function()
			if SPECTATOR.is_catching_up then
				local requested_at = tonumber(SPECTATOR.catch_up_requested_at)
				if requested_at and (os.clock() - requested_at) > CATCH_UP_TIMEOUT then
					-- Snapshot never arrived. Re-request once (the first push
					-- may have raced the target loading), then give up and
					-- resume direct execution from the latest seen step.
					SPECTATOR.catch_up_retries = (SPECTATOR.catch_up_retries or 0) + 1
					if SPECTATOR.catch_up_retries <= 1
						and MP.ACTIONS and MP.ACTIONS.spectator_request_snapshot
						and SPECTATOR.target_player_id then
						SPECTATOR.catch_up_requested_at = os.clock()
						MP.ACTIONS.spectator_request_snapshot(SPECTATOR.target_player_id)
						schedule_catch_up_timeout_check()
					else
					if SPECTATOR.finish_catch_up then
						SPECTATOR.finish_catch_up()
					else
						SPECTATOR.is_catching_up = false
					end
					end
				else
					schedule_catch_up_timeout_check()
				end
			end
			return true
		end,
	})
end

-- Enter catch-up mode. `send_request` should be false when the server is
-- already about to push a snapshot request to the target (watchTarget and
-- history both trigger a server-side push): sending our own request as well
-- used to produce 2-3 full board rebuilds per switch.
local function request_catch_up_snapshot(send_request)
	SPECTATOR.is_catching_up = true
	SPECTATOR.catch_up_retries = 0
	SPECTATOR.catch_up_requested_at = os.clock()
	if send_request
		and MP.ACTIONS and MP.ACTIONS.spectator_request_snapshot
		and SPECTATOR.target_player_id then
		MP.ACTIONS.spectator_request_snapshot(SPECTATOR.target_player_id)
	end
	schedule_catch_up_timeout_check()
end

local function finish_catch_up()
	local pending = SPECTATOR.pending_actions
	SPECTATOR.is_catching_up = false
	SPECTATOR.pending_actions = {}
	table.sort(pending, function(a, b)
		return (tonumber(a.step) or 0) < (tonumber(b.step) or 0)
	end)
	-- Snapshot is the board after the target's last action. Streamed
	-- steps already covered by that pickup must not run again (a second
	-- reroll is the usual desync).
	for _, action_obj in ipairs(pending) do
		local step = tonumber(action_obj.step)
		if not step or step > SPECTATOR.current_step then
			SPECTATOR.execute_action(action_obj)
		end
	end
end
SPECTATOR.finish_catch_up = finish_catch_up

-- The Cash Out button is NOT part of G.round_eval: vanilla builds it as an
-- anonymous standalone UIBox major'd onto round_eval and keeps no reference
-- (functions/common_events.lua, add_round_eval_row 'bottom'). Removing
-- round_eval therefore orphans it, and its creation event is delayed, so it
-- can even appear AFTER a switch tore the eval screen down. Enforced every
-- tick while spectating: outside eval states neither surface may exist.
function SPECTATOR.remove_stale_eval_surfaces()
	if not G or not G.I then
		return
	end

	-- The mod's lovely patch latches MP.GAME.prevent_eval after the first
	-- eval build of a round and only clears it in player round transitions —
	-- which never run on a spectator, so the latch would block every later
	-- eval screen (blank resolve state). Vanilla's own G.STATE_COMPLETE flag
	-- already scopes the setup to once per entry; the latch is redundant for
	-- a viewer, so it is released every tick while spectating.
	if MP.GAME then
		MP.GAME.prevent_eval = false
	end

	local in_eval_state = G.STATE == G.STATES.ROUND_EVAL or G.STATE == G.STATES.NEW_ROUND
	if in_eval_state then
		return
	end

	remove_ui_box_safely("round_eval")

	if G.I.UIBOX then
		for i = #G.I.UIBOX, 1, -1 do
			local box = G.I.UIBOX[i]
			if box ~= G.round_eval and not box.REMOVED and box.get_UIE_by_ID and box:get_UIE_by_ID("cash_out_button") then
				safe_remove(box)
			end
		end
	end
end

-- Canonical way to leave a round-eval state we inherited from a previous
-- target or replay. Vanilla re-creates the round-eval overlay every tick
-- while G.STATE is an eval state with pending setup, so removing the surface
-- alone would let a stale cash-in button resurrect; the state itself must
-- move. Parks quietly in BLIND_SELECT without building any UI — the real
-- screen is always driven by snapshot/stream data, never fabricated here.
local function exit_round_eval_to_blind_select()
	if not (G and G.GAME) then
		return false
	end
	if G.STATE ~= G.STATES.ROUND_EVAL and G.STATE ~= G.STATES.NEW_ROUND then
		return false
	end

	remove_ui_box_safely("blind_select")
	remove_ui_box_safely("blind_prompt_box")
	remove_ui_box_safely("shop")
	remove_ui_box_safely("SHOP_SIGN")
	teardown_pack_fx()
	if SMODS then
		SMODS.OPENED_BOOSTER = nil
	end
	remove_ui_box_safely("deck_preview")
	remove_ui_box_safely("round_eval")
	G.STATE = G.STATES.BLIND_SELECT
	G.STATE_COMPLETE = true
	-- The orphaned Cash Out button (standalone UIBox, no vanilla reference)
	-- must go too, or it keeps floating over whatever comes next.
	SPECTATOR.remove_stale_eval_surfaces()
	return true
end

-- Release an eval hold (see apply_live_board_state): the stream has moved
-- past the target's cash-out, so park in BLIND_SELECT. Do not kick
-- update_blind_select here — that is what stacked overlapping UIs.
local function release_eval_hold_to_blind_select()
	SPECTATOR.eval_hold = false
	if not (G and G.STATES) then
		return false
	end
	if G.STATE == G.STATES.ROUND_EVAL or G.STATE == G.STATES.NEW_ROUND then
		remove_ui_box_safely("round_eval")
		G.STATE = G.STATES.BLIND_SELECT
	end
	return G.STATE == G.STATES.BLIND_SELECT and G.blind_select ~= nil
end

local WATCH_SWITCH_GAP = 0.35

function SPECTATOR.flush_queued_watch()
	local queued = SPECTATOR.queued_watch
	if not queued then
		return
	end
	local last = tonumber(SPECTATOR.last_watch_sent_at)
	if last and (os.clock() - last) < WATCH_SWITCH_GAP then
		return
	end
	SPECTATOR.queued_watch = nil
	if queued.id ~= SPECTATOR.target_player_id then
		SPECTATOR.start_spectating(queued.id, queued.username)
	end
end

function SPECTATOR.start_spectating(target_player_id, username)
	-- Same target: the option cycle / history handshake used to call this
	-- again and tear the board down for a second snapshot.
	if SPECTATOR.is_spectating and SPECTATOR.target_player_id == target_player_id then
		SPECTATOR.queued_watch = nil
		if MP.UI and MP.UI.show_spectator_viewport then
			MP.UI.show_spectator_viewport(target_player_id, username)
		end
		return
	end

	-- Rapid A↔B↔A switches: update UI immediately so cycling feels instant,
	-- debounce the network watch request by WATCH_SWITCH_GAP.
	local last = tonumber(SPECTATOR.last_watch_sent_at)
	if last and (os.clock() - last) < WATCH_SWITCH_GAP then
		SPECTATOR.queued_watch = {
			id = target_player_id,
			username = username or "Player",
		}
		if MP.UI and MP.UI.show_spectator_viewport then
			MP.UI.show_spectator_viewport(target_player_id, username)
		end
		return
	end

	-- Clean transition: drop every queued replay action and tear down the
	-- previous target's UI before attaching to the new target, so stale
	-- retries and half-removed overlays can never leak across the switch.
	clear_pending_replay_state()
	reset_inherited_round_latch()
	if G and G.STAGE == G.STAGES.RUN then
		clear_pending_game_events()
		park_blind_hud()
		teardown_spectated_overlays()
		refresh_spectated_blind_backdrop(G.STATES and G.STATES.BLIND_SELECT)
		-- Quietly park engine in BLIND_SELECT with STATE_COMPLETE = true so vanilla
		-- never fabricates shop/pack/blind UI while waiting for the target snapshot.
		exit_round_eval_to_blind_select()
		reset_spectator_game_state()
		if G.STATES then
			G.STATE = G.STATES.BLIND_SELECT
			G.STATE_COMPLETE = true
		end
	end

	SPECTATOR.is_spectating = true
	SPECTATOR.target_player_id = target_player_id
	SPECTATOR.target_username = username or "Player"
	SPECTATOR.last_target_player_id = target_player_id
	SPECTATOR.current_step = 0
	SPECTATOR.last_watch_sent_at = os.clock()
	SPECTATOR.queued_watch = nil
	SPECTATOR.target_invalid_since = nil

	if MP.TESTING and MP.TESTING.log_spectator then
		MP.TESTING.log_spectator("SPEC", "switch", string.format("target=%s (%s)",
			tostring(target_player_id):sub(1, 8), tostring(username or "Player")))
	end

	safe_call(MP.NETWORKING_INTERNAL and MP.NETWORKING_INTERNAL.rebuild_spectator_phantoms)

	if MP.RECORDER and MP.RECORDER.stop then
		MP.RECORDER.stop()
	end

	if MP.ACTIONS and MP.ACTIONS.spectator_watch_target then
		MP.ACTIONS.spectator_watch_target(target_player_id)
	end

	if MP.UI and MP.UI.show_spectator_viewport then
		MP.UI.show_spectator_viewport(target_player_id, username)
	end

	if G and G.SETTINGS and G.SETTINGS.paused then
		G.SETTINGS.paused = false
	end

	if MP.PLATFORM and MP.PLATFORM.BALATRO and MP.PLATFORM.BALATRO.set_paused then
		MP.PLATFORM.BALATRO.set_paused(false)
	end

	if MP.GAME then
		MP.GAME.won = false
		MP.GAME.end_game_result = nil
		MP.GAME.round_failed = false
		MP.GAME.round_loss_processed = false
	end

	if not SPECTATOR.is_spectator_role then
		SPECTATOR.is_spectator_role = true
		if MP.ACTIONS and MP.ACTIONS.spectator_set_role then
			MP.ACTIONS.spectator_set_role("spectator")
		end
		if MP.LOBBY and MP.LOBBY.client then
			MP.LOBBY.client.role = "spectator"
			MP.LOBBY.client.is_spectator = true
		end
		local self_player = MP.get_self_lobby_player and MP.get_self_lobby_player()
		if self_player then
			self_player.role = "spectator"
			self_player.is_spectator = true
		end
	end

	if MP.UI and MP.UI.refresh_lives_hud_binding then
		MP.UI.refresh_lives_hud_binding({ force = true })
	end

	-- Mid-run spectating: watch_target above already triggers a server snapshot push.
	if G and G.STAGE == G.STAGES.RUN then
		request_catch_up_snapshot(false)
	end

end

function SPECTATOR.stop_spectating()
	SPECTATOR.is_spectating = false
	SPECTATOR.applying_snapshot = false
	clear_pack_return_latch()
	SPECTATOR.locked_centers = nil
	SPECTATOR.locked_jokers = nil
	SPECTATOR.queued_watch = nil
	SPECTATOR.last_watch_sent_at = nil
	SPECTATOR.target_invalid_since = nil
	SPECTATOR.target_player_id = nil
	SPECTATOR.target_username = "Player"
	SPECTATOR.current_step = 0
	clear_pending_replay_state()
	if G and G.STAGE == G.STAGES.RUN then
		clear_pending_game_events()
		park_blind_hud()
		teardown_spectated_overlays()
		refresh_spectated_blind_backdrop(G.STATES and G.STATES.BLIND_SELECT)
		-- Same quiet park as start_spectating: never leave the local game in
		-- an eval state (vanilla would keep rebuilding the cash-in overlay),
		-- and never fabricate UI that does not belong to anyone.
		exit_round_eval_to_blind_select()
		reset_spectator_game_state()
	end

	if MP.UI and MP.UI.hide_spectator_viewport then
		MP.UI.hide_spectator_viewport()
	end
	if MP.UI and MP.UI.restore_spectator_input then
		MP.UI.restore_spectator_input()
	end
end

local function get_card_area_by_name(area_name)
	if not G then return nil end
	if area_name == "jokers" then return G.jokers end
	if area_name == "consumeables" or area_name == "consumables" then return G.consumeables end
	if area_name == "hand" then return G.hand end
	if area_name == "deck" then return G.deck end
	if area_name == "discard" then return G.discard end
	if area_name == "shop_jokers" then return G.shop_jokers end
	if area_name == "shop_booster" then return G.shop_booster end
	if area_name == "shop_vouchers" then return G.shop_vouchers end
	if area_name == "pack_cards" then return G.pack_cards end
	return nil
end

local function normalize_blind_row(data)
	local blind_row = (type(data) == "table" and data.blind_row) or tostring(data or "Small")
	local lower_row = string.lower(tostring(blind_row or "small"))
	local norm_key = "small"
	local norm_title = "Small"
	if string.find(lower_row, "big") or lower_row == "2" then
		norm_key = "big"
		norm_title = "Big"
	elseif string.find(lower_row, "boss") or lower_row == "3" or (not string.find(lower_row, "small") and lower_row ~= "1") then
		norm_key = "boss"
		norm_title = "Boss"
	end
	return norm_key, norm_title
end

local function resolve_blind_def(data, norm_key, norm_title)
	local blind_key = type(data) == "table" and (data.key or (data.blind and data.blind.key))
	if blind_key and G.P_BLINDS and G.P_BLINDS[blind_key] then
		return G.P_BLINDS[blind_key]
	end

	local blind_name = type(data) == "table" and data.name
	if blind_name and G.P_BLINDS then
		for _, b in pairs(G.P_BLINDS) do
			if b and (b.name == blind_name or b.label == blind_name or b.key == blind_name) then
				return b
			end
		end
	end

	if G.GAME.round_resets and G.GAME.round_resets.blind_choices then
		local key = G.GAME.round_resets.blind_choices[norm_title]
			or G.GAME.round_resets.blind_choices[norm_key]
		if key and G.P_BLINDS and G.P_BLINDS[key] then
			return G.P_BLINDS[key]
		end
		if norm_key == "big" and G.P_BLINDS and G.P_BLINDS.bl_big then
			return G.P_BLINDS.bl_big
		end
	end

	if G.GAME.round_resets and G.GAME.round_resets.blind then
		return G.GAME.round_resets.blind
	end
	return nil
end

local function ensure_blind_select_ui_ready()
	if SPECTATOR.eval_hold then
		release_eval_hold_to_blind_select()
	end
	if G.blind_select and G.blind_prompt_box then
		return true
	end
	return false
end

local function invoke_g_func(func_name, e)
	local fn = G.FUNCS and G.FUNCS[func_name]
	if not fn then
		return false
	end
	SPECTATOR.is_executing_action = true
	local ok
	if e ~= nil then
		ok = pcall(fn, e)
	else
		ok = pcall(fn)
	end
	SPECTATOR.is_executing_action = false
	return ok
end

local function find_uie_by_id(id, preferred_box)
	if preferred_box and preferred_box.get_UIE_by_ID then
		local node = preferred_box:get_UIE_by_ID(id)
		if node then
			return node
		end
	end
	if G and G.I and G.I.UIBOX then
		for i = 1, #G.I.UIBOX do
			local box = G.I.UIBOX[i]
			if box and not box.REMOVED and box.get_UIE_by_ID then
				local node = box:get_UIE_by_ID(id)
				if node then
					return node
				end
			end
		end
	end
	return nil
end

function SPECTATOR.perform_select_blind(data)
	if not (G and G.GAME) then return false end
	if dismiss_leftover_pack() then
		return false
	end
	if not ensure_blind_select_ui_ready() then
		return false
	end

	local norm_key, norm_title = normalize_blind_row(data)
	local blind_def = resolve_blind_def(data, norm_key, norm_title)

	local box = G.blind_select_opts and (G.blind_select_opts[norm_key] or G.blind_select_opts[norm_title])

	local button = box and box.get_UIE_by_ID and box:get_UIE_by_ID("select_blind_button")
	if button and G.FUNCS and G.FUNCS.select_blind then
		button.config = button.config or {}
		button.config.func = nil
		button.config.button = "select_blind"
		button.config.one_press = true
		if blind_def then
			button.config.ref_table = blind_def
		end
		if invoke_g_func("select_blind", button) then
			return true
		end
	end

	return false
end

function SPECTATOR.perform_skip_blind(data)
	if not (G and G.GAME) then return false end
	if not ensure_blind_select_ui_ready() then
		return false
	end

	local norm_key, norm_title = normalize_blind_row(data)

	local box = G.blind_select_opts and (G.blind_select_opts[norm_key] or G.blind_select_opts[norm_title])

	local button = box and box.get_UIE_by_ID and (box:get_UIE_by_ID("skip_blind_button") or box:get_UIE_by_ID("tag_" .. norm_key) or box:get_UIE_by_ID("tag_" .. norm_title))

	if button and G.FUNCS and G.FUNCS.skip_blind then
		button.config = button.config or {}
		button.config.button = "skip_blind"
		if invoke_g_func("skip_blind", button) then
			return true
		end
	end

	return false
end

-- Offline, verify each slot still holds the recorded card so hand-order divergence fails loudly.
local function highlight_recorded_cards(data)
	G.hand:unhighlight_all()
	local offline = MP.REPLAY and MP.REPLAY.is_playing
	local keys = data and data.card_keys
	local highlighted_any = false
	for i, idx in ipairs((data and data.cards) or {}) do
		local card = G.hand.cards[idx]
		if card then
			if offline and keys and keys[i] ~= nil then
				local actual = card.base and card.base.suit and card.base.id
					and (card.base.suit .. card.base.id)
				if actual ~= keys[i] then
					return false
				end
			end
			G.hand:add_to_highlighted(card)
			highlighted_any = true
		end
	end
	return highlighted_any
end

function SPECTATOR.perform_play_hand(data)
	local cards_idx = {}
	if type(data) == "table" and type(data.cards) == "table" then
		for _, ci in ipairs(data.cards) do cards_idx[#cards_idx + 1] = tostring(ci) end
	end
	local idx_str = table.concat(cards_idx, ",")
	local cur_hand_count = (G and G.hand and G.hand.cards and #G.hand.cards) or 0

	if dismiss_leftover_pack() then
		return false
	end
	if not (G and G.hand and G.hand.cards and #G.hand.cards > 0) then
		if MP.TESTING and MP.TESTING.log_spectator then
			MP.TESTING.log_spectator("ACT", "play_wait", string.format("[%s] no hand cards", idx_str))
		end
		return false
	end
	if G.play and G.play.cards and #G.play.cards > 0 then
		-- Offline, cards lingering in G.play mean the prior hand never settled — fail, don't wipe.
		if MP.REPLAY and MP.REPLAY.is_playing then
			return false
		end
		wipe_card_area(G.play)
	end
	if G.STATE ~= G.STATES.SELECTING_HAND then
		if MP.TESTING and MP.TESTING.log_spectator then
			MP.TESTING.log_spectator("ACT", "play_wait", string.format("[%s] st=%s", idx_str, tostring(G.STATE)))
		end
		return false
	end

	local highlighted_any = highlight_recorded_cards(data)

	if not highlighted_any or not (G.hand.highlighted and #G.hand.highlighted > 0) then
		if MP.TESTING and MP.TESTING.log_spectator then
			MP.TESTING.log_spectator("FAIL", "play_miss", string.format("[%s] hand=%d (indices out of bounds)", idx_str, cur_hand_count))
		end
		return false
	end

	if G.FUNCS and G.FUNCS.play_cards_from_highlighted then
		local ok = invoke_g_func("play_cards_from_highlighted")
		if MP.TESTING and MP.TESTING.log_spectator then
			MP.TESTING.log_spectator(ok and "EXEC" or "FAIL", ok and "play_ok" or "play_err",
				string.format("[%s] hl=%d hand=%d", idx_str, #G.hand.highlighted, cur_hand_count))
		end
		return ok
	end
	return false
end

function SPECTATOR.perform_discard(data)
	local cards_idx = {}
	if type(data) == "table" and type(data.cards) == "table" then
		for _, ci in ipairs(data.cards) do cards_idx[#cards_idx + 1] = tostring(ci) end
	end
	local idx_str = table.concat(cards_idx, ",")
	local cur_hand_count = (G and G.hand and G.hand.cards and #G.hand.cards) or 0

	if not (G and G.hand and G.hand.cards and #G.hand.cards > 0) then
		if MP.TESTING and MP.TESTING.log_spectator then
			MP.TESTING.log_spectator("ACT", "discard_wait", string.format("[%s] no hand cards", idx_str))
		end
		return false
	end
	if G.STATE ~= G.STATES.SELECTING_HAND then
		if MP.TESTING and MP.TESTING.log_spectator then
			MP.TESTING.log_spectator("ACT", "discard_wait", string.format("[%s] st=%s", idx_str, tostring(G.STATE)))
		end
		return false
	end

	local highlighted_any = highlight_recorded_cards(data)

	if not highlighted_any or not (G.hand.highlighted and #G.hand.highlighted > 0) then
		if MP.TESTING and MP.TESTING.log_spectator then
			MP.TESTING.log_spectator("FAIL", "discard_miss", string.format("[%s] hand=%d (indices out of bounds)", idx_str, cur_hand_count))
		end
		return false
	end

	if G.FUNCS and G.FUNCS.discard_cards_from_highlighted then
		local ok = invoke_g_func("discard_cards_from_highlighted")
		if MP.TESTING and MP.TESTING.log_spectator then
			MP.TESTING.log_spectator(ok and "EXEC" or "FAIL", ok and "discard_ok" or "discard_err",
				string.format("[%s] hl=%d hand=%d", idx_str, #G.hand.highlighted, cur_hand_count))
		end
		return ok
	end
	return false
end

local function cash_out_already_passed()
	if not (G and G.STATES) then
		return false
	end
	return G.STATE == G.STATES.SHOP or G.STATE == G.STATES.BLIND_SELECT
end

local function in_pvp_hand()
	if not (G and G.STATES) then
		return false
	end
	local in_hand = G.STATE == G.STATES.SELECTING_HAND
		or G.STATE == G.STATES.HAND_PLAYED
		or G.STATE == G.STATES.DRAW_TO_HAND
	if not in_hand then
		return false
	end
	return (MP.is_pvp_boss and MP.is_pvp_boss())
		or (G.GAME.blind and G.GAME.blind.pvp)
		or (MP.is_server_resolved_blind and MP.is_server_resolved_blind())
end

function SPECTATOR.perform_end_pvp(data)
	if not (G and G.GAME) then
		return false
	end
	-- Idempotency: a round's outcome applies exactly once. end_pvp is reset by
	-- prepare_blind_selection / clear_end_pvp when the next round begins, so
	-- this skips duplicate END_PVP deliveries (notably unnumbered shared
	-- events, which bypass step dedup) without blocking the next round. Closes
	-- the duplicate-event double life decrement that fabricated spectator
	-- deaths. Lives/comeback are owned by authoritative ENEMY_INFO, not inferred.
	if MP.GAME and MP.GAME.end_pvp then
		return true
	end
	local lost = not not (data and data.lost)
	local pvp_timer_lost = not not (data and data.pvp_timer_lost)
	if MP.GAME then
		MP.GAME.end_pvp = true
		MP.GAME.round_failed = lost

		-- Lives and comeback are NOT inferred here. They are owned by the
		-- target's authoritative ENEMY_INFO (synced for spectators by
		-- network_state_apply.sync_spectator_lives_from_authoritative) and by
		-- the local resimulation for non-PvP losses. This handler applies only
		-- the recorded outcome and the phase transition.
		if lost and MP.LOBBY and MP.LOBBY.config and MP.LOBBY.config.no_gold_on_round_loss and BALATRO.set_current_blind_dollars then
			BALATRO.set_current_blind_dollars(0)
		end
	end
	local trigger_loss = MP and MP.trigger_pvp_timer_loss_context
	if lost and pvp_timer_lost and trigger_loss then
		trigger_loss()
	end
	if G.GAME and G.GAME.blind and MP.UI and MP.UI.get_pvp_score_to_beat then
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
	if MP.enter_pvp_new_round and (G.STATE == G.STATES.SELECTING_HAND or G.STATE == G.STATES.HAND_PLAYED or G.STATE == G.STATES.DRAW_TO_HAND) then
		MP.enter_pvp_new_round({ unhighlight_hand = true, draw_to_deck = true, state_complete = false })
	elseif MP.DOMAIN and MP.DOMAIN.MATCH and MP.DOMAIN.MATCH.mark_end_pvp then
		MP.DOMAIN.MATCH.mark_end_pvp()
	end
	return true
end

function SPECTATOR.perform_cash_out()
	if not (G and G.GAME) then return false end
	if cash_out_already_passed() then
		return true
	end
	if in_pvp_hand() and not (MP.GAME and MP.GAME.end_pvp) then
		if MP.enter_pvp_new_round then
			MP.enter_pvp_new_round({ unhighlight_hand = true, draw_to_deck = true, state_complete = false })
		elseif MP.DOMAIN and MP.DOMAIN.MATCH and MP.DOMAIN.MATCH.mark_end_pvp then
			MP.DOMAIN.MATCH.mark_end_pvp()
		end
		return false
	end
	-- Wait for round evaluation to land and present its Cash Out button naturally
	local button = find_uie_by_id("cash_out_button", G.round_eval)
	if not G.round_eval or not button then
		-- Fallback: if round_eval is already present and active, but the anonymous
		-- bottom row UIBox is delayed, dispatch cash_out directly rather than stalling
		-- the replay queue.
		if G.round_eval and (G.STATE == G.STATES.ROUND_EVAL or G.STATE == G.STATES.NEW_ROUND) then
			local queue = MP.REPLAY_EXECUTOR.queue
			local head = queue and queue[1]
			if head and head.type == "CASH_OUT" and (head.attempts or 0) > 30 then
				SPECTATOR.eval_hold = false
				return invoke_g_func("cash_out", { config = {} })
			end
		end
		return false
	end
	-- Handy can mark cash-out as already skipped on this client;
	-- that early-return would eat the spectator replay of the real click.
	if Handy and Handy.regular_keybinds then
		Handy.regular_keybinds.cashout_skipped = false
	end
	SPECTATOR.eval_hold = false
	return invoke_g_func("cash_out", button)
end

function SPECTATOR.perform_toggle_shop()
	if not (G and G.GAME) then return false end
	if G.STATE == G.STATES.SHOP or G.shop then
		-- Vanilla shop "Next" is next_round_button, bound to toggle_shop.
		local button = find_uie_by_id("next_round_button", G.shop)
		if not button then
			return false
		end
		return invoke_g_func("toggle_shop", button)
	end
	return false
end

local function card_center_key(card)
	return (card and card.config and card.config.center and card.config.center.key)
		or (card and card.config and card.config.center_key)
		or (card and card.ability and card.ability.name)
end

local function find_card_in_area(area, index, card_key)
	if not (area and area.cards and #area.cards > 0) then
		return nil
	end
	index = tonumber(index)
	local card = index and area.cards[index]

	-- 1. Exact slot match
	if card and (not card_key or card_center_key(card) == card_key) then
		return card
	end

	-- 2. If slot shifted, search area for matching card_key
	if card_key then
		for _, candidate in ipairs(area.cards) do
			if card_center_key(candidate) == card_key then
				return candidate
			end
		end
	end

	-- 3. Pure deterministic fallback: buy/use what simulation put in that slot.
	-- Offline replay has no catch-up snapshot, so a key mismatch is a permanent
	-- divergence — fail rather than substitute the wrong card.
	if card and not (MP.REPLAY and MP.REPLAY.is_playing) then
		return card
	end

	return nil
end

local function find_card_by_sort_id(area, sort_id)
	if not (area and area.cards and sort_id ~= nil) then
		return nil
	end
	for _, card in ipairs(area.cards) do
		if card and tostring(card.sort_id or card.ID) == tostring(sort_id) then
			return card
		end
	end
	return nil
end

local function consumeable_needs_targets(card)
	local ability = card and card.ability and card.ability.consumeable
	if type(ability) == "table" and (ability.max_highlighted or ability.min_highlighted) then
		return true
	end
	local cfg = card and card.config and card.config.center and card.config.center.config
	if type(cfg) == "table" and (cfg.max_highlighted or cfg.min_highlighted) then
		return true
	end
	return false
end

-- Vanilla Card:use_consumeable closes over G.hand.highlighted[1] (Talisman
-- family) or reads it later from a delayed event (Aura/Cryptid). If the
-- spectator invokes use without those highlights, those events crash.
local function apply_consumeable_targets(data)
	local indices = (data and data.target_indices) or {}
	local ids = (data and data.target_ids) or {}
	if #indices == 0 and #ids == 0 then
		return true
	end
	local area = get_card_area_by_name((data and data.target_area) or "hand") or G.hand
	if not (area and area.cards) then
		return false
	end
	safe_call(area.unhighlight_all, area)
	local n = math.max(#indices, #ids)
	for i = 1, n do
		local card = nil
		if ids[i] ~= nil then
			card = find_card_by_sort_id(area, ids[i])
		end
		if not card and indices[i] then
			card = area.cards[indices[i]]
		end
		if not card then
			return false
		end
		area:add_to_highlighted(card)
	end
	return area.highlighted and #area.highlighted == n
end

local function prepare_consumeable_use(card, data)
	local applied = apply_consumeable_targets(data)
	if not consumeable_needs_targets(card) then
		return applied
	end
	if not applied then
		local has_payload = (data and ((data.target_indices and #data.target_indices > 0) or (data.target_ids and #data.target_ids > 0)))
		if not has_payload then
			-- Old stream with no targets: skip rather than queue a crash.
			return "skip"
		end
		return false
	end
	local area = get_card_area_by_name((data and data.target_area) or "hand") or G.hand
	if not (area and area.highlighted and #area.highlighted > 0) then
		return false
	end
	return true
end

-- One-shot replay diagnostic: a buy that blocks at a stable shop means the
-- re-simulated board diverged from the recording. Capture the exact guard and
-- the real shop/money once per step so the divergence is visible in the log.
local buy_block_logged = {}
local function trace_buy_block(data, area, reason, card)
	if not (MP.REPLAY and MP.REPLAY.is_playing) then return end
	if not (MP.UTILS and MP.UTILS.trace_gameplay) then return end
	local step = (tonumber(SPECTATOR.current_step) or 0) + 1
	if buy_block_logged[step] then return end
	buy_block_logged[step] = true
	local cards = {}
	for i, c in ipairs((area and area.cards) or {}) do
		cards[i] = tostring(card_center_key(c)) .. ":$" .. tostring(c and c.cost)
	end
	MP.UTILS.trace_gameplay("replay", "buy_blocked", {
		step = step, reason = reason,
		area = (data and data.area) or "shop_jokers",
		want_index = data and data.index, want_key = data and data.card_key,
		found_key = card and card_center_key(card), found_cost = card and card.cost,
		dollars = G.GAME and G.GAME.dollars, bankrupt_at = G.GAME and G.GAME.bankrupt_at,
		count = #((area and area.cards) or {}), cards = table.concat(cards, ","),
		level = "error",
	})
end

-- Offline, mirror vanilla's UI affordability gate so money divergence surfaces instead of compounding.
local function purchase_unaffordable(card)
	if not (MP.REPLAY and MP.REPLAY.is_playing) then
		return false
	end
	local cost = card and card.cost
	if not cost or cost <= 0 then
		return false
	end
	return cost > (G.GAME.dollars - G.GAME.bankrupt_at)
end

local function find_affordable_shop_card(data)
	local area_name = (data and data.area) or "shop_jokers"
	local area = get_card_area_by_name(area_name)
	if not (area and area.cards and #area.cards > 0) then
		trace_buy_block(data, area, "empty_area")
		return nil
	end

	local card = find_card_in_area(area, data and data.index, data and data.card_key)
	if not card then
		trace_buy_block(data, area, "card_not_found")
		return nil
	end
	if purchase_unaffordable(card) then
		trace_buy_block(data, area, "unaffordable", card)
		return nil
	end
	return card
end

function SPECTATOR.perform_buy_card(data)
	if not (G and G.GAME) then return false end
	local card = find_affordable_shop_card(data)
	if not card then return false end

	-- Morphing the shop card to the recorded key was a board-stamp. Buy the
	-- card that simulation actually put in that slot.

	if G.FUNCS and G.FUNCS.buy_from_shop then
		return invoke_g_func("buy_from_shop", {
			config = { ref_table = card, id = "buy" },
		})
	end
	return false
end

function SPECTATOR.perform_buy_and_use(data)
	if not (G and G.GAME) then return false end
	local card = find_affordable_shop_card(data)
	if not card then return false end

	local prepared = prepare_consumeable_use(card, data)
	if prepared == "skip" then
		return true
	end
	if prepared == false then
		return false
	end

	-- Vanilla's buy_and_use is a full purchase that never emplaces the card:
	-- it pays, removes the shop slot, and re-enters use_card internally.
	-- Calling use_card directly here skipped payment, left the shop card in
	-- place, and desynced hand levels for planets/tarots bought this way.
	if G.FUNCS and G.FUNCS.buy_from_shop then
		return invoke_g_func("buy_from_shop", {
			config = { ref_table = card, id = "buy_and_use" },
		})
	end
	return false
end

function SPECTATOR.perform_reroll_shop()
	if not (G and G.FUNCS and G.FUNCS.reroll_shop) then
		return false
	end
	if not (G.STATE == G.STATES.SHOP or G.shop) then
		return false
	end
	-- Vanilla reroll draws from the shared seed. Do not wait for a stamped
	-- offer and do not skip the RNG spawn.
	SPECTATOR.is_executing_action = true
	local ok = pcall(G.FUNCS.reroll_shop)
	SPECTATOR.is_executing_action = false
	return ok
end

local function has_editionless_joker()
	if not (G and G.jokers and G.jokers.cards) then
		return false
	end
	for i = 1, #G.jokers.cards do
		local joker = G.jokers.cards[i]
		if joker and not joker.edition then
			return true
		end
	end
	return false
end

function SPECTATOR.perform_use_card(data)
	if not (G and G.GAME) then
		return false
	end
	local area = get_card_area_by_name((data and data.area) or "consumeables")
	local card = find_card_in_area(area, data and data.index, data and data.card_key)
	if not card then
		return false
	end
	if (data and data.area) == "shop_vouchers" and purchase_unaffordable(card) then
		return false
	end

	-- Wheel / Ectoplasm pick a random editionless joker in a delayed event.
	-- Vanilla crashes if that list is empty (card.lua eligible_card = nil).
	local key = card_center_key(card)
	if (key == "c_wheel_of_fortune" or key == "c_ectoplasm") and not has_editionless_joker() then
		-- Offline, a recorded use implies an editionless joker existed; lacking one is divergence.
		if MP.REPLAY and MP.REPLAY.is_playing then
			return false
		end
		return true
	end

	local prepared = prepare_consumeable_use(card, data)
	if prepared == "skip" then
		return true
	end
	if prepared == false then
		return false
	end

	if card.check_use and card:check_use() then
		return false
	end
	if not (G.FUNCS and G.FUNCS.use_card) then
		return false
	end
	return invoke_g_func("use_card", { config = { ref_table = card } })
end

function SPECTATOR.perform_sell_card(data)
	if not (G and data) then
		return false
	end
	local area = get_card_area_by_name(data.area or "jokers")
	local card = find_card_in_area(area, data.index or 1, data.card_key)
	if not card then
		return false
	end
	if G.FUNCS and G.FUNCS.sell_card then
		return invoke_g_func("sell_card", { config = { ref_table = card } })
	end
	return false
end

local function remember_pack_interrupt()
	if not (G and G.GAME and G.STATES) then
		return
	end
	if G.GAME.PACK_INTERRUPT ~= nil then
		SPECTATOR.pack_interrupt = G.GAME.PACK_INTERRUPT
		return
	end
	if SPECTATOR.pack_interrupt then
		G.GAME.PACK_INTERRUPT = SPECTATOR.pack_interrupt
		return
	end
	if G.shop and not G.shop.REMOVED then
		G.GAME.PACK_INTERRUPT = G.STATES.SHOP
	elseif G.blind_select and not G.blind_select.REMOVED then
		G.GAME.PACK_INTERRUPT = G.STATES.BLIND_SELECT
	end
	SPECTATOR.pack_interrupt = G.GAME.PACK_INTERRUPT
end

function SPECTATOR.perform_buy_booster(data)
	if not (G and G.FUNCS and G.FUNCS.use_card) then
		return false
	end
	local area = get_card_area_by_name("shop_booster")
	local card = find_card_in_area(area, data and data.index, data and data.card_key)
	if not card then
		return false
	end
	if purchase_unaffordable(card) then
		return false
	end
	local ok = invoke_g_func("use_card", { config = { ref_table = card } })
	remember_pack_interrupt()
	return ok
end

function SPECTATOR.perform_select_pack_card(data)
	if not (G and G.FUNCS and G.FUNCS.use_card) then
		return false
	end
	remember_pack_interrupt()
	local area = get_card_area_by_name("pack_cards")
	local card = find_card_in_area(area, (data and data.index) or 1, data and data.card_key)
	if not card then
		return false
	end
	local prepared = prepare_consumeable_use(card, data)
	if prepared == "skip" then
		return true
	end
	if prepared == false then
		return false
	end
	return invoke_g_func("use_card", { config = { ref_table = card } })
end

function SPECTATOR.perform_skip_pack()
	remember_pack_interrupt()
	if not (G and G.FUNCS and G.FUNCS.skip_booster) then
		return false
	end
	if not (G.booster_pack and not G.booster_pack.REMOVED) then
		return false
	end
	return invoke_g_func("skip_booster")
end

function SPECTATOR.handle_pack_closed(return_state)
	if not (SPECTATOR.is_spectating and G and G.STATES) then
		return
	end
	if SPECTATOR._handling_pack_exit then
		return
	end
	SPECTATOR._handling_pack_exit = true

	return_state = tonumber(return_state) or return_state or SPECTATOR.pack_interrupt or (G.GAME and G.GAME.PACK_INTERRUPT)

	-- Live follow: vanilla end_consumeable already closed the pack and slid
	-- shop back. Doing that again is the shake. Only re-enter a missing screen
	-- after a switch-onto-pack snapshot, which never had a parked shop.
	if return_state == G.STATES.SHOP and (not G.shop or G.shop.REMOVED) then
		G.STATE = G.STATES.SHOP
		G.STATE_COMPLETE = false
	elseif return_state == G.STATES.BLIND_SELECT and (not G.blind_select or G.blind_select.REMOVED) then
		G.STATE = G.STATES.BLIND_SELECT
		G.STATE_COMPLETE = false
	end

	clear_pack_return_latch()
end

-- One-shot after a pack actually ends. Must not run while waiting in
-- BLIND_SELECT for a switch snapshot (STATE_COMPLETE is true on purpose).
function SPECTATOR.ensure_post_pack_ui()
	if not (SPECTATOR.is_spectating and G and G.STATES) then
		return
	end
	if SPECTATOR.applying_snapshot or SPECTATOR._handling_pack_exit then
		return
	end
	if not SPECTATOR.pack_interrupt then
		return
	end
	if is_booster_pack_state(G.STATE) or (G.booster_pack and not G.booster_pack.REMOVED) then
		return
	end
	SPECTATOR.handle_pack_closed(SPECTATOR.pack_interrupt)
end

function SPECTATOR.perform_sort_hand(data)
	if not (G and G.FUNCS) then
		return false
	end
	local func = (data and data.mode == "value") and G.FUNCS.sort_hand_value or G.FUNCS.sort_hand_suit
	if not func then
		return false
	end
	SPECTATOR.is_executing_action = true
	local ok = pcall(func)
	SPECTATOR.is_executing_action = false
	return ok
end

function SPECTATOR.perform_reroll_boss()
	if not (G and G.FUNCS and G.FUNCS.reroll_boss) then
		return false
	end
	if not (G.STATE == G.STATES.BLIND_SELECT or G.blind_select) then
		return false
	end
	SPECTATOR.is_executing_action = true
	local ok = pcall(G.FUNCS.reroll_boss)
	SPECTATOR.is_executing_action = false
	return ok
end

function SPECTATOR.perform_reorder_cards(data)
	if not (G and data) then
		return false
	end
	local area = get_card_area_by_name(data.area)
	if not (area and area.cards and data.order) then
		return false
	end
	local new_cards = {}
	for _, old_idx in ipairs(data.order) do
		if area.cards[old_idx] then
			new_cards[#new_cards + 1] = area.cards[old_idx]
		end
	end
	if #new_cards ~= #area.cards then
		return false
	end
	area.cards = new_cards
	-- align_cards writes each card's target T from the new list order.
	-- Leave VT alone: Moveable eases VT toward T the same way a live drag
	-- settle does. hard_set_cards would copy T onto VT and teleport.
	for i, card in ipairs(area.cards) do
		if card then
			card.rank = i
		end
	end
	safe_call(area.align_cards, area)
	return true
end

function SPECTATOR.perform_team_card_sync(data)
	local sync = MP.SYNC and MP.SYNC.TEAM_CARD
	if not (sync and sync.handle_sync and type(data) == "table" and data.cardKey) then
		return false
	end
	local ok, applied = pcall(sync.handle_sync, {
		cardKey = data.cardKey,
		actionType = data.actionType,
		cardData = data.cardData,
		playerId = data.playerId or data.sourcePlayerId,
		sourcePlayerId = data.sourcePlayerId or data.playerId,
	})
	return ok and applied ~= false
end

-- Shared events arrive independently of the watched player's local actions.
-- Apply the same state/domain operations without re-entering network handlers.
function SPECTATOR.perform_shared_event(action_type, data)
	if type(data) ~= "table" then return false end
	local state_apply = MP.STATE_APPLY
	local internal = MP.NETWORKING_INTERNAL or {}
	if action_type == "ENEMY_INFO" then
		if not (state_apply and state_apply.enemy_info) then return false end
		state_apply.enemy_info(data)
		if MP.check_replay_server_round_end then
			MP.check_replay_server_round_end()
		end
	elseif action_type == "ENEMY_LOCATION" then
		if not (state_apply and state_apply.enemy_location) then return false end
		state_apply.enemy_location(data)
	elseif action_type == "PLAYER_INFO" then
		if not (state_apply and state_apply.player_info) then return false end
		state_apply.player_info(data.lives, data.lifeLossReason, data.previousLives, data.team)
		if MP.check_replay_server_round_end then
			MP.check_replay_server_round_end()
		end
	elseif action_type == "MONEY_UPDATE" then
		if not (state_apply and state_apply.money_update) then return false end
		state_apply.money_update(data.money, data.delta, data.sourcePlayerId)
	elseif action_type == "TEAM_CARD_SYNC" then
		return SPECTATOR.perform_team_card_sync(data)
	elseif action_type == "TEAM_HAND_LEVEL_SYNC" then
		local sync = MP.SYNC and MP.SYNC.TEAM_HAND_LEVEL
		if not (sync and sync.handle_sync) then return false end
		return sync.handle_sync(data, true)
	elseif action_type == "START_ANTE_TIMER" or action_type == "PAUSE_ANTE_TIMER" then
		local timer = MP.ANTE_TIMER_RUNTIME
		if not timer then return false end
		if MP.REPLAY and MP.REPLAY.is_playing then
			return timer.apply_recorded_state({
				time = data.time, timer_started = action_type == "START_ANTE_TIMER" and not data.local_timer,
				nemesis_timer_started = action_type == "START_ANTE_TIMER" and data.local_timer,
			})
		end
		local handler = action_type == "START_ANTE_TIMER" and timer.handle_start_ante_timer or timer.handle_pause_ante_timer
		if not handler then return false end
		handler(data.time, data.serverNow, data.deadlineAt, data.timerGeneration)
	elseif action_type == "COOP_BLIND_START" then
		if not internal.start_match_blind_runtime then return false end
		internal.start_match_blind_runtime(data.blindRow, data.blindKind, data.duelRole, data.blindTarget)
	elseif action_type == "TEAM_SKIP_BLIND" then
		if not internal.handle_team_skip_blind_runtime then return false end
		internal.handle_team_skip_blind_runtime(data.blindRow, data.ante)
	elseif action_type == "END_COOP_BLIND" then
		if not internal.end_current_coop_blind_runtime then return false end
		internal.end_current_coop_blind_runtime(data.lost)
	elseif action_type == "COOP_BOSS_BLIND" then
		local boss = MP.COOP_BOSS_BLIND
		if not (boss and boss.handle_server_update) then return false end
		if boss.can_apply_replay_update and not boss.can_apply_replay_update(data) then return false end
		boss.handle_server_update(data)
	elseif action_type == "END_PVP" then
		return SPECTATOR.perform_end_pvp(data)
	elseif action_type == "PARTICIPANT_DISCONNECTED" then
		local flow = MP.NETWORKING_INTERNAL
		if not (flow and flow.handle_enemy_disconnected) then return false end
		flow.handle_enemy_disconnected(data.username, data.timeout, data.playerId)
	elseif action_type == "PARTICIPANT_RECONNECTED" then
		local flow = MP.NETWORKING_INTERNAL
		if not (flow and flow.handle_enemy_reconnected) then return false end
		flow.handle_enemy_reconnected(data.username, data.playerId)
	elseif action_type == "NEMESIS_ASSIGNMENTS_CHANGED" then
		if type(data.assignments) ~= "table" then return true end
		if MP.STATE_APPLY and MP.STATE_APPLY.lobby_nemesis_assignments then
			MP.STATE_APPLY.lobby_nemesis_assignments(data.assignments)
		elseif MP.DOMAIN and MP.DOMAIN.LOBBY and MP.DOMAIN.LOBBY.apply_nemesis_assignments then
			MP.DOMAIN.LOBBY.apply_nemesis_assignments(data.assignments)
		end
	elseif MP.NETWORKING_INTERNAL and MP.NETWORKING_INTERNAL.apply_shared_feature_event then
		return MP.NETWORKING_INTERNAL.apply_shared_feature_event(action_type, data)
	else
		return nil
	end
	return true
end
-- Returns true (done), false (not ready — caller may queue), or nil
-- (unknown type). Integrity verification of recorded hashes is owned by the
-- executor (replay_executor.lua), not by individual handlers.
function SPECTATOR.perform_action(action_type, data)
	if action_type == "START_RUN" then
		return SPECTATOR.perform_start_run(data)
	elseif action_type == "PLAY_HAND" then
		return SPECTATOR.perform_play_hand(data)
	elseif action_type == "DISCARD" then
		return SPECTATOR.perform_discard(data)
	elseif action_type == "SELECT_BLIND" then
		return SPECTATOR.perform_select_blind(data)
	elseif action_type == "SKIP_BLIND" then
		return SPECTATOR.perform_skip_blind(data)
	elseif action_type == "CASH_OUT" then
		return SPECTATOR.perform_cash_out()
	elseif action_type == "TOGGLE_SHOP" then
		return SPECTATOR.perform_toggle_shop()
	elseif action_type == "BUY_CARD" then
		return SPECTATOR.perform_buy_card(data)
	elseif action_type == "BUY_AND_USE" then
		return SPECTATOR.perform_buy_and_use(data)
	elseif action_type == "BUY_BOOSTER" then
		return SPECTATOR.perform_buy_booster(data)
	elseif action_type == "SELECT_PACK_CARD" then
		return SPECTATOR.perform_select_pack_card(data)
	elseif action_type == "SKIP_PACK" then
		return SPECTATOR.perform_skip_pack()
	elseif action_type == "REROLL_SHOP" then
		return SPECTATOR.perform_reroll_shop()
	elseif action_type == "USE_CARD" then
		return SPECTATOR.perform_use_card(data)
	elseif action_type == "SELL_CARD" then
		return SPECTATOR.perform_sell_card(data)
	elseif action_type == "REORDER_CARDS" then
		return SPECTATOR.perform_reorder_cards(data)
	elseif action_type == "SORT_HAND" then
		return SPECTATOR.perform_sort_hand(data)
	elseif action_type == "REROLL_BOSS" then
		return SPECTATOR.perform_reroll_boss()
	else
		return SPECTATOR.perform_shared_event(action_type, data)
	end
end

-- The ordered playback loop (queue, readiness waits, apply, settle, verify)
-- lives in replay_executor.lua, shared by live spectating and offline replay.
-- These delegates preserve the historical SPECTATOR API for the viewport,
-- hooks, and stream ingress; integrity verification is owned by the executor.
function SPECTATOR.enqueue_replay_action(action_type, data, step, board_state, verification, settled_verification)
	return MP.REPLAY_EXECUTOR.enqueue(action_type, data, step, board_state, verification, settled_verification)
end

function SPECTATOR.execute_action(action)
	return MP.REPLAY_EXECUTOR.execute(action)
end

function SPECTATOR.handle_shared_event(action_type, data)
	if not SPECTATOR.is_spectating or SPECTATOR.is_catching_up then return false end
	return MP.REPLAY_EXECUTOR.execute({ type = action_type, data = data })
end

-- After a switch snapshot rebuild, put the sim inputs vanilla uses for
-- the next shop roll. Painting cards consumes local RNG and can leave
-- the previous target's owned-joker set / rates in place.
local original_get_current_pool = nil

local UNLOCKABLE_CENTER_POOLS = { "Joker", "Voucher", "Tarot", "Spectral", "Planet" }

local function copy_locked_keys(source)
	local locked = {}
	if type(source) ~= "table" then
		return locked
	end
	for k, v in pairs(source) do
		if v then
			locked[tostring(k)] = true
		end
	end
	return locked
end

local function install_spectator_pool_unlock_wrap()
	if original_get_current_pool or type(get_current_pool) ~= "function" then
		return
	end
	original_get_current_pool = get_current_pool
	function get_current_pool(_type, _rarity, _legendary, _append)
		local replay_or_spectating = SPECTATOR.is_spectating or (MP.REPLAY and MP.REPLAY.is_playing)
		local locked_centers = SPECTATOR.locked_centers
		if type(locked_centers) ~= "table" and type(SPECTATOR.locked_jokers) == "table" then
			locked_centers = { Joker = SPECTATOR.locked_jokers }
		end
		if not (replay_or_spectating and type(locked_centers) == "table") then
			return original_get_current_pool(_type, _rarity, _legendary, _append)
		end
		local changed = {}
		local pools = G and G.P_CENTER_POOLS
		if type(pools) == "table" then
			for _, pool_name in ipairs(UNLOCKABLE_CENTER_POOLS) do
				local pool = pools[pool_name]
				local pool_locked = locked_centers[pool_name]
				if type(pool) == "table" and type(pool_locked) == "table" then
					for _, center in ipairs(pool) do
						if center and center.key then
							local want = not pool_locked[center.key]
							if center.unlocked ~= want then
								changed[#changed + 1] = { center = center, unlocked = center.unlocked }
								center.unlocked = want
							end
						end
					end
				end
			end
		end
		local pool_result, pool_key = original_get_current_pool(_type, _rarity, _legendary, _append)
		for i = 1, #changed do
			changed[i].center.unlocked = changed[i].unlocked
		end
		return pool_result, pool_key
	end
end

local function restore_locked_centers(sim_or_board)
	install_spectator_pool_unlock_wrap()
	if type(sim_or_board) ~= "table" then
		return
	end
	if type(sim_or_board.locked_centers) == "table" then
		local locked_centers = {}
		for _, pool_name in ipairs(UNLOCKABLE_CENTER_POOLS) do
			if type(sim_or_board.locked_centers[pool_name]) == "table" then
				locked_centers[pool_name] = copy_locked_keys(sim_or_board.locked_centers[pool_name])
			end
		end
		SPECTATOR.locked_centers = locked_centers
		SPECTATOR.locked_jokers = locked_centers.Joker
	elseif type(sim_or_board.locked_jokers) == "table" then
		local locked_jokers = copy_locked_keys(sim_or_board.locked_jokers)
		SPECTATOR.locked_jokers = locked_jokers
		SPECTATOR.locked_centers = { Joker = locked_jokers }
	else
		SPECTATOR.locked_centers = nil
		SPECTATOR.locked_jokers = nil
	end
end
SPECTATOR.restore_locked_centers = restore_locked_centers

local function restore_shop_sim_inputs(board_state)
	if not (G and G.GAME and type(board_state) == "table") then
		return
	end
	restore_locked_centers(board_state)
	if type(board_state.used_jokers) == "table" then
		local used = {}
		for k, v in pairs(board_state.used_jokers) do
			if v then
				used[tostring(k)] = true
			end
		end
		G.GAME.used_jokers = used
	end
	if board_state.joker_rate ~= nil then
		G.GAME.joker_rate = tonumber(board_state.joker_rate) or G.GAME.joker_rate
	end
	if board_state.tarot_rate ~= nil then
		G.GAME.tarot_rate = tonumber(board_state.tarot_rate) or G.GAME.tarot_rate
	end
	if board_state.planet_rate ~= nil then
		G.GAME.planet_rate = tonumber(board_state.planet_rate) or G.GAME.planet_rate
	end
	if board_state.spectral_rate ~= nil then
		G.GAME.spectral_rate = tonumber(board_state.spectral_rate) or G.GAME.spectral_rate
	end
	if board_state.playing_card_rate ~= nil then
		G.GAME.playing_card_rate = tonumber(board_state.playing_card_rate) or G.GAME.playing_card_rate
	end
	if board_state.edition_rate ~= nil then
		G.GAME.edition_rate = tonumber(board_state.edition_rate) or G.GAME.edition_rate
	end
	if board_state.shop_joker_max ~= nil then
		G.GAME.shop = G.GAME.shop or {}
		G.GAME.shop.joker_max = tonumber(board_state.shop_joker_max) or G.GAME.shop.joker_max
	end
	if type(board_state.banned_keys) == "table" then
		local banned = {}
		for k, v in pairs(board_state.banned_keys) do
			if v then
				banned[tostring(k)] = true
			end
		end
		G.GAME.banned_keys = banned
	end
	if type(board_state.pool_flags) == "table" then
		local flags = {}
		for k, v in pairs(board_state.pool_flags) do
			if type(v) == "boolean" then
				flags[tostring(k)] = v
			end
		end
		G.GAME.pool_flags = flags
	end
	G.GAME.modifiers = G.GAME.modifiers or {}
	if board_state.enable_eternals_in_shop ~= nil then
		G.GAME.modifiers.enable_eternals_in_shop = not not board_state.enable_eternals_in_shop
	end
	if board_state.enable_perishables_in_shop ~= nil then
		G.GAME.modifiers.enable_perishables_in_shop = not not board_state.enable_perishables_in_shop
	end
	if board_state.enable_rentals_in_shop ~= nil then
		G.GAME.modifiers.enable_rentals_in_shop = not not board_state.enable_rentals_in_shop
	end
	if board_state.first_shop_buffoon ~= nil then
		G.GAME.first_shop_buffoon = not not board_state.first_shop_buffoon
	end
	restore_locked_centers(board_state)
end

-- START_RUN carries the target's pool / shop-roll inputs captured once at
-- its run start (collection unlocks, used_jokers, rates, bans, pool flags).
-- Applying them keeps seeded shop rolls identical to the target's WITHOUT
-- any snapshot — snapshots stay reserved for switching watched players.
function SPECTATOR.perform_start_run(data)
	if not (G and G.GAME) then
		return false
	end
	local sim_inputs = data and data.sim_inputs
	if MP.REPLAY and MP.REPLAY.is_playing then
		-- The canonical initial snapshot already contains G.GAME run state; still
		-- apply profile unlock parity + pool wrapper so shop rolls stay identical.
		if type(sim_inputs) == "table" then
			restore_locked_centers(sim_inputs)
		end
		return true
	end

	if type(sim_inputs) == "table" then
		restore_shop_sim_inputs(sim_inputs)
	end
	if data and data.sort_id ~= nil then
		G.sort_id = tonumber(data.sort_id) or G.sort_id
	end
	return true
end

-- Comeback $ (Total Lives Lost / sandbox comeback money) is stored on
-- MP.GAME, not G.GAME. The spectator client's flags stay at the initial
-- "already given" state unless we copy the target's values before
-- evaluate_round builds the cash-out rows.
--
-- Game:update_round_eval queues create-then-wait-for-VT-then-evaluate_round.
-- A switch snapshot never finishes that ease (same as skip packs), so the
-- first row never appears. Build the overlay on-screen and call
-- evaluate_round the same way vanilla does after the panel lands.
function SPECTATOR.apply_live_board_state(board_state)
	if not (MP.CANONICAL_STATE and MP.CANONICAL_STATE.is_snapshot(board_state)) then
		return false, "Canonical replay snapshot is required."
	end
	if SPECTATOR.applying_snapshot then
		return false, "A canonical snapshot is already being restored."
	end
	SPECTATOR.applying_snapshot = true
	local accepted, err = MP.CANONICAL_STATE.request_restore(board_state, {
		-- UI/QoL mod diffs are allowed by lobby policy; do not block live catch-up on them.
		check_identity = false,
		on_complete = function(ok, restore_err)
			SPECTATOR.applying_snapshot = false
			if not ok then
				if MP.UTILS and MP.UTILS.trace_gameplay then
					MP.UTILS.trace_gameplay("spectator", "canonical_snapshot_failed", { error = restore_err, level = "error" })
				end
				return
			end
			SPECTATOR.eval_hold = false
			clear_pack_return_latch()
			SPECTATOR.current_step = tonumber(board_state.step) or SPECTATOR.current_step
			safe_call(MP.UI and MP.UI.reapply_active_multiplayer_blind_ui)
			safe_call(MP.UI and MP.UI.show_enemy_location)
			safe_call(MP.SYNC and MP.SYNC.TEAM_CARD and MP.SYNC.TEAM_CARD.flush_startup_remote_changes)
			safe_call(MP.NETWORKING_INTERNAL and MP.NETWORKING_INTERNAL.rebuild_spectator_phantoms)
			if not (MP.REPLAY and MP.REPLAY.is_playing) then
				safe_call(MP.UI and MP.UI.show_spectator_viewport, SPECTATOR.target_player_id, SPECTATOR.target_username)
			end
			if MP.TESTING and MP.TESTING.log_spectator then
				local areas = board_state.run and board_state.run.cardAreas or {}
				local h_count = (areas.hand and areas.hand.cards and #areas.hand.cards) or 0
				local d_count = (areas.deck and areas.deck.cards and #areas.deck.cards) or 0
				MP.TESTING.log_spectator("SNAP", "applied", string.format("step=%s st=%s hand=%d deck=%d",
					tostring(board_state.step or ""),
					tostring(board_state.run and board_state.run.STATE or ""),
					h_count, d_count))
			end
			if SPECTATOR.is_catching_up then finish_catch_up() else SPECTATOR.is_catching_up = false end
		end,
	})
	if not accepted then SPECTATOR.applying_snapshot = false end
	return accepted, err
end

function SPECTATOR.handle_spectator_history(payload)
	if not payload then
		return
	end

	local previous_target = SPECTATOR.target_player_id
	if previous_target ~= payload.targetPlayerId then
		-- History for a different target: drop anything queued for the old
		-- one so no replay action crosses the switch.
		clear_pending_replay_state()
		SPECTATOR.current_step = 0
	end

	SPECTATOR.is_spectating = true
	SPECTATOR.target_player_id = payload.targetPlayerId

	local seed = payload.seed
	local stake = payload.stake or 1
	local back = payload.back or "Red Deck"
	local challenge = payload.challenge
	local sleeve = payload.sleeve
	local cocktail = payload.cocktail

	local lobby_domain = MP.DOMAIN and MP.DOMAIN.LOBBY
	local update = {
		back = back,
		stake = tostring(stake),
		challenge = challenge,
		sleeve = sleeve,
		cocktail = cocktail,
	}
	if lobby_domain and lobby_domain.apply_option_update then
		lobby_domain.apply_option_update(update)
	elseif lobby_domain and lobby_domain.update_run_deck then
		lobby_domain.update_run_deck(update)
	end
	if MP.UTILS and MP.UTILS.get_deck_key_from_name then
		local deck_key = MP.UTILS.get_deck_key_from_name(back) or back
		local deck_center = G and G.P_CENTERS and (G.P_CENTERS[deck_key] or (get_deck_from_name and get_deck_from_name(back)))
		if deck_center and G and G.GAME then
			G.GAME["viewed_back"] = Back and Back(deck_center) or nil
		end
	end

	-- Snapshots are only for switching onto a player. watchTarget already
	-- put start_spectating into catch-up; do not request another because
	-- history arrived, a reroll happened, or a step was skipped.
	if G and G.STAGE == G.STAGES.RUN then
		if previous_target ~= payload.targetPlayerId and not SPECTATOR.is_catching_up then
			request_catch_up_snapshot(false)
		end
		return
	end

	-- Initial game startup when first joining a match
	if BALATRO.start_lobby_run then
		BALATRO.start_lobby_run({
			seed = seed,
			stake = stake,
		})
	end
end

function SPECTATOR.handle_spectator_action_stream(parsed_action)
	if not SPECTATOR.is_spectating then
		return
	end
	if parsed_action.playerId and parsed_action.playerId ~= SPECTATOR.target_player_id then
		return
	end

	local raw_data = parsed_action.actionData
	if not raw_data or raw_data == "" then
		return
	end

	local ok, action_obj = pcall(json.decode, raw_data)
	if not ok or not action_obj then
		return
	end

	-- Settlement markers are verification metadata, not actions: attach them
	-- to the executor so the next stable boundary proves the post-action state.
	if action_obj.settled == true and type(action_obj.sequence) == "number" then
		MP.REPLAY_EXECUTOR.attach_settled(action_obj.sequence, action_obj.verification)
		return
	end

	local normalized, normalize_err = MP.REPLAY_EXECUTOR.normalize(action_obj)
	if not normalized then
		if MP.UTILS and MP.UTILS.trace_gameplay then
			MP.UTILS.trace_gameplay("spectator", "action_envelope_rejected", { error = normalize_err, level = "error" })
		end
		return
	end
	action_obj = normalized
	-- Unnumbered derived stream events arrive with stepIndex = 0 and no envelope
	-- sequence; treat step < 1 as unnumbered instead of dropping <= current_step.
	local stream_step = tonumber(parsed_action.stepIndex)
	local step = tonumber(action_obj.step) or (stream_step and stream_step >= 1 and stream_step or nil)
	action_obj.step = step
	if step and step <= SPECTATOR.current_step then return end
	if SPECTATOR.is_catching_up then
		SPECTATOR.pending_actions[#SPECTATOR.pending_actions + 1] = action_obj
		return
	end
	local queue = MP.REPLAY_EXECUTOR.queue
	if #queue > 0 or MP.REPLAY_EXECUTOR.is_busy(action_obj.type) or (step and step > SPECTATOR.current_step + 1) then
		SPECTATOR.enqueue_replay_action(action_obj.type, action_obj.data, step, nil, action_obj.verification, action_obj.settledVerification)
		return
	end

	local executed, err = SPECTATOR.execute_action(action_obj)
	if executed == false then
		MP.REPLAY_EXECUTOR.fail(action_obj, err)
	end
end

function SPECTATOR.handle_spectator_receive_snapshot(payload)
	if not payload or not payload.snapshotData then
		return
	end
	if payload.targetPlayerId and payload.targetPlayerId ~= SPECTATOR.target_player_id then
		return
	end

	-- The run has not spawned yet (spectator still booting). Hold the
	-- snapshot; marking it applied here would discard the only catch-up
	-- board and leave us generating blind-select UI forever.
	if not (G and G.GAME and G.STAGE == G.STAGES.RUN) then
		SPECTATOR.pending_snapshot_payload = payload
		return
	end
	SPECTATOR.pending_snapshot_payload = nil

	local ok, decoded = pcall(json.decode, payload.snapshotData)
	if not (ok and type(decoded) == "table") then
		return
	end

	-- Applying a snapshot rebuilds the whole board; duplicates (server push
	-- racing a client request) and stale steps are dropped before unpacking
	-- so a single switch applies exactly one snapshot.
	local snapshot_step = tonumber(decoded.step)
	local fingerprint = {
		target = tostring(payload.targetPlayerId or SPECTATOR.target_player_id),
		step = snapshot_step,
		len = #payload.snapshotData,
	}
	local last = SPECTATOR.last_applied_snapshot
	if last
		and last.target == fingerprint.target
		and last.step == fingerprint.step
		and last.len == fingerprint.len then
		return
	end
	if snapshot_step and snapshot_step < SPECTATOR.current_step then
		return
	end

	-- Discard invalid mid-animation snapshots (HAND_PLAYED or DRAW_TO_HAND)
	-- to prevent corrupting local state with missing/drawing cards.
	local raw_state_val = decoded.state or (decoded.run and decoded.run.STATE)
	local raw_st = tonumber(raw_state_val) or raw_state_val
	if G and G.STATES and (raw_st == G.STATES.HAND_PLAYED or raw_st == G.STATES.DRAW_TO_HAND) then
		if MP.TESTING and MP.TESTING.log_spectator then
			MP.TESTING.log_spectator("SNAP", "reject_mid_anim", string.format("st=%s", tostring(raw_st)))
		end
		return
	end

	local board_state = decoded
	if decoded.encoding == "mp.str_pack.v1" and type(decoded.data) == "string" then
		if not (MP.UTILS and MP.UTILS.str_decode_and_unpack) then
			return
		end
		local unpacked, unpack_err = MP.UTILS.str_decode_and_unpack(decoded.data, "spectator.snapshot")
		if type(unpacked) ~= "table" then
			if MP.UTILS and MP.UTILS.trace_gameplay then
				MP.UTILS.trace_gameplay("spectator", "snapshot_unpack_failed", { error = unpack_err, level = "warn" })
			end
			return
		end
		board_state = unpacked
	end

	-- The snapshot is the target's authoritative post-action board, so any
	-- streamed action still waiting to become replayable is already baked
	-- into it; keeping them would only replay stale work on top.
	if #MP.REPLAY_EXECUTOR.queue > 0 then
		MP.REPLAY_EXECUTOR.clear()
	end

	if MP.TESTING and MP.TESTING.log_spectator then
		local tgt_short = tostring(payload.targetPlayerId or SPECTATOR.target_player_id):sub(1, 8)
		local areas = board_state.run and board_state.run.cardAreas or {}
		local h_count = (areas.hand and areas.hand.cards and #areas.hand.cards) or 0
		local d_count = (areas.deck and areas.deck.cards and #areas.deck.cards) or 0
		MP.TESTING.log_spectator("SNAP", "recv", string.format("tgt=%s step=%s st=%s hand=%d deck=%d bytes=%d",
			tgt_short, tostring(snapshot_step or board_state.step or ""), tostring(raw_st or ""),
			h_count, d_count, #payload.snapshotData))
	end

	local applied = SPECTATOR.apply_live_board_state(board_state)
	if applied == false then
		return
	end
	SPECTATOR.last_applied_snapshot = fingerprint
end

function SPECTATOR.flush_pending_snapshot()
	local pending = SPECTATOR.pending_snapshot_payload
	if not pending then
		return
	end
	if not (G and G.GAME and G.STAGE == G.STAGES.RUN) then
		return
	end
	SPECTATOR.handle_spectator_receive_snapshot(pending)
end

-- Called from the spectator viewport update cycle: if the current target is
-- gone, eliminated, or disconnected, switch to the next spectatable player
-- (or stop spectating when nobody is left) instead of freezing on a dead
-- board.
function SPECTATOR.ensure_target_valid()
	if not (SPECTATOR.is_spectating and SPECTATOR.target_player_id and ((MP.LOBBY and MP.LOBBY.players) or (MP.GAME and MP.GAME.enemies))) then
		return
	end

	local target = nil
	if MP.LOBBY and MP.LOBBY.players then
		for _, player in ipairs(MP.LOBBY.players) do
			if player.id == SPECTATOR.target_player_id then
				target = player
				break
			end
		end
	end
	if not target and MP.GAME and MP.GAME.enemies then
		target = MP.GAME.enemies[SPECTATOR.target_player_id]
	end

	local reason = nil
	if not target then
		reason = "left"
	elseif target.is_disconnected then
		reason = "disconnected"
	else
		local enemy = MP.GAME and MP.GAME.enemies and MP.GAME.enemies[target.id]
		local lives = (enemy and enemy.lives ~= nil and enemy.lives) or target.lives
		if lives ~= nil and tonumber(lives) <= 0 then
			reason = "eliminated"
		end
	end
	if not reason then
		SPECTATOR.target_invalid_since = nil
		return
	end

	-- Lobby snapshots can briefly omit a player. Wait a beat before hopping
	-- so we do not A↔B snapshot-spam on a flicker.
	local now = os.clock()
	SPECTATOR.target_invalid_since = SPECTATOR.target_invalid_since or now
	if (now - SPECTATOR.target_invalid_since) < 1 then
		return
	end
	SPECTATOR.target_invalid_since = nil

	local spectatable = SPECTATOR.get_spectatable_players()
	local next_target = nil
	for _, candidate in ipairs(spectatable) do
		if candidate.id ~= SPECTATOR.target_player_id then
			next_target = candidate
			break
		end
	end

	if next_target then
		SPECTATOR.start_spectating(next_target.id, next_target.username)
	else
		SPECTATOR.stop_spectating()
	end
end

-- The watched match finished (server 'matchEnded'): leave the board and show
-- the end-game overlay, which offers Spectate-again and Return to Lobby.
function SPECTATOR.handle_match_ended()
	local target_id = SPECTATOR.target_player_id or SPECTATOR.last_target_player_id
	if SPECTATOR.target_player_id then
		SPECTATOR.last_target_player_id = SPECTATOR.target_player_id
	end
	if target_id and MP.UI and MP.UI.prepare_spectator_end_game_view then
		MP.UI.prepare_spectator_end_game_view(target_id)
		SPECTATOR.preserve_end_game_view_once = true
	end
	SPECTATOR.stop_spectating()
	if MP.NETWORKING_INTERNAL and MP.NETWORKING_INTERNAL.handle_match_ended_runtime then
		MP.NETWORKING_INTERNAL.handle_match_ended_runtime()
	end
end

return SPECTATOR
