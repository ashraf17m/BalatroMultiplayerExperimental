local match_domain = MP.DOMAIN and MP.DOMAIN.MATCH or {}

local function reset_multiplayer_run_transition_state()
	if match_domain.reset_ready_blind_state then
		match_domain.reset_ready_blind_state()
	end
	if match_domain.clear_end_pvp then
		match_domain.clear_end_pvp()
	end
	if match_domain.clear_end_coop_blind then
		match_domain.clear_end_coop_blind()
	end
end

local function show_enemy_location()
	if MP.UI.show_enemy_location then
		MP.UI.show_enemy_location()
	end
end

local function set_multiplayer_location(location)
	MP.ACTIONS.set_location(location)
	show_enemy_location()
end

local function get_current_location_type()
	local location = tostring((MP.GAME and MP.GAME.location) or "")
	return location:match("^([^-]+)") or location
end

MP.HOOKS.register_method_hook(Game, "Game", "update_shop", "mp.run_runtime.location_shop", {
	before = function()
		if not G.STATE_COMPLETE then
			reset_multiplayer_run_transition_state()
		end

		if MP.in_match_context and MP.in_match_context() and not G.STATE_COMPLETE and not G.GAME.USING_RUN then
			if get_current_location_type() ~= "loc_shop" then
				if match_domain.set_spent_before_shop then
					match_domain.set_spent_before_shop(to_big(MP.GAME.spent_total or 0))
				end
			end
			set_multiplayer_location("loc_shop")
		end
	end,
})

MP.HOOKS.register_method_hook(Game, "Game", "update_blind_select", "mp.run_runtime.location_selecting", {
	before = function()
		if MP.in_match_context and MP.in_match_context() and not G.STATE_COMPLETE then
			set_multiplayer_location("loc_selecting")
		end
	end,
})

MP.HOOKS.register_method_hook(Game, "Game", "start_run", "mp.run_runtime.start_run", {
	before = function(ctx)
		local run_args = ctx and ctx.args and ctx.args[1]
		if not (run_args and run_args.savetext) then
			G.sort_id = 0
		end
		-- Opt-in solo recording starts BEFORE the run so the start_run after
		-- hooks (which record START_RUN whenever the recorder is active) see it.
		-- Lobby matches, restores, and replay playback are excluded inside.
		if MP.RECORDER and MP.RECORDER.maybe_start_singleplayer then
			MP.RECORDER.maybe_start_singleplayer(run_args)
		end
		-- Replay restores the recorded ruleset into LOBBY.config but has no lobby code, so
		-- get_active_ruleset() reports nil; fall back to it or LoadReworks resets pools to vanilla.
		local active_ruleset = MP.get_active_ruleset and MP.get_active_ruleset()
			or (run_args and run_args.mp_canonical_replay and MP.LOBBY and MP.LOBBY.config and MP.LOBBY.config.ruleset)
			or nil
		MP.LoadReworks(active_ruleset)
	end,
	after = function(ctx)
		if MP.sync_local_money_state then
			MP.sync_local_money_state()
		end

		if not MP.LOBBY.client.connected or not MP.LOBBY.code then return end

		if MP.UI and MP.UI.refresh_lives_hud_binding and not (MP.LOBBY.config and MP.LOBBY.config.disable_live_and_timer_hud) then
			MP.UI.refresh_lives_hud_binding()
		end

		if MP.SPECTATOR and (MP.SPECTATOR.is_spectator_role or MP.SPECTATOR.is_spectating) then
			if not MP.SPECTATOR.target_player_id and MP.SPECTATOR.get_spectatable_players then
				local spectatable = MP.SPECTATOR.get_spectatable_players()
				local target = spectatable[1]
				if target and MP.SPECTATOR.start_spectating then
					MP.SPECTATOR.start_spectating(target.id, target.username)
				end
			end
			return
		end

		-- Note: RECORDER.reset() intentionally NOT called here. Match flow
		-- (match_flow_runtime.start_match_runtime) resets the recorder before
		-- starting the run; resetting again after start_run would zero the step
		-- counter after START_RUN was recorded as step 1, so the next action
		-- would reuse step 1 and get dropped by spectators as a duplicate.
	end,
})

-- Solo recording lifecycle: wins, losses, and quits all close the recording.
-- win_game shows its overlay without an immediate state change, so a per-frame
-- terminal check is the version-independent way to catch both outcomes. The
-- step guard keeps the MENU branch from firing before the run has spawned.
if MP.GAME_UPDATE_CYCLE and MP.GAME_UPDATE_CYCLE.register_after then
	MP.GAME_UPDATE_CYCLE.register_after("mp.run_runtime.solo_recording_finish", function()
		local rec = MP.RECORDER
		if not (rec and rec.is_recording and rec.kind == "singleplayer") then
			return
		end
		if not (G and G.STATES) then
			return
		end
		if G.GAME and G.GAME.won then
			rec.finish_match("win", "completed")
		elseif G.STATE == G.STATES.GAME_OVER then
			rec.finish_match("loss", "completed")
		elseif G.STATE == G.STATES.MENU and (tonumber(rec.step_index) or 0) > 0 then
			rec.finish_match("abandoned", "completed")
		end
	end, 6)
end
