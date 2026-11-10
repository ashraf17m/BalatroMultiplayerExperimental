MP.CANONICAL_STATE = MP.CANONICAL_STATE or {}

local STATE = MP.CANONICAL_STATE
STATE.KIND = "mp.replay.canonical_state"
STATE.VERSION = 1
STATE.adapters = STATE.adapters or {}
STATE.pending_restore = nil

-- These are viewer/runtime projections, not authoritative simulation values.
-- Logical timer values and phase are captured; wall-clock synchronization is not.
local EXCLUDED_MULTIPLAYER_FIELDS = {
	enemy = true, -- Derived mirror of an entry in enemies; rebuilt after restore.
	next_blind_context = true, -- UI object; SELECT_BLIND owns the decision data.
	timer_server_sync = true,
	timer_runtime_active = true,
	live_team_local_score_cache = true,
	coop_display_score = true,
	applying_remote_money = true,
}

local function state_error(path, message)
	error(path .. ": " .. message, 0)
end

local function is_insane_int(value)
	return type(value) == "table"
		and rawget(value, "_coefficient") ~= nil
		and rawget(value, "exponent") ~= nil
		and rawget(value, "e_count") ~= nil
end

local function exact_number(value, path)
	if type(value) ~= "number" or value ~= value or value == math.huge or value == -math.huge then
		state_error(path, "a finite number is required")
	end
	return string.format("%.17g", value)
end

local copy_value

local function copy_insane_int(value, path)
	if not (MP.INSANE_INT and MP.INSANE_INT.create) then
		state_error(path, "the precise score adapter is unavailable")
	end
	return {
		__mp_type = "mp.insane_int.v1",
		coefficient = exact_number(tonumber(value.coefficient), path .. ".coefficient"),
		exponent = exact_number(tonumber(value.exponent), path .. ".exponent"),
		e_count = exact_number(tonumber(value.e_count), path .. ".e_count"),
	}
end

local function copy_table_value(value, path, seen, depth)
	if depth > 128 then state_error(path, "state nesting exceeds 128 levels") end
	if seen[value] then state_error(path, "cyclic state is not supported") end
	if is_insane_int(value) then return copy_insane_int(value, path) end
	if getmetatable(value) ~= nil then
		state_error(path, "an explicit state adapter is required for this object")
	end

	seen[value] = true
	local copy = {}
	for key, child in pairs(value) do
		local key_type = type(key)
		if not (key_type == "string" or key_type == "number" or key_type == "boolean") then
			state_error(path, "unsupported table key type " .. key_type)
		end
		if key == "__mp_type" then state_error(path, "reserved state marker") end
		local child_path = path .. "[" .. tostring(key) .. "]"
		copy[key] = copy_value(child, child_path, seen, depth + 1)
	end
	seen[value] = nil
	return copy
end

copy_value = function(value, path, seen, depth)
	local value_type = type(value)
	if value_type == "nil" or value_type == "boolean" or value_type == "string" then
		return value
	end
	if value_type == "number" then
		exact_number(value, path)
		return value
	end
	if value_type == "table" then
		return copy_table_value(value, path, seen or {}, depth or 0)
	end
	state_error(path, "unsupported value type " .. value_type)
end

local function restore_value(value, path, depth)
	if type(value) ~= "table" then return value end
	if depth > 128 then state_error(path, "state nesting exceeds 128 levels") end
	if value.__mp_type ~= nil then
		if value.__mp_type ~= "mp.insane_int.v1" then
			state_error(path, "unknown atomic state adapter " .. tostring(value.__mp_type))
		end
		if not (MP.INSANE_INT and MP.INSANE_INT.create) then
			state_error(path, "the precise score adapter is unavailable")
		end
		local coefficient = tonumber(value.coefficient)
		local exponent = tonumber(value.exponent)
		local e_count = tonumber(value.e_count)
		if not (coefficient and exponent and e_count) then
			state_error(path, "invalid precise score representation")
		end
		local restored = MP.INSANE_INT.create(coefficient, exponent, e_count)
		-- create() normalizes for live arithmetic; snapshots must retain the exact
		-- persisted representation, including non-normalized third-party values.
		rawset(restored, "_coefficient", coefficient)
		rawset(restored, "exponent", exponent)
		rawset(restored, "e_count", e_count)
		return restored
	end
	local restored = {}
	for key, child in pairs(value) do
		restored[key] = restore_value(child, path .. "[" .. tostring(key) .. "]", depth + 1)
	end
	return restored
end

local function manual_replace_is_covered(path)
	return path == "run.GAME.blind"
		or path == "run.GAME.selected_back"
		or path == "run.GAME.current_scoring_calculation"
		or path:match("^run%.GAME%.tags%[%d+%]$") ~= nil
end

local function validate_saved_run(value, path, seen, depth)
	if type(value) ~= "table" then
		if type(value) == "function" or type(value) == "userdata" or type(value) == "thread" then
			state_error(path, "unsupported saved-run value type")
		end
		if value == "MANUAL_REPLACE" and not manual_replace_is_covered(path) then
			state_error(path, "unhandled object requires a canonical state adapter")
		end
		if type(value) == "number" then exact_number(value, path) end
		return
	end
	if depth > 128 then state_error(path, "saved-run nesting exceeds 128 levels") end
	if seen[value] then state_error(path, "cyclic saved-run state") end
	seen[value] = true
	for key, child in pairs(value) do
		local child_path = type(key) == "string" and (path .. "." .. key)
			or (path .. "[" .. tostring(key) .. "]")
		validate_saved_run(child, child_path, seen, depth + 1)
	end
	seen[value] = nil
end

local function capture_content_identity()
	local mods = {}
	for id, mod in pairs((SMODS and SMODS.MODS) or {}) do
		if type(mod) == "table" then
			mods[#mods + 1] = {
				id = tostring(mod.id or id),
				version = tostring(mod.version or mod.VERSION or ""),
			}
		end
	end
	table.sort(mods, function(a, b) return a.id < b.id end)
	return {
		game = tostring(G and G.VERSION or ""),
		mod = tostring(MP.version or ""),
		smods = tostring(SMODS and SMODS.version or ""),
		mods = mods,
	}
end

local function capture_card_identity(area)
	local identities = {}
	for index, card in ipairs((area and area.cards) or {}) do
		identities[index] = {
			mp_card_id = card.mp_card_id,
			sort_id = card.sort_id,
			engine_id = card.ID,
			playing_card = card.playing_card,
			phantom_owner = card.mp_phantom_player_id,
		}
	end
	return identities
end

local function get_card_area(key)
	if key == "MP.shared" then return MP.shared end
	return G and G[key] or nil
end

local function capture_card_identities(run_snapshot)
	local identities = {}
	for key in pairs(run_snapshot.cardAreas or {}) do
		local area = get_card_area(key)
		if area then identities[key] = capture_card_identity(area) end
	end
	return identities
end

local function capture_internal(step, position)
	if not (MP.RESUME and MP.RESUME.build_saved_run_snapshot) then
		error("The canonical saved-run serializer is unavailable.", 0)
	end
	local run_snapshot = MP.RESUME.build_saved_run_snapshot()
	if type(run_snapshot) ~= "table" then error("No active run can be captured.", 0) end

	-- MP.shared lives outside G, so vanilla's G-root CardArea loop cannot see it.
	if MP.shared and MP.shared.save and not run_snapshot.cardAreas["MP.shared"] then
		run_snapshot.cardAreas["MP.shared"] = MP.shared:save()
	end
	validate_saved_run(run_snapshot, "run", {}, 0)

	local multiplayer = {}
	for key, value in pairs(MP.GAME or {}) do
		if not EXCLUDED_MULTIPLAYER_FIELDS[key] then
			multiplayer[key] = copy_value(value, "multiplayer." .. tostring(key), {}, 0)
		end
	end

	local lobby = {}
	local match_domain = MP.DOMAIN and MP.DOMAIN.MATCH
	if match_domain and match_domain.capture_replay_lobby then
		lobby = match_domain.capture_replay_lobby() or {}
	end
	local saved_match = MP.RESUME.build_saved_match_state and MP.RESUME.build_saved_match_state() or {}
	local adapters = {}
	for id, adapter in pairs(STATE.adapters) do
		local captured = adapter.capture()
		adapters[id] = {
			version = adapter.version,
			state = copy_value(captured, "adapters." .. id, {}, 0),
		}
	end

	return {
		kind = STATE.KIND,
		version = STATE.VERSION,
		step = step,
		position = position,
		run = run_snapshot,
		multiplayer = multiplayer,
		lobby = copy_value(lobby, "lobby", {}, 0),
		card_identity = capture_card_identities(run_snapshot),
		team_card_restore = copy_value(saved_match.team_card_restore or {}, "team_card_restore", {}, 0),
		runtime = copy_value({
			state_complete = G and G.STATE_COMPLETE,
			stage = G and G.STAGE,
			tarot_interrupt = G and G.TAROT_INTERRUPT,
			sort_id = G and G.sort_id,
			controller_locks = G and G.CONTROLLER and G.CONTROLLER.locks or {},
		}, "runtime", {}, 0),
		identity = capture_content_identity(),
		adapters = adapters,
	}
end

function STATE.capture(step, position)
	step = tonumber(step) or 0
	if step < 0 or step % 1 ~= 0 then return nil, "Invalid canonical action boundary." end
	if type(position) ~= "string" or position == "" then return nil, "A snapshot position is required." end
	local ok, snapshot = pcall(capture_internal, step, position)
	if not ok then return nil, tostring(snapshot) end
	return snapshot
end

function STATE.is_snapshot(snapshot)
	return type(snapshot) == "table" and snapshot.kind == STATE.KIND
end

function STATE.validate(snapshot, options)
	options = options or {}
	if not STATE.is_snapshot(snapshot) then return false, "This is not a canonical replay snapshot." end
	if snapshot.version ~= STATE.VERSION then
		return false, "Unsupported canonical snapshot version: " .. tostring(snapshot.version)
	end
	local step = tonumber(snapshot.step)
	if not step or step < 0 or step % 1 ~= 0 then return false, "Invalid snapshot action boundary." end
	if type(snapshot.position) ~= "string" or snapshot.position == "" then return false, "Invalid snapshot position." end
	if type(snapshot.run) ~= "table" or type(snapshot.multiplayer) ~= "table" then
		return false, "The canonical run or multiplayer state is missing."
	end
	local ok, err = pcall(validate_saved_run, snapshot.run, "run", {}, 0)
	if not ok then return false, tostring(err) end
	if type(snapshot.adapters) ~= "table" then return false, "Canonical state adapters are missing." end
	for id, saved in pairs(snapshot.adapters) do
		local adapter = STATE.adapters[id]
		if not adapter then return false, "Missing canonical state adapter: " .. id end
		if type(saved) ~= "table" or saved.version ~= adapter.version then
			return false, "Incompatible canonical state adapter: " .. id
		end
	end
	for id, adapter in pairs(STATE.adapters) do
		local saved = snapshot.adapters[id]
		if type(saved) ~= "table" then return false, "Snapshot omits required canonical state adapter: " .. id end
		if saved.version ~= adapter.version then return false, "Incompatible canonical state adapter: " .. id end
	end
	if options.check_identity then
		local fingerprint = MP.STATE_FINGERPRINT
		if not (fingerprint and fingerprint.encode) then return false, "State identity encoding is unavailable." end
		local expected = fingerprint.encode(capture_content_identity())
		local actual = fingerprint.encode(snapshot.identity)
		if expected ~= actual then return false, "The recording uses different game/mod content." end
	end
	return true
end

function STATE.hash(snapshot)
	if not (MP.STATE_FINGERPRINT and MP.STATE_FINGERPRINT.hash_snapshot) then
		return nil, "Canonical hashing is unavailable."
	end
	return MP.STATE_FINGERPRINT.hash_snapshot(snapshot)
end

function STATE.diff(expected, actual, limit)
	local differences = {}
	local maximum = tonumber(limit) or 20
	local function encode(value)
		if MP.STATE_FINGERPRINT and MP.STATE_FINGERPRINT.encode then
			return MP.STATE_FINGERPRINT.encode(value)
		end
		return tostring(value)
	end
	local function visit(left, right, path)
		if #differences >= maximum then return end
		if type(left) ~= type(right) or type(left) ~= "table" then
			if left ~= right then
				differences[#differences + 1] = { path = path, expected = encode(left), actual = encode(right) }
			end
			return
		end
		local seen, keys = {}, {}
		for key in pairs(left) do seen[key] = true; keys[#keys + 1] = key end
		for key in pairs(right) do
			if not seen[key] then keys[#keys + 1] = key end
		end
		local order = { boolean = 1, number = 2, string = 3 }
		table.sort(keys, function(a, b)
			if type(a) ~= type(b) then return (order[type(a)] or 99) < (order[type(b)] or 99) end
			if type(a) == "boolean" then return a == false and b == true end
			if type(a) == "number" or type(a) == "string" then return a < b end
			return tostring(a) < tostring(b)
		end)
		for _, key in ipairs(keys) do
			visit(left[key], right[key], path .. "[" .. type(key) .. ":" .. tostring(key) .. "]")
			if #differences >= maximum then return end
		end
	end
	visit(expected, actual, "state")
	return differences
end

-- Background loops, such as the splash spin in game.lua, never return true.
-- They stay in the base queue for the whole run and must not block settlement.
function STATE.event_blocks_settlement(event)
	if type(event) ~= "table" then return false end
	if event.blockable == false and event.blocking ~= true then return false end
	return true
end

local function count_gameplay_events()
	local queues = G and G.E_MANAGER and G.E_MANAGER.queues
	if type(queues) ~= "table" then return 0 end
	local count = 0
	for name, queue in pairs(queues) do
		if name ~= "ambient" and name ~= "particles" and type(queue) == "table" then
			for _, event in ipairs(queue) do
				if STATE.event_blocks_settlement(event) then count = count + 1 end
			end
		end
	end
	return count
end

function STATE.is_stable_boundary()
	if not (G and G.GAME and G.STAGES and G.STAGE == G.STAGES.RUN) then return false, "no_active_run" end
	if G.screenwipe then return false, "screen_transition" end
	if G.STATE_COMPLETE == false then return false, "state_incomplete" end
	if SMODS and tonumber(SMODS.cards_to_draw) and tonumber(SMODS.cards_to_draw) > 0 then
		return false, "cards_to_draw"
	end
	for name, locked in pairs((G.CONTROLLER and G.CONTROLLER.locks) or {}) do
		if locked then return false, "controller_lock:" .. tostring(name) end
	end
	local count = count_gameplay_events()
	if count > 0 then return false, "event_queue:" .. tostring(count) end
	return true
end

local function restore_card_identities(snapshot)
	for key, saved_area in pairs(snapshot.run.cardAreas or {}) do
		local area = get_card_area(key)
		if not (area and area.load and area.cards) then
			error("Saved card area is unavailable after restore: " .. tostring(key), 0)
		end
		if key == "MP.shared" then area:load(saved_area) end
		local identities = (snapshot.card_identity or {})[key] or {}
		if #area.cards ~= #identities then
			error("Card count changed while restoring area: " .. tostring(key), 0)
		end
		for index, identity in ipairs(identities) do
			local card = area.cards[index]
			card.mp_card_id = identity.mp_card_id
			card.sort_id = identity.sort_id
			card.ID = identity.engine_id
			card.playing_card = identity.playing_card
			card.mp_phantom_player_id = identity.phantom_owner
		end
	end
	local next_id = snapshot.team_card_restore and snapshot.team_card_restore.next_card_id
	if next_id ~= nil and G.GAME then G.GAME.mp_card_next_id = tonumber(next_id) or next_id end
end

local function apply_restored_state(snapshot)
	restore_card_identities(snapshot)
	local restored_multiplayer = restore_value(snapshot.multiplayer, "multiplayer", 0)
	local match_domain = MP.DOMAIN and MP.DOMAIN.MATCH
	local base = match_domain and match_domain.build_initial_state and match_domain.build_initial_state() or {}
	for key, value in pairs(restored_multiplayer) do base[key] = value end
	MP.GAME = base
	if match_domain and match_domain.apply_replay_lobby then
		if not match_domain.apply_replay_lobby(snapshot.lobby) then error("Could not restore replay participants.", 0) end
	end
	for id, saved in pairs(snapshot.adapters or {}) do
		local restored = restore_value(saved.state, "adapters." .. id, 0)
		local ok, err = STATE.adapters[id].restore(restored)
		if ok == false then error("State adapter " .. id .. " failed: " .. tostring(err), 0) end
	end
	G.STATE = snapshot.run.STATE
	-- Keep STATE_COMPLETE false (as start_run left it): the engine builds the current
	-- state's UI (e.g. the blind-select panel) only while it is false. Restoring the
	-- captured settled flag suppresses that rebuild and blanks the board.
	G.STAGE = snapshot.runtime and snapshot.runtime.stage or G.STAGE
	G.TAROT_INTERRUPT = snapshot.runtime and snapshot.runtime.tarot_interrupt or nil
	G.sort_id = snapshot.runtime and snapshot.runtime.sort_id or G.sort_id
	if G.CONTROLLER and snapshot.runtime and snapshot.runtime.controller_locks then
		G.CONTROLLER.locks = restore_value(snapshot.runtime.controller_locks, "runtime.controller_locks", 0)
	end
	if MP.OPPONENTS and MP.OPPONENTS.refresh_primary_enemy_view then MP.OPPONENTS.refresh_primary_enemy_view() end
	if MP.RESUME and MP.RESUME.repair_post_resume_run_state then MP.RESUME.repair_post_resume_run_state() end
end

local function clone_saved_run(value)
	if type(value) ~= "table" then return value end
	local clone = {}
	for key, child in pairs(value) do clone[key] = clone_saved_run(child) end
	return clone
end

function STATE.request_restore(snapshot, options)
	options = options or {}
	if STATE.pending_restore then return false, "Another canonical state restore is already active." end
	local valid, err = STATE.validate(snapshot, { check_identity = options.check_identity ~= false })
	if not valid then return false, err end
	local balatro = MP.PLATFORM and MP.PLATFORM.BALATRO
	if not (balatro and balatro.start_run) then return false, "Balatro saved-run restoration is unavailable." end
	local token = options.restore_token or {}
	local copy_ok, restored_run = pcall(clone_saved_run, snapshot.run)
	if not copy_ok then return false, tostring(restored_run) end
	STATE.pending_restore = { snapshot = snapshot, callback = options.on_complete, token = token }
	-- Repair a private copy. Mutating the stored snapshot would invalidate its
	-- persisted hash and make a second seek restore a different representation.
	local ok, started = pcall(function()
		if MP.RESUME and MP.RESUME.repair_saved_run_snapshot then
			MP.RESUME.repair_saved_run_snapshot(restored_run)
		end
		return balatro.start_run({
			savetext = restored_run,
			mp_canonical_replay = true,
			mp_replay_restore_token = token,
		})
	end)
	if not ok or started == false then
		local pending = STATE.pending_restore
		if pending and pending.token == token then STATE.pending_restore = nil end
		return false, tostring(ok and "Balatro rejected the saved run." or started)
	end
	return true, token
end

function STATE.finish_restore(args)
	local pending = STATE.pending_restore
	if not pending or not (args and args.mp_canonical_replay)
		or args.mp_replay_restore_token ~= pending.token then return false end
	STATE.pending_restore = nil
	local ok, err = xpcall(function() apply_restored_state(pending.snapshot) end, function(value)
		return tostring(value)
	end)
	if pending.callback then pcall(pending.callback, ok, ok and nil or err) end
	return ok, err
end

function STATE.cancel_restore(token)
	local pending = STATE.pending_restore
	if not pending or (token ~= nil and pending.token ~= token) then return false end
	STATE.pending_restore = nil
	return true
end

function STATE.register_adapter(id, adapter)
	if type(id) ~= "string" or id == "" or type(adapter) ~= "table" then return false end
	if type(adapter.version) ~= "string" or adapter.version == ""
		or type(adapter.capture) ~= "function" or type(adapter.restore) ~= "function" then return false end
	STATE.adapters[id] = adapter
	return true
end

return STATE
