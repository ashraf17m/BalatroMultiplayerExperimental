MP.UTILS = {}

function MP.UTILS.is_finite_number(value)
	return type(value) == "number" and value == value and value ~= math.huge and value ~= -math.huge
end
MP.UTILS.is_safe_number = MP.UTILS.is_finite_number

function MP.UTILS.get_profile_prefix()
	local profile = (G and G.SETTINGS and G.SETTINGS["profile"] or 1)
	return tostring(profile) .. "/"
end

-- Overflow contract (shared with the server's InsaneInt parser): a vanilla
-- score that overflowed a double (+inf, shown as "naneinf", or NaN) is a real
-- played hand, not an invalid one. It is reported as the largest double so the
-- server records it and it beats every finite score. Negative overflow is 0.
MP.UTILS.MAX_DOUBLE_SCORE_TEXT = "1.7976931348623157e308"

function MP.UTILS.normalize_score_text(value)
	if type(value) == "string" then
		return string.gsub(value, ",", "")
	end

	local to_big_fn = to_big or function(v) return v end
	local big_value = to_big_fn(value or 0)
	if type(big_value) == "number" and not MP.UTILS.is_finite_number(big_value) then
		if big_value == -math.huge then
			return "0"
		end
		return MP.UTILS.MAX_DOUBLE_SCORE_TEXT
	end
	return string.gsub(tostring(big_value), ",", "")
end

function MP.UTILS.copy_table_shallow(source)
	local result = {}
	for key, value in pairs(source or {}) do
		result[key] = value
	end
	return result
end
MP.UTILS.copy_shallow = MP.UTILS.copy_table_shallow

function MP.UTILS.copy_sequence(source)
	local result = {}
	for index, value in ipairs(source or {}) do
		result[index] = value
	end
	return result
end

local RUNTIME_TRACE_LOG_FILE = "mp_runtime_trace.log"
local MAX_RUNTIME_TRACE_LOG_BYTES = 2 * 1024 * 1024

local function get_runtime_trace_config()
	if MP.EXPERIMENTAL and MP.EXPERIMENTAL.runtime_trace_logging == true then
		return true
	end

	local smods = MP.PLATFORM and MP.PLATFORM.SMODS or nil
	if smods and type(smods.get_config_value) == "function" then
		return smods.get_config_value("logging", false, MP)
	end

	return MP.config and MP.config.logging
end

local function format_runtime_trace_value(value)
	local value_type = type(value)
	if value_type == "string" or value_type == "number" or value_type == "boolean" then
		return tostring(value)
	end
	if value == nil then
		return "nil"
	end
	return "<" .. value_type .. ">"
end

local function trim_runtime_trace_log_if_needed()
	local fs = love and love.filesystem
	if not (fs and fs.getInfo and fs.remove) then
		return
	end

	local info = fs.getInfo(RUNTIME_TRACE_LOG_FILE)
	if not (info and tonumber(info.size) and tonumber(info.size) > MAX_RUNTIME_TRACE_LOG_BYTES) then
		return
	end

	local keep_bytes = math.floor(MAX_RUNTIME_TRACE_LOG_BYTES / 2)
	if fs.read and fs.write then
		local content = fs.read(RUNTIME_TRACE_LOG_FILE)
		if type(content) == "string" and #content > keep_bytes then
			local tail = content:sub(-keep_bytes)
			local nl = tail:find("\n", 1, true)
			if nl and nl < #tail then
				tail = tail:sub(nl + 1)
			end
			if fs.write(RUNTIME_TRACE_LOG_FILE, "--- Runtime trace log trimmed ---\n" .. tail) then
				return
			end
		end
	end
	fs.remove(RUNTIME_TRACE_LOG_FILE)
end

local function append_runtime_trace_log(message)
	local fs = love and love.filesystem
	if not (fs and fs.append) then
		return false
	end

	trim_runtime_trace_log_if_needed()
	return fs.append(RUNTIME_TRACE_LOG_FILE, message .. "\n") == true
end

function MP.UTILS.is_runtime_trace_enabled()
	return get_runtime_trace_config() == true
end

function MP.UTILS.trace_runtime_event(event, fields)
	if not MP.UTILS.is_runtime_trace_enabled() then
		return false
	end

	local message = "[runtime] " .. tostring(event or "event")
	if type(fields) == "table" then
		local keys = {}
		for key, _ in pairs(fields) do
			table.insert(keys, key)
		end
		table.sort(keys)

		for _, key in ipairs(keys) do
			message = message
				.. " "
				.. tostring(key)
				.. "="
				.. format_runtime_trace_value(fields[key])
		end
	end

	local emitted = append_runtime_trace_log(message)
	if type(sendTraceMessage) == "function" then
		local ok = pcall(sendTraceMessage, message, "MULTIPLAYER")
		emitted = emitted or ok == true
	end
	return emitted
end

-- Gameplay diagnostics are supplied by testing_tools. Production modules call
-- this boundary, but no logger, file, or MP.TESTING state exists without them.
function MP.UTILS.trace_gameplay(feature, event, fields)
	local testing = MP.TESTING
	if type(testing) ~= "table" or type(testing.log_gameplay) ~= "function" then
		return false
	end
	local ok, emitted = pcall(testing.log_gameplay, feature, event, fields)
	return ok and emitted ~= false
end

function MP.UTILS.trace_replay(event, fields)
	return MP.UTILS.trace_gameplay("replay", event, fields)
end

function MP.UTILS.with_phantom_sync_suppressed(callback)
	local content_runtime = MP.CONTENT and MP.CONTENT.RUNTIME or nil
	if content_runtime and content_runtime.with_phantom_sync_suppressed then
		return content_runtime.with_phantom_sync_suppressed(callback)
	end
	return callback()
end

MP.UTILS.build_traceback = (MP.BOOTSTRAP_INTERNAL and MP.BOOTSTRAP_INTERNAL.build_traceback) or function(err)
	if debug and debug.traceback then
		return debug.traceback(tostring(err), 2)
	end

	return tostring(err)
end

function MP.UTILS.pack_values(...)
	return MP.BOOTSTRAP_INTERNAL.pack_values(...)
end

function MP.UTILS.unpack_packed(values)
	return MP.BOOTSTRAP_INTERNAL.unpack_packed(values)
end

function MP.UTILS.has_required_methods(surface, methods)
	if type(surface) ~= "table" then
		return false
	end
	if not methods then
		return true
	end
	if type(methods) == "string" then
		return type(surface[methods]) == "function"
	end
	if type(methods) ~= "table" then
		return false
	end
	for _, method_name in ipairs(methods) do
		if type(surface[method_name]) ~= "function" then
			return false
		end
	end
	return true
end

function MP.UTILS.load_required_domain(domain_key, required_field, file_path, warning_message)
	local domain = MP.DOMAIN and MP.DOMAIN[domain_key] or nil
	if MP.UTILS.has_required_methods(domain, required_field) then
		return domain
	end

	local loaded = MP.PLATFORM.SMODS.load_mod_file(file_path, { required = true })
	if loaded == nil then
		return nil
	end
	if MP.UTILS.has_required_methods(loaded, required_field) then
		return loaded
	end

	domain = MP.DOMAIN and MP.DOMAIN[domain_key] or nil
	if MP.UTILS.has_required_methods(domain, required_field) then
		return domain
	end

	sendWarnMessage(warning_message, "MULTIPLAYER")
	return nil
end

function MP.UTILS.load_required_service(file_path, required_methods, warning_message, resolve)
	local service = type(resolve) == "function" and resolve() or nil
	if MP.UTILS.has_required_methods(service, required_methods) then
		return service
	end

	local loaded = MP.PLATFORM.SMODS.load_mod_file(file_path, { required = true })
	if loaded == nil then
		return nil
	end
	if MP.UTILS.has_required_methods(loaded, required_methods) then
		return loaded
	end

	service = type(resolve) == "function" and resolve() or nil
	if MP.UTILS.has_required_methods(service, required_methods) then
		return service
	end

	sendWarnMessage(warning_message, "MULTIPLAYER")
	return nil
end

local function get_localization_dictionary()
	return G.localization.misc.dictionary
end

local function resolve_team_row_location_label(row_key)
	local dictionary = get_localization_dictionary()
	local row_label = dictionary["k_mp_team_ready_row_" .. tostring(row_key or "")]
	if row_label then
		return row_label
	end

	return tostring(row_key or "") .. " Blind"
end

local function join_location_text(location, location_text, value)
	if not value or value == "" then
		return location_text
	end
	if location == "loc_selecting" then
		location_text = tostring(location_text or ""):gsub("%s*[Aa]%s+[Bb]lind%s*$", "")
	end
	if not tostring(location_text or ""):match("%s$") then
		location_text = tostring(location_text or "") .. " "
	end
	return location_text .. value
end

local LOCATION_FALLBACK_TEXT = {
	loc_ready_for_team_row = "Ready for ",
	loc_ready_to_skip_for_team_row = "ready to skip ",
}

function MP.UTILS.resolve_location_text(location_str)
	if not location_str then
		return nil, "Unknown"
	end

	local dictionary = get_localization_dictionary()
	local location = tostring(location_str)
	local value = ""

	if location == "loc_disconnected" then
		return location, "Disconnected"
	end

	local split_location, split_value = location:match("^([^-]+)%-(.*)$")
	if split_location then
		location = split_location
		value = split_value or ""
	end

	if (location == "loc_ready_for_team_row" or location == "loc_ready_to_skip_for_team_row")
		and value and value ~= "" then
		local location_text = dictionary[location] or LOCATION_FALLBACK_TEXT[location]
		return location, location_text .. resolve_team_row_location_label(value)
	end

	if location == "loc_playing" and value == "bl_mp_nemesis" then
		value = "PvP"
	else
		local loc_name = localize and localize({ type = "name_text", key = value, set = "Blind" }) or "ERROR"
		if loc_name ~= "ERROR" then
			value = loc_name
		else
			value = (G and G.P_BLINDS and G.P_BLINDS[value] and G.P_BLINDS[value].name) or value
		end
	end

	local location_text = dictionary[location]
	if location_text == nil then
		location_text = LOCATION_FALLBACK_TEXT[location] or location or "Unknown"
	end

	return location, join_location_text(location, location_text, value)
end
