MP.Layer("gambling_opportunity", {
	banned_enhancements = {
		"m_gold",
		"m_lucky",
	},
})

MP.Layer("no_uncommons", {
	banned_jokers = {},
	on_apply_bans = function()
		if not (G and G.GAME and G.GAME.banned_keys and G.P_CENTERS) then
			return
		end
		for key, center in pairs(G.P_CENTERS) do
			if type(center) == "table" and center.set == "Joker" and center.rarity == 2 then
				G.GAME.banned_keys[key] = true
			end
		end
	end,
})
