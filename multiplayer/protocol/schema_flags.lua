local SCHEMA_IDS = {
	system = {
		hello = "system.hello.v2",
		hello_ack = "system.helloAck.v2",
	},
	lobby = {
		intent = "lobby.intent.v2",
		snapshot = "lobby.snapshot.v2",
	},
	match = {
		intent = "match.intent.v2",
		state = "match.state.v2",
	},
	team = {
		state = "team.state.v2",
	},
	sync = {
		state = "sync.state.v2",
	},
	endgame = {
		state = "endgame.state.v2",
	},
	feature = {
		event = "feature.event.v2",
	},
	coopSave = {
		intent = "coopSave.intent.v2",
		state = "coopSave.state.v2",
	},
}

function MP.PROTOCOL.get_schema_id(family, action)
	local family_schemas = SCHEMA_IDS[tostring(family or "")]
	return family_schemas and family_schemas[tostring(action or "")] or nil
end
