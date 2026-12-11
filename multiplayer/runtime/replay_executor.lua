-- The single ordered playback executor, shared by live spectating and offline
-- replay: restore -> wait for event -> validate phase -> apply -> settle ->
-- verify -> advance. The queue pump lives here; event handlers live in
-- action_playback.lua (MP.SPECTATOR.perform_action) and readiness POLICY lives
-- in replay_contract/readiness.lua. This module owns the loop, the envelope
-- boundary, and the always-on integrity verification of recorded hashes.
MP.REPLAY_EXECUTOR = MP.REPLAY_EXECUTOR or {}

local EXECUTOR = MP.REPLAY_EXECUTOR
EXECUTOR.queue = EXECUTOR.queue or {}
EXECUTOR.is_executing_action = false
-- step -> { type, pre, post } awaiting a real stable boundary after apply.
EXECUTOR.pending_verification = EXECUTOR.pending_verification or {}
-- step -> settled marker that arrived before its action was applied (live).
EXECUTOR.settled_markers = EXECUTOR.settled_markers or {}

local PENDING_RETRY_TIMEOUT = 4
local PHASE_RETRY_TIMEOUT = 17
-- Readiness waits are bounded by wall-clock time, not tick counts, so high-FPS
-- frame rates neither burn retry budgets prematurely nor hang the queue head.
local STUCK_BUSY_TIMEOUT = 20

local function spectator()
	return MP.SPECTATOR
end

local function offline_replay()
	return MP.REPLAY and MP.REPLAY.is_playing
end

local trace = (MP.UTILS and MP.UTILS.trace_replay) or function() end

local function numeric_step(step)
	if step == nil then
		return nil
	end
	local numeric = tonumber(step)
	if not numeric or numeric < 1 or numeric % 1 ~= 0 then
		return nil, "Invalid action step."
	end
	return numeric
end

-- Convert the persisted/streamed v2 envelope once at the playback boundary.
-- Internal queue entries deliberately retain the engine-facing shape.
function EXECUTOR.normalize(action)
	if type(action) ~= "table" or type(action.type) ~= "string" or action.type == "" then
		return nil, "Invalid replay action."
	end
	if action.format == nil and action.sequence == nil and action.payload == nil then return action end
	if action.format ~= "mpe.action_replay" or action.formatVersion ~= 2
		or type(action.payload) ~= "table" or type(action.sequence) ~= "number" then
		return nil, "Unsupported or invalid replay action envelope."
	end
	return {
		type = action.type, data = action.payload, step = action.sequence,
		verification = action.verification, settledVerification = action.settledVerification,
	}
end

-- Never turn an arbitrary tick count into a settled state. A busy engine stays
-- busy until its actual queues, locks, draws, and transitions have finished.
local function count_e_manager_events()
	local queues = G and G.E_MANAGER and G.E_MANAGER.queues
	if type(queues) ~= "table" then
		return 0
	end
	local total = 0
	for _, q in pairs(queues) do
		if type(q) == "table" then
			total = total + #q
		end
	end
	return total
end

local function engine_not_settled()
	if MP.CANONICAL_STATE and MP.CANONICAL_STATE.is_stable_boundary then
		return not MP.CANONICAL_STATE.is_stable_boundary()
	end
	return (SMODS and tonumber(SMODS.cards_to_draw) or 0) > 0 or count_e_manager_events() > 0
end

function EXECUTOR.is_busy(action_type)
	local head = EXECUTOR.queue[1]
	return MP.REPLAY_READINESS.is_busy(action_type, head and head.type, engine_not_settled)
end

-- Some actions only ever make sense on a specific game surface. Once that
-- surface is gone the entry can never become ready again, so it is dropped
-- immediately instead of blocking the queue head with futile retries.
local ACTION_WINDOW_CLOSED = {
	CASH_OUT = function()
		if not G then
			return true
		end
		-- SELECTING_HAND is "eval has not opened yet", not "eval is gone".
		if G.STATES and (G.STATE == G.STATES.SHOP or G.STATE == G.STATES.BLIND_SELECT) then
			return false
		end
		if G.STATES and (
			G.STATE == G.STATES.GAME_OVER
			or G.STATE == G.STATES.MENU
			or G.STATE == G.STATES.SPLASH
		) then
			return true
		end
		return false
	end,
}

function EXECUTOR.clear()
	EXECUTOR.queue = {}
	EXECUTOR.pending_verification = {}
	EXECUTOR.settled_markers = {}
end

function EXECUTOR.fail(entry, message)
	local description = string.format("Action #%s (%s) could not be applied: %s",
		tostring(entry.step or "?"), tostring(entry.type), tostring(message))
	if offline_replay() then
		-- Keep the failed entry in place. Besides preserving diagnostics, this
		-- prevents Next from skipping it and continuing from an invalid state.
		if MP.REPLAY.clear_seek_target then
			MP.REPLAY.clear_seek_target(true)
		else
			MP.REPLAY.paused = true
			MP.REPLAY.seek_target = nil
		end
		MP.REPLAY.last_error = description
		trace("action_failed", {
			step = entry.step, action = entry.type, attempts = entry.attempts,
			queue = #EXECUTOR.queue, state = G and G.STATE or nil,
			error = description, level = "error",
		})
	else
		-- A live spectator can recover from the target's authoritative snapshot.
		local spec = spectator()
		if spec and spec.clear_pending_replay_state then spec.clear_pending_replay_state() end
		if spec and spec.request_catch_up_snapshot then spec.request_catch_up_snapshot(true) end
		if MP.TESTING and MP.TESTING.log_spectator then
			MP.TESTING.log_spectator("QUEUE", "playback_failed", description)
		end
	end
end

-- Integrity verification: envelopes carry compact pre/post settled hashes.
-- When present they are checked here for every viewer (live and offline);
-- a mismatch stops at the exact event instead of continuing into a fabricated
-- board. Deep field diffs remain available through the testing verifier.
local function report_mismatch(entry, stage, expected_hash, actual_hash, actual_snapshot)
	trace("state_mismatch", {
		step = entry.step, action = entry.type, stage = stage,
		expected = expected_hash, actual = actual_hash,
		state = G and G.STATE or nil, level = "error",
	})
	local verifier = MP.TESTING and MP.TESTING.STATE_VERIFIER
	if verifier and verifier.report_mismatch then
		pcall(verifier.report_mismatch, entry.step, entry.type, expected_hash, actual_hash, actual_snapshot, stage)
	end
end

-- Integrity hashes are persisted metadata. By default a divergence is logged as
-- a diagnostic and playback continues: a live spectator joins from an
-- authoritative snapshot and cannot reproduce the exact pre-state of early
-- actions, so hash equality is not a live gameplay gate. Hard-stop only when
-- strict verification is explicitly enabled (developer.env replay_verification
-- or the testing verifier) for deliberate offline parity runs.
local function verification_strict()
	return (MP.ENV and MP.ENV.replay_verification == true)
		or (MP.TESTING and MP.TESTING.STATE_VERIFIER and MP.TESTING.STATE_VERIFIER.enabled == true)
end

local function divergence(entry, stage, expected, actual, snapshot, message)
	if verification_strict() then
		report_mismatch(entry, stage, expected, actual, snapshot)
		EXECUTOR.fail(entry, message)
		return false
	end
	local first_path
	local initial_snapshot = offline_replay() and MP.REPLAY and MP.REPLAY.data and MP.REPLAY.data.initial_snapshot or nil
	if stage == "before_action" and snapshot and initial_snapshot
		and tonumber(entry.step) and tonumber(entry.step) - 1 == tonumber(initial_snapshot.step)
		and MP.CANONICAL_STATE and MP.CANONICAL_STATE.diff then
		local diffs = MP.CANONICAL_STATE.diff(initial_snapshot, snapshot, 1)
		first_path = diffs and diffs[1] and diffs[1].path or nil
	end
	trace("state_divergence_diagnostic", {
		step = entry.step, action = entry.type, stage = stage,
		expected = expected, actual = actual, path = first_path, state = G and G.STATE or nil,
	})
	return true
end

local function verify_pre(entry)
	local verification = entry.verification
	if type(verification) ~= "table" or type(verification.preSettledHash) ~= "string" then
		return true
	end
	local fp = MP.STATE_FINGERPRINT
	if not (fp and fp.capture) then
		return true
	end
	if verification.v ~= fp.VERSION then
		return divergence(entry, "version", verification.v, fp.VERSION, nil, "Unsupported verification metadata version.")
	end
	local step = tonumber(verification.step)
	if not step then
		return divergence(entry, "boundary", "step", "missing", nil, "Verification metadata has no action boundary.")
	end
	local actual, err, snapshot = fp.capture(step - 1, "before_action")
	if not actual then
		-- Capture can fail on overflowed scores; never block playback for it.
		trace("verification_capture_skipped", { step = step, action = entry.type, stage = "before_action", error = err })
		return true
	end
	if actual ~= verification.preSettledHash then
		return divergence(entry, "before_action", verification.preSettledHash, actual, snapshot, "The board diverged from the recording before this action.")
	end
	return true
end

local function register_post(entry)
	if not verification_strict() then return end
	local step = tonumber(entry.step)
	if not step then return end
	local post = entry.settledVerification or EXECUTOR.settled_markers[step]
	EXECUTOR.settled_markers[step] = nil
	if type(post) ~= "table" or type(post.postSettledHash) ~= "string" then return end
	EXECUTOR.pending_verification[step] = {
		step = step, type = entry.type, pre = entry.verification, post = post,
	}
end

-- A live settlement marker can arrive after its action was applied. Attach it
-- so the next stable boundary still proves the post-action state. A marker for
-- a boundary the live board has already moved past is dropped (verification is
-- best-effort live); offline recordings carry markers up front and never race.
function EXECUTOR.attach_settled(step, verification)
	if not verification_strict() then return end
	step = tonumber(step)
	if not step or type(verification) ~= "table" then return end
	local pending = EXECUTOR.pending_verification[step]
	if pending then
		pending.post = verification
		return
	end
	local spec = spectator()
	local current = tonumber(spec and spec.current_step) or 0
	if step < current then return end
	if step == current then
		EXECUTOR.pending_verification[step] = {
			step = step, type = verification.type or "?", pre = nil, post = verification,
		}
	else
		EXECUTOR.settled_markers[step] = verification
	end
end

local function verify_settled()
	local spec = spectator()
	local current = tonumber(spec and spec.current_step) or 0
	local step, pending
	for candidate, value in pairs(EXECUTOR.pending_verification) do
		if candidate <= current and (not step or candidate < step) then
			step, pending = candidate, value
		end
	end
	if not pending then return true end
	if not (MP.CANONICAL_STATE and MP.CANONICAL_STATE.is_stable_boundary()) then
		return true
	end
	local fp = MP.STATE_FINGERPRINT
	if not (fp and fp.capture) then
		EXECUTOR.pending_verification[step] = nil
		return true
	end
	if step < current then
		EXECUTOR.pending_verification[step] = nil
		if verification_strict() and offline_replay() then
			report_mismatch(pending, "settlement_boundary", pending.post.postSettledHash, "boundary missed", nil)
			EXECUTOR.fail(pending, "The settlement boundary passed before the state could be verified.")
			return false
		end
		return true
	end
	local post = pending.post
	if type(post) ~= "table" or post.step ~= step
		or type(post.postSettledHash) ~= "string"
		or (pending.pre and post.preSettledHash ~= pending.pre.preSettledHash) then
		EXECUTOR.pending_verification[step] = nil
		return divergence(pending, "settlement_link", "linked settled marker", "missing or mismatched marker", nil, "The settlement marker does not match the recorded action.")
	end
	local actual, err, snapshot = fp.capture(step, "after_action")
	EXECUTOR.pending_verification[step] = nil
	if not actual then
		trace("verification_capture_skipped", { step = step, action = pending.type, stage = "after_action", error = err })
		return true
	end
	if actual ~= post.postSettledHash then
		return divergence(pending, "after_action", post.postSettledHash, actual, snapshot, "The board diverged from the recording after this action.")
	end
	trace("state_verified", { step = step, action = pending.type, hash = actual })
	return true
end

function EXECUTOR.enqueue(action_type, data, step, board_state, verification, settled_verification)
	local entry = {
		type = action_type, data = data, step = step, board_state = board_state,
		verification = verification, settledVerification = settled_verification,
		target = spectator() and spectator().target_player_id, attempts = 0,
	}
	local queue = EXECUTOR.queue
	-- Shared events retain arrival order. Numbered actions can be repaired into
	-- sequence without allowing an unnumbered event to sort ahead of them.
	if step ~= nil then
		for index, queued in ipairs(queue) do
			local queued_step = tonumber(queued.step)
			if queued_step and queued_step > step then
				table.insert(queue, index, entry)
				return
			end
		end
	end
	queue[#queue + 1] = entry
end

local function perform(entry)
	local spec = spectator()
	EXECUTOR.is_executing_action = true
	EXECUTOR.executing_step = entry and entry.step or nil
	local ok, result = pcall(spec.perform_action, entry.type, entry.data)
	EXECUTOR.executing_step = nil
	EXECUTOR.is_executing_action = false
	return ok, result
end

-- Drains at most one ready action per call (called from the update cycle).
function EXECUTOR.drain()
	local spec = spectator()
	if not (spec and spec.is_spectating) or spec.is_catching_up then
		return
	end
	if offline_replay() and (MP.REPLAY.leave_pending or MP.REPLAY.startup_failed
		or MP.REPLAY.last_error or (G and G.screenwipe)) then
		return
	end
	if not verify_settled() then return end
	if offline_replay() and MP.REPLAY.last_error then return end
	local queue = EXECUTOR.queue
	if #queue == 0 then return end

	local entry = queue[1]
	if entry.target ~= spec.target_player_id then
		table.remove(queue, 1)
		return
	end
	local step, step_err = numeric_step(entry.step)
	if step_err then
		EXECUTOR.fail(entry, step_err)
		return
	end
	if step and step <= spec.current_step then
		table.remove(queue, 1)
		return
	end
	if step and step > spec.current_step + 1 then
		EXECUTOR.fail(entry, string.format("Expected action #%d first.", spec.current_step + 1))
		return
	end

	local now = os.clock()
	entry.wait_started_at = entry.wait_started_at or now
	local is_phase_action = entry.type == "CASH_OUT"
		or entry.type == "SELECT_BLIND"
		or entry.type == "TOGGLE_SHOP"
		or entry.type == "END_PVP"
		or entry.type == "END_COOP_BLIND"
	local retry_timeout = is_phase_action and PHASE_RETRY_TIMEOUT or PENDING_RETRY_TIMEOUT
	local total_timeout = STUCK_BUSY_TIMEOUT + retry_timeout

	if EXECUTOR.is_busy(entry.type) then
		entry.ready_since = nil
		entry.busy_since = entry.busy_since or now
		if (now - entry.busy_since) > STUCK_BUSY_TIMEOUT
			or (entry.attempts >= 1 and (now - entry.wait_started_at) > total_timeout) then
			EXECUTOR.fail(entry, "Engine never reached a stable boundary (readiness wait exceeded).")
		end
		return
	end
	entry.busy_since = nil

	entry.ready_since = entry.ready_since or now
	entry.attempts = entry.attempts + 1
	-- Retry budget is separate from readiness class: phase actions wait on UI
	-- surfaces that can legitimately take longer to appear, bounded by real time.
	if entry.attempts >= 2 and (
		(now - entry.ready_since) > retry_timeout
		or (now - entry.wait_started_at) > total_timeout
	) then
		EXECUTOR.fail(entry, "Timed out while waiting for Balatro to become ready.")
		return
	end

	local window_closed = ACTION_WINDOW_CLOSED[entry.type]
	if window_closed and window_closed() then
		EXECUTOR.fail(entry, "Its gameplay window has already closed.")
		return
	end

	if EXECUTOR.is_executing_action then return end
	if verification_strict() and not verify_pre(entry) then return end
	local ok, result = perform(entry)
	if not ok then
		EXECUTOR.fail(entry, result)
		return
	end
	if result == true then
		if step then spec.current_step = step end
		register_post(entry)
		if offline_replay() then
			trace("action_applied", {
				step = entry.step, action = entry.type, attempts = entry.attempts,
				queue = math.max(0, #queue - 1), state = G and G.STATE or nil,
			})
		elseif MP.TESTING and MP.TESTING.log_spectator then
			MP.TESTING.log_spectator("QUEUE", "exec_ok", string.format("%s #%s (try=%d)", entry.type, tostring(entry.step or "?"), entry.attempts))
		end
		table.remove(queue, 1)
	elseif result == nil then
		EXECUTOR.fail(entry, "Unsupported replay action type.")
	end
end

function EXECUTOR.execute(action)
	local err
	action, err = EXECUTOR.normalize(action)
	if not action then return false, err end
	local spec = spectator()
	local step, step_err = numeric_step(action.step)
	if step_err then return false, step_err end
	if step and step <= spec.current_step then return true end
	if not verify_settled() then return false, MP.REPLAY and MP.REPLAY.last_error or "State verification failed." end

	if #EXECUTOR.queue > 0 or EXECUTOR.is_busy(action.type) then
		EXECUTOR.enqueue(action.type, action.data, step, nil, action.verification, action.settledVerification)
		return true
	end
	if step and step > spec.current_step + 1 then
		return false, string.format("Expected action #%d before #%d.", spec.current_step + 1, step)
	end
	local entry = {
		type = action.type, data = action.data or {}, step = step,
		verification = action.verification, settledVerification = action.settledVerification,
	}
	if not verify_pre(entry) then
		return false, MP.REPLAY and MP.REPLAY.last_error or "State verification failed."
	end
	local ok, result = perform(entry)
	if not ok then return false, tostring(result) end
	if result == false then
		EXECUTOR.enqueue(entry.type, entry.data, step, nil, entry.verification, entry.settledVerification)
		return true
	end
	if result == nil then return false, "Unsupported replay action type: " .. entry.type end
	if step then spec.current_step = step end
	register_post(entry)
	return true
end

return EXECUTOR