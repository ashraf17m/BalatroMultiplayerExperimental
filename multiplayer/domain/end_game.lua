MP.DOMAIN = MP.DOMAIN or {}
MP.DOMAIN.END_GAME = MP.DOMAIN.END_GAME or {}

local END_GAME_DOMAIN = MP.DOMAIN.END_GAME

function END_GAME_DOMAIN.build_view_state()
	return {
		players = nil,
		self_player = nil,
		standings_participants = nil,
		target_id = nil,
		target_index = 1,
	}
end

function END_GAME_DOMAIN.ensure_view_state()
	END_GAME_DOMAIN.view_state = END_GAME_DOMAIN.view_state or END_GAME_DOMAIN.build_view_state()
	return END_GAME_DOMAIN.view_state
end

function END_GAME_DOMAIN.reset_view_state()
	END_GAME_DOMAIN.view_state = END_GAME_DOMAIN.build_view_state()
	return END_GAME_DOMAIN.view_state
end

local function copy_player_snapshot(player)
	return {
		id = player.id,
		username = player.username,
		blind_col = player.blind_col,
		team = player.team,
		is_owner = player.is_owner,
		is_in_match = player.is_in_match,
		config = player.config,
	}
end

local function copy_standings_player_snapshot(player)
	return {
		id = player.id,
		username = player.username,
		blind_col = player.blind_col,
		team = player.team,
		is_self = player.is_self,
		lives = player.lives,
		hands = player.hands,
		score_text = player.score_target_text or player.score_text,
		config = player.config,
	}
end

local function is_spectator_participant(player)
	return type(player) == "table" and (
		player.is_spectator == true
		or player.role == "spectator"
		or (MP and MP.is_spectator_player and MP.is_spectator_player(player) == true)
	)
end

local function build_standings_participant_snapshot(players)
	local snapshot = {}

	for _, player in ipairs(players or {}) do
		if not is_spectator_participant(player) then
			snapshot[#snapshot + 1] = copy_standings_player_snapshot(player)
		end
	end

	return snapshot
end

local function build_viewable_player_snapshot(players, self_player_id)
	local snapshot = {}
	local self_snapshot = nil

	for _, player in ipairs(players or {}) do
		if not is_spectator_participant(player) then
			if player.id == self_player_id then
				self_snapshot = copy_player_snapshot(player)
			else
				snapshot[#snapshot + 1] = copy_player_snapshot(player)
			end
		end
	end

	return snapshot, self_snapshot
end

function END_GAME_DOMAIN.get_standings_participants()
	local state = END_GAME_DOMAIN.ensure_view_state()
	return state.standings_participants or {}
end

function END_GAME_DOMAIN.get_viewable_players(lobby_players, self_player_id)
	local state = END_GAME_DOMAIN.ensure_view_state()
	if state.players then
		return state.players
	end

	local snapshot = build_viewable_player_snapshot(lobby_players, self_player_id)
	return snapshot
end

function END_GAME_DOMAIN.get_self_player(lobby_players, self_player_id)
	local state = END_GAME_DOMAIN.ensure_view_state()
	if state.self_player then
		return state.self_player
	end

	local _, self_snapshot = build_viewable_player_snapshot(lobby_players, self_player_id)
	return self_snapshot
end

local function resolve_preferred_target(snapshot, self_snapshot, preferred_target_id)
	if preferred_target_id ~= nil then
		for index, player in ipairs(snapshot) do
			if player.id == preferred_target_id then
				return index, player.id
			end
		end
		if self_snapshot and self_snapshot.id == preferred_target_id then
			return 1, self_snapshot.id
		end
	end
	return 1, snapshot[1] and snapshot[1].id or (self_snapshot and self_snapshot.id or nil)
end

function END_GAME_DOMAIN.capture_view_players(lobby_players, self_player_id, standings_players, preferred_target_id)
	local state = END_GAME_DOMAIN.ensure_view_state()
	local standings_participants = build_standings_participant_snapshot(standings_players)
	local snapshot, self_snapshot = build_viewable_player_snapshot(lobby_players, self_player_id)
	local target_index, target_id = resolve_preferred_target(snapshot, self_snapshot, preferred_target_id)

	state.standings_participants = standings_participants
	state.players = snapshot
	state.self_player = self_snapshot
	state.target_index = target_index
	state.target_id = target_id

	return snapshot
end

function END_GAME_DOMAIN.hydrate_view_state(options)
	options = type(options) == "table" and options or {}
	local state = END_GAME_DOMAIN.ensure_view_state()
	local snapshot, self_snapshot = build_viewable_player_snapshot(options.players, options.self_player_id)
	if not self_snapshot and type(options.self_player) == "table" and not is_spectator_participant(options.self_player) then
		self_snapshot = copy_player_snapshot(options.self_player)
	end
	local standings_participants = build_standings_participant_snapshot(options.standings_participants)
	local target_index, target_id = resolve_preferred_target(snapshot, self_snapshot, options.preferred_target_id)

	state.standings_participants = standings_participants
	state.players = snapshot
	state.self_player = self_snapshot
	state.target_index = target_index
	state.target_id = target_id

	return snapshot
end

function END_GAME_DOMAIN.resolve_view_target(lobby_players, self_player_id)
	local state = END_GAME_DOMAIN.ensure_view_state()
	local players = END_GAME_DOMAIN.get_viewable_players(lobby_players, self_player_id)
	local self_player = END_GAME_DOMAIN.get_self_player(lobby_players, self_player_id)

	if #players == 0 then
		state.target_index = 1
		state.target_id = self_player and self_player.id or nil
		return players, self_player, nil
	end

	local target_index = nil
	if state.target_id then
		for i, player in ipairs(players) do
			if player.id == state.target_id then
				target_index = i
				break
			end
		end
	end

	if not target_index and self_player and state.target_id == self_player.id then
		target_index = math.min(math.max(state.target_index or 1, 1), #players)
		state.target_index = target_index
		return players, self_player, target_index
	end

	if not target_index then
		target_index = state.target_index or 1
		target_index = math.min(math.max(target_index, 1), #players)
	end

	local target = players[target_index]
	state.target_index = target_index
	state.target_id = target and target.id or nil

	return players, target, target_index
end

function END_GAME_DOMAIN.select_view_target(target, lobby_players, self_player_id)
	local state = END_GAME_DOMAIN.ensure_view_state()
	state.target_id = target and target.id or nil

	if state.target_id == nil then
		state.target_index = 1
		return nil
	end

	local players = END_GAME_DOMAIN.get_viewable_players(lobby_players, self_player_id)
	for i, player in ipairs(players) do
		if player.id == state.target_id then
			state.target_index = i
			return player
		end
	end

	return target
end

return END_GAME_DOMAIN
