local function encode_v2_packet(packet)
	local family, action_or_err, schema_id = MP.PROTOCOL.validate_v2_header(packet)
	if not family then
		return nil, action_or_err
	end

	return {
		version = MP.PROTOCOL.VERSION,
		family = family,
		action = action_or_err,
		schemaId = schema_id,
		payload = type(packet.payload) == "table" and packet.payload or {},
	}
end

function MP.PROTOCOL.build_v2_packet_for_schema(family, schema_action, action, payload)
	return encode_v2_packet({
		version = MP.PROTOCOL.VERSION,
		family = family,
		action = action,
		schemaId = MP.PROTOCOL.get_schema_id and MP.PROTOCOL.get_schema_id(family, schema_action) or nil,
		payload = payload,
	})
end
