MP.REPLAY_CONTRACT = MP.REPLAY_CONTRACT or {}
local contract = MP.REPLAY_CONTRACT

contract.FORMAT = { id = "mpe.action_replay", version = 2 }
contract.ENVELOPE = {
	schema = "mp.replay.envelope.v2",
	required = {
		"format", "formatVersion", "matchId", "sequence", "eventId", "actorId",
		"source", "type", "payloadSchema", "payload", "boundary",
	},
	optional = { "expectedPhase", "checkpointRef", "verification" },
	verification = { "preSettledHash", "postSettledHash", "phaseBefore", "phaseAfter" },
}
contract.COMPATIBILITY = {
	unknown_event = "reject_with_diagnostic",
	unsupported_version = "reject_with_diagnostic",
	missing_adapter = "reject_with_diagnostic",
	state_divergence = "stop_at_first_unsettled_or_mismatched_event",
	old_recordings = "may_be_rejected_explicitly",
}

local VALID_ORIGIN = { ["local"] = true, network = true, engine = true, snapshot = true, adapter = true, transport = true }
local VALID_EFFECT = { simulation = true, multiplayer = true, presentation = true, control = true }
local VALID_COVERAGE = {
	recorded = true, snapshot_only = true, missing = true, derived = true,
	adapter_required = true, excluded = true,
}
local VALID_STATE_CURRENT = { complete = true, partial = true, missing = true, derived = true }
local VALID_HUD_ROW = { score = true, location = true, interrupted_phase = true, hidden = true }
local VALID_HUD_PANEL = { preserve = true, restore = true, remove = true }

local function add_message(list, message)
	list[#list + 1] = message
end

local function new_report()
	return {
		ok = true, errors = {}, warnings = {}, gaps = {},
		counts = { coverage = {}, origin = {}, effect = {} },
		event_count = 0, state_count = 0, hud_count = 0,
	}
end

local function finish_report(report)
	report.ok = #report.errors == 0
	return report
end

local function sorted_keys(map)
	local keys = {}
	for key in pairs(map or {}) do keys[#keys + 1] = key end
	table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
	return keys
end

local function build_event_indexes(events)
	local by_id, by_route = {}, {}
	for _, entry in ipairs(events or {}) do
		if type(entry) == "table" then
			if type(entry.id) == "string" then by_id[entry.id] = entry end
			if type(entry.route) == "string" then by_route[entry.route] = entry end
		end
	end
	return by_id, by_route
end

local function route_without_schema(route_key)
	if type(route_key) ~= "string" then return nil end
	local family, action = string.match(route_key, "^([^:]+):([^:]+)")
	if not family or not action then return nil end
	return family .. ":" .. action
end

function contract.validate(overrides)
	overrides = overrides or {}
	local events = overrides.events or contract.EVENTS or {}
	local state_groups = overrides.state_groups or contract.STATE_GROUPS or {}
	local hud_phases = overrides.hud_phases or contract.HUD_PHASES or {}
	local report = new_report()
	local ids, routes = {}, {}
	local state_ids, hud_ids = {}, {}

	for _, state in ipairs(state_groups) do
		if type(state) == "table" and type(state.id) == "string" and state.id ~= "" then
			if state_ids[state.id] then
				add_message(report.errors, "Duplicate state group ID: " .. state.id)
			else
				state_ids[state.id] = true
			end
		end
	end
	for _, hud in ipairs(hud_phases) do
		if type(hud) == "table" and type(hud.id) == "string" and hud.id ~= "" then
			if hud_ids[hud.id] then
				add_message(report.errors, "Duplicate HUD phase ID: " .. hud.id)
			else
				hud_ids[hud.id] = true
			end
		end
	end

	for index, entry in ipairs(events) do
		report.event_count = report.event_count + 1
		if type(entry) ~= "table" then
			add_message(report.errors, "Event #" .. index .. " is not a table.")
		else
			local label = tostring(entry.id or ("#" .. index))
			if type(entry.id) ~= "string" or entry.id == "" then
				add_message(report.errors, "Event #" .. index .. " has no valid ID.")
			elseif ids[entry.id] then
				add_message(report.errors, "Duplicate event ID: " .. entry.id)
			else
				ids[entry.id] = true
			end
			if not VALID_ORIGIN[entry.origin] then
				add_message(report.errors, label .. " has invalid origin: " .. tostring(entry.origin))
			end
			if not VALID_EFFECT[entry.effect] then
				add_message(report.errors, label .. " has invalid effect: " .. tostring(entry.effect))
			end
			if not VALID_COVERAGE[entry.coverage] then
				add_message(report.errors, label .. " has invalid coverage: " .. tostring(entry.coverage))
			end
			report.counts.coverage[entry.coverage] = (report.counts.coverage[entry.coverage] or 0) + 1
			report.counts.origin[entry.origin] = (report.counts.origin[entry.origin] or 0) + 1
			report.counts.effect[entry.effect] = (report.counts.effect[entry.effect] or 0) + 1

			if entry.route ~= nil then
				local route = route_without_schema(entry.route)
				if route ~= entry.route then
					add_message(report.errors, label .. " route must be family:action without a schema suffix.")
				elseif routes[route] then
					add_message(report.errors, "Duplicate event route: " .. route .. " (" .. routes[route] .. " and " .. label .. ")")
				else
					routes[route] = label
				end
			end

			if entry.coverage == "excluded" then
				if type(entry.reason) ~= "string" or entry.reason == "" then
					add_message(report.errors, label .. " is excluded without a reason.")
				end
			else
				if type(entry.source) ~= "string" or entry.source == "" then
					add_message(report.errors, label .. " has no recorder/ingress source.")
				end
				if type(entry.boundary) ~= "string" or entry.boundary == "" then
					add_message(report.errors, label .. " has no playback/settlement boundary.")
				end
				if type(entry.payload_schema) ~= "string" or entry.payload_schema == "" then
					add_message(report.errors, label .. " has no payload schema version.")
				end
				if type(entry.checkpoint) ~= "string" or entry.checkpoint == "" then
					add_message(report.errors, label .. " has no checkpoint policy.")
				end
				if not entry.all_state then
					if type(entry.state_groups) ~= "table" or #entry.state_groups == 0 then
						add_message(report.errors, label .. " owns no mutable state groups.")
					else
						for _, state_id in ipairs(entry.state_groups) do
							if not state_ids[state_id] then
								add_message(report.errors, label .. " references unknown state group: " .. tostring(state_id))
							end
						end
					end
				end
				if entry.hud ~= "unchanged" and entry.hud ~= "derived" and not hud_ids[entry.hud] then
					add_message(report.errors, label .. " references unknown HUD phase: " .. tostring(entry.hud))
				end
				if entry.coverage == "missing" or entry.coverage == "adapter_required" then
					report.gaps[#report.gaps + 1] = label .. " [" .. entry.coverage .. "]"
				end
			end
		end
	end

	for index, state in ipairs(state_groups) do
		report.state_count = report.state_count + 1
		local label = type(state) == "table" and tostring(state.id or ("#" .. index)) or ("#" .. index)
		if type(state) ~= "table" or type(state.id) ~= "string" or state.id == "" then
			add_message(report.errors, "State group #" .. index .. " has no valid ID.")
		end
		if type(state) == "table" then
			if type(state.fields) ~= "table" or #state.fields == 0 then
				add_message(report.errors, label .. " has no mutable fields.")
			end
			if type(state.invariant) ~= "string" or state.invariant == "" then
				add_message(report.errors, label .. " has no state invariant.")
			end
			if not VALID_STATE_CURRENT[state.current] then
				add_message(report.errors, label .. " has invalid current capture status.")
			end
			if type(state.adapter) ~= "string" or state.adapter == "" then
				add_message(report.errors, label .. " has no serializer adapter version.")
			end
			if type(state.checkpoint) ~= "string" or state.checkpoint == "" then
				add_message(report.errors, label .. " has no checkpoint policy.")
			end
		end
	end

	for index, hud in ipairs(hud_phases) do
		report.hud_count = report.hud_count + 1
		local label = type(hud) == "table" and tostring(hud.id or ("#" .. index)) or ("#" .. index)
		if type(hud) ~= "table" or type(hud.id) ~= "string" or hud.id == "" then
			add_message(report.errors, "HUD phase #" .. index .. " has no valid ID.")
		end
		if type(hud) == "table" then
			if type(hud.engine_states) ~= "table" or #hud.engine_states == 0 then
				add_message(report.errors, label .. " has no engine states.")
			end
			if not VALID_HUD_ROW[hud.row] then
				add_message(report.errors, label .. " has invalid score/location policy.")
			end
			if not VALID_HUD_PANEL[hud.panel] then
				add_message(report.errors, label .. " has invalid panel policy.")
			end
			if type(hud.inputs) ~= "table" or #hud.inputs == 0 then
				add_message(report.errors, label .. " has no state inputs.")
			else
				for _, state_id in ipairs(hud.inputs) do
					if not state_ids[state_id] then
						add_message(report.errors, label .. " references unknown state input: " .. tostring(state_id))
					end
				end
			end
			if hud.score_node == hud.location_node then
				add_message(report.errors, label .. " reuses one element ID for score and location.")
			end
		end
	end

	local nodes = overrides.hud_nodes or contract.HUD_NODES
	if nodes and (not nodes.score or not nodes.location or nodes.score == nodes.location) then
		add_message(report.errors, "HUD score and location node IDs must exist and be distinct.")
	end
	return finish_report(report)
end

function contract.reindex()
	local report = contract.validate()
	contract.EVENT_BY_ID, contract.ROUTE_INDEX = build_event_indexes(contract.EVENTS)
	contract.STATE_GROUP_BY_ID = {}
	contract.HUD_PHASE_BY_ID = {}
	for _, state in ipairs(contract.STATE_GROUPS or {}) do contract.STATE_GROUP_BY_ID[state.id] = state end
	for _, hud in ipairs(contract.HUD_PHASES or {}) do contract.HUD_PHASE_BY_ID[hud.id] = hud end
	contract.last_validation = report
	return report
end

function contract.get_event(id)
	return contract.EVENT_BY_ID and contract.EVENT_BY_ID[id] or nil
end

function contract.get_route(route_key)
	local route = route_without_schema(route_key)
	return route and contract.ROUTE_INDEX and contract.ROUTE_INDEX[route] or nil
end

local function audit_route(route, entry, report, actual_routes)
	if not route then
		add_message(report.errors, "Invalid network route key in replay coverage audit.")
		return
	end
	report.route_count = report.route_count + 1
	actual_routes[route] = true
	if not entry then
		add_message(report.errors, "Unknown network route has no replay classification: " .. route)
	elseif entry.coverage == "excluded" then
		report.excluded_route_count = report.excluded_route_count + 1
	else
		report.gameplay_route_count = report.gameplay_route_count + 1
		if entry.coverage == "missing" or entry.coverage == "adapter_required" then
			report.gaps[#report.gaps + 1] = entry.id .. " [" .. entry.coverage .. "]"
		end
	end
end

function contract.audit_routes(protocol_routes, local_routes, route_index)
	local report = new_report()
	report.route_count = 0
	report.gameplay_route_count = 0
	report.excluded_route_count = 0
	route_index = route_index or contract.ROUTE_INDEX or select(2, build_event_indexes(contract.EVENTS))
	local actual_routes = {}

	for _, key in ipairs(sorted_keys(protocol_routes)) do
		local route = route_without_schema(key)
		audit_route(route, route and route_index[route] or nil, report, actual_routes)
	end
	for _, action in ipairs(sorted_keys(local_routes)) do
		local route = "local:" .. tostring(action)
		audit_route(route, route_index[route], report, actual_routes)
	end

	-- A typo in a declared non-excluded network route is also an error; auditing
	-- only incoming keys would otherwise never notice that missing registry route.
	for _, entry in ipairs(contract.EVENTS or {}) do
		if entry.origin == "network" and entry.coverage ~= "excluded" and entry.route and not actual_routes[entry.route] then
			add_message(report.errors, "Declared gameplay route is absent from dispatch: " .. entry.route .. " (" .. entry.id .. ")")
		end
	end
	return finish_report(report)
end

function contract.audit_runtime(internal)
	internal = internal or MP.NETWORKING_INTERNAL or {}
	local report = contract.reindex()
	local route_report = contract.audit_routes(internal.PROTOCOL_V2_ROUTES, internal.LOCAL_ACTION_ROUTES)
	for _, message in ipairs(route_report.errors) do add_message(report.errors, message) end
	report.route_count = route_report.route_count
	report.gameplay_route_count = route_report.gameplay_route_count
	report.excluded_route_count = route_report.excluded_route_count
	report.coverage_complete = #report.gaps == 0
	contract.last_audit = finish_report(report)
	return contract.last_audit
end

function contract.report_runtime_audit(report)
	report = report or contract.last_audit
	if not report or type(sendWarnMessage) ~= "function" then return report end
	for _, message in ipairs(report.errors or {}) do
		sendWarnMessage("Replay contract error: " .. message, "REPLAY_CONTRACT")
	end
	local missing = report.counts.coverage.missing or 0
	local adapters = report.counts.coverage.adapter_required or 0
	if missing > 0 or adapters > 0 then
		sendWarnMessage(
			"Replay Phase A coverage gaps: " .. missing .. " missing, " .. adapters .. " adapter-required. See multiplayer/replay_contract/events.lua.",
			"REPLAY_CONTRACT"
		)
	end
	if #report.errors == 0 and type(sendDebugMessage) == "function" then
		sendDebugMessage(
			"Replay contract validated: " .. report.event_count .. " events, " .. report.state_count .. " state groups, "
			.. report.hud_count .. " HUD phases, " .. tostring(report.route_count or 0) .. " routes.",
			"REPLAY_CONTRACT"
		)
	end
	return report
end

contract.reindex()
return contract
