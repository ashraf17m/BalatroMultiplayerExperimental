MP.CANONICAL_STATE = MP.CANONICAL_STATE or {}

local STATE = MP.CANONICAL_STATE
STATE.KIND = "mp.replay.canonical_state"
STATE.VERSION = 1
STATE.pending_restore = nil
STATE.pending_backward_morph = nil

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
	_capturing_eval_rows = true,
	restore_eval_from_context = true,
	_pre_eval_snapshot_hint = true,
}

local NONFINITE_MARKERS = {
	inf = math.huge,
	["-inf"] = -math.huge,
	nan = 0 / 0,
}

local DEFERRED_SHOP_AREAS = {
	shop_jokers = true,
	shop_vouchers = true,
	shop_booster = true,
}

local BACKWARD_MORPH_AREAS = {
	"hand",
	"play",
	"discard",
	"deck",
	"jokers",
	"consumeables",
	"shop_jokers",
	"shop_vouchers",
	"shop_booster",
	"pack_cards",
	"MP.shared",
}

local FOREGROUND_MATERIALIZE_AREAS = {
	hand = true,
	jokers = true,
	consumeables = true,
	shop_jokers = true,
	shop_vouchers = true,
	shop_booster = true,
	pack_cards = true,
	["MP.shared"] = true,
}

local function state_error(path, message)
	error(path .. ": " .. message, 0)
end

local function is_nonfinite_marker(value)
	return type(value) == "table"
		and rawget(value, "__mp_type") == "mp.nonfinite.v1"
		and NONFINITE_MARKERS[rawget(value, "value")] ~= nil
end

local function encode_nonfinite(value)
	if type(value) ~= "number" then return nil end
	if value ~= value then
		return { __mp_type = "mp.nonfinite.v1", value = "nan" }
	elseif value == math.huge then
		return { __mp_type = "mp.nonfinite.v1", value = "inf" }
	elseif value == -math.huge then
		return { __mp_type = "mp.nonfinite.v1", value = "-inf" }
	end
	return nil
end

local function decode_nonfinite(value)
	if not is_nonfinite_marker(value) then return nil end
	return NONFINITE_MARKERS[value.value]
end

local function is_insane_int(value)
	return type(value) == "table"
		and rawget(value, "_coefficient") ~= nil
		and rawget(value, "exponent") ~= nil
		and rawget(value, "e_count") ~= nil
end

local function exact_number(value, path)
	if type(value) ~= "number" then
		state_error(path, "a number is required")
	end
	return encode_nonfinite(value) or value
end

local copy_value

local function copy_insane_int(value, path)
	if not (MP.INSANE_INT and MP.INSANE_INT.create) then
		state_error(path, "the precise score adapter is unavailable")
	end
	local coeff = tonumber(value.coefficient)
	local exp = tonumber(value.exponent)
	local e_count = tonumber(value.e_count)
	if coeff == nil or exp == nil or e_count == nil then
		state_error(path, "invalid precise score representation")
	end
	return {
		__mp_type = "mp.insane_int.v1",
		coefficient = string.format("%.17g", coeff),
		exponent = string.format("%.17g", exp),
		e_count = string.format("%.17g", e_count),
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
		return exact_number(value, path)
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
		if value.__mp_type == "mp.nonfinite.v1" then
			local decoded = decode_nonfinite(value)
			if decoded == nil and value.value ~= "nan" then
				state_error(path, "invalid non-finite number representation")
			end
			return NONFINITE_MARKERS[value.value]
		end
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

local function validate_and_sanitize_run(value, path, seen, depth, mutate)
	if type(value) ~= "table" then
		if type(value) == "function" or type(value) == "userdata" or type(value) == "thread" then
			state_error(path, "unsupported saved-run value type")
		end
		if value == "MANUAL_REPLACE" and not manual_replace_is_covered(path) then
			state_error(path, "unhandled object requires a canonical state adapter")
		end
		if type(value) == "number" then
			local marker = encode_nonfinite(value)
			if marker then
				if mutate then return marker end
				return value
			end
		end
		return value
	end
	if is_nonfinite_marker(value) then
		return value
	end
	if depth > 128 then state_error(path, "saved-run nesting exceeds 128 levels") end
	if seen[value] then state_error(path, "cyclic saved-run state") end
	seen[value] = true
	for key, child in pairs(value) do
		local child_path = type(key) == "string" and (path .. "." .. key)
			or (path .. "[" .. tostring(key) .. "]")
		local updated = validate_and_sanitize_run(child, child_path, seen, depth + 1, mutate)
		if mutate and updated ~= child then
			value[key] = updated
		end
	end
	seen[value] = nil
	return value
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

function STATE.is_pack_state(state)
	local states = G and G.STATES
	if not states then return false end
	state = tonumber(state) or state
	return state == states.TAROT_PACK
		or state == states.PLANET_PACK
		or state == states.SPECTRAL_PACK
		or state == states.STANDARD_PACK
		or state == states.BUFFOON_PACK
		or state == states.SMODS_BOOSTER_OPENED
end
local is_pack_state = STATE.is_pack_state

local function capture_smods_state()
	if not (SMODS or booster_obj) then return nil end
	local smods_state = {}
	if SMODS and SMODS.last_hand then
		smods_state.last_hand_scoring_name = SMODS.last_hand.scoring_name
	end
	if SMODS and type(SMODS.last_hand_score) == "number" then
		smods_state.last_hand_score = exact_number(SMODS.last_hand_score, "smods.last_hand_score")
	end
	if SMODS and SMODS.last_hand_oneshot ~= nil then
		smods_state.last_hand_oneshot = not not SMODS.last_hand_oneshot
	end
	local opened = SMODS and SMODS.OPENED_BOOSTER or nil
	local booster_center = (opened and opened.config and opened.config.center) or booster_obj or nil
	if G and is_pack_state(G.STATE) and (opened or booster_center) then
		local center_key = (opened and opened.config and (opened.config.center_key or (opened.config.center and opened.config.center.key)))
			or (booster_center and booster_center.key)
			or nil
		if center_key then
			smods_state.opened_booster = {
				key = center_key,
				extra = opened and opened.ability and tonumber(opened.ability.extra) or nil,
				choose = opened and opened.ability and tonumber(opened.ability.choose) or nil,
				pack_size = G.GAME and tonumber(G.GAME.pack_size) or nil,
				pack_choices = G.GAME and tonumber(G.GAME.pack_choices) or nil,
			}
		end
	end
	if next(smods_state) == nil then return nil end
	return smods_state
end

local function restore_smods_state(smods_state)
	if SMODS then
		SMODS.OPENED_BOOSTER = nil
	end
	booster_obj = nil
	if type(smods_state) ~= "table" then return end
	if SMODS then
		if type(smods_state.last_hand_score) ~= "nil" then
			local decoded = decode_nonfinite(smods_state.last_hand_score)
			if smods_state.last_hand_score and type(smods_state.last_hand_score) == "table" and smods_state.last_hand_score.__mp_type == "mp.nonfinite.v1" then
				SMODS.last_hand_score = NONFINITE_MARKERS[smods_state.last_hand_score.value]
			else
				SMODS.last_hand_score = tonumber(decoded ~= nil and decoded or smods_state.last_hand_score) or 0
			end
		end
		if smods_state.last_hand_oneshot ~= nil then
			SMODS.last_hand_oneshot = not not smods_state.last_hand_oneshot
		end
		if smods_state.last_hand_scoring_name ~= nil and type(SMODS.last_hand) == "table" then
			SMODS.last_hand.scoring_name = smods_state.last_hand_scoring_name
		end
	end
	local opened_info = smods_state.opened_booster
	if type(opened_info) == "table" and opened_info.key and G and G.P_CENTERS and G.P_CENTERS[opened_info.key] then
		local center = G.P_CENTERS[opened_info.key]
		local extra = tonumber(opened_info.extra) or tonumber(opened_info.pack_size) or (center.config and center.config.extra) or 3
		local choose = tonumber(opened_info.choose) or tonumber(opened_info.pack_choices) or (center.config and center.config.choose) or 1
		if SMODS then
			SMODS.OPENED_BOOSTER = {
				ability = {
					extra = extra,
					set = "Booster",
					name = center.name,
					choose = choose,
				},
				config = { center = center, center_key = opened_info.key },
			}
		end
		booster_obj = center
		if G.GAME then
			G.GAME.pack_size = tonumber(opened_info.pack_size) or extra
			G.GAME.pack_choices = choose
		end
	end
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
	validate_and_sanitize_run(run_snapshot, "run", {}, 0, true)

	local multiplayer = {}
	local in_round_eval = G and G.STATES and (G.STATE == G.STATES.ROUND_EVAL or G.STATE == G.STATES.NEW_ROUND)
	for key, value in pairs(MP.GAME or {}) do
		if not EXCLUDED_MULTIPLAYER_FIELDS[key] and (key ~= "eval_context" or in_round_eval) then
			multiplayer[key] = copy_value(value, "multiplayer." .. tostring(key), {}, 0)
		end
	end

	local lobby = {}
	local match_domain = MP.DOMAIN and MP.DOMAIN.MATCH
	if match_domain and match_domain.capture_replay_lobby then
		lobby = match_domain.capture_replay_lobby() or {}
	end
	local team_card_restore = MP.RESUME.build_team_card_restore()

	local active_locks = {}
	for name, locked in pairs((G and G.CONTROLLER and G.CONTROLLER.locks) or {}) do
		if locked then active_locks[name] = true end
	end

	local locked_centers = nil
	if MP.RECORDER then
		if MP.RECORDER.capture_locked_centers then
			locked_centers = MP.RECORDER.capture_locked_centers()
		elseif MP.RECORDER.capture_sim_inputs then
			local sim_inputs = MP.RECORDER.capture_sim_inputs()
			locked_centers = sim_inputs and sim_inputs.locked_centers or nil
		end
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
		team_card_restore = copy_value(team_card_restore or {}, "team_card_restore", {}, 0),
		smods = capture_smods_state(),
		locked_centers = copy_value(locked_centers or {}, "locked_centers", {}, 0),
		runtime = copy_value({
			state_complete = G and G.STATE_COMPLETE,
			stage = G and G.STAGE,
			tarot_interrupt = G and G.TAROT_INTERRUPT,
			sort_id = G and G.sort_id,
			controller_locks = active_locks,
		}, "runtime", {}, 0),
		identity = capture_content_identity(),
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
	local ok, err = pcall(validate_and_sanitize_run, snapshot.run, "run", {}, 0, false)
	if not ok then return false, tostring(err) end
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

local function apply_area_identities(area, identities, key)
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

local function capture_backward_morph(target_snapshot)
	local from_state = G and G.STATE or nil
	local target_state = target_snapshot and target_snapshot.run and target_snapshot.run.STATE or nil
	local morph = {
		same_phase = from_state ~= nil and target_state ~= nil and from_state == target_state,
		by_sort_id = {},
		by_mp_id = {},
	}
	for _, key in ipairs(BACKWARD_MORPH_AREAS) do
		local area = get_card_area(key)
		if area and type(area.cards) == "table" then
			for _, card in ipairs(area.cards) do
				local vt = type(card) == "table" and card.VT or nil
				if type(vt) == "table" and type(vt.x) == "number" and type(vt.y) == "number" then
					local visual = {
						x = vt.x,
						y = vt.y,
						r = tonumber(vt.r) or 0,
						area = key,
					}
					if card.mp_card_id ~= nil then
						morph.by_mp_id[card.mp_card_id] = visual
					end
					if card.sort_id ~= nil then
						morph.by_sort_id[card.sort_id] = visual
					end
				end
			end
		end
	end
	return morph
end

local function find_prev_card_visual(morph, card)
	if type(morph) ~= "table" or type(card) ~= "table" then return nil end
	if card.mp_card_id ~= nil and morph.by_mp_id[card.mp_card_id] then
		return morph.by_mp_id[card.mp_card_id]
	end
	if card.sort_id ~= nil and morph.by_sort_id[card.sort_id] then
		return morph.by_sort_id[card.sort_id]
	end
	return nil
end

local function apply_area_backward_morph(area, key, morph)
	if type(morph) ~= "table" or not (area and type(area.cards) == "table") then return end
	for _, card in ipairs(area.cards) do
		if type(card) == "table" then
			local prev = find_prev_card_visual(morph, card)
			if prev and type(card.VT) == "table" then
				-- Keep restored card.T targets intact and rewind card.VT so
				-- Moveable smoothly eases cards back from their step-N locations.
				card.VT.x = prev.x
				card.VT.y = prev.y
				card.VT.r = prev.r
			elseif not prev and morph.same_phase and FOREGROUND_MATERIALIZE_AREAS[key]
				and type(card.start_materialize) == "function" then
				pcall(card.start_materialize, card, nil, true, 0.45)
			end
		end
	end
end

local function apply_immediate_backward_morph(morph)
	if type(morph) ~= "table" then return end
	local deferred_lookup = {}
	for _, entry in ipairs(STATE.pending_deferred_areas or {}) do
		if entry.key then deferred_lookup[entry.key] = true end
	end
	for _, key in ipairs(BACKWARD_MORPH_AREAS) do
		if not deferred_lookup[key] then
			apply_area_backward_morph(get_card_area(key), key, morph)
		end
	end
end

function STATE.clear_backward_morph()
	STATE.pending_backward_morph = nil
end

local function copy_shallow_or_nested(value)
	if type(value) ~= "table" then
		return value
	end
	local copy = {}
	for k, v in pairs(value) do
		if type(k) == "string" or type(k) == "number" then
			copy[k] = copy_shallow_or_nested(v)
		end
	end
	return copy
end

local function sanitize_eval_number(value)
	if type(value) == "number" then
		return value
	end
	if to_number then
		local ok, num = pcall(to_number, value)
		if ok and type(num) == "number" then
			return num
		end
	end
	return tonumber(tostring(value or "")) or 0
end

local function build_pre_eval_context()
	if not (G and G.GAME) then
		return nil
	end
	local tags = {}
	if G.GAME.tags then
		for _, tag in ipairs(G.GAME.tags) do
			if tag and tag.key then
				tags[#tags + 1] = {
					key = tag.key,
					triggered = not not tag.triggered,
					pos = tag.pos and copy_shallow_or_nested(tag.pos) or nil,
				}
			end
		end
	end
	local last = G.GAME.last_blind or {}
	local blind = G.GAME.blind
	local blind_obj = blind and blind.config and blind.config.blind or nil
	local blind_key = blind_obj and blind_obj.key or nil
	if (not blind_key or blind_key == "") and blind and blind.name and G.P_BLINDS then
		for k, b in pairs(G.P_BLINDS) do
			if b and b.name == blind.name then
				blind_key = k
				break
			end
		end
	end
	local blind_chips = blind and blind.chips ~= nil and sanitize_eval_number(blind.chips) or nil
	local chip_text = blind and blind.chip_text or nil
	local is_pvp = (blind and (blind.pvp or blind_key == "bl_mp_nemesis" or blind.name == "bl_mp_nemesis"))
		or (MP.is_pvp_boss and MP.is_pvp_boss())
		or (MP.is_pvp and MP.is_pvp())
		or (MP.GAME and MP.GAME.end_pvp)
	if is_pvp and (not chip_text or chip_text == "0" or chip_text == "") and MP.UI and MP.UI.get_pvp_score_to_beat then
		local pvp_int, pvp_text = MP.UI.get_pvp_score_to_beat()
		if pvp_text and pvp_text ~= "" and pvp_text ~= "0" then
			chip_text = pvp_text
			if (not blind_chips or blind_chips == 0) and pvp_int and MP.INSANE_INT and MP.INSANE_INT.to_safe_number then
				blind_chips = sanitize_eval_number(MP.INSANE_INT.to_safe_number(pvp_int))
			elseif not blind_chips or blind_chips == 0 then
				local num = tonumber((string.gsub(tostring(pvp_text), ",", "")))
				if num then blind_chips = num end
			end
		end
	end
	return {
		round = sanitize_eval_number(G.GAME.round),
		dollars = sanitize_eval_number(G.GAME.dollars),
		tags = tags,
		last_blind_boss = not not last.boss,
		last_blind_name = last.name,
		blind_key = blind_key,
		blind_name = blind and blind.name or nil,
		blind_dollars = blind and sanitize_eval_number(blind.dollars) or nil,
		blind_chips = blind_chips,
		chip_text = chip_text,
		blind_pos = blind and blind.pos and copy_shallow_or_nested(blind.pos) or nil,
		blind_atlas = blind_obj and blind_obj.atlas or nil,
		comeback_bonus = MP.GAME and tonumber(MP.GAME.comeback_bonus) or nil,
		eval_rows = {},
	}
end

function STATE.capture_eval_context()
	local ctx = build_pre_eval_context()
	if not ctx then
		return nil
	end
	if MP.GAME then
		MP.GAME.eval_context = ctx
	end
	return ctx
end

local function find_joker_index(card)
	if not (card and G and G.jokers and G.jokers.cards) then
		return nil
	end
	for i, j in ipairs(G.jokers.cards) do
		if j == card then
			return i
		end
	end
	return nil
end

function STATE.record_eval_row(config)
	if type(config) ~= "table" or not (MP.GAME and MP.GAME._capturing_eval_rows and MP.GAME.eval_context) then
		return
	end
	local ctx = MP.GAME.eval_context
	ctx.eval_rows = ctx.eval_rows or {}
	if config.name == "blind1" and G and G.GAME and G.GAME.blind then
		local blind = G.GAME.blind
		local blind_obj = blind.config and blind.config.blind or nil
		if blind.chip_text and blind.chip_text ~= "" then
			ctx.chip_text = blind.chip_text
		end
		if blind.chips ~= nil then
			ctx.blind_chips = sanitize_eval_number(blind.chips)
		end
		if blind.pos then
			ctx.blind_pos = copy_shallow_or_nested(blind.pos)
		end
		if blind_obj and blind_obj.atlas then
			ctx.blind_atlas = blind_obj.atlas
		end
		if blind_obj and blind_obj.key then
			ctx.blind_key = blind_obj.key
		end
	end
	local row = {
		name = config.name,
		dollars = config.dollars ~= nil and sanitize_eval_number(config.dollars) or nil,
		bonus = config.bonus,
		pitch = config.pitch,
		saved = config.saved,
		disp = config.disp,
		condition = config.condition,
		pos = config.pos and copy_shallow_or_nested(config.pos) or nil,
		text = config.text,
		text_colour = config.text_colour and copy_shallow_or_nested(config.text_colour) or nil,
		text_scale = config.text_scale,
		number = config.number,
		number_colour = config.number_colour and copy_shallow_or_nested(config.number_colour) or nil,
		number_scale = config.number_scale,
		loc_opts = config.loc_opts and copy_shallow_or_nested(config.loc_opts) or nil,
		card_index = find_joker_index(config.card),
	}
	ctx.eval_rows[#ctx.eval_rows + 1] = row
end

local function infer_defeated_blind_from_hint()
	local game = G and G.GAME
	local blind = game and game.blind
	local hint = MP.GAME and MP.GAME._pre_eval_snapshot_hint
	local hint_blind = hint and hint.blind
	if hint_blind and ((tonumber(hint_blind.chips) or 0) > 0 or (type(hint_blind.name) == "string" and hint_blind.name ~= "") or (type(hint_blind.config_blind) == "string" and hint_blind.config_blind ~= "")) then
		return {
			key = hint_blind.config_blind,
			name = hint_blind.name,
			chips = hint_blind.chips,
			chip_text = hint_blind.chip_text,
			dollars = hint_blind.dollars,
			pos = hint_blind.pos,
			atlas = hint_blind.config_blind == "bl_mp_nemesis" and "mp_player_blind_col" or nil,
		}
	end
	if blind and ((tonumber(blind.chips) or 0) > 0 or (type(blind.name) == "string" and blind.name ~= "")) then
		return {
			key = blind.config and blind.config.blind and blind.config.blind.key,
			name = blind.name,
			chips = blind.chips,
			chip_text = blind.chip_text,
			dollars = blind.dollars,
			pos = blind.pos,
		}
	end
	local resets = game and game.round_resets
	local states = resets and resets.blind_states or {}
	local choices = resets and resets.blind_choices or {}
	local slot
	for _, candidate in ipairs({ "Boss", "Big", "Small" }) do
		if states[candidate] == "Defeated" or states[candidate] == "Current" then
			slot = candidate
			break
		end
	end
	slot = slot or (game and game.blind_on_deck) or "Small"
	local b_key = (choices and choices[slot]) or (slot == "Small" and "bl_small") or (slot == "Big" and "bl_big") or nil
	local def = b_key and G.P_BLINDS and G.P_BLINDS[b_key]
	if def then
		local ante = (resets and (resets.blind_ante or resets.ante)) or 1
		local base_chips = type(get_blind_amount) == "function" and get_blind_amount(ante) or 300
		local scaling = resets and game.starting_params and game.starting_params.ante_scaling or 1
		local chips = math.floor((tonumber(base_chips) or 300) * (tonumber(def.mult) or 1) * (tonumber(scaling) or 1))
		local dollars = tonumber(def.dollars) or 0
		if game.modifiers and game.modifiers.no_blind_reward and game.modifiers.no_blind_reward[slot] then
			dollars = 0
		end
		return {
			key = b_key,
			name = def.name,
			chips = chips,
			chip_text = number_format and number_format(chips) or tostring(chips),
			dollars = dollars,
			pos = def.pos,
			atlas = def.atlas,
		}
	end
	return nil
end

local function compute_comeback_dollars_fallback()
	local game = G and G.GAME
	local lobby_cfg = MP.LOBBY and MP.LOBBY.config or {}
	if lobby_cfg.ruleset == "ruleset_mp_sandbox" then
		local ante = (game and game.round_resets and tonumber(game.round_resets.ante)) or 1
		return 3 * math.max(0, ante - 1)
	end
	if MP.is_major_league_ruleset and MP.is_major_league_ruleset() then
		return 4 * ((MP.GAME and tonumber(MP.GAME.comeback_bonus)) or 0)
	end
	local stake = (game and tonumber(game.stake)) or 1
	return stake >= 6 and 2 or 4
end

local function synthesize_eval_context_from_state()
	local game = G and G.GAME
	if not game then
		return { eval_rows = {} }
	end
	local existing = MP.GAME and MP.GAME.eval_context
	local hint = MP.GAME and MP.GAME._pre_eval_snapshot_hint
	local binfo = infer_defeated_blind_from_hint() or {}
	local blind_key = (existing and existing.blind_key) or binfo.key
	local blind_name = (existing and existing.blind_name) or binfo.name or ""
	local blind_chips = (existing and existing.blind_chips ~= nil and existing.blind_chips) or binfo.chips or 0
	local chip_text = (existing and existing.chip_text) or binfo.chip_text or (number_format and number_format(blind_chips) or tostring(blind_chips))
	local blind_dollars = (existing and existing.blind_dollars ~= nil and existing.blind_dollars) or binfo.dollars or 0
	local blind_pos = (existing and existing.blind_pos) or binfo.pos or { x = 0, y = 0 }
	local blind_atlas = (existing and existing.blind_atlas) or binfo.atlas

	local rows = {}
	local pitch = 0.95
	local sum_dollars = 0
	local blind_saved = not not game.saved
	local in_mp = (MP.in_match_context and MP.in_match_context()) or (MP.LOBBY and MP.LOBBY.code) or (MP.REPLAY and MP.REPLAY.is_playing)
	local no_loss_gold = MP.LOBBY and MP.LOBBY.config and MP.LOBBY.config.no_gold_on_round_loss
	local won_round = (to_big and to_big(game.chips or 0) >= to_big(blind_chips or 0))
		or ((tonumber(game.chips) or 0) >= (tonumber(blind_chips) or 0))
	local server_resolved = MP.is_server_resolved_blind and MP.is_server_resolved_blind()
	if blind_saved then
		rows[#rows + 1] = { name = "blind1", dollars = 0, pitch = pitch, saved = true }
	elseif won_round or server_resolved or (in_mp and MP.GAME and MP.GAME.round_failed and not no_loss_gold) then
		rows[#rows + 1] = { name = "blind1", dollars = blind_dollars, pitch = pitch }
		sum_dollars = sum_dollars + (tonumber(blind_dollars) or 0)
	end
	pitch = pitch + 0.06

	local cr = game.current_round or {}
	local is_pvp = MP.is_pvp_boss and MP.is_pvp_boss()
	if (tonumber(cr.hands_left) or 0) > 0 and not (game.modifiers and game.modifiers.no_extra_hand_money) and not is_pvp then
		local hand_mult = (game.modifiers and tonumber(game.modifiers.money_per_hand)) or 1
		local d = (tonumber(cr.hands_left) or 0) * hand_mult
		rows[#rows + 1] = { name = "hands", disp = cr.hands_left, dollars = d, bonus = true, pitch = pitch }
		sum_dollars = sum_dollars + d
		pitch = pitch + 0.06
	end
	if (tonumber(cr.discards_left) or 0) > 0 and game.modifiers and game.modifiers.money_per_discard then
		local d = (tonumber(cr.discards_left) or 0) * game.modifiers.money_per_discard
		rows[#rows + 1] = { name = "discards", disp = cr.discards_left, dollars = d, bonus = true, pitch = pitch }
		sum_dollars = sum_dollars + d
		pitch = pitch + 0.06
	end
	if G.jokers and G.jokers.cards then
		for i, j in ipairs(G.jokers.cards) do
			if j and type(j.calculate_dollar_bonus) == "function" then
				local ok, ret = pcall(j.calculate_dollar_bonus, j)
				if ok and type(ret) == "number" and ret ~= 0 then
					rows[#rows + 1] = { name = "joker" .. i, dollars = ret, bonus = true, pitch = pitch, card_index = i }
					sum_dollars = sum_dollars + ret
					pitch = pitch + 0.06
				end
			end
		end
	end
	-- Consumed Investment Tag(s) visible in pre-eval snapshot tags
	if hint and type(hint.tags) == "table" and G.P_TAGS then
		local current_tag_counts = {}
		for _, t in ipairs(game.tags or {}) do
			if t and t.key then current_tag_counts[t.key] = (current_tag_counts[t.key] or 0) + 1 end
		end
		local prev_tag_counts = {}
		for _, t in ipairs(hint.tags) do
			if t and t.key and G.P_TAGS[t.key] then
				prev_tag_counts[t.key] = (prev_tag_counts[t.key] or 0) + 1
				if prev_tag_counts[t.key] > (current_tag_counts[t.key] or 0) and t.key == "tag_investment" and not (binfo.key == "bl_small" or binfo.key == "bl_big") then
					local def = G.P_TAGS[t.key]
					local d = (def.config and tonumber(def.config.dollars)) or 25
					rows[#rows + 1] = {
						name = "tag" .. #rows, dollars = d, bonus = true, pitch = pitch,
						condition = "Boss defeated", pos = def.pos and copy_shallow_or_nested(def.pos) or { x = 0, y = 0 },
					}
					sum_dollars = sum_dollars + d
					pitch = pitch + 0.06
				end
			end
		end
	end
	if not (game.modifiers and game.modifiers.no_interest) then
		local rate = (game.modifiers and tonumber(game.modifiers.mp_modified_interest_rate)) or 5
		local unit_dollars = tonumber(game.interest_amount) or 1
		local cap = tonumber(game.interest_cap) or 25
		local cur_dollars = tonumber(game.dollars) or 0
		if cur_dollars >= rate then
			local d = unit_dollars * math.min(math.floor(cur_dollars / rate), math.floor(cap / rate))
			if d > 0 then
				rows[#rows + 1] = {
					name = (game.modifiers and game.modifiers.mp_modified_interest_rate) and "mp_modified_interest" or "interest",
					dollars = d, bonus = true, pitch = pitch,
				}
				sum_dollars = sum_dollars + d
				pitch = pitch + 0.06
			end
		end
	end

	local recorded_total = tonumber(cr.dollars)
	local cur_cb_bonus = (MP.GAME and tonumber(MP.GAME.comeback_bonus)) or 0
	local hint_cb_bonus = hint and tonumber(hint.comeback_bonus) or 0
	local cb_triggered = MP.GAME and MP.GAME.comeback_bonus_given
		and (
			(hint and not hint.comeback_bonus_given)
			or (hint and cur_cb_bonus > hint_cb_bonus)
			or (not hint and MP.GAME.comeback_eval_pending and recorded_total and recorded_total > sum_dollars)
		)
	if cb_triggered then
		local cb_dollars = compute_comeback_dollars_fallback()
		if cb_dollars > 0 then
			rows[#rows + 1] = { name = "comeback", dollars = cb_dollars, bonus = true, pitch = pitch }
			sum_dollars = sum_dollars + cb_dollars
		end
	end
	local final_total = recorded_total ~= nil and math.max(recorded_total, sum_dollars) or sum_dollars
	rows[#rows + 1] = { name = "bottom", dollars = final_total }

	return {
		blind_key = blind_key,
		blind_name = blind_name,
		blind_chips = blind_chips,
		chip_text = chip_text,
		blind_dollars = blind_dollars,
		blind_pos = blind_pos,
		blind_atlas = blind_atlas,
		comeback_bonus = MP.GAME and tonumber(MP.GAME.comeback_bonus) or nil,
		eval_rows = rows,
	}
end

local function apply_blind_display_for_round_eval(ctx)
	local blind = G and G.GAME and G.GAME.blind
	if not (blind and type(ctx) == "table") then
		return
	end
	local blind_key = ctx.blind_key
	local base_def = (blind_key and G.P_BLINDS and G.P_BLINDS[blind_key])
		or (blind.config and blind.config.blind)
		or {}
	local copy_def = copy_shallow_or_nested(base_def)
	if ctx.blind_atlas then
		copy_def.atlas = ctx.blind_atlas
	end
	if blind_key and not copy_def.key then
		copy_def.key = blind_key
	end
	if ctx.blind_name and not copy_def.name then
		copy_def.name = ctx.blind_name
	end
	blind.config = blind.config or {}
	blind.config.blind = copy_def
	if ctx.blind_pos then
		blind.pos = copy_shallow_or_nested(ctx.blind_pos)
	elseif base_def.pos then
		blind.pos = copy_shallow_or_nested(base_def.pos)
	end
	if ctx.blind_name ~= nil then
		blind.name = ctx.blind_name
	end
	if ctx.blind_dollars ~= nil then
		blind.dollars = ctx.blind_dollars
	end
	if ctx.blind_chips ~= nil then
		blind.chips = ctx.blind_chips
	end
	if ctx.chip_text ~= nil then
		blind.chip_text = ctx.chip_text
	end
end

function STATE.apply_restored_round_eval()
	if not (G and G.GAME) then
		return false
	end
	local ctx = MP.GAME and MP.GAME.eval_context
	if type(ctx) ~= "table" or type(ctx.eval_rows) ~= "table" or #ctx.eval_rows == 0 then
		ctx = synthesize_eval_context_from_state()
		if MP.GAME then
			MP.GAME.eval_context = ctx
		end
	end
	apply_blind_display_for_round_eval(ctx)
	if MP.GAME and ctx.comeback_bonus ~= nil then
		MP.GAME.comeback_bonus = ctx.comeback_bonus
	end
	total_cashout_rows = 0
	if type(add_round_eval_row) == "function" then
		local prev_capturing = MP.GAME and MP.GAME._capturing_eval_rows or nil
		if MP.GAME then
			MP.GAME._capturing_eval_rows = false
		end
		for _, row in ipairs(ctx.eval_rows or {}) do
			local cfg = copy_shallow_or_nested(row)
			if row.card_index and G.jokers and G.jokers.cards then
				cfg.card = G.jokers.cards[row.card_index]
			end
			if cfg.card_index == nil or cfg.card ~= nil or cfg.name == "blind1" or cfg.name == "bottom" then
				add_round_eval_row(cfg)
			end
		end
		if MP.GAME then
			MP.GAME._capturing_eval_rows = prev_capturing
		end
	end
	return true
end

function STATE.clear_eval_context()
	if MP.GAME then
		MP.GAME.eval_context = nil
		MP.GAME._capturing_eval_rows = nil
		MP.GAME.restore_eval_from_context = nil
		MP.GAME._pre_eval_snapshot_hint = nil
	end
end

function STATE.before_evaluate_round(ctx)
	if MP.GAME and MP.GAME.restore_eval_from_context then
		MP.GAME.restore_eval_from_context = nil
		STATE.apply_restored_round_eval()
		if MP.GAME then
			MP.GAME._pre_eval_snapshot_hint = nil
		end
		if type(ctx) == "table" then
			ctx.skip_original = true
			ctx.results = { n = 0 }
		end
		return true
	end
	STATE.capture_eval_context()
	if MP.RECORDER and MP.RECORDER.is_recording and not (MP.SPECTATOR and MP.SPECTATOR.is_spectating) then
		MP.RECORDER.eval_context = MP.GAME and MP.GAME.eval_context or nil
	end
	if MP.GAME then
		MP.GAME._capturing_eval_rows = true
	end
	return false
end

function STATE.after_evaluate_round()
	if MP.GAME then
		MP.GAME._capturing_eval_rows = nil
	end
end

function STATE.flush_deferred_areas()
	local pending = STATE.pending_deferred_areas
	if not (pending and #pending > 0 and G) then
		return
	end
	local remaining = {}
	local morph = STATE.pending_backward_morph
	for _, entry in ipairs(pending) do
		local key = entry.key
		local area = G[key]
		if entry.mode == "pack" and area and area.load and area.cards and G.load_pack_cards then
			area:load(G.load_pack_cards)
			G.load_pack_cards = nil
			apply_area_identities(area, entry.identities, key)
			if morph then apply_area_backward_morph(area, key, morph) end
		elseif entry.mode == "shop" and area and area.cards and G["load_" .. key] == nil then
			apply_area_identities(area, entry.identities, key)
			if morph then apply_area_backward_morph(area, key, morph) end
		else
			remaining[#remaining + 1] = entry
		end
	end
	STATE.pending_deferred_areas = #remaining > 0 and remaining or nil
	if not STATE.pending_deferred_areas then
		STATE.pending_backward_morph = nil
	end
end

local function first_blocking_deferred_area()
	local pending = STATE.pending_deferred_areas
	if not pending then
		return nil
	end
	local in_pack_phase = G and G.STATES and (is_pack_state(G.STATE) or (G.GAME and G.GAME.PACK_INTERRUPT ~= nil))
	for _, entry in ipairs(pending) do
		if not (in_pack_phase and entry.mode == "shop") then
			return entry.key
		end
	end
	return nil
end

function STATE.is_stable_boundary()
	STATE.flush_deferred_areas()
	if not (G and G.GAME and G.STAGES and G.STAGE == G.STAGES.RUN) then return false, "no_active_run" end
	local blocking_area = first_blocking_deferred_area()
	if blocking_area then
		return false, "deferred_card_areas:" .. tostring(blocking_area)
	end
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

local function ensure_shared_area()
	if MP.shared or not (CardArea and G and G.consumeables) then return MP.shared end
	MP.shared = CardArea(
		G.consumeables.T.x + (G.consumeables.T.w / 2),
		G.consumeables.T.y + G.consumeables.T.h + 0.4,
		G.consumeables.T.w / 2,
		G.consumeables.T.h,
		{ card_limit = 0, type = "joker", highlight_limit = 1 }
	)
	return MP.shared
end

local function restore_card_identities(snapshot)
	STATE.pending_deferred_areas = nil
	local deferred = {}
	for key, saved_area in pairs(snapshot.run.cardAreas or {}) do
		local identities = (snapshot.card_identity or {})[key] or {}
		local area = key == "MP.shared" and ensure_shared_area() or (G and G[key] or nil)
		if area and area.load and area.cards then
			if key == "MP.shared" then
				area:load(saved_area)
				if G and G.consumeables and G.consumeables.T and area.T then
					area.T.x = G.consumeables.T.x + (G.consumeables.T.w / 2)
					area.T.y = G.consumeables.T.y + G.consumeables.T.h + 0.4
					if area.hard_set_cards then area:hard_set_cards() end
				end
			end
			apply_area_identities(area, identities, key)
		elseif DEFERRED_SHOP_AREAS[key] and G and G["load_" .. key] ~= nil then
			-- Game:start_run puts shop_* into G.load_shop_* until update_shop builds the UI.
			deferred[#deferred + 1] = { key = key, mode = "shop", identities = identities }
		elseif key == "pack_cards" and G and G.load_pack_cards ~= nil then
			deferred[#deferred + 1] = { key = key, mode = "pack", identities = identities }
		else
			error("Saved card area is unavailable after restore: " .. tostring(key), 0)
		end
	end
	STATE.pending_deferred_areas = #deferred > 0 and deferred or nil
	if G and type(G.playing_cards) == "table" then
		-- Game:start_run{savetext} sorts G.playing_cards descending; restore ascending order.
		table.sort(G.playing_cards, function(a, b)
			return (tonumber(a and a.playing_card) or 0) < (tonumber(b and b.playing_card) or 0)
		end)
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
	if G.STATES and snapshot.run.STATE == G.STATES.ROUND_EVAL then
		-- update_round_eval skips UI creation while prevent_eval is true.
		base.prevent_eval = false
		base.restore_eval_from_context = true
	else
		base.eval_context = nil
		base.restore_eval_from_context = nil
		base._pre_eval_snapshot_hint = nil
	end
	MP.GAME = base
	if MP.SPECTATOR then
		MP.SPECTATOR._handling_pack_exit = nil
		MP.SPECTATOR.pack_interrupt = is_pack_state(snapshot.run.STATE)
			and (G and G.GAME and G.GAME.PACK_INTERRUPT) or nil
	end
	local is_live_spectating = MP.SPECTATOR and MP.SPECTATOR.is_spectating
		and not (MP.REPLAY and MP.REPLAY.is_playing)
	if not is_live_spectating and match_domain and match_domain.apply_replay_lobby then
		if not match_domain.apply_replay_lobby(snapshot.lobby) then error("Could not restore replay participants.", 0) end
	end
	if MP.SYNC and MP.SYNC.TEAM_CARD and MP.SYNC.TEAM_CARD.refresh_restored_caches then
		MP.SYNC.TEAM_CARD.refresh_restored_caches()
	end
	restore_smods_state(snapshot.smods)
	if type(snapshot.locked_centers) == "table" and MP.SPECTATOR and MP.SPECTATOR.restore_locked_centers then
		MP.SPECTATOR.restore_locked_centers({ locked_centers = restore_value(snapshot.locked_centers, "locked_centers", 0) })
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
	if (MP.is_offline_replay and MP.is_offline_replay() or (MP.REPLAY and MP.REPLAY.is_playing))
		and type(snapshot.lobby) == "table" and snapshot.lobby.viewpoint_player_id ~= nil then
		MP.REPLAY.viewpoint_player_id = snapshot.lobby.viewpoint_player_id
	end
	if G and G.GAME and G.GAME.blind then
		local blind = G.GAME.blind
		local blind_key = blind.config and blind.config.blind and blind.config.blind.key or blind.name
		local pvp_choices = G.GAME.round_resets and G.GAME.round_resets.pvp_blind_choices
		if blind_key == "bl_mp_nemesis"
			or (type(pvp_choices) == "table" and G.GAME.blind_on_deck and pvp_choices[G.GAME.blind_on_deck]) then
			blind.pvp = true
			if MP.PLATFORM and MP.PLATFORM.BALATRO and MP.PLATFORM.BALATRO.apply_multiplayer_blind_sprite then
				MP.PLATFORM.BALATRO.apply_multiplayer_blind_sprite(
					MP.UTILS and MP.UTILS.get_pvp_blind_key and MP.UTILS.get_pvp_blind_key() or "bl_mp_nemesis"
				)
			end
		else
			blind.pvp = nil
		end
	end
	if MP.OPPONENTS and MP.OPPONENTS.refresh_primary_enemy_view then MP.OPPONENTS.refresh_primary_enemy_view() end
	if MP.RESUME and MP.RESUME.repair_post_resume_run_state then MP.RESUME.repair_post_resume_run_state() end
	if MP.UI and MP.UI.reset_player_list_runtime then MP.UI.reset_player_list_runtime() end
	if MP.UI and MP.UI.reapply_active_multiplayer_blind_ui then MP.UI.reapply_active_multiplayer_blind_ui() end
end

local function clone_saved_run(value)
	if type(value) ~= "table" then return value end
	if is_nonfinite_marker(value) then
		return NONFINITE_MARKERS[value.value]
	end
	local clone = {}
	for key, child in pairs(value) do clone[key] = clone_saved_run(child) end
	return clone
end

local function clear_wipe_artifacts()
	if not G then return end
	if G.screenwipe then
		pcall(function() G.screenwipe:remove() end)
		G.screenwipe = nil
	end
	if G.screenwipecard then
		pcall(function() G.screenwipecard:remove() end)
		G.screenwipecard = nil
	end
	if G.CONTROLLER and G.CONTROLLER.locks then
		G.CONTROLLER.locks.wipe = nil
	end
	G.STAGE_OBJECT_INTERRUPT = false
end

local skip_wipe_hook_installed = false
local start_run_restore_hook_installed = false
local suppress_restore_side_effects = false
local saved_restore_globals = nil

local function restore_suppressed_globals()
	suppress_restore_side_effects = false
	local saved = saved_restore_globals
	if not saved then return end
	saved_restore_globals = nil
	rawset(_G, "delay", saved.delay)
	rawset(_G, "check_for_unlock", saved.check_for_unlock)
	rawset(_G, "check_and_set_high_score", saved.check_and_set_high_score)
	rawset(_G, "unlock_notify", saved.unlock_notify)
end

local function noop() end

local function ensure_replay_restore_hooks(skip_wipe)
	if skip_wipe and not skip_wipe_hook_installed
		and G and G.FUNCS and type(G.FUNCS.start_run) == "function" then
		skip_wipe_hook_installed = true
		local orig_start_run = G.FUNCS.start_run
		G.FUNCS.start_run = function(e, args)
			local skip = (type(args) == "table" and args.mp_skip_wipe == true)
				or (MP.REPLAY_BAKER and MP.REPLAY_BAKER.active)
			if not skip then
				return orig_start_run(e, args)
			end
			local orig_wipe_on = G.FUNCS.wipe_on
			local orig_wipe_off = G.FUNCS.wipe_off
			G.FUNCS.wipe_on = noop
			G.FUNCS.wipe_off = noop
			local results = { pcall(orig_start_run, e, args) }
			G.FUNCS.wipe_on = orig_wipe_on
			G.FUNCS.wipe_off = orig_wipe_off
			clear_wipe_artifacts()
			if G.SETTINGS then G.SETTINGS.paused = false end
			if not results[1] then
				error(results[2], 0)
			end
			return unpack(results, 2)
		end
	end

	if not start_run_restore_hook_installed
		and MP.HOOKS and MP.HOOKS.register_method_hook and Game then
		if type(Game.save_settings) == "function" then
			MP.HOOKS.register_method_hook(Game, "Game", "save_settings", "mp.canonical_state.skip_save_settings", {
				before = function(ctx)
					if suppress_restore_side_effects then
						ctx.skip_original = true
						ctx.results = { n = 0 }
					end
				end,
			})
		end
		if type(Game.start_run) == "function" then
			start_run_restore_hook_installed = MP.HOOKS.register_method_hook(
				Game,
				"Game",
				"start_run",
				"mp.canonical_state.replay_restore",
				{
					before = function(ctx)
						local args = ctx and ctx.args and ctx.args[1] or nil
						if type(args) ~= "table" or args.mp_canonical_replay ~= true then
							return
						end
						suppress_restore_side_effects = true
						if not saved_restore_globals then
							saved_restore_globals = {
								delay = rawget(_G, "delay"),
								check_for_unlock = rawget(_G, "check_for_unlock"),
								check_and_set_high_score = rawget(_G, "check_and_set_high_score"),
								unlock_notify = rawget(_G, "unlock_notify"),
							}
						end
						-- Replay restores reconstruct canonical state directly: avoid vanilla
						-- wipe delays (0.5s), settings disk saves, and profile unlock/score hooks.
						rawset(_G, "delay", noop)
						rawset(_G, "check_for_unlock", noop)
						rawset(_G, "check_and_set_high_score", noop)
						rawset(_G, "unlock_notify", noop)
					end,
					after = function(ctx)
						local args = ctx and ctx.args and ctx.args[1] or nil
						if type(args) ~= "table" or args.mp_canonical_replay ~= true then
							return
						end
						restore_suppressed_globals()
						if G and G.CONTROLLER and G.CONTROLLER.locks then
							G.CONTROLLER.locks.load = nil
						end
						if args.mp_skip_wipe then
							clear_wipe_artifacts()
						end
					end,
				}
			) == true
		end
	end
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
	local skip_wipe = options.skip_wipe == true
	ensure_replay_restore_hooks(skip_wipe)
	local backward_morph = options.animate_backwards == true and capture_backward_morph(snapshot) or nil
	STATE.pending_deferred_areas = nil
	STATE.pending_backward_morph = nil
	STATE.pending_restore = {
		snapshot = snapshot,
		callback = options.on_complete,
		token = token,
		skip_wipe = skip_wipe,
		backward_morph = backward_morph,
	}
	-- Repair a private copy. Mutating the stored snapshot would invalidate its
	-- persisted hash and make a second seek restore a different representation.
	local ok, started = pcall(function()
		if MP.RESUME and MP.RESUME.repair_saved_run_snapshot then
			MP.RESUME.repair_saved_run_snapshot(restored_run)
		end
		if type(restored_run.cardAreas) == "table" then
			-- MP.shared lives on MP rather than G, so vanilla's G[k] loader would
			-- error and create G.load_MP.shared; restore_card_identities loads it.
			restored_run.cardAreas["MP.shared"] = nil
		end
		return balatro.start_run({
			savetext = restored_run,
			mp_canonical_replay = true,
			mp_replay_restore_token = token,
			mp_skip_wipe = skip_wipe or nil,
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
	restore_suppressed_globals()
	local pending = STATE.pending_restore
	if not pending or not (args and args.mp_canonical_replay)
		or args.mp_replay_restore_token ~= pending.token then return false end
	STATE.pending_restore = nil
	local morph = pending.backward_morph
	local ok, err = xpcall(function() apply_restored_state(pending.snapshot) end, function(value)
		return tostring(value)
	end)
	if ok and morph then
		apply_immediate_backward_morph(morph)
		if STATE.pending_deferred_areas and #STATE.pending_deferred_areas > 0 then
			STATE.pending_backward_morph = morph
		else
			STATE.pending_backward_morph = nil
		end
		local balatro = MP.PLATFORM and MP.PLATFORM.BALATRO
		if balatro and balatro.play_sound then
			pcall(balatro.play_sound, "card1", 0.85, 0.35)
		end
	else
		STATE.pending_backward_morph = nil
	end
	if pending.skip_wipe or (args and args.mp_skip_wipe) then
		clear_wipe_artifacts()
	end
	if pending.callback then pcall(pending.callback, ok, ok and nil or err) end
	return ok, err
end

function STATE.cancel_restore(token)
	restore_suppressed_globals()
	local pending = STATE.pending_restore
	if not pending or (token ~= nil and pending.token ~= token) then return false end
	STATE.pending_restore = nil
	STATE.pending_deferred_areas = nil
	STATE.pending_backward_morph = nil
	return true
end

return STATE
