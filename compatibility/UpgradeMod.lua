if MP.PLATFORM.SMODS.is_mod_loadable("upgrademod") then
	MP.COMPAT = MP.COMPAT or {}
	local function upgrademod_action_asteroid()
		local hand_type = MP.UTILS.get_highest_level_poker_hand(function(_, hand_state)
			return hand_state.visible
		end)

		MP.PLATFORM.SMODS.upgrade_poker_hands({
			hands = hand_type,
			level_up = -((rawget(_G, "asteroid_factor") or 1) * (rawget(_G, "planet_level") or 1)),
		})
	end
	MP.COMPAT.action_asteroid = upgrademod_action_asteroid
	rawset(_G, "action_asteroid", upgrademod_action_asteroid)
end
