local function clear_glass_bans(unban_justice)
	if not (G and G.GAME and G.GAME.banned_keys) then
		return
	end
	G.GAME.banned_keys["m_glass"] = nil
	if unban_justice then
		G.GAME.banned_keys["c_justice"] = nil
	end
end

MP.Layer("glass_vanilla", {
	reworked_enhancements = { "m_glass" },
	on_apply_bans = function()
		clear_glass_bans(true)
	end,
})

MP.Layer("glass_standard", {
	banned_consumables = { "c_justice" },
	reworked_enhancements = { "m_glass" },
	on_apply_bans = function()
		clear_glass_bans(false)
	end,
})

MP.Layer("glass_legacy", {
	reworked_enhancements = { "m_glass" },
	on_apply_bans = function()
		clear_glass_bans(true)
	end,
})

MP.Layer("glass_experimental", {
	banned_consumables = { "c_justice" },
	banned_enhancements = { "m_glass" },
	reworked_enhancements = { "m_glass" },
})
