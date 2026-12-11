MP.REPLAY = MP.REPLAY or {}

local REPLAY = MP.REPLAY
local REPLAY_TARGET_ID = "offline_replay"
local BALATRO = MP.PLATFORM and MP.PLATFORM.BALATRO or {}

REPLAY.is_playing = false
REPLAY.paused = false
REPLAY.finished = false
REPLAY.data = nil
REPLAY.next_action_index = 1
REPLAY.SEEK_GAMESPEED = 4
REPLAY.SEEK_MP_SPEED = 16

local saving_with_restored_speed = false

local function apply_seek_speed_boost()
	if not (G and type(G.SETTINGS) == "table") then
		return
	end
	if (tonumber(G.SETTINGS.GAMESPEED) or 1) < REPLAY.SEEK_GAMESPEED then
		G.SETTINGS.GAMESPEED = REPLAY.SEEK_GAMESPEED
	end
	if (tonumber(G.SETTINGS.mp_speed) or 1) < REPLAY.SEEK_MP_SPEED then
		G.SETTINGS.mp_speed = REPLAY.SEEK_MP_SPEED
	end
end

local function install_save_settings_guard()
	if REPLAY._save_settings_guard_installed then
		return
	end
	if not (Game and type(Game.save_settings) == "function" and MP.HOOKS and MP.HOOKS.register_method_hook) then
		return
	end
	REPLAY._save_settings_guard_installed = MP.HOOKS.register_method_hook(
		Game,
		"Game",
		"save_settings",
		"mp.replay.preserve_seek_speed",
		{
			before = function()
				local saved = REPLAY._saved_seek_speed
				if not (saved and G and type(G.SETTINGS) == "table") or G.SETTINGS.paused then
					return
				end
				saving_with_restored_speed = true
				G.SETTINGS.GAMESPEED = saved.gamespeed
				G.SETTINGS.mp_speed = saved.mp_speed
			end,
			after = function()
				if not saving_with_restored_speed then
					return
				end
				saving_with_restored_speed = false
				if REPLAY.seek_target and REPLAY._saved_seek_speed and not (G and G.SETTINGS and G.SETTINGS.paused) then
					apply_seek_speed_boost()
				end
			end,
		}
	) == true
end

local function begin_seek_speed_boost()
	if not (G and type(G.SETTINGS) == "table") or G.SETTINGS.paused then
		return
	end
	install_save_settings_guard()
	if not REPLAY._saved_seek_speed then
		REPLAY._saved_seek_speed = {
			gamespeed = G.SETTINGS.GAMESPEED,
			mp_speed = G.SETTINGS.mp_speed,
		}
	end
	apply_seek_speed_boost()
end

local function restore_seek_speed()
	local saved = REPLAY._saved_seek_speed
	if not saved then
		return
	end
	REPLAY._saved_seek_speed = nil
	if G and type(G.SETTINGS) == "table" then
		G.SETTINGS.GAMESPEED = saved.gamespeed
		G.SETTINGS.mp_speed = saved.mp_speed
	end
end

function REPLAY.clear_seek_target(pause)
	REPLAY.seek_target = nil
	if pause ~= nil then
		REPLAY.paused = pause
	end
	restore_seek_speed()
end

local trace_replay = (MP.UTILS and MP.UTILS.trace_replay) or function() end

local function transition_active()
	return not not (G and G.screenwipe)
end

local function copy_table(value)
	if type(value) ~= "table" then
		return {}
	end
	if type(_G.copy_table) == "function" then
		return _G.copy_table(value)
	end
	local copy = {}
	for key, child in pairs(value) do
		copy[key] = type(child) == "table" and copy_table(child) or child
	end
	return copy
end

local function remember_lobby_setup()
	local lobby = MP.LOBBY or {}
	REPLAY.previous_lobby_setup = {
		config = copy_table(lobby.config),
		run_deck = copy_table(lobby.run_deck),
		lobby_type = lobby.lobby_type,
		players = copy_table(lobby.players),
		is_host = lobby.is_host,
		match_in_progress = lobby.match_in_progress,
	}
end

local function restore_lobby_setup()
	local previous = REPLAY.previous_lobby_setup
	if previous and MP.LOBBY and not MP.LOBBY.code then
		MP.LOBBY.config = previous.config
		MP.LOBBY.run_deck = previous.run_deck
		MP.LOBBY.lobby_type = previous.lobby_type
		MP.LOBBY.players = previous.players
		MP.LOBBY.is_host = previous.is_host
		MP.LOBBY.match_in_progress = previous.match_in_progress
	end
	REPLAY.previous_lobby_setup = nil
	REPLAY.viewpoint_player_id = nil
end

local function prepare_offline_viewer(replay)
	local spectator = MP.SPECTATOR
	MP.REPLAY_EXECUTOR.clear()
	spectator.pending_actions = {}
	spectator.pending_snapshot_payload = nil
	spectator.is_spectating = true
	spectator.is_catching_up = false
	MP.REPLAY_EXECUTOR.is_executing_action = false
	spectator.applying_snapshot = false
	spectator.eval_hold = false
	spectator.current_step = 0
	spectator.target_player_id = REPLAY_TARGET_ID
	spectator.target_username = replay.metadata.player_name or "Recorded player"
	spectator.target_invalid_since = nil

	if MP.DOMAIN and MP.DOMAIN.MATCH and MP.DOMAIN.MATCH.build_initial_state then
		MP.GAME = MP.DOMAIN.MATCH.build_initial_state()
	end
end

local function set_next_action_after(step)
	local actions = REPLAY.data.actions
	REPLAY.next_action_index = #actions + 1
	for index, action in ipairs(actions) do
		if (tonumber(action.sequence) or index) > step then
			REPLAY.next_action_index = index
			break
		end
	end
end

local function restore_snapshot(snapshot, completed_step, options)
	options = options or {}
	if REPLAY.restore_pending then return false, "Another replay state restore is already active." end
	if not (MP.CANONICAL_STATE and MP.CANONICAL_STATE.request_restore) then
		return false, "Canonical replay restoration is unavailable."
	end
	if tonumber(snapshot and snapshot.step) ~= completed_step then return false, "The snapshot has the wrong action boundary." end
	local spectator = MP.SPECTATOR
	MP.REPLAY_EXECUTOR.clear()
	spectator.pending_actions = {}
	MP.REPLAY_EXECUTOR.is_executing_action, spectator.is_catching_up = false, false
	local restore_token = {}
	REPLAY.restore_pending = restore_token
	REPLAY._restoring_step = completed_step
	local accepted, request_err = MP.CANONICAL_STATE.request_restore(snapshot, {
		-- Offline replay re-simulates actions on the restored state; an exact game/mod
		-- version match must not block playback. Adapter compatibility is still validated.
		check_identity = false,
		restore_token = restore_token,
		skip_wipe = options.skip_wipe == true or nil,
		animate_backwards = options.animate_backwards == true or nil,
		on_complete = function(ok, err)
			if REPLAY.restore_pending ~= restore_token then return end
			REPLAY.restore_pending = nil
			REPLAY._restoring_step = nil
			if not REPLAY.is_playing then return end
			if not ok then
				REPLAY._queued_seek_step = nil
				REPLAY.clear_seek_target(true)
				REPLAY.last_error = tostring(err or "The replay snapshot could not be restored.")
				trace_replay("snapshot_restore_failed", { step = completed_step, error = REPLAY.last_error, level = "error" })
				return
			end
			spectator.current_step = completed_step
			set_next_action_after(completed_step)
			REPLAY.initial_restored = true
			if REPLAY.seek_target and completed_step >= REPLAY.seek_target then
				REPLAY.clear_seek_target(true)
			end
			trace_replay("snapshot_restored", {
				step = completed_step, next_action_index = REPLAY.next_action_index,
				state = G and G.STATE or nil,
			})
			local queued_step = REPLAY._queued_seek_step
			REPLAY._queued_seek_step = nil
			if queued_step ~= nil and queued_step ~= completed_step and REPLAY.seek_to then
				REPLAY.seek_to(queued_step)
			end
		end,
	})
	if not accepted then
		if REPLAY.restore_pending == restore_token then
			REPLAY.restore_pending = nil
			REPLAY._restoring_step = nil
		end
		return false, request_err
	end
	return true
end
REPLAY._restore_snapshot = restore_snapshot

local function initial_completed_step()
	local replay = REPLAY.data
	return replay and (tonumber(replay.manifest and replay.manifest.initial_step)
		or tonumber(replay.initial_snapshot and replay.initial_snapshot.step)) or 0
end

local function restore_initial_snapshot(options)
	if REPLAY.initial_restored then return true end
	if REPLAY.restore_pending or transition_active() then return false end
	if not REPLAY.data then return false, "The replay has no canonical starting state." end
	-- The saved run itself creates the run shell. Starting a second seeded run
	-- through spectator history would consume RNG and invalidate this snapshot.
	local restored, err = restore_snapshot(REPLAY.data.initial_snapshot, initial_completed_step(), options)
	if not restored then
		REPLAY.startup_failed = true
		REPLAY.paused = true
		REPLAY.last_error = err
		trace_replay("initial_snapshot_failed", {
			step = initial_completed_step(), state = G and G.STATE or nil,
			error = err, level = "error",
		})
		return false, err
	end
	return true
end

function REPLAY._restore_initial_after_bake()
	if not (REPLAY.is_playing and REPLAY.data and REPLAY.data.initial_snapshot) then
		return false
	end
	REPLAY.initial_restored = false
	REPLAY.next_action_index = 1
	return restore_snapshot(REPLAY.data.initial_snapshot, initial_completed_step(), { skip_wipe = true })
end

local function controls_ready()
	if not (REPLAY.is_playing and REPLAY.data and REPLAY.initial_restored) then
		return false, "The replay is still loading."
	end
	if MP.REPLAY_BAKER and MP.REPLAY_BAKER.is_active and MP.REPLAY_BAKER.is_active() then
		return false, "Wait for replay indexing to finish."
	end
	if REPLAY.seek_target or REPLAY.restore_pending then
		return false, "Wait for seeking to finish."
	end
	if REPLAY.last_error then return false, REPLAY.last_error end
	if MP.CANONICAL_STATE then
		local stable, reason = MP.CANONICAL_STATE.is_stable_boundary()
		if not stable then
			return false, "Wait for the current action to settle (" .. tostring(reason or "unknown") .. ")."
		end
	end
	if transition_active() then
		return false, "Wait for the screen transition to finish."
	end
	local queue = MP.REPLAY_EXECUTOR.queue
	if #queue > 0 then
		return false, "Wait for the current action to finish."
	end
	return true
end

-- The terminal result is stored in the manifest, not the timeline (ENDGAME_*
-- routes are not journaled). Apply it when the recorded actions run out so the
-- final board reflects how the match ended.
local function apply_terminal_result()
	local result = REPLAY.data and REPLAY.data.manifest and REPLAY.data.manifest.result
	local domain = MP.DOMAIN and MP.DOMAIN.MATCH
	if not (result and domain) then return end
	local mark = result == "win" and domain.mark_match_won
		or result == "loss" and domain.mark_match_lost
		or (result == "abandoned" or result == "alone" or result == "ended") and domain.mark_match_abandoned
	if mark then mark() end
	if MP.UI and MP.UI.load_replay_end_game_state then
		MP.UI.load_replay_end_game_state(REPLAY.data)
	end
	-- Marking the domain changes no screen: without the overlay the viewer is
	-- left on the round-eval cash-out, which reads as a win after a loss.
	BALATRO.set_paused(true)
	BALATRO.call_ui_function("overlay_endgame_menu")
end

local function recording_completed()
	local manifest = REPLAY.data and REPLAY.data.manifest
	return not not (manifest and manifest.status == "completed")
end

local function settled_action_after(index)
	local actions = REPLAY.data and REPLAY.data.actions or {}
	for i = index + 1, #actions do
		if actions[i].settled == true then return true end
	end
	return false
end

local function has_baked_timeline()
	local replay = REPLAY.data
	return type(replay) == "table"
		and type(replay.timeline) == "table"
		and replay.timeline.complete == true
		and MP.REPLAY_STORE ~= nil
		and type(MP.REPLAY_STORE.read_baked_step) == "function"
end

function REPLAY.has_baked_timeline()
	return has_baked_timeline()
end

function REPLAY.get_timeline()
	local replay = REPLAY.data
	if type(replay) ~= "table" or type(replay.timeline) ~= "table" then
		return {}
	end
	return replay.timeline.steps or {}
end

local function feed_next_action(options)
	options = options or {}
	local spectator = MP.SPECTATOR
	local actions = REPLAY.data.actions
	local action = actions[REPLAY.next_action_index]
	while action and (tonumber(action.sequence) or REPLAY.next_action_index) <= spectator.current_step do
		REPLAY.next_action_index = REPLAY.next_action_index + 1
		action = actions[REPLAY.next_action_index]
	end
	if not action then
		local was_seeking = REPLAY.seek_target ~= nil
		REPLAY.clear_seek_target()
		if options.suppress_terminal then
			return false
		end
		REPLAY.finished = not was_seeking
		if REPLAY.finished then
			apply_terminal_result()
		end
		return false
	end
	local step = tonumber(action.sequence) or REPLAY.next_action_index
	if action.settled ~= true then
		-- A finished match can end on network churn (e.g. the friend's final
		-- score sync) that never settled before the terminal outcome arrived.
		-- With nothing settled after it, this is the tail of a completed
		-- recording: show the recorded result rather than stranding the viewer
		-- on the losing round's cash-out. An unsettled gap mid-replay still halts.
		if recording_completed() and not settled_action_after(REPLAY.next_action_index) then
			REPLAY.clear_seek_target()
			if options.suppress_terminal then
				return false
			end
			REPLAY.finished = true
			apply_terminal_result()
			return false
		end
		REPLAY.clear_seek_target(true)
		REPLAY.last_error = "Action #" .. tostring(step) .. " has no verified settlement marker; playback stopped before it."
		trace_replay("unsettled_action", { step = step, action = action.type, level = "error" })
		return false
	end
	if REPLAY.seek_target and step > REPLAY.seek_target then
		REPLAY.clear_seek_target(true)
		return false
	end
	local ok, executed, err = pcall(MP.REPLAY_EXECUTOR.execute, action)
	if not ok or executed == false then
		REPLAY.clear_seek_target(true)
		REPLAY.last_error = tostring(ok and err or executed)
		trace_replay("action_rejected", {
			step = step, action = action.type, state = G and G.STATE or nil,
			error = REPLAY.last_error, level = "error",
		})
		return false
	end
	REPLAY.next_action_index = REPLAY.next_action_index + 1
	trace_replay("action_accepted", {
		step = step, action = action.type, queue = #(MP.REPLAY_EXECUTOR.queue or {}),
	})
	return true
end
REPLAY._feed_next_action = feed_next_action

function REPLAY.start(replay, source)
	if REPLAY.leave_pending then
		return false, "Wait for the current replay to close."
	end
	if MP.LOBBY and MP.LOBBY.code then
		return false, "Leave the lobby before opening a replay."
	end
	if not (G and G.STAGES and G.STAGE == G.STAGES.MAIN_MENU) then
		return false, REPLAY.is_playing and "A replay is already open."
			or "Return to the main menu before opening a replay."
	end
	-- A replay opens only from the main menu, so a lingering is_playing flag here is an
	-- orphan (a failed restore, or a finished replay exited without Leave). Clear it
	-- instead of wedging every retry on "A replay is already open."
	if REPLAY.is_playing then REPLAY.stop() end
	if transition_active() then
		return false, "Wait for the screen transition to finish."
	end
	if type(replay) ~= "table" or not (MP.CANONICAL_STATE and MP.CANONICAL_STATE.is_snapshot
		and MP.CANONICAL_STATE.is_snapshot(replay.initial_snapshot)) then
		return false, "This replay has no valid canonical starting state."
	end
	if type(replay.actions) ~= "table" or type(replay.metadata) ~= "table"
		or not (MP.SPECTATOR and MP.SPECTATOR.perform_action) then
		return false, "Replay playback is unavailable."
	end

	remember_lobby_setup()
	REPLAY.data = replay
	REPLAY.source = source
	REPLAY.next_action_index = 1
	-- Load the initial board without advancing until the player presses Play.
	REPLAY.paused = true
	REPLAY.finished = false
	REPLAY.initial_restored = false
	REPLAY.restore_pending = nil
	REPLAY._queued_seek_step = nil
	REPLAY.clear_seek_target()
	REPLAY.startup_failed = false
	REPLAY.notice = nil
	REPLAY.last_error = nil
	REPLAY.is_playing = true
	prepare_offline_viewer(replay)
	local recorded_lobby = replay.initial_snapshot.lobby
	REPLAY.viewpoint_player_id = recorded_lobby and recorded_lobby.viewpoint_player_id or nil
	local match_domain = MP.DOMAIN and MP.DOMAIN.MATCH
	if match_domain and match_domain.apply_replay_lobby then
		match_domain.apply_replay_lobby(recorded_lobby)
	end

	local can_bake = REPLAY.BAKER_ENABLED ~= false
		and not has_baked_timeline()
		and MP.REPLAY_BAKER
		and type(MP.REPLAY_BAKER.start) == "function"
		and type(replay.directory) == "string" and replay.directory ~= ""
		and #replay.actions > 0
	if can_bake then
		local ok, started, bake_err = pcall(MP.REPLAY_BAKER.start, replay)
		if ok and started then
			return true
		end
		if not ok then bake_err = tostring(started) end
		trace_replay("bake_start_fallback", { error = bake_err, level = "warn" })
	end

	local restore_opts = has_baked_timeline() and { skip_wipe = true } or nil
	local ok, restored, err = pcall(restore_initial_snapshot, restore_opts)
	if not ok then restored, err = false, tostring(restored) end
	if restored == false and err then
		REPLAY.last_error = err
		if transition_active() then
			REPLAY.leave_pending, REPLAY.paused = true, true
		else
			REPLAY.stop()
		end
		return false, err
	end
	return true
end

local function trace_start_result(source, replay, ok, err)
	trace_replay(ok and "viewer_opened" or "viewer_start_failed", {
		source = source, replay_id = replay.manifest and replay.manifest.id,
		actions = type(replay.actions) == "table" and #replay.actions or 0,
		initial_step = replay.manifest and replay.manifest.initial_step,
		error = err, level = not ok and "error" or nil,
	})
	return ok, err
end

function REPLAY.start_latest(kind)
	if not MP.REPLAY_STORE then
		return false, "Replay storage is unavailable."
	end
	local replay, err = MP.REPLAY_STORE.load_latest(kind)
	if not replay then
		return false, err
	end
	return trace_start_result("latest", replay, REPLAY.start(replay, "latest"))
end

function REPLAY.start_saved(id)
	if not MP.REPLAY_STORE then
		return false, "Replay storage is unavailable."
	end
	local replay, err = MP.REPLAY_STORE.load_saved(id)
	if not replay then
		return false, err
	end
	return trace_start_result("saved", replay, REPLAY.start(replay, "saved"))
end

function REPLAY.toggle_pause()
	if REPLAY.is_playing and not REPLAY.finished and not REPLAY.seek_target and not REPLAY.startup_failed then
		REPLAY.paused = not REPLAY.paused
		REPLAY.notice = nil
	end
	return REPLAY.paused
end

local NON_STEP_SIMULATION_EVENTS = {
	SPEEDRUN = true,
	PHANTOM_ADD = true,
	PHANTOM_REMOVE = true,
	ASTEROID = true,
	LETS_GO_GAMBLING = true,
	EAT_PIZZA = true,
	MAGNET_REQUEST = true,
	MAGNET_RESPONSE = true,
}

-- A replay stop is a strategic/board decision the player made or a hand an
-- opponent played (tracked via ENEMY_INFO score/handsLeft changes). Non-hand
-- syncs (blind entry/duplicates/skips/life-loss ENEMY_INFO), cross-seat procs
-- (Phantom/Asteroid/Pizza/Magnet/etc.), locations, timers, and round outcomes
-- apply silently alongside main steps and never count as their own < > stop.
local function normalize_enemy_score(value)
	if value == nil then
		return nil
	end
	if type(value) == "table" and MP.INSANE_INT and MP.INSANE_INT.to_string then
		local ok, text = pcall(MP.INSANE_INT.to_string, value)
		if ok and text then
			return tostring(text)
		end
	end
	return tostring(value)
end

local function create_enemy_step_tracker(initial_snapshot)
	local tracker = {}
	local enemies = initial_snapshot and initial_snapshot.multiplayer and initial_snapshot.multiplayer.enemies
	if type(enemies) == "table" then
		for pid, enemy in pairs(enemies) do
			if type(enemy) == "table" then
				local score_str = normalize_enemy_score(enemy.score_text)
				if not score_str or score_str == "" then
					score_str = "0"
				end
				tracker[tostring(pid)] = {
					score = score_str,
					hands_left = tonumber(enemy.hands),
				}
			end
		end
	end
	return tracker
end
REPLAY._create_enemy_step_tracker = create_enemy_step_tracker

local function is_enemy_hand_played(action, enemy_tracker)
	local payload = action and (action.payload or action.data)
	if type(payload) ~= "table" then
		return false
	end
	local raw_pid = payload.playerId or payload.player_id
	if raw_pid == nil then
		return false
	end
	local pid = tostring(raw_pid)
	local score_raw = payload.score ~= nil and payload.score or payload.score_str
	local score_str = normalize_enemy_score(score_raw)
	if not score_str or score_str == "" then
		score_str = "0"
	end
	local hands_left = tonumber(payload.handsLeft ~= nil and payload.handsLeft or payload.hands_left_str)
	local has_life_loss = payload.lifeLossReason ~= nil
		or payload.life_loss_reason ~= nil
		or payload.previousLives ~= nil
		or payload.previous_lives ~= nil

	local prev = enemy_tracker and enemy_tracker[pid] or nil
	if enemy_tracker ~= nil then
		enemy_tracker[pid] = { score = score_str, hands_left = hands_left }
	end

	if has_life_loss then
		return false
	end
	-- Blind resets return score to "0"; never count those as a played hand.
	if score_str == "0" and prev ~= nil and prev.score ~= "0" then
		return false
	end
	if score_str ~= "0" and (prev == nil or score_str ~= prev.score) then
		return true
	end
	if prev ~= nil and prev.hands_left ~= nil and hands_left ~= nil and hands_left < prev.hands_left then
		return true
	end
	return false
end

local function is_decision(action, enemy_tracker)
	local action_type = action and action.type
	if NON_STEP_SIMULATION_EVENTS[action_type] then
		return false
	end
	if action_type == "ENEMY_INFO" then
		return is_enemy_hand_played(action, enemy_tracker)
	end
	local contract = MP.REPLAY_CONTRACT
	local entry = contract and contract.get_event and contract.get_event(action_type)
	return not not (entry and entry.effect == "simulation")
end
REPLAY._is_decision_action = is_decision

local function build_decision_steps(actions, initial_snapshot)
	local tracker = create_enemy_step_tracker(initial_snapshot)
	local steps = {}
	for index, action in ipairs(actions or {}) do
		local sequence = tonumber(action and action.sequence) or index
		if is_decision(action, tracker) then
			steps[sequence] = true
		end
	end
	return steps
end
REPLAY._build_decision_steps = build_decision_steps

local nav_cache = { data = nil, action_count = nil, floor = nil, steps = nil, ordered = nil }
local function ensure_navigation_cache()
	local data = REPLAY.data
	local actions = data and data.actions or {}
	local floor = initial_completed_step()
	if nav_cache.data == data and nav_cache.action_count == #actions
		and nav_cache.floor == floor and nav_cache.steps then
		return nav_cache
	end
	local steps = {}
	local tracker = create_enemy_step_tracker(data and data.initial_snapshot)
	-- Index 0 holds the starting snapshot boundary; 1..N hold decision stop sequences.
	local ordered = { [0] = floor }
	for index, action in ipairs(actions) do
		local sequence = tonumber(action.sequence) or index
		if is_decision(action, tracker) then
			local first_seen = not steps[sequence]
			steps[sequence] = true
			if first_seen and sequence > floor then
				ordered[#ordered + 1] = sequence
			end
		end
	end
	if #ordered == 0 then
		-- An idle-winner POV can finish with only opponent/sync events after START_RUN;
		-- expose those sequences as navigable stops instead of showing 0 / 0.
		for index, action in ipairs(actions) do
			local sequence = tonumber(action.sequence) or index
			if sequence > floor and not steps[sequence] then
				steps[sequence] = true
				ordered[#ordered + 1] = sequence
			end
		end
	end
	nav_cache.data = data
	nav_cache.action_count = #actions
	nav_cache.floor = floor
	nav_cache.steps = steps
	nav_cache.ordered = ordered
	return nav_cache
end

local function navigation_steps()
	return ensure_navigation_cache().steps
end

local function is_byproduct_step(action)
	return not navigation_steps()[tonumber(action.sequence)]
end

local function previous_step_sequence(current)
	local actions = REPLAY.data and REPLAY.data.actions or {}
	local steps = navigation_steps()
	for index = #actions, 1, -1 do
		local sequence = tonumber(actions[index].sequence) or index
		if sequence < current and steps[sequence] then
			return sequence
		end
	end
	return initial_completed_step()
end

local function next_step_sequence(current)
	local ordered = ensure_navigation_cache().ordered
	for i = 1, #ordered do
		if ordered[i] > current then
			return ordered[i]
		end
	end
	return nil
end

function REPLAY.step_sequences()
	return ensure_navigation_cache().ordered
end

function REPLAY.step_progress()
	local ordered = ensure_navigation_cache().ordered
	local current_step = tonumber(MP.SPECTATOR and MP.SPECTATOR.current_step) or 0
	local current = 0
	for i = 1, #ordered do
		if ordered[i] <= current_step then
			current = current + 1
		end
	end
	return current, #ordered
end

local function seek_via_checkpoint(target_step)
	local ready, err = controls_ready()
	if not ready then return false, err end
	local snapshot, completed_step = MP.REPLAY_STORE.read_checkpoint(REPLAY.data, target_step)
	if not snapshot then
		local message = completed_step or "Could not read a replay checkpoint."
		trace_replay("seek_failed", { step = target_step, error = message, level = "error" })
		return false, message
	end
	REPLAY.paused = true
	REPLAY.finished = false
	REPLAY.notice = nil
	REPLAY.last_error = nil
	REPLAY.seek_target = target_step
	begin_seek_speed_boost()
	local restored, restore_err = restore_snapshot(snapshot, completed_step)
	if not restored then
		REPLAY.clear_seek_target()
		REPLAY.last_error = restore_err
		trace_replay("seek_snapshot_failed", {
			step = target_step, checkpoint_step = completed_step, error = restore_err, level = "error",
		})
		return false, restore_err
	end
	return true
end

local function attach_legacy_eval_hint(snapshot, resolved_step, floor)
	if not (snapshot and snapshot.run and G and G.STATES and snapshot.run.STATE == G.STATES.ROUND_EVAL) then
		return
	end
	local mp = snapshot.multiplayer
	if type(mp) == "table" and type(mp.eval_context) == "table"
		and type(mp.eval_context.eval_rows) == "table" and #mp.eval_context.eval_rows > 0 then
		return
	end
	local earliest = math.max(floor, resolved_step - 4)
	for prev_step = resolved_step - 1, earliest, -1 do
		local prev = MP.REPLAY_STORE and MP.REPLAY_STORE.read_baked_step
			and MP.REPLAY_STORE.read_baked_step(REPLAY.data, prev_step) or nil
		if not prev and prev_step <= floor and REPLAY.data and REPLAY.data.initial_snapshot then
			prev = REPLAY.data.initial_snapshot
		end
		local b = prev and prev.run and prev.run.BLIND
		if type(b) == "table" and ((tonumber(b.chips) or 0) > 0
			or (type(b.name) == "string" and b.name ~= "")
			or (type(b.config_blind) == "string" and b.config_blind ~= "")) then
			snapshot.multiplayer = snapshot.multiplayer or {}
			snapshot.multiplayer._pre_eval_snapshot_hint = {
				blind = b,
				last_blind = prev.run.GAME and prev.run.GAME.last_blind or nil,
				tags = prev.run.tags,
				comeback_bonus_given = prev.multiplayer and prev.multiplayer.comeback_bonus_given,
				comeback_bonus = prev.multiplayer and prev.multiplayer.comeback_bonus,
			}
			return
		end
	end
end

function REPLAY.seek_to(target_step, options)
	options = options or {}
	if not (REPLAY.is_playing and REPLAY.data) then
		return false, "No replay is open."
	end
	if MP.REPLAY_BAKER and MP.REPLAY_BAKER.is_active and MP.REPLAY_BAKER.is_active() then
		return false, "Wait for replay indexing to finish."
	end
	local floor = initial_completed_step()
	target_step = math.max(floor, math.floor(tonumber(target_step) or 0))
	local actions = REPLAY.data.actions or {}
	local max_step = #actions > 0 and (tonumber(actions[#actions].sequence) or #actions) or floor
	if target_step > max_step then
		target_step = max_step
	end

	if REPLAY.restore_pending then
		if has_baked_timeline() then
			REPLAY._queued_seek_step = target_step
			return true
		end
		return false, "Wait for seeking to finish."
	end

	if has_baked_timeline() then
		if not REPLAY.initial_restored then
			return false, "The replay is still loading."
		end
		REPLAY.paused = true
		REPLAY.finished = false
		REPLAY.notice = nil
		REPLAY.last_error = nil
		local snapshot, resolved_step = MP.REPLAY_STORE.read_baked_step(REPLAY.data, target_step)
		if not snapshot and target_step <= floor and REPLAY.data.initial_snapshot then
			snapshot, resolved_step = REPLAY.data.initial_snapshot, floor
		end
		if snapshot then
			attach_legacy_eval_hint(snapshot, resolved_step, floor)
			REPLAY.clear_seek_target(true)
			local restored, restore_err = restore_snapshot(snapshot, resolved_step, {
				skip_wipe = true,
				animate_backwards = options.animate_backwards == true,
			})
			if restored then
				if resolved_step < target_step then
					REPLAY.seek_target = target_step
				end
				return true
			end
			trace_replay("baked_seek_fallback", { step = target_step, error = restore_err, level = "warn" })
		end
	end

	return seek_via_checkpoint(target_step)
end

function REPLAY.previous()
	if has_baked_timeline() then
		if not (REPLAY.is_playing and REPLAY.data and REPLAY.initial_restored) then
			return false, "The replay is still loading."
		end
		if MP.REPLAY_BAKER and MP.REPLAY_BAKER.is_active and MP.REPLAY_BAKER.is_active() then
			return false, "Wait for replay indexing to finish."
		end
		local floor = initial_completed_step()
		local current = REPLAY._queued_seek_step
			or (REPLAY.restore_pending and REPLAY._restoring_step)
			or (tonumber(MP.SPECTATOR and MP.SPECTATOR.current_step) or 0)
		if current <= floor then
			return false, "Already at the start of the replay."
		end
		local is_single_step_back = (not REPLAY.restore_pending and not REPLAY._queued_seek_step)
		return REPLAY.seek_to(previous_step_sequence(current), {
			animate_backwards = is_single_step_back,
		})
	end

	local ready, err = controls_ready()
	if not ready then return false, err end
	local current = tonumber(MP.SPECTATOR.current_step) or 0
	if current <= initial_completed_step() then
		return false, "Already at the start of the replay."
	end
	return seek_via_checkpoint(previous_step_sequence(current))
end

local function glide_past_byproducts(actions, spectator)
	local fed = feed_next_action()
	-- Byproducts (info syncs, locations, money) change no decision surface;
	-- glide past them so stops and auto-play land on the next decision or seek target.
	while fed and #(MP.REPLAY_EXECUTOR.queue or {}) == 0
		and not (REPLAY.seek_target and spectator.current_step >= REPLAY.seek_target)
		and is_byproduct_step(actions[REPLAY.next_action_index - 1]) do
		fed = feed_next_action()
	end
	return fed
end

function REPLAY.next()
	if has_baked_timeline() then
		if not (REPLAY.is_playing and REPLAY.data and REPLAY.initial_restored) then
			return false, "The replay is still loading."
		end
		if MP.REPLAY_BAKER and MP.REPLAY_BAKER.is_active and MP.REPLAY_BAKER.is_active() then
			return false, "Wait for replay indexing to finish."
		end
		if REPLAY.last_error then
			return false, REPLAY.last_error
		end
		local queue = MP.REPLAY_EXECUTOR and MP.REPLAY_EXECUTOR.queue or {}
		local unstable = MP.CANONICAL_STATE and MP.CANONICAL_STATE.is_stable_boundary
			and not MP.CANONICAL_STATE.is_stable_boundary()
		local busy = REPLAY.restore_pending ~= nil or REPLAY.seek_target ~= nil
			or #queue > 0 or transition_active() or unstable
		if busy then
			-- Rapid >> taps skip waiting on live animations/restores and jump via baked snapshots.
			local current = REPLAY._queued_seek_step
				or (REPLAY.restore_pending and REPLAY._restoring_step)
				or (tonumber(MP.SPECTATOR and MP.SPECTATOR.current_step) or 0)
			if not REPLAY.restore_pending then
				local actions = REPLAY.data.actions or {}
				local last_fed = actions[(tonumber(REPLAY.next_action_index) or 1) - 1]
				local last_seq = last_fed and tonumber(last_fed.sequence) or 0
				local seek_target = tonumber(REPLAY.seek_target) or 0
				if seek_target > current then
					current = seek_target
				elseif last_seq > current then
					current = last_seq
				end
			end
			local target_step = next_step_sequence(current)
			if not target_step then
				REPLAY.finished = true
				return false, "Already at the end of the replay."
			end
			return REPLAY.seek_to(target_step)
		end
	end

	local ready, err = controls_ready()
	if not ready then return false, err end
	if REPLAY.next_action_index > #REPLAY.data.actions then
		REPLAY.finished = true
		return false, "Already at the end of the replay."
	end
	REPLAY.paused = true
	REPLAY.finished = false
	REPLAY.notice = nil
	REPLAY.last_error = nil
	local fed = glide_past_byproducts(REPLAY.data.actions, MP.SPECTATOR)
	return fed, fed and nil or REPLAY.last_error
end

function REPLAY.save()
	if not (REPLAY.is_playing and REPLAY.data) then
		return nil, "No replay is open."
	end
	if REPLAY.source ~= "latest" then
		return nil, "This replay is already permanently saved."
	end
	local metadata = REPLAY.data.manifest and REPLAY.data.manifest.metadata or {}
	return MP.REPLAY_STORE.save_latest(REPLAY.data.manifest.id, metadata.kind)
end

function REPLAY.stop()
	if not REPLAY.is_playing then
		return
	end
	REPLAY.is_playing = false
	REPLAY._queued_seek_step = nil
	REPLAY._restoring_step = nil
	if MP.REPLAY_BAKER and MP.REPLAY_BAKER.is_active and MP.REPLAY_BAKER.is_active() then
		MP.REPLAY_BAKER.cancel()
	end
	local restore_token = REPLAY.restore_pending
	REPLAY.restore_pending = nil
	if restore_token and MP.CANONICAL_STATE and MP.CANONICAL_STATE.cancel_restore then
		MP.CANONICAL_STATE.cancel_restore(restore_token)
	end
	if MP.CANONICAL_STATE and MP.CANONICAL_STATE.clear_backward_morph then
		MP.CANONICAL_STATE.clear_backward_morph()
	end
	if MP.REPLAY_STORE and MP.REPLAY_STORE.clear_baked_cache then
		MP.REPLAY_STORE.clear_baked_cache()
	end
	REPLAY.paused = false
	REPLAY.finished = false
	REPLAY.data = nil
	REPLAY.source = nil
	REPLAY.next_action_index = 1
	REPLAY.clear_seek_target()
	REPLAY.initial_restored = false
	REPLAY.startup_failed = false
	REPLAY.notice = nil
	REPLAY.last_error = nil
	if MP.UI and MP.UI.hide_replay_viewport then
		MP.UI.hide_replay_viewport()
	end
	if MP.UI and MP.UI.remove_player_list then
		MP.UI.remove_player_list(true)
	end
	if MP.UI and MP.UI.reset_player_list_runtime then
		MP.UI.reset_player_list_runtime()
	end
	if MP.SPECTATOR and MP.SPECTATOR.stop_spectating then
		MP.SPECTATOR.stop_spectating()
	end
	if MP.SPECTATOR then
		MP.SPECTATOR.last_target_player_id = nil
		MP.SPECTATOR.preserve_end_game_view_once = nil
	end
	if MP.UI and MP.UI.reset_end_game_view_runtime then
		MP.UI.reset_end_game_view_runtime({ preserve_cache = false })
	end
	restore_lobby_setup()
end

local function finish_leave()
	REPLAY.leave_pending = nil
	REPLAY.stop()
	-- Do not stack go_to_menu on an already-completed return to the menu.
	if G and G.FUNCS and G.FUNCS.go_to_menu
		and (not G.STAGES or G.STAGE ~= G.STAGES.MAIN_MENU) then
		G.FUNCS.go_to_menu()
	end
end

function REPLAY.leave()
	if not REPLAY.is_playing then
		return
	end
	if transition_active() then
		REPLAY.leave_pending = true
		REPLAY.paused = true
		return
	end
	finish_leave()
end

function REPLAY.update()
	if MP.REPLAY_BAKER and MP.REPLAY_BAKER.is_active and MP.REPLAY_BAKER.is_active() then
		return
	end
	if G and type(G.SETTINGS) == "table" and G.SETTINGS.paused then
		if REPLAY._saved_seek_speed then
			restore_seek_speed()
		end
	elseif not REPLAY.seek_target and REPLAY._saved_seek_speed then
		restore_seek_speed()
	elseif REPLAY.seek_target and REPLAY.is_playing and not REPLAY.startup_failed and not REPLAY.last_error then
		begin_seek_speed_boost()
	end
	if REPLAY.leave_pending then
		if not transition_active() then finish_leave() end
		return
	end
	if not REPLAY.is_playing or REPLAY.startup_failed or REPLAY.last_error
		or REPLAY.restore_pending then return end
	if transition_active() then return end
	if not restore_initial_snapshot() then return end
	if (REPLAY.paused and not REPLAY.seek_target) or REPLAY.finished then return end
	local spectator = MP.SPECTATOR
	if MP.REPLAY_EXECUTOR.queue and #MP.REPLAY_EXECUTOR.queue > 0 then
		return
	end
	if MP.CANONICAL_STATE and not MP.CANONICAL_STATE.is_stable_boundary() then
		return
	end
	if REPLAY.seek_target and spectator.current_step >= REPLAY.seek_target then
		REPLAY.clear_seek_target(true)
		return
	end
	glide_past_byproducts(REPLAY.data.actions, spectator)
	if REPLAY.seek_target and spectator.current_step >= REPLAY.seek_target
		and #(MP.REPLAY_EXECUTOR.queue or {}) == 0 then
		REPLAY.clear_seek_target(true)
	end
end

if MP.GAME_UPDATE_CYCLE and MP.GAME_UPDATE_CYCLE.register_after then
	MP.GAME_UPDATE_CYCLE.register_after("mp.replay.controller", function()
		REPLAY.update()
	end, 10)
end

return REPLAY
