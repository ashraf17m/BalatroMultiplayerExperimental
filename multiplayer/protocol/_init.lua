MP.PROTOCOL = MP.PROTOCOL or {}

function MP.PROTOCOL.build_route_key(family, action, schema_id)
	return string.format("%s:%s:%s", tostring(family or ""), tostring(action or ""), tostring(schema_id or ""))
end

function MP.PROTOCOL.build_route_key_from_message(message)
	message = message or {}
	return MP.PROTOCOL.build_route_key(message.family, message.action, message.schema_id or message.schemaId)
end

function MP.PROTOCOL.validate_v2_header(packet)
	if type(packet) ~= "table" then
		return nil, "Protocol v2 packet must be a table."
	end
	if not MP.PROTOCOL.is_supported_version(packet.version) then
		return nil, "Unsupported protocol version."
	end

	local family = tostring(packet.family or "")
	if not MP.PROTOCOL.is_known_family(family) then
		return nil, "Unknown protocol family."
	end

	local action = tostring(packet.action or "")
	if action == "" then
		return nil, "Protocol action is required."
	end

	local schema_id = tostring(packet.schemaId or packet.schema_id or "")
	if schema_id == "" then
		return nil, "Protocol schema id is required."
	end

	return family, action, schema_id
end

function MP.PROTOCOL.try_finite_number(value)
	local numeric_value = tonumber(value) or tonumber(tostring(value))
	return MP.UTILS.is_finite_number(numeric_value) and numeric_value or nil
end

function MP.PROTOCOL.to_finite_number(value, fallback)
	local numeric_value = MP.PROTOCOL.try_finite_number(value)
	if numeric_value == nil then
		return fallback or 0
	end
	return numeric_value
end

function MP.PROTOCOL.try_trunc_number(value)
	local numeric_value = MP.PROTOCOL.try_finite_number(value)
	if numeric_value == nil then
		return nil
	end
	if numeric_value < 0 then
		return math.ceil(numeric_value)
	end
	return math.floor(numeric_value)
end

function MP.PROTOCOL.trunc_number(value)
	return MP.PROTOCOL.try_trunc_number(value) or 0
end

function MP.PROTOCOL.normalize_non_negative_integer(value)
	return math.max(0, math.floor(MP.PROTOCOL.to_finite_number(value, 0)))
end
