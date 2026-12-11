local BALATRO = MP.PLATFORM and MP.PLATFORM.BALATRO or {}
local OPPONENTS = MP.OPPONENTS or {}
local NO_NEMESIS_PLAYER = { username = "No Nemesis" }

local function use_standings_hud()
	return (MP.is_ffa_mode and MP.is_ffa_mode())
		or (MP.is_duels_mode and MP.is_duels_mode())
		or (MP.is_teams_mode and MP.is_teams_mode())
end

local function has_blind_hud_context()
	return MP and ((MP.LOBBY and MP.LOBBY.code) or (MP.REPLAY and MP.REPLAY.is_playing))
end

local function get_current_blind_key()
	local blind = (G and G.GAME and G.GAME.blind) or nil
	return blind and blind.config and blind.config.blind and blind.config.blind.key or blind and blind.name or nil
end

function MP.UI.update_primary_opponent_blind_name(pop_in)
	if not (has_blind_hud_context() and BALATRO.get_hud_blind and BALATRO.get_hud_blind() and MP.is_pvp_boss and MP.is_pvp_boss()) then
		return false
	end

	if use_standings_hud() then
		return false
	end

	local blind_name = BALATRO.get_hud_blind_element_by_id("HUD_blind_name")
	if not blind_name then
		return false
	end

	return BALATRO.set_text_object_ref(
		blind_name,
		(OPPONENTS.get_primary_lobby_player and OPPONENTS.get_primary_lobby_player()) or NO_NEMESIS_PLAYER,
		"username",
		pop_in
	)
end

local function apply_one_v_one_blind_hud(target_hud)
	if not (has_blind_hud_context() and MP.is_pvp_boss and MP.is_pvp_boss()) then
		return false
	end
	if use_standings_hud() then
		return false
	end
	local current_hud = BALATRO.get_hud_blind and BALATRO.get_hud_blind() or nil
	if not current_hud or (target_hud and current_hud ~= target_hud) then
		return false
	end

	local proxy = OPPONENTS.get_primary_enemy_state and OPPONENTS.get_primary_enemy_state() or MP.GAME.empty_enemy
	local blind_count = BALATRO.get_hud_blind_element_by_id("HUD_blind_count")
	if blind_count then
		BALATRO.set_text_ref_node(blind_count, proxy, "score_text", "multiplayer_blind_chip_UI_scale")
	end

	local hud_blind_panel = BALATRO.get_hud_blind_element_by_id("HUD_blind")
	if hud_blind_panel then
		hud_blind_panel.states.visible = true
		BALATRO.set_hud_blind_panel_labels(localize("k_enemy_score"), localize("k_enemy_hands"))
	end

	local dollars = BALATRO.get_hud_blind_element_by_id("dollars_to_be_earned")
	BALATRO.set_text_object_ref(dollars, proxy, "hands")

	BALATRO.set_hud_blind_visible(true)
	return true
end

function MP.UI.reapply_active_multiplayer_blind_ui()
	if not (has_blind_hud_context() and (G and G.STAGES and G.STAGE == G.STAGES.RUN or false)
		and (G and G.GAME and G.GAME.blind) and BALATRO.get_hud_blind and BALATRO.get_hud_blind()) then
		return false
	end

	if not (MP.is_pvp_boss and MP.is_pvp_boss()) then
		if MP.UI.reset_blind_HUD then
			MP.UI.reset_blind_HUD()
		end
		return true
	end

	local standings_hud = use_standings_hud()
	if standings_hud then
		BALATRO.set_current_blind_floating_icon_hidden(true)
		if MP.UI.update_blind_HUD then
			MP.UI.update_blind_HUD()
		end
		if MP.UI.refresh_player_list then
			MP.UI.refresh_player_list()
		end
	else
		if MP.UI.remove_player_list then
			MP.UI.remove_player_list(true)
		end
		apply_one_v_one_blind_hud(BALATRO.get_hud_blind())
		if get_current_blind_key() == "bl_mp_nemesis" and BALATRO.apply_multiplayer_blind_sprite then
			BALATRO.apply_multiplayer_blind_sprite(MP.UTILS and MP.UTILS.get_pvp_blind_key and MP.UTILS.get_pvp_blind_key() or "bl_mp_nemesis")
		end
		if MP.UI.update_primary_opponent_blind_name then
			MP.UI.update_primary_opponent_blind_name(false)
		end
	end

	BALATRO.recalculate_hud_blind()

	return true
end

function MP.UI.update_blind_HUD()
	if has_blind_hud_context() then
		local standings_hud = use_standings_hud()
		if standings_hud then
			if MP.is_pvp_boss() then
				BALATRO.set_current_blind_floating_icon_hidden(true)
				if MP.UI.create_unified_player_list then
					MP.UI.create_unified_player_list()
				end
			else
				if MP.UI.remove_player_list then
					MP.UI.remove_player_list(true)
				end
			end
		else
			if MP.UI.remove_player_list then
				MP.UI.remove_player_list(true)
			end
			if not MP.is_pvp_boss() then
				if MP.UI.reset_blind_HUD then MP.UI.reset_blind_HUD() end
				return
			end

			local target_hud = BALATRO.get_hud_blind and BALATRO.get_hud_blind() or nil
			BALATRO.set_hud_blind_visible(false)

			BALATRO.queue_event({
				trigger = "after",
				delay = 0.3,
				blockable = false,
				func = function()
					apply_one_v_one_blind_hud(target_hud)
					return true
				end,
			})
		end

		if get_current_blind_key() == "bl_mp_nemesis" then
			BALATRO.apply_multiplayer_blind_sprite(MP.UTILS and MP.UTILS.get_pvp_blind_key and MP.UTILS.get_pvp_blind_key() or "bl_mp_nemesis")
		end
	end
end

function MP.UI.reset_blind_HUD()
	if has_blind_hud_context() then
		if MP.UI.remove_player_list then
			MP.UI.remove_player_list(true)
		end

		if get_current_blind_key() ~= "bl_mp_nemesis" then
			local current_blind = (G and G.GAME and G.GAME.blind) or nil
			if current_blind and current_blind.chips ~= nil then
				current_blind.chip_text = number_format(current_blind.chips)
			end
		end

		if BALATRO.get_hud_blind and BALATRO.get_hud_blind() then
			BALATRO.set_hud_blind_visible(true)
			local blind_name = BALATRO.get_hud_blind_element_by_id("HUD_blind_name")
			BALATRO.set_text_object_ref(blind_name, (G and G.GAME and G.GAME.blind or nil), "loc_name")

			local blind_count = BALATRO.get_hud_blind_element_by_id("HUD_blind_count")
			if blind_count then
				BALATRO.set_text_ref_node(blind_count, (G and G.GAME and G.GAME.blind or nil), "chip_text", "blind_chip_UI_scale")
				BALATRO.call_ui_function("blind_chip_UI_scale", blind_count)
			end

			BALATRO.set_hud_blind_panel_labels(localize("ph_blind_score_at_least"), localize("ph_blind_reward"))

			local dollars = BALATRO.get_hud_blind_element_by_id("dollars_to_be_earned")
			BALATRO.set_text_object_ref(dollars, (G and G.GAME and G.GAME.current_round or nil), "dollars_to_be_earned")
		end
	end
end
BALATRO.set_ui_function("multiplayer_blind_chip_UI_scale", function(e)
	local enemy_view = OPPONENTS.get_primary_enemy_state and OPPONENTS.get_primary_enemy_state()
	if not enemy_view then return end
	local new_score_text = MP.INSANE_INT.to_string(enemy_view.score)
	if (G and G.GAME and G.GAME.blind) and enemy_view.score and enemy_view.score_text ~= new_score_text then
		if not MP.INSANE_INT.reaches_e_switch_point(enemy_view.score) then
			e.config.scale = scale_number(MP.INSANE_INT.to_safe_number(enemy_view.score) or enemy_view.score.coefficient, 0.7, 100000)
		end
		enemy_view.score_text = new_score_text
	end
end)

function MP.UI.juice_up_pvp_hud()
	if MP.is_pvp_boss() then
		local is_ffa = (MP.is_ffa_mode and MP.is_ffa_mode())
			or (MP.is_duels_mode and MP.is_duels_mode())

		if not is_ffa then
			local blind_count = BALATRO.get_hud_blind_element_by_id("HUD_blind_count")
			if blind_count then blind_count:juice_up() end
		end
		local dollars = BALATRO.get_hud_blind_element_by_id("dollars_to_be_earned")
		if dollars then dollars:juice_up() end
	end
end
