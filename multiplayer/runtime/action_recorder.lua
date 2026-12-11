MP.RECORDER = MP.RECORDER or {}

local json = require("json")
local RECORDER = MP.RECORDER

RECORDER.is_recording = false
RECORDER.step_index = 0
RECORDER.kind = "multiplayer"
RECORDER.match_id = nil

local function singleplayer_recording_enabled()
	local smods = MP.PLATFORM and MP.PLATFORM.SMODS
	if not (smods and smods.get_config_value) then
		return false
	end
	return smods.get_config_value("replay.record_singleplayer", false) == true
end
RECORDER.singleplayer_recording_enabled = singleplayer_recording_enabled

local function profile_name()
	local profile = G and G.SETTINGS and G.SETTINGS.profile or 1
	local profiles = G and G.PROFILES
	local entry = profiles and profiles[profile]
	return entry and entry.name or nil
end

local function build_match_metadata(run_info, kind)
	run_info = type(run_info) == "table" and run_info or {}
	kind = (kind == "singleplayer") and "singleplayer" or "multiplayer"
	local lobby_config = MP.LOBBY and MP.LOBBY.config or {}
	local client_policy = MP.RUNTIME_POLICY and MP.RUNTIME_POLICY.client or {}
	if kind == "singleplayer" then
		return {
			kind = kind,
			seed = run_info.seed,
			stake = run_info.stake,
			back = run_info.back,
			challenge = run_info.challenge,
			sleeve = run_info.sleeve,
			cocktail = run_info.cocktail,
			game_mode = "solo",
			player_name = profile_name(),
			mod_version = client_policy.version or MP.version,
			game_version = G and G.VERSION or nil,
		}
	end
	return {
		kind = kind,
		seed = run_info.seed,
		stake = run_info.stake or lobby_config.stake,
		back = run_info.back or lobby_config.back,
		challenge = run_info.challenge or lobby_config.challenge,
		sleeve = run_info.sleeve or lobby_config.sleeve,
		cocktail = run_info.cocktail or lobby_config.cocktail,
		game_mode = lobby_config.gamemode,
		ruleset = lobby_config.ruleset,
		player_name = MP.LOBBY and MP.LOBBY.client and MP.LOBBY.client.username or nil,
		mod_version = client_policy.version or MP.version,
		game_version = G and G.VERSION or nil,
	}
end

local function json_num(v)
	if type(v) == "number" then
		return v
	end
	if type(v) == "string" then
		return tonumber(v) or 0
	end
	if v == nil then
		return 0
	end
	if to_number then
		local ok, n = pcall(to_number, v)
		if ok and n ~= nil then
			return tonumber(n) or n
		end
	end
	return tonumber(tostring(v)) or 0
end

local trace_replay = (MP.UTILS and MP.UTILS.trace_replay) or function() end

function RECORDER.reset(run_info, kind)
	RECORDER.stop()
	if MP.REPLAY_JOURNAL and MP.REPLAY_JOURNAL.reset then MP.REPLAY_JOURNAL.reset() end
	RECORDER.step_index = 0
	RECORDER.is_recording = true
	RECORDER.eval_context = nil
	RECORDER.last_replay_id = nil
	RECORDER._cached_locked_centers = nil
	kind = (kind == "singleplayer") and "singleplayer" or "multiplayer"
	RECORDER.kind = kind
	if kind == "singleplayer" then
		-- Synthetic match id: solo runs have no lobby code, but the journal
		-- envelope still needs a stable match identity.
		RECORDER.match_id = string.format("solo-%d-%06d", os.time(), math.random(0, 999999))
	else
		RECORDER.match_id = MP.LOBBY and MP.LOBBY.code and tostring(MP.LOBBY.code) or nil
	end
	if MP.REPLAY_STORE and MP.REPLAY_STORE.begin_match and not (MP.SPECTATOR and MP.SPECTATOR.is_spectating) then
		local replay_id, err = MP.REPLAY_STORE.begin_match(build_match_metadata(run_info, kind))
		RECORDER.last_replay_id = replay_id
		trace_replay(replay_id and "recording_started" or "recording_unavailable", {
			replay_id = replay_id, kind = kind, error = err, level = not replay_id and "error" or nil,
		})
	end
end

-- Opt-in single-player recording. Fresh vanilla runs only: never a saved-run
-- restore, a replay playback, a lobby match, or a spectator session. Starting
-- a new solo run closes an unfinished one as abandoned; turning the toggle
-- off closes the active solo recording and starts nothing.
function RECORDER.maybe_start_singleplayer(run_info)
	run_info = type(run_info) == "table" and run_info or {}
	local function close_abandoned()
		if RECORDER.is_recording and RECORDER.kind == "singleplayer" then
			RECORDER.finish_match("abandoned", "completed")
		end
	end
	if not singleplayer_recording_enabled() then
		close_abandoned()
		return
	end
	if run_info.savetext or run_info.mp_canonical_replay then
		return
	end
	if MP.LOBBY and MP.LOBBY.code then
		return
	end
	if MP.SPECTATOR and MP.SPECTATOR.is_spectating then
		return
	end
	if RECORDER.is_recording then
		if RECORDER.kind ~= "singleplayer" then
			return
		end
		close_abandoned()
	end
	RECORDER.reset(run_info, "singleplayer")
end

function RECORDER.stop()
	local was_recording = RECORDER.is_recording
	local finished
	if MP.REPLAY_STORE and MP.REPLAY_STORE.finish_match then
		finished = MP.REPLAY_STORE.finish_match(nil, "interrupted")
	end
	if was_recording then
		trace_replay(finished and "recording_interrupted" or "recording_interrupt_failed", {
			step = RECORDER.step_index, level = not finished and "error" or nil,
		})
	end
	RECORDER.is_recording = false
	RECORDER.eval_context = nil
	RECORDER._cached_locked_centers = nil
end

function RECORDER.finish_match(result, status)
	local end_game = nil
	if MP.NETWORKING_INTERNAL and MP.NETWORKING_INTERNAL.export_replay_end_game_state then
		end_game = MP.NETWORKING_INTERNAL.export_replay_end_game_state(result)
	end
	local finished, finished_id
	if MP.REPLAY_STORE and MP.REPLAY_STORE.finish_match then
		finished, finished_id = MP.REPLAY_STORE.finish_match(result, status or "completed", end_game)
	end
	if finished_id then
		RECORDER.last_replay_id = finished_id
	end
	trace_replay(finished and "recording_finished" or "recording_finish_failed", {
		result = result, status = status or "completed", step = RECORDER.step_index,
		level = not finished and "error" or nil,
	})
	RECORDER.is_recording = false
	RECORDER.eval_context = nil
	RECORDER._cached_locked_centers = nil
end

function RECORDER.update_end_game_payload(target_id, request_kind, payload)
	if not (RECORDER.last_replay_id and target_id and MP.REPLAY_STORE and MP.REPLAY_STORE.update_end_game) then
		return false
	end
	if (MP.REPLAY and MP.REPLAY.is_playing) or (MP.SPECTATOR and MP.SPECTATOR.is_spectating) then
		return false
	end
	local field_by_kind = {
		jokers = { "jokers", "jokers_received" },
		deck = { "deck", "deck_received" },
		summary = { "summary", "summary_received" },
	}
	local pair = field_by_kind[request_kind]
	if not pair then
		return false
	end
	return MP.REPLAY_STORE.update_end_game(RECORDER.last_replay_id, {
		cache = {
			[tostring(target_id)] = {
				[pair[1]] = payload or "",
				[pair[2]] = true,
			},
		},
	})
end

-- evaluate_round consumes Investment (Tag:yep removes it) and Blind:defeat
-- eventually set_blind(nil). A snapshot taken on the cash-out screen would
-- otherwise miss the tag row and the "score at least / $reward" row.
function RECORDER.capture_eval_context()
	if not (G and G.GAME) then
		return
	end
	if MP.SPECTATOR and MP.SPECTATOR.is_spectating then
		return
	end
	if MP.GAME and MP.GAME._capturing_eval_rows and MP.GAME.eval_context then
		RECORDER.eval_context = MP.GAME.eval_context
		return
	end
	if MP.CANONICAL_STATE and MP.CANONICAL_STATE.capture_eval_context then
		RECORDER.eval_context = MP.CANONICAL_STATE.capture_eval_context()
		return
	end
	local tags = {}
	if G.GAME.tags then
		for _, tag in ipairs(G.GAME.tags) do
			if tag and tag.key then
				tags[#tags + 1] = { key = tag.key, triggered = not not tag.triggered }
			end
		end
	end
	local last = G.GAME.last_blind or {}
	local blind = G.GAME.blind
	local blind_chips = blind and json_num(blind.chips) or nil
	local chip_text = blind and blind.chip_text or nil
	local is_pvp = (blind and (blind.pvp or (blind.config and blind.config.blind and blind.config.blind.key == "bl_mp_nemesis") or blind.name == "bl_mp_nemesis"))
		or (MP.is_pvp_boss and MP.is_pvp_boss())
		or (MP.is_pvp and MP.is_pvp())
		or (MP.GAME and MP.GAME.end_pvp)
	if is_pvp and (not chip_text or chip_text == "0" or chip_text == "") and MP.UI and MP.UI.get_pvp_score_to_beat then
		local pvp_int, pvp_text = MP.UI.get_pvp_score_to_beat()
		if pvp_text and pvp_text ~= "" and pvp_text ~= "0" then
			chip_text = pvp_text
			if (not blind_chips or blind_chips == 0) and pvp_int and MP.INSANE_INT then
				blind_chips = MP.INSANE_INT.to_safe_number(pvp_int)
			elseif (not blind_chips or blind_chips == 0) and pvp_text then
				local num = tonumber((string.gsub(tostring(pvp_text), ",", "")))
				if num then blind_chips = num end
			end
		end
	end
	RECORDER.eval_context = {
		round = json_num(G.GAME.round),
		dollars = json_num(G.GAME.dollars),
		tags = tags,
		last_blind_boss = not not last.boss,
		last_blind_name = last.name,
		blind_dollars = blind and json_num(blind.dollars) or nil,
		blind_chips = blind_chips,
		chip_text = chip_text,
	}
end

local SIM_INPUT_POOLS = { "Joker", "Voucher", "Tarot", "Spectral", "Planet" }

local function build_locked_centers()
	local locked_centers = {}
	for _, pool_name in ipairs(SIM_INPUT_POOLS) do
		local pool_locked = {}
		local pool = G and G.P_CENTER_POOLS and G.P_CENTER_POOLS[pool_name]
		if type(pool) == "table" then
			for _, center in ipairs(pool) do
				if center and center.key and center.unlocked == false then
					pool_locked[center.key] = true
				end
			end
		end
		locked_centers[pool_name] = pool_locked
	end
	return locked_centers
end

-- Profile unlocks stay fixed during a match; cache once per match instead of
-- re-scanning all 5 G.P_CENTER_POOLS arrays on every canonical capture.
function RECORDER.capture_locked_centers()
	if not (G and G.P_CENTER_POOLS) then
		return nil
	end
	if RECORDER.is_recording and RECORDER._cached_locked_centers then
		return RECORDER._cached_locked_centers
	end
	local locked_centers = build_locked_centers()
	if RECORDER.is_recording then
		RECORDER._cached_locked_centers = locked_centers
	end
	return locked_centers
end

-- Pool / shop-roll inputs the spectator's simulation must share with this
-- client for seeded draws to land on identical cards. Captured once at run
-- start (streamed inside START_RUN) and refreshed in deep snapshots.
function RECORDER.capture_sim_inputs()
	if not (G and G.GAME) then
		return nil
	end

	local inputs = {}

	if G.GAME.used_jokers then
		local used = {}
		for k, v in pairs(G.GAME.used_jokers) do
			if v then
				used[tostring(k)] = true
			end
		end
		inputs.used_jokers = used
	end
	inputs.joker_rate = tonumber(G.GAME.joker_rate)
	inputs.tarot_rate = tonumber(G.GAME.tarot_rate)
	inputs.planet_rate = tonumber(G.GAME.planet_rate)
	inputs.spectral_rate = tonumber(G.GAME.spectral_rate)
	inputs.playing_card_rate = tonumber(G.GAME.playing_card_rate)
	inputs.edition_rate = tonumber(G.GAME.edition_rate)
	if G.GAME.shop then
		inputs.shop_joker_max = tonumber(G.GAME.shop.joker_max)
	end
	if G.GAME.banned_keys then
		local banned = {}
		for k, v in pairs(G.GAME.banned_keys) do
			if v then
				banned[tostring(k)] = true
			end
		end
		inputs.banned_keys = banned
	end
	if G.GAME.pool_flags then
		local flags = {}
		for k, v in pairs(G.GAME.pool_flags) do
			if type(v) == "boolean" then
				flags[tostring(k)] = v
			end
		end
		inputs.pool_flags = flags
	end
	local modifiers = G.GAME.modifiers or {}
	inputs.enable_eternals_in_shop = not not modifiers.enable_eternals_in_shop
	inputs.enable_perishables_in_shop = not not modifiers.enable_perishables_in_shop
	inputs.enable_rentals_in_shop = not not modifiers.enable_rentals_in_shop
	inputs.first_shop_buffoon = not not (G.GAME and G.GAME.first_shop_buffoon)
	-- Collection unlocks change which cards appear in seeded shop / booster pools.
	-- Sync all unlockable center pools so different unlock progress cannot desync rolls.
	local locked_centers = RECORDER.capture_locked_centers() or {}
	inputs.locked_centers = locked_centers
	inputs.locked_jokers = locked_centers.Joker

	return inputs
end

local function upload_match_checkpoint(snapshot, step, position)
	if not RECORDER.is_recording or not (MP.LOBBY and MP.LOBBY.code) then
		return
	end
	if MP.SPECTATOR and MP.SPECTATOR.is_spectating then
		return
	end
	if not (snapshot and MP.ACTIONS and MP.ACTIONS.match_replay_checkpoint) then
		return
	end
	local packed, pack_err
	if MP.UTILS and MP.UTILS.str_pack_and_encode then
		local pack_ok, result, err = pcall(MP.UTILS.str_pack_and_encode, snapshot, "replay.checkpoint")
		if pack_ok and type(result) == "string" and result ~= "" then
			packed = result
		else
			pack_err = err or result
		end
	end
	if not packed then
		trace_replay("checkpoint_upload_skipped", {
			step = step,
			position = position,
			error = pack_err or "str_pack_and_encode unavailable",
			level = "warn",
		})
		return
	end
	local envelope = {
		step = tonumber(snapshot.step) or step,
		position = position or snapshot.position or "after_action",
		encoding = "mp.str_pack.v1",
		data = packed,
	}
	local ok, json_data = pcall(json.encode, envelope)
	if ok and json_data then
		MP.ACTIONS.match_replay_checkpoint(json_data, step, position)
	else
		trace_replay("checkpoint_upload_encode_failed", {
			step = step,
			position = position,
			error = json_data,
			level = "warn",
		})
	end
end
RECORDER.upload_match_checkpoint = upload_match_checkpoint

local function trace_storage_failure(operation, step, ok, result)
	if ok and result ~= false then
		return
	end
	trace_replay("storage_failed", {
		stage = operation, step = step, level = "error",
		error = ok and "The replay store rejected the operation." or tostring(result),
	})
end

local function append_recorded_action(action_type, payload, stream_to_spectators, source)
	local journal = MP.REPLAY_JOURNAL
	if not (journal and journal.begin) then return false, "Replay journaling is unavailable." end
	local step, err = journal.begin(action_type, payload, {
		source = source or (stream_to_spectators and "local" or "network"),
		stream_to_spectators = stream_to_spectators,
	})
	if not step then
		trace_replay("action_rejected", { action = action_type, error = err, level = "error" })
		return false, err
	end
	if MP.TESTING and MP.TESTING.log_spectator then
		MP.TESTING.log_spectator("REC", action_type, "#" .. tostring(step))
	end
	return step
end

-- Local decisions stream to live spectators only in multiplayer; a solo
-- recording is a private journal and never touches the server.
local function live_stream_enabled()
	return RECORDER.kind == "multiplayer" and MP.LOBBY and MP.LOBBY.code and true or false
end

function RECORDER.record_action(action_type, payload)
	return append_recorded_action(action_type, payload, live_stream_enabled(), "local")
end

-- Derived round outcomes the playback engine can apply directly. They are not
-- journaled inputs (the sim re-derives them offline), but live spectators need
-- them as unnumbered shared events to follow the watched seat's round results.
local STREAMABLE_DERIVED_OUTCOMES = {
	END_PVP = true,
	COOP_BLIND_START = true,
	END_COOP_BLIND = true,
	COOP_BOSS_BLIND = true,
	TEAM_SKIP_BLIND = true,
}

local function stream_unnumbered_shared_event(action_type, payload)
	if not live_stream_enabled() then return end
	if not (MP.ACTIONS and MP.ACTIONS.spectator_action_stream) then return end
	local ok, encoded = pcall(json.encode, { type = action_type, data = payload })
	if ok and encoded then
		MP.ACTIONS.spectator_action_stream(encoded, nil)
	end
end

function RECORDER.record_shared_event_application(action_type, payload, apply)
	if not (RECORDER.is_recording and MP.LOBBY and MP.LOBBY.code
		and not (MP.SPECTATOR and MP.SPECTATOR.is_spectating)) then return apply() end
	local contract = MP.REPLAY_CONTRACT
	local entry = contract and contract.get_event and contract.get_event(action_type)
	local coverage = entry and entry.coverage or "unknown"
	if coverage ~= "recorded" then
		-- Derived results still apply to the live match. They are not inputs.
		if coverage == "missing" or coverage == "adapter_required" or coverage == "unknown" then
			trace_replay("action_rejected", {
				action = action_type,
				error = "Replay event is not recording-ready: " .. tostring(action_type) .. " [" .. coverage .. "]",
				level = "error",
			})
		end
		local result = apply()
		if result ~= false and STREAMABLE_DERIVED_OUTCOMES[action_type] then
			stream_unnumbered_shared_event(action_type, payload)
		end
		return result
	end
	local journal = MP.REPLAY_JOURNAL
	for _, pending_item in ipairs(journal and journal.pending or {}) do
		if pending_item.type == "START_RUN" then
			-- START_RUN has not settled its initial snapshot yet; apply live packets
			-- immediately without assigning a mid-load sequence number or pre-hash.
			local result = apply()
			if result ~= false then
				stream_unnumbered_shared_event(action_type, payload)
			end
			return result
		end
	end
	-- Recorded cross-seat events are journaled AND streamed: a spectator sees
	-- the watched seat's complete input stream, including other players' effects.
	local pending, err = journal and journal.prepare(action_type, payload, {
		source = "network", stream_to_spectators = live_stream_enabled(),
	})
	if not pending then
		trace_replay("action_rejected", { action = action_type, error = err, level = "error" })
		-- A replay coverage failure is visible in diagnostics; it must not prevent
		-- the real multiplayer packet from reaching its existing game handler.
		return apply()
	end
	local ok, result = pcall(apply)
	if not ok then journal.cancel(pending, result); error(result, 0) end
	if result == false then journal.cancel(pending, "The shared event was buffered or rejected."); return false end
	local step, commit_err = journal.commit_applied(pending)
	if not step then return false, commit_err end
	return result
end

function RECORDER.handle_spectator_request_snapshot(payload)
	if not payload or not payload.spectatorPlayerId then
		return
	end
	if not RECORDER.is_recording or (MP.SPECTATOR and MP.SPECTATOR.is_spectating) then
		return
	end

	local spec_short = tostring(payload.spectatorPlayerId):sub(1, 8)
	if MP.TESTING and MP.TESTING.log_spectator then
		MP.TESTING.log_spectator("SNAP", "req", "from=" .. spec_short)
	end

	local function serve()
		local snapshot, cap_err
		if MP.CANONICAL_STATE and MP.CANONICAL_STATE.capture then
			snapshot, cap_err = MP.CANONICAL_STATE.capture(tonumber(RECORDER.step_index) or 0, "spectator_snapshot")
		end
		if not snapshot then
			trace_replay("spectator_snapshot_capture_failed", {
				error = cap_err or "canonical_state_unavailable",
				level = "warn",
			})
			return true
		end

		local packed, pack_err
		if MP.UTILS and MP.UTILS.str_pack_and_encode then
			local pack_ok, result, err = pcall(MP.UTILS.str_pack_and_encode, snapshot, "spectator.snapshot")
			if pack_ok and type(result) == "string" and result ~= "" then
				packed = result
			else
				pack_err = err or result
			end
		end
		if not packed then
			trace_replay("spectator_snapshot_pack_failed", {
				error = pack_err or "str_pack_and_encode_unavailable",
				level = "warn",
			})
			return true
		end

		local envelope = {
			step = tonumber(snapshot.step) or 0,
			state = snapshot.run and snapshot.run.STATE or nil,
			encoding = "mp.str_pack.v1",
			data = packed,
		}
		local ok, json_data = pcall(json.encode, envelope)
		if ok and json_data and MP.ACTIONS and MP.ACTIONS.spectator_provide_snapshot then
			local self_id = (G and G.MP_ID or "")
			MP.ACTIONS.spectator_provide_snapshot(payload.spectatorPlayerId, self_id, json_data)
			if MP.TESTING and MP.TESTING.log_spectator then
				MP.TESTING.log_spectator("SNAP", "serve", string.format("to=%s step=%s st=%s bytes=%d",
					spec_short, tostring(envelope.step), tostring(envelope.state or ""), #json_data))
			end
		end
		return true
	end

	local function is_open_pack_state()
		return MP.CANONICAL_STATE and MP.CANONICAL_STATE.is_pack_state and MP.CANONICAL_STATE.is_pack_state(G and G.STATE) or false
	end

	local function pack_cards_ready()
		local n = G.pack_cards and G.pack_cards.cards and #G.pack_cards.cards or 0
		if n <= 0 then
			return false
		end
		local want = tonumber(G.GAME and G.GAME.pack_size)
		local opened = SMODS and SMODS.OPENED_BOOSTER
		if opened and opened.ability and opened.ability.extra then
			want = want or tonumber(opened.ability.extra)
		end
		if want and want > 0 then
			return n >= want
		end
		return true
	end

	local function count_e_manager_events()
		local queues = G and G.E_MANAGER and G.E_MANAGER.queues
		if type(queues) ~= "table" then
			return 0
		end
		local total = 0
		for k, q in pairs(queues) do
			if k ~= "ambient" and k ~= "particles" and type(q) == "table" then
				total = total + #q
			end
		end
		return total
	end

	-- Shop: wait until the offer row exists (same as before).
	-- Pack / skip-into-pack: Card:open sets STATE immediately, but cards
	-- are only emplaced after pack_cards.VT.y is on-screen. Serving before
	-- that captures an empty pack; the spectator then rebuilds chrome with
	-- no cards (the "blank skip pack").
	local function snapshot_board_ready(attempts)
		if not G then
			return true
		end
		-- Mid-scoring / card drawing: cards are in G.play rather than G.hand,
		-- and scoring animation events are in progress. Serving here would capture
		-- an incomplete hand and trap the spectator in HAND_PLAYED with no events.
		if G.STATES and (G.STATE == G.STATES.HAND_PLAYED or G.STATE == G.STATES.DRAW_TO_HAND) then
			return false
		end
		if SMODS and SMODS.cards_to_draw and SMODS.cards_to_draw > 0 then
			return false
		end
		if G.play and G.play.cards and #G.play.cards > 0 then
			return false
		end
		if is_open_pack_state() then
			return pack_cards_ready()
		end
		if G.STATES and G.STATE == G.STATES.ROUND_EVAL then
			return RECORDER.eval_context ~= nil
		end
		if G.CONTROLLER and G.CONTROLLER.locks and G.CONTROLLER.locks.skip_blind then
			return false
		end
		if G.STATE == G.STATES.SHOP then
			if attempts and attempts >= 4 then
				return true
			end
			if G.shop_jokers and G.shop_jokers.cards and #G.shop_jokers.cards > 0 then
				return true
			end
			return count_e_manager_events() == 0
		end
		return true
	end

	if snapshot_board_ready(0) then
		return serve()
	end

	if MP.TESTING and MP.TESTING.log_spectator then
		MP.TESTING.log_spectator("SNAP", "hold", string.format("st=%s hand=%d play=%d",
			tostring(G and G.STATE or ""),
			(G and G.hand and G.hand.cards and #G.hand.cards) or 0,
			(G and G.play and G.play.cards and #G.play.cards) or 0))
	end

	local balatro = MP.PLATFORM and MP.PLATFORM.BALATRO or nil
	if not (balatro and balatro.queue_event) then
		return serve()
	end

	local attempts = 0
	local start_time = os.clock()
	balatro.queue_event({
		trigger = "after",
		delay = 0.05,
		func = function()
			attempts = attempts + 1
			if snapshot_board_ready(attempts) then
				return serve()
			end
			if attempts % 30 == 0 and MP.TESTING and MP.TESTING.log_spectator then
				MP.TESTING.log_spectator("SNAP", "wait", string.format("try=%d st=%s hand=%d",
					attempts, tostring(G and G.STATE or ""),
					(G and G.hand and G.hand.cards and #G.hand.cards) or 0))
			end
			-- Never serve an incomplete board mid-scoring, mid-draw, or mid-pack.
			-- Wait until scoring/drawing finishes and snapshot_board_ready() is true.
			-- If elapsed real time exceeds 15 seconds (unrecoverable engine hang), abort cleanly without serving.
			local elapsed = os.clock() - start_time
			if elapsed > 15 then
				if MP.TESTING and MP.TESTING.log_spectator then
					MP.TESTING.log_spectator("SNAP", "timeout_abort", string.format("st=%s elapsed=%.1fs",
						tostring(G and G.STATE or ""), elapsed))
				end
				return true
			end
			return false
		end,
	})
end

-- Helper functions to record specific actions

-- Called by the journal only after START_RUN reaches a real stable boundary.
-- Capturing inside Game:start_run can persist loading locks, draws, and queues.
function RECORDER.capture_initial_snapshot(step, run_info)
	local snapshot, snapshot_err = MP.CANONICAL_STATE and MP.CANONICAL_STATE.capture(step, "initial")
	if not snapshot then
		trace_replay("initial_snapshot_capture_failed", { error = snapshot_err, level = "error" })
		return false, snapshot_err
	end
	if MP.REPLAY_STORE then
		local storage_ok, stored = pcall(MP.REPLAY_STORE.capture_initial_snapshot, snapshot, build_match_metadata(run_info, RECORDER.kind))
		trace_storage_failure("initial_snapshot", snapshot.step, storage_ok, stored)
		if not storage_ok or stored == false then return false, stored end
		trace_replay("initial_snapshot_saved", { step = snapshot.step })
		if MP.REPLAY_BAKER and MP.REPLAY_BAKER.begin_live and MP.REPLAY_STORE.active_recording_info then
			MP.REPLAY_BAKER.begin_live(MP.REPLAY_STORE.active_recording_info(), snapshot)
		end
	end
	upload_match_checkpoint(snapshot, snapshot.step, "initial")
	return true
end

function RECORDER.record_start_run(run_info)
	local data = run_info or {}
	-- Live spectators still use these inputs when constructing the run shell.
	-- Offline playback restores them from the post-START_RUN initial snapshot.
	local sim_inputs = RECORDER.capture_sim_inputs()
	if sim_inputs then data.sim_inputs = sim_inputs end
	RECORDER.record_action("START_RUN", data)
end

function RECORDER.record_play_hand(card_indices, card_keys)
	RECORDER.record_action("PLAY_HAND", {
		cards = card_indices or {},
		card_keys = card_keys,
	})
end

function RECORDER.record_discard(card_indices, card_keys)
	RECORDER.record_action("DISCARD", {
		cards = card_indices or {},
		card_keys = card_keys,
	})
end

function RECORDER.record_select_blind(blind_info)
	local data = {}
	if type(blind_info) == "table" then
		data.key = blind_info.key
		data.name = blind_info.name
		data.blind_row = blind_info.blind_row
	else
		data.blind_row = blind_info
	end
	RECORDER.record_action("SELECT_BLIND", data)
	RECORDER.eval_context = nil
end

function RECORDER.record_skip_blind(blind_info)
	local data = {}
	if type(blind_info) == "table" then
		data.key = blind_info.key
		data.name = blind_info.name
		data.blind_row = blind_info.blind_row
	else
		data.blind_row = blind_info
	end
	RECORDER.record_action("SKIP_BLIND", data)
end

function RECORDER.record_buy_card(area_type, index, card_key, edition)
	RECORDER.record_action("BUY_CARD", {
		area = area_type or "shop_jokers",
		index = index,
		card_key = card_key,
		edition = edition,
	})
end

function RECORDER.record_buy_and_use(area_type, index, card_key, edition, targets)
	targets = targets or {}
	RECORDER.record_action("BUY_AND_USE", {
		area = area_type or "shop_jokers",
		index = index,
		card_key = card_key,
		edition = edition,
		target_area = targets.target_area or "hand",
		target_indices = targets.target_indices or {},
		target_ids = targets.target_ids or {},
	})
end

function RECORDER.record_buy_booster(index, card_key)
	RECORDER.record_action("BUY_BOOSTER", {
		index = index,
		card_key = card_key,
	})
end

function RECORDER.record_select_pack_card(index, card_key, targets)
	targets = targets or {}
	RECORDER.record_action("SELECT_PACK_CARD", {
		index = index,
		card_key = card_key,
		target_area = targets.target_area or "hand",
		target_indices = targets.target_indices or {},
		target_ids = targets.target_ids or {},
	})
end

function RECORDER.record_skip_pack()
	RECORDER.record_action("SKIP_PACK", {})
end

function RECORDER.record_reroll_shop()
	RECORDER.record_action("REROLL_SHOP", {})
end

function RECORDER.record_toggle_shop()
	RECORDER.record_action("TOGGLE_SHOP", {})
end

function RECORDER.record_cash_out()
	RECORDER.record_action("CASH_OUT", {})
	RECORDER.eval_context = nil
end

function RECORDER.record_use_card(area_type, index, target_indices, target_area, card_key, target_ids)
	RECORDER.record_action("USE_CARD", {
		area = area_type,
		index = index,
		card_key = card_key,
		target_indices = target_indices or {},
		target_area = target_area or "hand",
		target_ids = target_ids or {},
	})
end

function RECORDER.record_sell_card(area_type, index)
	RECORDER.record_action("SELL_CARD", {
		area = area_type,
		index = index,
	})
end

function RECORDER.record_reorder_cards(area_type, order_indices)
	RECORDER.record_action("REORDER_CARDS", {
		area = area_type,
		order = order_indices or {},
	})
end

function RECORDER.record_reroll_boss()
	RECORDER.record_action("REROLL_BOSS", {})
end

function RECORDER.record_sort_hand(mode)
	RECORDER.record_action("SORT_HAND", {
		mode = (mode == "value") and "value" or "suit",
	})
end

return RECORDER
