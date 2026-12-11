MP.REPLAY_JOURNAL = MP.REPLAY_JOURNAL or {}

local JOURNAL = MP.REPLAY_JOURNAL
local json = require("json")
JOURNAL.FORMAT = "mpe.action_replay"
JOURNAL.FORMAT_VERSION = 2
JOURNAL.pending = JOURNAL.pending or {}
JOURNAL.pending_by_step = JOURNAL.pending_by_step or {}

local CHECKPOINT_AFTER = { SELECT_BLIND = true, CASH_OUT = true }

local trace = (MP.UTILS and MP.UTILS.trace_replay) or function() end

local function phase()
	return G and G.STATE or nil
end

local function actor_id()
	return tostring((G and G.MP_ID) or "local")
end

local function can_record()
	if not (MP.RECORDER and MP.RECORDER.is_recording) then return false end
	if MP.SPECTATOR and MP.SPECTATOR.is_spectating then return false end
	-- Multiplayer records under the lobby code; opt-in solo runs record under
	-- their synthetic match id without any lobby.
	return (MP.LOBBY and MP.LOBBY.code) or MP.RECORDER.kind == "singleplayer"
end

local function match_id()
	return tostring((MP.LOBBY and MP.LOBBY.code)
		or (MP.RECORDER and MP.RECORDER.match_id)
		or "local")
end

local function event_contract(action_type, source)
	local contract = MP.REPLAY_CONTRACT
	local entry = contract and contract.get_event and contract.get_event(action_type) or nil
	if not entry then return nil, "Unknown replay gameplay event: " .. tostring(action_type) end
	if entry.coverage ~= "recorded" then
		return nil, "Replay event is not recording-ready: " .. action_type .. " [" .. tostring(entry.coverage) .. "]"
	end
	if source and entry.origin ~= source then
		return nil, "Replay event origin mismatch for " .. action_type .. ": " .. tostring(entry.origin)
	end
	return entry
end

local function is_verifier_active(verifier)
	return (MP.ENV and MP.ENV.replay_verification == true)
		or (type(verifier) == "table" and verifier.enabled == true)
end

local function capture_pre(action_type, step)
	local verifier = MP.TESTING and MP.TESTING.STATE_VERIFIER
	if not is_verifier_active(verifier) then
		return { phaseBefore = phase() }
	end
	if verifier and verifier.record then
		local ok, verification = pcall(verifier.record, action_type, step)
		if ok and verification then
			verification.phaseBefore = verification.phaseBefore or phase()
			return verification
		end
		trace("verification_pre_failed", { step = step, action = action_type, error = verification, level = "error" })
	end
	local fp = MP.STATE_FINGERPRINT
	if fp and fp.capture then
		local ok, hash, err = pcall(fp.capture, step - 1, "before_action")
		if ok and hash then
			return { v = fp.VERSION, step = step, preSettledHash = hash, phaseBefore = phase() }
		end
		trace("verification_pre_skipped", { step = step, action = action_type, error = err })
	end
	return { phaseBefore = phase() }
end

function JOURNAL.prepare(action_type, payload, options)
	options = options or {}
	if not can_record() then return nil, "Recording is not active." end
	local entry, err = event_contract(action_type, options.source)
	if not entry then
		trace("action_rejected", { action = action_type, error = err, level = "error" })
		return nil, err
	end
	if payload ~= nil and type(payload) ~= "table" then
		return nil, "Replay payload must be a table: " .. tostring(action_type)
	end
	local step = (tonumber(MP.RECORDER.step_index) or 0) + 1
	local actor = actor_id()
	local match = match_id()
	local verification = capture_pre(action_type, step)
	verification.phaseBefore = verification.phaseBefore or phase()
	return {
		step = step,
		type = action_type,
		applied = options.applied == true,
		stream = options.stream_to_spectators == true,
		checkpoint = CHECKPOINT_AFTER[action_type] == true,
		entry = {
			format = JOURNAL.FORMAT,
			formatVersion = JOURNAL.FORMAT_VERSION,
			matchId = match,
			sequence = step,
			eventId = match .. ":" .. actor .. ":" .. tostring(step),
			actorId = actor,
			source = options.source or entry.origin,
			type = action_type,
			payloadSchema = entry.payload_schema,
			payload = payload or {},
			boundary = entry.boundary,
			expectedPhase = phase(),
			verification = verification,
		},
	}
end

local function stream_action(pending, encoded)
	if pending.stream and MP.ACTIONS and MP.ACTIONS.spectator_action_stream then
		MP.ACTIONS.spectator_action_stream(encoded, pending.step)
	end
end

function JOURNAL.commit(pending)
	if not pending or JOURNAL.pending_by_step[pending.step] then return nil, "Invalid or duplicate replay action." end
	if not can_record() or pending.step ~= (tonumber(MP.RECORDER.step_index) or 0) + 1 then
		return nil, "Replay actions must be committed in accepted order."
	end
	local ok, encoded = pcall(json.encode, pending.entry)
	if not ok or type(encoded) ~= "string" then
		trace("action_encode_failed", { step = pending.step, action = pending.type, error = encoded, level = "error" })
		return nil, tostring(encoded)
	end
	if not (MP.REPLAY_STORE and MP.REPLAY_STORE.append_action) then return nil, "Replay storage is unavailable." end
	local storage_ok, stored = pcall(MP.REPLAY_STORE.append_action, encoded, pending.entry)
	if not storage_ok or stored == false then
		trace("storage_failed", { step = pending.step, action = pending.type, error = stored, level = "error" })
		return nil, "The replay action could not be stored."
	end

	MP.RECORDER.step_index = pending.step
	pending.encoded = encoded
	pending.accepted_frame = MP.GAME_UPDATE_CYCLE and MP.GAME_UPDATE_CYCLE.frame or 0
	JOURNAL.pending[#JOURNAL.pending + 1] = pending
	JOURNAL.pending_by_step[pending.step] = pending
	stream_action(pending, encoded)
	trace("action_accepted", { step = pending.step, action = pending.type, applied = pending.applied })
	return pending.step
end

function JOURNAL.begin(action_type, payload, options)
	local pending, err = JOURNAL.prepare(action_type, payload, options)
	if not pending then return nil, err end
	return JOURNAL.commit(pending)
end

function JOURNAL.commit_applied(pending)
	if not pending then return nil, "Missing prepared replay event." end
	pending.applied = true
	return JOURNAL.commit(pending)
end

function JOURNAL.cancel(pending, reason)
	if not pending then return false end
	local verifier = MP.TESTING and MP.TESTING.STATE_VERIFIER
	if is_verifier_active(verifier) and verifier and verifier.discard then verifier.discard(pending.step) end
	trace("action_not_applied", { step = pending.step, action = pending.type, error = reason })
	return true
end

local function live_baker_active()
	return MP.REPLAY_BAKER and MP.REPLAY_BAKER.is_live_active and MP.REPLAY_BAKER.is_live_active()
end

local function save_checkpoint(pending, snapshot)
	if not pending.checkpoint then return true end
	local need_upload = MP.RECORDER and MP.RECORDER.upload_match_checkpoint
		and MP.LOBBY and MP.LOBBY.code ~= nil
	local need_disk = not live_baker_active()
	if not need_upload and not need_disk then
		return true, nil, snapshot
	end
	if not snapshot then
		local err
		snapshot, err = MP.CANONICAL_STATE.capture(pending.step, "after_action")
		if not snapshot then
			trace("checkpoint_capture_failed", { step = pending.step, action = pending.type, error = err, level = "error" })
			return false
		end
	end
	if need_disk then
		local ok, stored = pcall(MP.REPLAY_STORE.capture_checkpoint, pending.step, snapshot, "after_action")
		if not ok or stored == false then
			trace("storage_failed", { stage = "checkpoint", step = pending.step, error = stored, level = "error" })
			return false
		end
		trace("checkpoint_saved", { step = pending.step, position = "after_action" })
	end
	if need_upload then
		MP.RECORDER.upload_match_checkpoint(snapshot, pending.step, "after_action")
	end
	return true, nil, snapshot
end

local function settle(pending)
	local verifier = MP.TESTING and MP.TESTING.STATE_VERIFIER
	local post_verification = { phaseAfter = phase() }
	local post_snapshot
	local pre = pending.entry.verification
	if is_verifier_active(verifier) and pre and pre.preSettledHash then
		if verifier and verifier.record_settled then
			local ok, result, snapshot = pcall(verifier.record_settled, pending.type, pre)
			if ok and result then
				post_verification = result
				post_snapshot = snapshot
			else
				trace("verification_post_failed", { step = pending.step, action = pending.type, error = result, level = "error" })
			end
		else
			local fp = MP.STATE_FINGERPRINT
			if fp and fp.capture then
				local ok, hash, err, snapshot = pcall(fp.capture, pending.step, "after_action")
				if ok and hash then
					post_verification = {
						v = fp.VERSION, step = pending.step,
						preSettledHash = pre.preSettledHash, postSettledHash = hash,
						phaseAfter = phase(),
					}
					post_snapshot = snapshot
				else
					trace("verification_post_skipped", { step = pending.step, action = pending.type, error = err })
				end
			end
		end
	end
	post_verification.phaseAfter = post_verification.phaseAfter or phase()
	local completion = {
		format = JOURNAL.FORMAT,
		formatVersion = JOURNAL.FORMAT_VERSION,
		matchId = pending.entry.matchId,
		sequence = pending.step,
		eventId = pending.entry.eventId,
		type = pending.type,
		settled = true,
		verification = post_verification,
	}
	local ok, encoded = pcall(json.encode, completion)
	if not ok or not (MP.REPLAY_STORE and MP.REPLAY_STORE.complete_action) then return false, encoded end
	local storage_ok, stored = pcall(MP.REPLAY_STORE.complete_action, encoded, completion)
	if not storage_ok or stored == false then return false, stored end
	-- Live spectators receive the settlement marker on the same stream channel
	-- so the executor can verify the post-action boundary as it happens.
	if pending.stream and MP.ACTIONS and MP.ACTIONS.spectator_action_stream then
		MP.ACTIONS.spectator_action_stream(encoded, pending.step)
	end
	-- The initial boundary is after START_RUN, not inside Game:start_run. This
	-- keeps restored loading locks and startup queues out of the canonical state.
	if pending.type == "START_RUN" and MP.RECORDER and MP.RECORDER.capture_initial_snapshot then
		local capture_ok, captured = pcall(MP.RECORDER.capture_initial_snapshot, pending.step, pending.entry.payload)
		if not capture_ok or captured == false then
			trace("initial_snapshot_failed", { step = pending.step, error = captured, level = "error" })
		end
	end
	-- Completion is durable. A sparse checkpoint is an optimization, so its
	-- failure is reported separately and can never settle this action twice.
	local checkpoint_ok, checkpoint_err, checkpoint_snapshot = save_checkpoint(pending, post_snapshot)
	if not checkpoint_ok then
		trace("checkpoint_failed", { step = pending.step, action = pending.type, error = checkpoint_err, level = "error" })
	end
	-- capture_initial_snapshot/begin_live already submitted START_RUN's initial step.
	if pending.type ~= "START_RUN" and MP.REPLAY_BAKER and MP.REPLAY_BAKER.push_live_step then
		MP.REPLAY_BAKER.push_live_step(pending.step, pending.type, post_snapshot or checkpoint_snapshot, pending.entry)
	end
	table.remove(JOURNAL.pending, 1)
	JOURNAL.pending_by_step[pending.step] = nil
	trace("action_settled", {
		step = pending.step, action = pending.type,
		phase = post_verification.phaseAfter, hash = post_verification.postSettledHash,
		checkpoint = pending.checkpoint and checkpoint_ok or nil,
	})
	return true
end

local function settlement_wait_details()
	local details = {
		"state_complete=" .. tostring(G and G.STATE_COMPLETE),
		"cards_to_draw=" .. tostring(SMODS and SMODS.cards_to_draw),
	}
	local locks = {}
	for name, locked in pairs((G and G.CONTROLLER and G.CONTROLLER.locks) or {}) do
		if locked then locks[#locks + 1] = tostring(name) end
	end
	table.sort(locks)
	details[#details + 1] = "locks=" .. (#locks > 0 and table.concat(locks, ",") or "none")
	local queues = {}
	local blocks = MP.CANONICAL_STATE and MP.CANONICAL_STATE.event_blocks_settlement
	for name, queue in pairs((G and G.E_MANAGER and G.E_MANAGER.queues) or {}) do
		if name ~= "ambient" and name ~= "particles" and type(queue) == "table" and #queue > 0 then
			local event = nil
			local blocking_count = 0
			for _, candidate in ipairs(queue) do
				if not blocks or blocks(candidate) then
					blocking_count = blocking_count + 1
					event = event or candidate
				end
			end
			if blocking_count > 0 then
				local source = ""
				if event and type(event.func) == "function" and debug and debug.getinfo then
					local info = debug.getinfo(event.func, "S")
					if info and info.source then
						source = "@" .. tostring(info.source):match("([^/\\]+)$") .. ":" .. tostring(info.linedefined or 0)
					end
				end
				queues[#queues + 1] = string.format("%s=%d(trigger=%s,blocking=%s,no_delete=%s%s)",
					tostring(name), blocking_count, tostring(event and event.trigger),
					tostring(event and event.blocking), tostring(event and event.no_delete), source)
			end
		end
	end
	table.sort(queues)
	details[#details + 1] = "queues=" .. (#queues > 0 and table.concat(queues, ",") or "none")
	return table.concat(details, " ")
end

function JOURNAL.update()
	if not can_record() then return end
	local pending = JOURNAL.pending[1]
	if not pending then return end
	local frame = MP.GAME_UPDATE_CYCLE and MP.GAME_UPDATE_CYCLE.frame or 0
	-- A local hook records before the original function. Returning to a game
	-- update proves only that the hook returned; engine queues must also drain.
	if not pending.applied and frame > (pending.accepted_frame or 0) then pending.applied = true end
	local stable, wait_reason = pending.applied, not pending.applied and "waiting_for_application" or nil
	if pending.applied then
		if MP.CANONICAL_STATE and MP.CANONICAL_STATE.is_stable_boundary then
			stable, wait_reason = MP.CANONICAL_STATE.is_stable_boundary()
		else
			stable, wait_reason = false, "canonical_state_unavailable"
		end
	end
	if stable then
		local ok, err = settle(pending)
		if not ok and not pending.settlement_error_reported then
			pending.settlement_error_reported = true
			trace("settlement_failed", { step = pending.step, error = err, level = "error" })
		end
	elseif pending.wait_reason ~= wait_reason then
		-- One entry per changed reason exposes a stuck lifecycle without writing
		-- a new diagnostic line on every game frame.
		pending.wait_reason = wait_reason
		trace("settlement_waiting", {
			step = pending.step, action = pending.type, reason = wait_reason,
			state = phase(), applied = pending.applied, frame = frame,
			details = settlement_wait_details(),
		})
	end
end

function JOURNAL.reset()
	local verifier = MP.TESTING and MP.TESTING.STATE_VERIFIER
	if verifier and verifier.reset then verifier.reset() end
	JOURNAL.pending = {}
	JOURNAL.pending_by_step = {}
end

function JOURNAL.status()
	local count, first = 0, nil
	for step in pairs(JOURNAL.pending_by_step) do
		count = count + 1
		first = first and math.min(first, step) or step
	end
	return { pending = count, first_pending = first }
end

if MP.GAME_UPDATE_CYCLE and MP.GAME_UPDATE_CYCLE.register_after then
	MP.GAME_UPDATE_CYCLE.register_after("mp.replay.journal", function() JOURNAL.update() end, 5)
end

return JOURNAL
