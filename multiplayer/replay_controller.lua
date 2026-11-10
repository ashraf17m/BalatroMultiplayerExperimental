MP.REPLAY = MP.REPLAY or {}

local REPLAY = MP.REPLAY
local REPLAY_TARGET_ID = "offline_replay"

REPLAY.is_playing = false
REPLAY.paused = false
REPLAY.finished = false
REPLAY.data = nil
REPLAY.next_action_index = 1

local function trace_replay(event, fields)
	if MP.UTILS and MP.UTILS.trace_gameplay then
		MP.UTILS.trace_gameplay("replay", event, fields)
	end
end

local function transition_active()
	return not not (G and G.screenwipe)
end

local function copy_table(value)
	if type(value) ~= "table" then
		return {}
	end
	if MP.UTILS and MP.UTILS.copy_table then
		return MP.UTILS.copy_table(value)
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
	spectator.pending_replay_queue = {}
	spectator.pending_actions = {}
	spectator.pending_snapshot_payload = nil
	spectator.is_spectating = true
	spectator.is_catching_up = false
	spectator.is_executing_action = false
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

local function restore_snapshot(snapshot, completed_step)
	if REPLAY.restore_pending then return false, "Another replay state restore is already active." end
	if not (MP.CANONICAL_STATE and MP.CANONICAL_STATE.request_restore) then
		return false, "Canonical replay restoration is unavailable."
	end
	if tonumber(snapshot and snapshot.step) ~= completed_step then return false, "The snapshot has the wrong action boundary." end
	local spectator = MP.SPECTATOR
	spectator.pending_replay_queue, spectator.pending_actions = {}, {}
	spectator.is_executing_action, spectator.is_catching_up = false, false
	local restore_token = {}
	REPLAY.restore_pending = restore_token
	local accepted, request_err = MP.CANONICAL_STATE.request_restore(snapshot, {
		-- Offline replay re-simulates actions on the restored state; an exact game/mod
		-- version match must not block playback. Adapter compatibility is still validated.
		check_identity = false,
		restore_token = restore_token,
		on_complete = function(ok, err)
			if REPLAY.restore_pending ~= restore_token then return end
			REPLAY.restore_pending = nil
			if not REPLAY.is_playing then return end
			if not ok then
				REPLAY.paused, REPLAY.seek_target = true, nil
				REPLAY.last_error = tostring(err or "The replay snapshot could not be restored.")
				trace_replay("snapshot_restore_failed", { step = completed_step, error = REPLAY.last_error, level = "error" })
				return
			end
			spectator.current_step = completed_step
			set_next_action_after(completed_step)
			REPLAY.initial_restored = true
			if REPLAY.seek_target and completed_step >= REPLAY.seek_target then
				REPLAY.seek_target, REPLAY.paused = nil, true
			end
			trace_replay("snapshot_restored", {
				step = completed_step, next_action_index = REPLAY.next_action_index,
				state = G and G.STATE or nil,
			})
		end,
	})
	if not accepted then
		if REPLAY.restore_pending == restore_token then REPLAY.restore_pending = nil end
		return false, request_err
	end
	return true
end

local function initial_completed_step()
	local replay = REPLAY.data
	return replay and (tonumber(replay.manifest and replay.manifest.initial_step)
		or tonumber(replay.initial_snapshot and replay.initial_snapshot.step)) or 0
end

local function restore_initial_snapshot()
	if REPLAY.initial_restored then return true end
	if REPLAY.restore_pending or transition_active() then return false end
	if not REPLAY.data then return false, "The replay has no canonical starting state." end
	-- The saved run itself creates the run shell. Starting a second seeded run
	-- through spectator history would consume RNG and invalidate this snapshot.
	local restored, err = restore_snapshot(REPLAY.data.initial_snapshot, initial_completed_step())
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

local function controls_ready()
	if not (REPLAY.is_playing and REPLAY.data and REPLAY.initial_restored) then
		return false, "The replay is still loading."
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
	local queue = MP.SPECTATOR.pending_replay_queue or {}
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

local function feed_next_action()
	local spectator = MP.SPECTATOR
	local actions = REPLAY.data.actions
	local action = actions[REPLAY.next_action_index]
	while action and (tonumber(action.sequence) or REPLAY.next_action_index) <= spectator.current_step do
		REPLAY.next_action_index = REPLAY.next_action_index + 1
		action = actions[REPLAY.next_action_index]
	end
	if not action then
		REPLAY.finished = not REPLAY.seek_target
		REPLAY.seek_target = nil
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
			REPLAY.finished = true
			REPLAY.seek_target = nil
			apply_terminal_result()
			return false
		end
		REPLAY.paused, REPLAY.seek_target = true, nil
		REPLAY.last_error = "Action #" .. tostring(step) .. " has no verified settlement marker; playback stopped before it."
		trace_replay("unsettled_action", { step = step, action = action.type, level = "error" })
		return false
	end
	if REPLAY.seek_target and step > REPLAY.seek_target then
		REPLAY.seek_target, REPLAY.paused = nil, true
		return false
	end
	local ok, executed, err = pcall(spectator.execute_action, action)
	if not ok or executed == false then
		REPLAY.paused, REPLAY.seek_target = true, nil
		REPLAY.last_error = tostring(ok and err or executed)
		trace_replay("action_rejected", {
			step = step, action = action.type, state = G and G.STATE or nil,
			error = REPLAY.last_error, level = "error",
		})
		return false
	end
	REPLAY.next_action_index = REPLAY.next_action_index + 1
	trace_replay("action_accepted", {
		step = step, action = action.type, queue = #(spectator.pending_replay_queue or {}),
	})
	return true
end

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
	REPLAY.seek_target = nil
	REPLAY.startup_ticks = 0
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

	local ok, restored, err = pcall(restore_initial_snapshot)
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

function REPLAY.start_latest()
	if not MP.REPLAY_STORE then
		return false, "Replay storage is unavailable."
	end
	local replay, err = MP.REPLAY_STORE.load_latest()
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

-- A replay stop is a decision the player made (effect "simulation") or a hand
-- the friend scored (ENEMY_INFO with a rising score). Round-start syncs, score
-- resets, locations, and other info churn are byproducts: they are applied
-- silently between stops and never surfaced as their own < > step.
local function is_decision(action)
	local contract = MP.REPLAY_CONTRACT
	local entry = contract and contract.get_event and contract.get_event(action and action.type)
	return not not (entry and entry.effect == "simulation")
end

local nav_cache = { data = nil, steps = nil }
local function navigation_steps()
	local data = REPLAY.data
	if nav_cache.data == data and nav_cache.steps then return nav_cache.steps end
	local steps, score = {}, {}
	for index, action in ipairs(data and data.actions or {}) do
		local sequence = tonumber(action.sequence) or index
		local stop = is_decision(action)
		if action.type == "ENEMY_INFO" then
			local payload = action.payload or {}
			local player = payload.playerId or "_"
			local current = tonumber(payload.score) or 0
			if current > (score[player] or 0) then stop = true end
			score[player] = current
		end
		if stop then steps[sequence] = true end
	end
	nav_cache.data, nav_cache.steps = data, steps
	return steps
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

function REPLAY.step_progress()
	local actions = REPLAY.data and REPLAY.data.actions or {}
	local steps = navigation_steps()
	local current_step = tonumber(MP.SPECTATOR and MP.SPECTATOR.current_step) or 0
	-- Stops baked into the initial snapshot (e.g. START_RUN) are already on
	-- the board and can never be a navigation stop, so they don't count.
	local floor = initial_completed_step()
	local current, total = 0, 0
	for index, action in ipairs(actions) do
		local sequence = tonumber(action.sequence) or index
		if sequence > floor and steps[sequence] then
			total = total + 1
			if sequence <= current_step then
				current = current + 1
			end
		end
	end
	return current, total
end

function REPLAY.previous()
	local ready, err = controls_ready()
	if not ready then return false, err end
	local current = tonumber(MP.SPECTATOR.current_step) or 0
	if current <= initial_completed_step() then
		return false, "Already at the start of the replay."
	end

	local target = previous_step_sequence(current)
	local snapshot, completed_step = MP.REPLAY_STORE.read_checkpoint(REPLAY.data, target)
	if not snapshot then
		local message = completed_step or "Could not read a replay checkpoint."
		trace_replay("seek_failed", { step = target, error = message, level = "error" })
		return false, message
	end
	REPLAY.paused = true
	REPLAY.finished = false
	REPLAY.notice = nil
	REPLAY.last_error = nil
	REPLAY.seek_target = target
	local restored, restore_err = restore_snapshot(snapshot, completed_step)
	if not restored then
		REPLAY.seek_target = nil
		REPLAY.last_error = restore_err
		trace_replay("seek_snapshot_failed", {
			step = target, checkpoint_step = completed_step, error = restore_err, level = "error",
		})
		return false, restore_err
	end
	return true
end

function REPLAY.next()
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
	local spectator = MP.SPECTATOR
	local actions = REPLAY.data.actions
	local fed = feed_next_action()
	-- Byproducts (info syncs, locations, money) are consequences of decisions
	-- and scored hands, not stops. Glide past them until a press lands on the
	-- next stop, or we reach the seek target.
	while fed and #(spectator.pending_replay_queue or {}) == 0
		and not (REPLAY.seek_target and spectator.current_step >= REPLAY.seek_target)
		and is_byproduct_step(actions[REPLAY.next_action_index - 1]) do
		fed = feed_next_action()
	end
	return fed, fed and nil or REPLAY.last_error
end

function REPLAY.save()
	if not (REPLAY.is_playing and REPLAY.data) then
		return nil, "No replay is open."
	end
	if REPLAY.source ~= "latest" then
		return nil, "This replay is already permanently saved."
	end
	return MP.REPLAY_STORE.save_latest(REPLAY.data.manifest.id)
end

function REPLAY.stop()
	if not REPLAY.is_playing then
		return
	end
	REPLAY.is_playing = false
	local restore_token = REPLAY.restore_pending
	REPLAY.restore_pending = nil
	if restore_token and MP.CANONICAL_STATE and MP.CANONICAL_STATE.cancel_restore then
		MP.CANONICAL_STATE.cancel_restore(restore_token)
	end
	REPLAY.paused = false
	REPLAY.finished = false
	REPLAY.data = nil
	REPLAY.source = nil
	REPLAY.next_action_index = 1
	REPLAY.seek_target = nil
	REPLAY.initial_restored = false
	REPLAY.startup_ticks = 0
	REPLAY.startup_failed = false
	REPLAY.notice = nil
	REPLAY.last_error = nil
	if MP.UI and MP.UI.hide_replay_viewport then
		MP.UI.hide_replay_viewport()
	end
	if MP.SPECTATOR and MP.SPECTATOR.stop_spectating then
		MP.SPECTATOR.stop_spectating()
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
	if spectator.pending_replay_queue and #spectator.pending_replay_queue > 0 then
		return
	end
	if MP.CANONICAL_STATE and not MP.CANONICAL_STATE.is_stable_boundary() then
		return
	end
	if REPLAY.seek_target and spectator.current_step >= REPLAY.seek_target then
		REPLAY.seek_target, REPLAY.paused = nil, true
		return
	end
	local actions = REPLAY.data.actions
	local fed = feed_next_action()
	-- Byproducts change no decision surface; glide past them in auto-play too so
	-- the viewer never idles on a consequence, stopping at the next stop or the
	-- seek target.
	while fed and #(spectator.pending_replay_queue or {}) == 0
		and not (REPLAY.seek_target and spectator.current_step >= REPLAY.seek_target)
		and is_byproduct_step(actions[REPLAY.next_action_index - 1]) do
		fed = feed_next_action()
	end
	if REPLAY.seek_target and spectator.current_step >= REPLAY.seek_target
		and #(spectator.pending_replay_queue or {}) == 0 then
		REPLAY.seek_target, REPLAY.paused = nil, true
	end
end

if MP.GAME_UPDATE_CYCLE and MP.GAME_UPDATE_CYCLE.register_after then
	MP.GAME_UPDATE_CYCLE.register_after("mp.replay.controller", function()
		REPLAY.update()
	end, 10)
end

return REPLAY
