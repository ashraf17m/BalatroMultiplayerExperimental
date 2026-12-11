MP.REPLAY_CONTRACT = MP.REPLAY_CONTRACT or {}

local events = {}

local function add(entry)
	entry.payload_schema = entry.payload_schema or ("mp.replay." .. entry.id .. ".v1")
	entry.checkpoint = entry.checkpoint or "stable_boundary"
	events[#events + 1] = entry
end

local function local_decision(id, source, state_groups, hud)
	add({
		id = id, origin = "local", effect = "simulation", coverage = "recorded",
		source = source, boundary = "decision_accepted_then_settled",
		state_groups = state_groups, hud = hud or "unchanged",
	})
end

local function network_event(id, route, coverage, effect, source, state_groups, hud, boundary)
	add({
		id = id, origin = "network", effect = effect, coverage = coverage, route = route,
		source = source, boundary = boundary or "network_applied_then_settled",
		state_groups = state_groups, hud = hud or "unchanged",
	})
end

local function snapshot_event(id, source, state_groups, hud, route, all_state)
	add({
		id = id, origin = route and "network" or "snapshot", effect = "control",
		coverage = "snapshot_only", route = route, source = source,
		boundary = "stable_snapshot_restore", state_groups = state_groups,
		all_state = all_state, hud = hud or "derived", checkpoint = "self",
	})
end

-- Accepted local decisions currently captured by spectator_record_hooks.lua.
add({
	id = "START_RUN", origin = "local", effect = "simulation", coverage = "recorded",
	source = "Game:start_run / RECORDER.record_start_run", boundary = "run_initialized_then_settled",
	state_groups = { "run_identity", "content_definitions", "rng_and_pools", "round_structure", "card_identity", "playing_cards", "hand_levels" },
	hud = "run_start", checkpoint = "initial",
})
local_decision("PLAY_HAND", "G.FUNCS.play_cards_from_highlighted", { "playing_cards", "card_areas", "scoring", "round_resolution", "rng_and_pools" }, "scoring_hand")
local_decision("DISCARD", "G.FUNCS.discard_cards_from_highlighted (player input only)", { "playing_cards", "card_areas", "round_resolution", "rng_and_pools" }, "drawing_hand")
local_decision("SELECT_BLIND", "G.FUNCS.select_blind", { "phase_transitions", "round_structure", "blind_state", "teams" }, "selecting_hand")
local_decision("SKIP_BLIND", "G.FUNCS.skip_blind", { "round_structure", "tags_vouchers", "timers", "economy" }, "blind_select")
local_decision("BUY_CARD", "G.FUNCS.buy_from_shop", { "shop", "jokers", "consumables", "playing_cards", "economy", "card_identity" }, "shop")
local_decision("BUY_AND_USE", "G.FUNCS.buy_from_shop (buy_and_use)", { "shop", "consumables", "playing_cards", "jokers", "hand_levels", "economy", "rng_and_pools" }, "using_consumable")
local_decision("BUY_BOOSTER", "G.FUNCS.use_card / buy_from_shop (shop_booster)", { "shop", "packs", "phase_transitions", "economy", "rng_and_pools" }, "pack")
local_decision("SELECT_PACK_CARD", "G.FUNCS.use_card (pack_cards)", { "packs", "playing_cards", "jokers", "consumables", "hand_levels", "rng_and_pools" }, "using_consumable")
local_decision("SKIP_PACK", "G.FUNCS.skip_booster", { "packs", "phase_transitions" }, "derived")
local_decision("REROLL_SHOP", "G.FUNCS.reroll_shop", { "shop", "economy", "rng_and_pools" }, "shop")
local_decision("TOGGLE_SHOP", "G.FUNCS.toggle_shop", { "phase_transitions", "shop", "round_structure" }, "blind_select")
local_decision("CASH_OUT", "G.FUNCS.cash_out", { "phase_transitions", "round_resolution", "economy", "shop", "tags_vouchers", "rng_and_pools" }, "shop")
local_decision("USE_CARD", "G.FUNCS.use_card", { "consumables", "playing_cards", "jokers", "card_areas", "hand_levels", "economy", "rng_and_pools" }, "using_consumable")
local_decision("SELL_CARD", "Card:sell_card", { "jokers", "consumables", "economy", "multiplayer_effects" }, "unchanged")
local_decision("REORDER_CARDS", "CardArea:align_cards / Node:stop_drag", { "card_areas", "playing_cards", "jokers", "consumables" }, "unchanged")
local_decision("REROLL_BOSS", "G.FUNCS.reroll_boss", { "blind_state", "round_structure", "economy", "rng_and_pools" }, "blind_select")
local_decision("SORT_HAND", "G.FUNCS.sort_hand_suit / sort_hand_value", { "playing_cards", "card_areas" }, "unchanged")

-- Location is a HUD label. The phase already comes from the choice that caused it.
add({
	id = "SET_LOCATION", origin = "local", effect = "presentation", coverage = "derived",
	source = "MP.ACTIONS.set_location / run_runtime and blind_choice transitions",
	boundary = "observed_within_parent_then_settled", state_groups = { "phase_transitions", "participants" }, hud = "derived",
	checkpoint = "with_parent",
})

-- Blind/round coordination and the PvP outcome. Left derived for the journal:
-- offline replay re-derives them from the recorded local decisions and round
-- resolution. Live spectators still receive them as unnumbered shared events
-- (see STREAMABLE_DERIVED_OUTCOMES in action_recorder.lua) so the watched seat's
-- round results apply in real time. Lives are never inferred: they arrive via
-- the recorded ENEMY_INFO / PLAYER_INFO state events.
network_event("END_PVP", "match:endPvp", "recorded", "multiplayer", "handle_end_pvp / end_current_pvp_runtime", { "round_resolution", "teams", "participants", "timers", "match_outcome" }, "round_eval", "observed_within_parent_then_settled")
network_event("COOP_BLIND_START", "match:startBlind", "recorded", "multiplayer", "handle_start_blind", { "phase_transitions", "round_structure", "blind_state", "teams", "timers" }, "selecting_hand", "observed_within_parent_then_settled")
network_event("END_COOP_BLIND", "match:endCoopBlind", "recorded", "multiplayer", "handle_end_coop_blind", { "round_resolution", "blind_state", "teams", "match_outcome" }, "round_eval", "observed_within_parent_then_settled")
network_event("COOP_BOSS_BLIND", "match:coopBossBlind", "recorded", "multiplayer", "handle_coop_boss_blind", { "blind_state", "round_structure", "rng_and_pools" }, "blind_select", "observed_within_parent_then_settled")
network_event("TEAM_SKIP_BLIND", "team:skipBlind", "recorded", "multiplayer", "handle_team_skip_blind", { "round_structure", "tags_vouchers", "timers", "teams" }, "blind_select", "observed_within_parent_then_settled")

-- Cross-seat and server-authoritative state. No local decision reproduces it in
-- offline replay and each handler converges to the authoritative value, so these
-- are journaled as inputs AND streamed to live spectators: spectating means
-- receiving the watched seat's complete input stream, other seats included.
network_event("ENEMY_INFO", "match:enemyInfo", "recorded", "multiplayer", "handle_enemy_info / STATE_APPLY.enemy_info", { "participants", "teams", "scoring" }, "derived")
network_event("PLAYER_INFO", "match:playerInfo", "recorded", "multiplayer", "handle_player_info / STATE_APPLY.player_info", { "participants", "teams", "round_resolution", "match_outcome" }, "unchanged")
network_event("MONEY_UPDATE", "team:moneyUpdate", "recorded", "multiplayer", "handle_money_update / STATE_APPLY.money_update", { "economy", "teams", "participants" }, "unchanged")
network_event("ENEMY_LOCATION", "match:enemyLocation", "recorded", "presentation", "handle_enemy_location / STATE_APPLY.enemy_location", { "participants", "phase_transitions" }, "derived")
network_event("TEAM_CARD_SYNC", "sync:teamCard", "recorded", "multiplayer", "handle_team_card_sync", { "card_identity", "playing_cards", "jokers", "consumables", "shared_cards", "card_areas" }, "unchanged")
network_event("TEAM_HAND_LEVEL_SYNC", "sync:teamHandLevel", "recorded", "multiplayer", "handle_team_hand_level_sync", { "hand_levels", "teams" }, "unchanged")
-- The clock is not produced by the seed. Start and pause are inputs; expiry follows the recorded deadline.
network_event("START_ANTE_TIMER", "match:startAnteTimer", "recorded", "multiplayer", "handle_start_ante_timer", { "timers", "round_structure" }, "unchanged", "logical_timer_state_applied")
network_event("PAUSE_ANTE_TIMER", "match:pauseAnteTimer", "recorded", "multiplayer", "handle_pause_ante_timer", { "timers", "round_structure" }, "unchanged", "logical_timer_state_applied")

-- Match initialization is represented by START_RUN plus its exact initial snapshot.
network_event("MATCH_START", "match:startGame", "derived", "control", "handle_start_game / start_match_runtime", { "run_identity", "content_definitions", "teams", "participants" }, "run_start", "initial_snapshot_then_run_initialized")

-- Cross-seat effects delivered over the network that cannot be derived from local
-- inputs alone during single-seat offline replay.
network_event("SPEEDRUN", "match:speedrun", "recorded", "simulation", "handle_speedrun / calculate_context(mp_speedrun)", { "multiplayer_effects", "consumables", "rng_and_pools" }, "unchanged", "network_applied_then_settled")
network_event("ENDGAME_WIN", "endgame:win", "derived", "control", "handle_win_game", { "match_outcome", "participants", "phase_transitions" }, "game_win", "observed_within_parent_then_settled")
network_event("ENDGAME_ALONE", "endgame:alone", "derived", "control", "handle_alone_game", { "match_outcome", "participants", "phase_transitions" }, "game_over", "observed_within_parent_then_settled")
network_event("ENDGAME_LOSE", "endgame:lose", "derived", "control", "handle_lose_game", { "match_outcome", "participants", "phase_transitions" }, "game_over", "observed_within_parent_then_settled")
network_event("PHANTOM_ADD", "feature:sendPhantom", "recorded", "simulation", "handle_send_phantom", { "shared_cards", "card_identity", "jokers", "multiplayer_effects" }, "unchanged", "network_applied_then_settled")
network_event("PHANTOM_REMOVE", "feature:removePhantom", "recorded", "simulation", "handle_remove_phantom", { "shared_cards", "card_identity", "jokers", "multiplayer_effects" }, "unchanged", "network_applied_then_settled")
network_event("ASTEROID", "feature:asteroid", "recorded", "simulation", "handle_asteroid / UpgradeMod.action_asteroid", { "hand_levels", "multiplayer_effects" }, "unchanged", "network_applied_then_settled")
network_event("LETS_GO_GAMBLING", "feature:letsGoGamblingNemesis", "recorded", "simulation", "handle_lets_go_gambling_nemesis", { "economy", "multiplayer_effects", "shared_cards" }, "unchanged", "network_applied_then_settled")
network_event("EAT_PIZZA", "feature:eatPizza", "recorded", "simulation", "handle_eat_pizza", { "round_resolution", "round_structure", "multiplayer_effects" }, "unchanged", "network_applied_then_settled")
network_event("SOLD_JOKER", "feature:soldJoker", "recorded", "multiplayer", "handle_sold_joker", { "participants", "multiplayer_effects" }, "unchanged", "network_applied_then_settled")
network_event("SPENT_LAST_SHOP", "feature:spentLastShop", "recorded", "multiplayer", "handle_spent_last_shop", { "participants", "economy", "multiplayer_effects" }, "shop", "network_applied_then_settled")
network_event("MAGNET_REQUEST", "feature:magnet", "recorded", "simulation", "handle_magnet", { "jokers", "rng_and_pools", "multiplayer_effects" }, "unchanged", "network_applied_then_settled")
network_event("MAGNET_RESPONSE", "feature:magnetResponse", "recorded", "simulation", "handle_magnet_response", { "jokers", "card_identity", "multiplayer_effects" }, "unchanged", "network_applied_then_settled")
network_event("MODDED_ACTION", "feature:moddedAction", "adapter_required", "simulation", "handle_modded_action / MP.MOD_ACTIONS", { "mod_adapters" }, "derived", "registered_adapter_applied_then_settled")

network_event("JIMBO_APPEAR", "feature:jimboAppear", "derived", "presentation", "handle_jimbo_appear", { "multiplayer_effects" }, "unchanged", "observed_within_parent_then_settled")
network_event("JIMBO_TALK", "feature:jimboTalk", "derived", "presentation", "handle_jimbo_talk", { "multiplayer_effects" }, "unchanged", "observed_within_parent_then_settled")
network_event("JIMBO_MOVE", "feature:jimboMove", "derived", "presentation", "handle_jimbo_move", { "multiplayer_effects" }, "unchanged", "observed_within_parent_then_settled")
network_event("JIMBO_REMOVE", "feature:jimboRemove", "derived", "presentation", "handle_jimbo_remove", { "multiplayer_effects" }, "unchanged", "observed_within_parent_then_settled")
-- A player leaving is not implied by the seed. The timer pause that follows is recorded separately.
network_event("PARTICIPANT_DISCONNECTED", "lobby:enemyDisconnected", "recorded", "control", "handle_enemy_disconnected", { "participants", "teams", "timers", "match_outcome" }, "derived")
network_event("PARTICIPANT_RECONNECTED", "lobby:enemyReconnected", "recorded", "control", "handle_enemy_reconnected", { "participants", "teams", "timers" }, "derived")

-- Snapshots are recovery/seek inputs, never substitutes for missing timeline events.
snapshot_event("STATE_CHECKPOINT", "MP.CANONICAL_STATE", nil, "derived", nil, true)
snapshot_event("MATCH_CONTENT_SNAPSHOT", "run initialization and content manifest capture", { "run_identity", "content_definitions", "rng_and_pools", "mod_adapters" }, "run_start")
snapshot_event("TEAM_ASSIGNMENT_CHANGED", "handle_lobby_player_team", { "participants", "teams" }, "derived", "lobby:playerTeam")
network_event("NEMESIS_ASSIGNMENTS_CHANGED", "lobby:nemesisAssignments", "recorded", "multiplayer", "handle_lobby_nemesis_assignments", { "participants", "teams", "multiplayer_effects" }, "derived")
snapshot_event("LOBBY_OPTIONS_CHANGED", "handle_lobby_options (including mid-match updates)", { "run_identity", "teams", "timers", "economy" }, "derived", "lobby:options")
snapshot_event("LOBBY_TYPE_CHANGED", "handle_lobby_type_changed", { "participants", "teams", "run_identity" }, "derived", "lobby:typeChanged")

-- Per-event readiness class, consumed by the executor's readiness module
-- (replay_contract/readiness.lua) instead of hardcoded exception lists:
--   presentation     -> never gated (HUD-only projection, applies on arrival)
--   idle_hand        -> may apply while a server-resolved blind idles in HAND_PLAYED
--   phase_transition -> the recorded transition OUT of HAND_PLAYED idle
--   stable (default) -> requires a stable engine boundary; blocked during HAND_PLAYED
--                       idle unless a phase_transition is at the queue head
local READINESS_CLASSES = {
	ENEMY_INFO = "presentation",
	ENEMY_LOCATION = "presentation",
	SOLD_JOKER = "presentation",
	SPENT_LAST_SHOP = "presentation",
	PLAYER_INFO = "idle_hand",
	MONEY_UPDATE = "idle_hand",
	TEAM_CARD_SYNC = "idle_hand",
	TEAM_HAND_LEVEL_SYNC = "idle_hand",
	START_ANTE_TIMER = "idle_hand",
	PAUSE_ANTE_TIMER = "idle_hand",
	PHANTOM_ADD = "idle_hand",
	PHANTOM_REMOVE = "idle_hand",
	ASTEROID = "idle_hand",
	LETS_GO_GAMBLING = "idle_hand",
	EAT_PIZZA = "idle_hand",
	SPEEDRUN = "idle_hand",
	MAGNET_REQUEST = "idle_hand",
	MAGNET_RESPONSE = "idle_hand",
	END_PVP = "phase_transition",
	CASH_OUT = "phase_transition",
	END_COOP_BLIND = "phase_transition",
}
for _, entry in ipairs(events) do
	entry.readiness = READINESS_CLASSES[entry.id] or "stable"
end

MP.REPLAY_CONTRACT.EVENTS = events
return events
