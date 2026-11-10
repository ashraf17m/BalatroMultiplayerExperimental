MP.REPLAY_CONTRACT = MP.REPLAY_CONTRACT or {}

-- This is the complete mutable-state ownership ledger, not a claim that the
-- current partial board serializer already captures every listed field.
local groups = {}

local function group(id, fields, invariant, current, adapter)
	groups[#groups + 1] = {
		id = id, fields = fields, invariant = invariant,
		current = current or "partial", adapter = adapter or ("mp.state." .. id .. ".v1"),
		checkpoint = "required_at_initial_and_stable_boundaries",
	}
end

group("run_identity", {
	"seed", "stake", "deck", "sleeve", "challenge", "cocktail", "ruleset", "gamemode",
	"mutators", "starting_params", "unlock_state", "selected_profile_content", "content_digest",
}, "Run identity and enabled content must match before the first decision.", "partial")
group("content_definitions", {
	"mod_and_smods_versions", "center_definitions", "blind_definitions", "deck_definitions",
	"ruleset_layers", "custom_object_config", "content_manifest_hash",
}, "Definition hashes and behavior versions are identical; names alone are insufficient.", "missing")
group("rng_and_pools", {
	"all_pseudorandom_streams", "seed_hashes", "RNG_request_context", "pool_flags", "banned_keys",
	"used_jokers", "locked_centers", "card_rates", "edition_rate", "probability_normal", "shop_roll_state",
}, "Every random draw consumes the same stream in the same context and order.", "partial")
group("phase_transitions", {
	"G.STATE", "G.STATE_COMPLETE", "G.STAGE", "PACK_INTERRUPT", "TAROT_INTERRUPT",
	"controller_locks", "stable_event_queue_boundary", "pending_transition", "logical_clock",
}, "A new event starts only at its declared phase and a stable engine boundary.", "partial")
group("round_structure", {
	"ante", "blind_ante", "ante_display", "round", "blind_on_deck", "blind_choices",
	"pvp_blind_choices", "blind_states", "blind_tags", "base_hands", "base_discards",
	"ready_and_skip_state", "furthest_blind", "ante_scaling", "skip_count",
}, "Blind choices, round counters and ready/skip transitions agree for every seat.", "partial")
group("blind_state", {
	"key", "name", "chips", "chip_text", "multiplayer_target", "dollars", "boss", "disabled",
	"debuff", "debuff_text", "blind_set", "boss_effect_state", "per_blind_saved_abilities",
}, "The active blind, its real target and all mutable boss state are exact.", "partial")
group("round_resolution", {
	"chips", "hands_left", "discards_left", "hands_played", "discards_used", "hands_sub",
	"discards_sub", "round_failed", "round_loss_processed", "round_ended", "end_pvp",
	"end_coop_blind", "comeback_bonus", "comeback_eval_pending", "deck_out_latches", "eval_context",
}, "Win/loss follows settled simulation and recorded external outcomes, never HUD text.", "partial")
group("card_identity", {
	"stable_card_id", "mp_card_id", "sort_id", "engine_ID", "playing_card_index", "area_membership",
}, "Every card keeps one stable identity across creation, movement, reorder and destruction.", "partial")
group("playing_cards", {
	"ordered_deck_hand_discard_and_play_areas", "complete_Card_save", "rank", "suit", "base_id",
	"nominal", "enhancement", "edition", "seal", "debuff", "dynamic_ability", "stickers",
	"temporary_modifiers", "facing", "highlighted_identity_set",
}, "Complete saved card state and ordered area membership round-trip losslessly.", "partial")
group("jokers", {
	"ordered_jokers", "complete_Card_save", "center_key", "full_ability_and_extra", "edition",
	"eternal", "perishable", "rental", "pinned", "stickers", "costs", "added_to_deck_state",
}, "No dynamic joker counter, sticker or trigger-relevant order is discarded.", "partial")
group("consumables", {
	"ordered_consumables", "complete_Card_save", "center_key", "full_ability_and_extra", "edition",
	"stickers", "costs", "consumeable_buffer", "last_tarot_planet", "use_and_target_state",
}, "Consumables and all delayed-use/targeting state survive a snapshot exactly.", "partial")
group("shared_cards", {
	"ordered_MP_shared_cards", "phantom_owner", "phantom_key", "complete_Card_save", "edition",
	"shared_area_membership", "remote_phantom_registry",
}, "Phantom and shared cards have explicit owners and are neither omitted nor duplicated.", "partial")
group("card_areas", {
	"all_area_order", "highlighted_identities", "card_limits", "base_and_modifier_slots", "old_slots",
	"temporary_hand_size", "consumeable_buffer", "creation_and_destruction_buffers", "sort_state",
}, "Area capacities, buffers and trigger-relevant order agree at settled boundaries.", "partial")
group("scoring", {
	"local_score", "score_text", "score_display", "current_hand_chips", "current_hand_mult",
	"current_hand_name_and_level", "played_hand_cards", "scoring_calculation_state", "shared_score_text",
}, "Score is a lossless value produced by scoring, not a stamped corrective field.", "partial")
group("hand_levels", {
	"all_poker_hands", "level", "played", "played_this_round", "chips", "mult", "s_chips",
	"s_mult", "l_chips", "l_mult", "visible", "order", "orbital_choices", "team_level_overrides",
}, "All base and scaling values, including custom hands and team overrides, match.", "partial")
group("participants", {
	"player_identities", "enemy_states", "submitted_scores", "hands_remaining", "lives",
	"locations", "sells", "sells_per_ante", "spent_in_shop", "connection_state", "in_match",
}, "Every participant contribution and mutable opponent field has an owning player ID.", "partial")
group("teams", {
	"team_assignments", "nemesis_assignments", "shared_score", "team_score", "team_lives",
	"shared_money", "sync_group", "local_and_remote_contributions", "coop_blind_state",
}, "Team totals are derived from identified participant state without double counting.", "partial")
group("economy", {
	"dollars", "spent_total", "spent_before_shop", "interest_cap", "interest_rate", "discount_percent",
	"reroll_cost", "reroll_cost_increments", "round_rewards", "money_transfer_state", "bankruptcy_state",
}, "Currency and cost changes preserve large values and their settled ordering.", "partial")
group("shop", {
	"shop_jokers", "shop_vouchers", "shop_booster", "offer_card_saves", "costs", "editions",
	"reroll_state", "used_packs", "shop_spawn_flags", "first_shop_buffoon", "shop_tag_effects",
}, "Generated offers and consumed slots agree; snapshots never roll an extra shop.", "partial")
group("packs", {
	"opened_booster", "pack_cards", "pack_choices", "pack_size", "pack_cost", "PACK_INTERRUPT",
	"pack_return_phase", "pack_selection_state", "from_tag", "pack_particles_lifecycle",
}, "Pack contents and the underlying interrupted phase are restored together.", "partial")
group("tags_vouchers", {
	"ordered_tags", "tag_key", "tag_triggered", "tag_ability_state", "skip_effects",
	"used_vouchers", "voucher_effects", "redeem_state", "voucher_spawn_state",
}, "Tag/voucher ownership, trigger state and consumption occur exactly once.", "partial")
group("timers", {
	"timer", "timer_started", "nemesis_timer_started", "timer_consumed", "timer_locked_for_ante",
	"timer_generation", "server_deadline", "logical_deadline", "skip_bonuses", "timeout_result",
}, "Playback uses recorded logical time and outcomes, never the viewer wall clock.", "partial")
group("multiplayer_effects", {
	"phantom_registry", "speedrun_context", "magnet_request_and_response", "pizza_discards",
	"gambling_rewards", "asteroid_effect", "sold_joker_counters", "shop_spending",
	"Jimbo_presentation_model", "custom_content_effect_state",
}, "Every custom network effect is applied once at its recorded application boundary.", "missing")
group("match_outcome", {
	"won", "end_game_result", "terminal_transition", "abandoned", "remaining_players",
	"recorded_win_loss_reason", "endgame_snapshot_references",
}, "Terminal outcome comes from its authoritative event and cannot be inferred from HUD state.", "partial")
group("mod_adapters", {
	"namespaced_mod_id", "action_name", "payload_schema_version", "state_adapter_version",
	"serialized_mod_state", "content_dependencies", "settle_contract",
}, "External content is replayable only through an explicit compatible adapter.", "missing")

MP.REPLAY_CONTRACT.STATE_GROUPS = groups
return groups
