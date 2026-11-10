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

local function derived_event(id, source, state_groups, hud, effect)
	add({
		id = id, origin = "engine", effect = effect or "simulation", coverage = "derived",
		source = source, boundary = "observed_within_parent_then_settled",
		state_groups = state_groups, hud = hud or "unchanged", checkpoint = "with_parent",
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

-- Blind/round coordination and the PvP outcome. Left derived: journaling risks
-- double-applying a transition already captured by the recorded local decisions
-- (select_blind/skip_blind) and round resolution. END_PVP's playback handler also
-- applies lives that the live recording client receives separately via PLAYER_INFO.
network_event("END_PVP", "match:endPvp", "derived", "multiplayer", "handle_end_pvp / end_current_pvp_runtime", { "round_resolution", "teams", "participants", "timers", "match_outcome" }, "round_eval", "observed_within_parent_then_settled")
network_event("COOP_BLIND_START", "match:startBlind", "derived", "multiplayer", "handle_start_blind", { "phase_transitions", "round_structure", "blind_state", "teams", "timers" }, "selecting_hand", "observed_within_parent_then_settled")
network_event("END_COOP_BLIND", "match:endCoopBlind", "derived", "multiplayer", "handle_end_coop_blind", { "round_resolution", "blind_state", "teams", "match_outcome" }, "round_eval", "observed_within_parent_then_settled")
network_event("COOP_BOSS_BLIND", "match:coopBossBlind", "derived", "multiplayer", "handle_coop_boss_blind", { "blind_state", "round_structure", "rng_and_pools" }, "blind_select", "observed_within_parent_then_settled")
network_event("TEAM_SKIP_BLIND", "team:skipBlind", "derived", "multiplayer", "handle_team_skip_blind", { "round_structure", "tags_vouchers", "timers", "teams" }, "blind_select", "observed_within_parent_then_settled")

-- Cross-seat and server-authoritative state. No local decision reproduces it in
-- offline replay and each handler converges to the authoritative value, so these
-- are journaled as inputs. Recorded network events never stream to live spectators.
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

-- Effects of a recorded choice on another seat. Simulating that seat produces them.
network_event("SPEEDRUN", "match:speedrun", "derived", "simulation", "handle_speedrun / calculate_context(mp_speedrun)", { "multiplayer_effects", "consumables", "rng_and_pools" }, "unchanged", "observed_within_parent_then_settled")
network_event("ENDGAME_WIN", "endgame:win", "derived", "control", "handle_win_game", { "match_outcome", "participants", "phase_transitions" }, "game_win", "observed_within_parent_then_settled")
network_event("ENDGAME_ALONE", "endgame:alone", "derived", "control", "handle_alone_game", { "match_outcome", "participants", "phase_transitions" }, "game_over", "observed_within_parent_then_settled")
network_event("ENDGAME_LOSE", "endgame:lose", "derived", "control", "handle_lose_game", { "match_outcome", "participants", "phase_transitions" }, "game_over", "observed_within_parent_then_settled")
network_event("PHANTOM_ADD", "feature:sendPhantom", "derived", "simulation", "handle_send_phantom", { "shared_cards", "card_identity", "jokers", "multiplayer_effects" }, "unchanged", "observed_within_parent_then_settled")
network_event("PHANTOM_REMOVE", "feature:removePhantom", "derived", "simulation", "handle_remove_phantom", { "shared_cards", "card_identity", "jokers", "multiplayer_effects" }, "unchanged", "observed_within_parent_then_settled")
network_event("ASTEROID", "feature:asteroid", "derived", "simulation", "handle_asteroid / UpgradeMod.action_asteroid", { "hand_levels", "multiplayer_effects" }, "unchanged", "observed_within_parent_then_settled")
network_event("LETS_GO_GAMBLING", "feature:letsGoGamblingNemesis", "derived", "simulation", "handle_lets_go_gambling_nemesis", { "economy", "multiplayer_effects", "shared_cards" }, "unchanged", "observed_within_parent_then_settled")
network_event("EAT_PIZZA", "feature:eatPizza", "derived", "simulation", "handle_eat_pizza", { "round_resolution", "round_structure", "multiplayer_effects" }, "unchanged", "observed_within_parent_then_settled")
network_event("SOLD_JOKER", "feature:soldJoker", "derived", "multiplayer", "handle_sold_joker", { "participants", "multiplayer_effects" }, "unchanged", "observed_within_parent_then_settled")
network_event("SPENT_LAST_SHOP", "feature:spentLastShop", "derived", "multiplayer", "handle_spent_last_shop", { "participants", "economy", "multiplayer_effects" }, "shop", "observed_within_parent_then_settled")
network_event("MAGNET_REQUEST", "feature:magnet", "derived", "simulation", "handle_magnet", { "jokers", "rng_and_pools", "multiplayer_effects" }, "unchanged", "observed_within_parent_then_settled")
network_event("MAGNET_RESPONSE", "feature:magnetResponse", "derived", "simulation", "handle_magnet_response", { "jokers", "card_identity", "multiplayer_effects" }, "unchanged", "observed_within_parent_then_settled")
network_event("MODDED_ACTION", "feature:moddedAction", "adapter_required", "simulation", "handle_modded_action / MP.MOD_ACTIONS", { "mod_adapters" }, "derived", "registered_adapter_applied_then_settled")

network_event("JIMBO_APPEAR", "feature:jimboAppear", "derived", "presentation", "handle_jimbo_appear", { "multiplayer_effects" }, "unchanged", "observed_within_parent_then_settled")
network_event("JIMBO_TALK", "feature:jimboTalk", "derived", "presentation", "handle_jimbo_talk", { "multiplayer_effects" }, "unchanged", "observed_within_parent_then_settled")
network_event("JIMBO_MOVE", "feature:jimboMove", "derived", "presentation", "handle_jimbo_move", { "multiplayer_effects" }, "unchanged", "observed_within_parent_then_settled")
network_event("JIMBO_REMOVE", "feature:jimboRemove", "derived", "presentation", "handle_jimbo_remove", { "multiplayer_effects" }, "unchanged", "observed_within_parent_then_settled")
-- A player leaving is not implied by the seed. The timer pause that follows is recorded separately.
network_event("PARTICIPANT_DISCONNECTED", "lobby:enemyDisconnected", "recorded", "control", "handle_enemy_disconnected", { "participants", "teams", "timers", "match_outcome" }, "derived")
network_event("PARTICIPANT_RECONNECTED", "lobby:enemyReconnected", "recorded", "control", "handle_enemy_reconnected", { "participants", "teams", "timers" }, "derived")

-- Engine effects derived from accepted actions. They are verification boundaries,
-- not extra player inputs; recording them again would duplicate the simulation.
derived_event("HAND_SCORING_STARTED", "play_cards_from_highlighted / evaluate_play", { "phase_transitions", "scoring", "playing_cards", "card_areas" }, "scoring_hand")
derived_event("HAND_SCORE_SETTLED", "MP.ACTIONS.play_hand / scoring event chain", { "scoring", "teams", "participants", "round_resolution", "hand_levels" }, "scoring_hand")
derived_event("CARDS_DRAWN", "Game:update_draw_to_hand / SMODS.draw_cards", { "playing_cards", "card_areas", "round_resolution", "rng_and_pools" }, "drawing_hand")
derived_event("FORCED_DISCARD", "Boss/card effects calling discard_cards_from_highlighted(nil, ...)", { "playing_cards", "card_areas", "round_resolution", "rng_and_pools" }, "drawing_hand")
derived_event("ROUND_RESOLUTION_STARTED", "G.FUNCS.evaluate_round", { "phase_transitions", "round_resolution", "blind_state", "scoring", "economy" }, "round_eval")
derived_event("ROUND_WON", "Blind:defeat / evaluate_round", { "round_resolution", "blind_state", "economy", "round_structure" }, "round_eval")
derived_event("ROUND_LOST", "evaluate_round / fail_round / match life domain", { "round_resolution", "participants", "teams", "match_outcome" }, "round_eval")
derived_event("DECK_OUT_RESOLUTION", "cooperative deck-out resolution / final-hand draw", { "round_resolution", "playing_cards", "card_areas", "teams" }, "scoring_hand")
derived_event("ZERO_HAND_RESOLUTION", "evaluate_round with zero hands remaining", { "round_resolution", "blind_state", "scoring" }, "round_eval")
derived_event("LIFE_CHANGED", "PLAYER_INFO / PvP and round-loss domain transitions", { "participants", "teams", "match_outcome", "round_resolution" }, "unchanged", "multiplayer")
derived_event("TIMER_EXPIRED", "fail_timer / fail_pvp_timer followed by authoritative outcome", { "timers", "round_resolution", "match_outcome" }, "derived", "multiplayer")
derived_event("TIMER_SKIP_BONUS_APPLIED", "skip_blind / apply_skip_for_ante", { "timers", "tags_vouchers", "round_structure" }, "blind_select", "multiplayer")
derived_event("CARD_CREATED", "create_card / Card:add_to_deck", { "card_identity", "playing_cards", "jokers", "consumables", "card_areas", "rng_and_pools" }, "unchanged")
derived_event("CARD_DESTROYED", "Card:remove / Card:start_dissolve", { "card_identity", "playing_cards", "jokers", "consumables", "shared_cards", "card_areas" }, "unchanged")
derived_event("CARD_AREA_TRANSFER", "CardArea:emplace / remove_card", { "card_identity", "card_areas", "playing_cards" }, "unchanged")
derived_event("BOSS_DISABLED", "Blind:disable", { "blind_state", "playing_cards", "jokers" }, "scoring_hand")
derived_event("BOSS_DEBUFF_REFRESHED", "Blind:set_blind / Blind:debuff_card", { "blind_state", "playing_cards", "jokers" }, "scoring_hand")
derived_event("RANDOM_ROUND_SELECTION", "new_round / reset_blind / current_round random selectors", { "round_structure", "round_resolution", "rng_and_pools" }, "unchanged")
derived_event("HAND_LEVEL_CHANGED", "level_up_hand / SMODS.upgrade_poker_hands", { "hand_levels", "scoring", "rng_and_pools" }, "unchanged")
derived_event("ECONOMY_SETTLED", "ease_dollars / ease_discard / purchase and reward chains", { "economy", "round_resolution", "shop" }, "unchanged")
derived_event("TAG_ACQUIRED", "add_tag / Tag:apply_to_run", { "tags_vouchers", "round_structure" }, "blind_select")
derived_event("TAG_TRIGGERED", "Tag:yep / Tag:apply_to_run", { "tags_vouchers", "shop", "packs", "economy", "rng_and_pools" }, "derived")
derived_event("TAG_CONSUMED", "Tag:remove / Tag:remove_from_game", { "tags_vouchers" }, "unchanged")
derived_event("SHOP_ENTERED", "Game:update_shop", { "phase_transitions", "shop", "economy", "tags_vouchers" }, "shop")
derived_event("SHOP_GENERATED", "create_card_for_shop / voucher and booster generation", { "shop", "card_identity", "rng_and_pools" }, "shop")
derived_event("SHOP_EXITED", "G.FUNCS.toggle_shop", { "phase_transitions", "shop", "round_structure" }, "blind_select")
derived_event("PACK_OPENED", "Card:open / SMODS.Booster.update_pack", { "phase_transitions", "packs", "rng_and_pools" }, "pack")
derived_event("PACK_CLOSED", "end_consumeable / skip_booster", { "phase_transitions", "packs", "shop" }, "derived")
derived_event("VOUCHER_REDEEMED", "Card:redeem / voucher purchase chain", { "tags_vouchers", "shop", "economy", "card_areas" }, "shop")
derived_event("CAPACITY_CHANGED", "CardArea card-limit and hand-size updates", { "card_areas", "round_structure", "round_resolution" }, "unchanged")
derived_event("PHASE_CHANGED", "Game state dispatch and state-completion boundaries", { "phase_transitions" }, "derived", "control")

-- Snapshots are recovery/seek inputs, never substitutes for missing timeline events.
snapshot_event("STATE_CHECKPOINT", "RECORDER.capture_live_board_state / future canonical serializer", nil, "derived", nil, true)
snapshot_event("MATCH_CONTENT_SNAPSHOT", "run initialization and content manifest capture", { "run_identity", "content_definitions", "rng_and_pools", "mod_adapters" }, "run_start")
snapshot_event("TEAM_ASSIGNMENT_CHANGED", "handle_lobby_player_team", { "participants", "teams" }, "derived", "lobby:playerTeam")
snapshot_event("NEMESIS_ASSIGNMENTS_CHANGED", "handle_lobby_nemesis_assignments", { "participants", "teams", "multiplayer_effects" }, "derived", "lobby:nemesisAssignments")
snapshot_event("LOBBY_OPTIONS_CHANGED", "handle_lobby_options (including mid-match updates)", { "run_identity", "teams", "timers", "economy" }, "derived", "lobby:options")
snapshot_event("LOBBY_TYPE_CHANGED", "handle_lobby_type_changed", { "participants", "teams", "run_identity" }, "derived", "lobby:typeChanged")

-- Explicit non-gameplay exclusions. Their reasons are audited just like routes.
local function exclude_route(route, reason)
	add({
		id = "EXCLUDED_" .. string.upper(string.gsub(route, "[^%w]+", "_")),
		origin = "transport", effect = "control", coverage = "excluded",
		route = route, source = "network route audit", reason = reason,
	})
end

local function exclude_routes(routes, reason)
	for _, route in ipairs(routes) do exclude_route(route, reason) end
end

exclude_routes({ "system:connected", "system:requestVersion", "system:error" }, "Connection/version handshake; no simulation mutation.")
exclude_routes({
	"lobby:joined", "lobby:rejoined", "lobby:snapshot", "lobby:list",
	"lobby:joinRequest", "lobby:joinPending", "lobby:joinRejected", "lobby:joinRequestClosed",
	"lobby:playerJoined", "lobby:playerUpdated", "lobby:playerLeft", "lobby:kicked",
}, "Lobby/session membership and discovery control; match-relevant state has a separate registered event or snapshot.")
exclude_routes({
	"endgame:getEndGameJokers", "endgame:receiveEndGameJokers",
	"endgame:getNemesisDeck", "endgame:receiveNemesisDeck",
	"endgame:getEndGameSummary", "endgame:receiveEndGameSummary",
}, "Post-match query/response data for end screens; it does not advance the recorded simulation.")
exclude_routes({
	"endgame:spectatorEnd", "feature:spectatorActionStream", "feature:spectatorHistory",
	"feature:spectatorRequestSnapshot", "feature:spectatorReceiveSnapshot",
	"feature:spectatorWatchTarget", "feature:spectatorProvideSnapshot",
	"feature:spectatorSetRole", "feature:matchReplayCheckpoint",
}, "Replay/spectator transport or viewer control; not a new gameplay event in the source match.")
exclude_routes({ "coopSave:vote", "coopSave:start" }, "Co-op save restoration starts from an exact saved snapshot rather than replaying lobby votes.")
exclude_routes({ "local:disconnected", "local:reconnecting", "local:error", "local:keepAlive", "local:keepAliveAck" }, "Local transport lifecycle; connection health is not a Balatro action.")

local function exclude_engine(id, reason)
	add({
		id = id, origin = "engine", effect = "presentation", coverage = "excluded",
		source = "Balatro presentation loop", reason = reason,
	})
end
exclude_engine("EXCLUDED_POINTER_HOVER", "Hover and focus are viewer-local presentation with no gameplay effect.")
exclude_engine("EXCLUDED_CARD_TILT", "Ordinary tilt, easing and idle motion are regenerated by the viewer.")
exclude_engine("EXCLUDED_FRAME_UPDATES", "Per-frame rendering is not recorded; only accepted actions and stable outcomes enter the journal.")

MP.REPLAY_CONTRACT.EVENTS = events
return events
