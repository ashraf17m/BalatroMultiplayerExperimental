MP.FEATURE_WIRE = MP.FEATURE_WIRE or {}
local normalize_non_negative_integer = MP.PROTOCOL.normalize_non_negative_integer

local function build_feature_event(action_name, extra_fields)
	return MP.PROTOCOL.build_v2_packet_for_schema("feature", "event", action_name, extra_fields)
end

local function build_sync_state(action_name, extra_fields)
	return MP.PROTOCOL.build_v2_packet_for_schema("sync", "state", action_name, extra_fields)
end

local function build_endgame_state(action_name, extra_fields)
	return MP.PROTOCOL.build_v2_packet_for_schema("endgame", "state", action_name, extra_fields)
end

function MP.FEATURE_WIRE.build_modded_action_payload(mod_id, mod_action, params, target)
	local packet = build_feature_event("moddedAction", {
		modId = mod_id,
		modAction = mod_action,
	})
	local payload = packet.payload

	for key, value in pairs(params or {}) do
		payload[key] = value
	end

	if target ~= nil then
		payload.target = target
	end

	return packet
end

function MP.FEATURE_WIRE.build_team_card_sync_payload(card_key, action_type, card_data)
	return build_sync_state("teamCard", {
		cardKey = card_key,
		actionType = action_type,
		cardData = card_data,
	})
end

function MP.FEATURE_WIRE.build_team_hand_level_sync_payload(hand, level)
	local hand_level_sync = MP.SYNC and MP.SYNC.TEAM_HAND_LEVEL or nil
	local normalized_level = hand_level_sync
		and hand_level_sync.serialize_hand_level
		and hand_level_sync.serialize_hand_level(level)
		or (type(level) == "string" and level or nil)
	if type(hand) ~= "string" or hand == "" or type(normalized_level) ~= "string" or normalized_level == "" then
		return nil
	end

	return build_sync_state("teamHandLevel", {
		hand = hand,
		level = normalized_level,
	})
end

function MP.FEATURE_WIRE.build_send_phantom_payload(key)
	return build_feature_event("sendPhantom", {
		key = key,
	})
end

function MP.FEATURE_WIRE.build_remove_phantom_payload(key)
	return build_feature_event("removePhantom", {
		key = key,
	})
end

function MP.FEATURE_WIRE.build_asteroid_payload()
	return build_feature_event("asteroid")
end

function MP.FEATURE_WIRE.build_sold_joker_payload()
	return build_feature_event("soldJoker")
end

function MP.FEATURE_WIRE.build_lets_go_gambling_nemesis_payload()
	return build_feature_event("letsGoGamblingNemesis")
end

function MP.FEATURE_WIRE.build_eat_pizza_payload(discards)
	return build_feature_event("eatPizza", {
		whole = normalize_non_negative_integer(discards),
	})
end

function MP.FEATURE_WIRE.build_spent_last_shop_payload(amount)
	return build_feature_event("spentLastShop", {
		amount = normalize_non_negative_integer(amount),
	})
end

function MP.FEATURE_WIRE.build_magnet_payload()
	return build_feature_event("magnet")
end

function MP.FEATURE_WIRE.build_magnet_response_payload(key)
	return build_feature_event("magnetResponse", {
		key = key,
	})
end

local function build_target_snapshot_request(action_name, target_player_id, options)
	local payload = {
		targetPlayerId = target_player_id,
	}
	if options and options.fresh == true then
		payload.fresh = true
	end
	return build_endgame_state(action_name, payload)
end

function MP.FEATURE_WIRE.build_get_end_game_jokers_payload(target_player_id)
	return build_endgame_state("getEndGameJokers", {
		targetPlayerId = target_player_id,
	})
end

function MP.FEATURE_WIRE.build_get_nemesis_deck_payload(target_player_id)
	return build_endgame_state("getNemesisDeck", {
		targetPlayerId = target_player_id,
	})
end

function MP.FEATURE_WIRE.build_get_end_game_summary_payload(target_player_id, options)
	return build_target_snapshot_request("getEndGameSummary", target_player_id, options)
end

function MP.FEATURE_WIRE.build_receive_end_game_jokers_payload(keys, source_player_id, requester_player_id)
	return build_endgame_state("receiveEndGameJokers", {
		keys = keys,
		sourcePlayerId = source_player_id,
		requesterPlayerId = requester_player_id,
	})
end

function MP.FEATURE_WIRE.build_receive_nemesis_deck_payload(cards, source_player_id, requester_player_id)
	return build_endgame_state("receiveNemesisDeck", {
		cards = cards,
		sourcePlayerId = source_player_id,
		requesterPlayerId = requester_player_id,
	})
end

function MP.FEATURE_WIRE.build_receive_end_game_summary_payload(summary, source_player_id, requester_player_id)
	return build_endgame_state("receiveEndGameSummary", {
		summary = summary,
		sourcePlayerId = source_player_id,
		requesterPlayerId = requester_player_id,
	})
end

function MP.FEATURE_WIRE.build_spectator_action_stream_payload(action_data, step_index)
	return build_feature_event("spectatorActionStream", {
		actionData = tostring(action_data or ""),
		stepIndex = normalize_non_negative_integer(step_index) or 0,
	})
end

local VALID_CHECKPOINT_POSITIONS = {
	initial = "initial",
	before_action = "before_action",
	after_action = "after_action",
}

function MP.FEATURE_WIRE.build_match_replay_checkpoint_payload(snapshot_data, step_index, position)
	return build_feature_event("matchReplayCheckpoint", {
		snapshotData = tostring(snapshot_data or ""),
		stepIndex = normalize_non_negative_integer(step_index) or 0,
		position = VALID_CHECKPOINT_POSITIONS[position] or "before_action",
	})
end

function MP.FEATURE_WIRE.build_spectator_watch_target_payload(target_player_id)
	return build_feature_event("spectatorWatchTarget", {
		targetPlayerId = tostring(target_player_id or ""),
	})
end

function MP.FEATURE_WIRE.build_spectator_provide_snapshot_payload(spectator_player_id, target_player_id, snapshot_data)
	return build_feature_event("spectatorProvideSnapshot", {
		spectatorPlayerId = tostring(spectator_player_id or ""),
		targetPlayerId = tostring(target_player_id or ""),
		snapshotData = tostring(snapshot_data or ""),
	})
end

function MP.FEATURE_WIRE.build_spectator_request_snapshot_payload(target_player_id)
	return build_feature_event("spectatorRequestSnapshot", {
		targetPlayerId = tostring(target_player_id or ""),
	})
end

function MP.FEATURE_WIRE.build_spectator_set_role_payload(role)
	return build_feature_event("spectatorSetRole", {
		role = tostring(role or "player"),
	})
end

return MP.FEATURE_WIRE
