MP.REPLAY_CONTRACT = MP.REPLAY_CONTRACT or {}

-- Declarative policy only. Phase D will project this model into the live HUD;
-- loading this file does not replace any existing UI functions.
local phases = {}

local function phase(id, engine_states, row, inputs, panel, notes)
	phases[#phases + 1] = {
		id = id, engine_states = engine_states, row = row, inputs = inputs,
		panel = panel or "preserve", notes = notes,
		score_node = "mp_round_score_value",
		location_node = "mp_participant_location_value",
	}
end

phase("run_start", { "RUN_INITIALIZATION" }, "hidden", { "run_identity", "round_structure" }, "remove", "Build the run first; no stale score/location row survives initialization.")
phase("blind_select", { "BLIND_SELECT" }, "location", { "participants", "round_structure", "blind_state" }, "restore", "Blind selection has no active round score to display.")
phase("shop", { "SHOP" }, "location", { "participants", "shop", "round_structure" }, "restore", "Ordinary shop shows participant location, not an obsolete round score.")
phase("selecting_hand", { "SELECTING_HAND" }, "score", { "scoring", "teams", "blind_state" }, "restore", "Show local or cooperative score and the real blind target.")
phase("drawing_hand", { "DRAW_TO_HAND" }, "score", { "scoring", "teams", "blind_state", "card_areas" }, "restore", "Drawing does not suspend score display.")
phase("scoring_hand", { "HAND_PLAYED" }, "score", { "scoring", "teams", "participants", "blind_state" }, "restore", "Scoring uses settled simulation values; location packets cannot replace this row.")
phase("using_consumable", { "PLAY_TAROT" }, "score", { "scoring", "teams", "blind_state", "consumables" }, "restore", "Consumable use during a blind remains in the score context.")
phase("round_eval", { "ROUND_EVAL" }, "score", { "scoring", "teams", "blind_state", "round_resolution" }, "restore", "Round evaluation preserves the actual result until the next transition.")
phase("new_round", { "NEW_ROUND" }, "score", { "scoring", "teams", "blind_state", "round_resolution" }, "restore", "The engine's new-round transition still belongs to round resolution.")
phase("pack", { "TAROT_PACK", "PLANET_PACK", "SPECTRAL_PACK", "STANDARD_PACK", "BUFFOON_PACK", "SMODS_BOOSTER_OPENED" }, "interrupted_phase", { "packs", "phase_transitions", "scoring", "participants" }, "preserve", "Resolve through PACK_INTERRUPT; never infer the row from the latest location packet.")
phase("game_over", { "GAME_OVER" }, "hidden", { "match_outcome", "phase_transitions" }, "remove", "Remove the in-run panel before the terminal overlay.")
phase("game_win", { "GAME_WIN" }, "hidden", { "match_outcome", "phase_transitions" }, "remove", "Remove the in-run panel before the win presentation.")
phase("menu", { "MENU", "SPLASH" }, "hidden", { "phase_transitions" }, "remove", "No run HUD is projected outside a run.")

MP.REPLAY_CONTRACT.HUD_PHASES = phases
MP.REPLAY_CONTRACT.HUD_NODES = {
	score = "mp_round_score_value",
	location = "mp_participant_location_value",
	legacy_shared_score = "chip_UI_count",
	legacy_shared_location = "chip_UI_count",
}
return phases
