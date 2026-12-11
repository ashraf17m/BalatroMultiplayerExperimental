local function normalize_protocol_payload(payload)
	if type(payload) == "table" then
		return payload
	end

	return {}
end

function MP.PROTOCOL.decode_v2_packet(packet)
	local family, action_or_err, schema_id = MP.PROTOCOL.validate_v2_header(packet)
	if not family then
		return nil, action_or_err
	end
	local action = action_or_err

	local payload = normalize_protocol_payload(packet.payload)
	if packet.playerId ~= nil and payload.playerId == nil then
		payload.playerId = packet.playerId
	end

	return {
		version = MP.PROTOCOL.VERSION,
		family = family,
		action = action,
		schema_id = schema_id,
		payload = payload,
		playerId = payload.playerId or packet.playerId,
	}
end
