MP.REPLAY_CONTRACT = MP.REPLAY_CONTRACT or {}
local contract = MP.REPLAY_CONTRACT

contract.FORMAT = { id = "mpe.action_replay", version = 2 }

function contract.reindex()
	local by_id = {}
	for _, entry in ipairs(contract.EVENTS or {}) do
		if type(entry) == "table" and type(entry.id) == "string" then
			by_id[entry.id] = entry
		end
	end
	contract.EVENT_BY_ID = by_id
	return by_id
end

function contract.get_event(id)
	return contract.EVENT_BY_ID and contract.EVENT_BY_ID[id] or nil
end

contract.reindex()
return contract
