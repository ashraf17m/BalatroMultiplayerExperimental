local broken_center = {
	order = 1,
	unlocked = true,
	start_alerted = true,
	discovered = true,
	blueprint_compat = true,
	perishable_compat = true,
	eternal_compat = true,
	rarity = 4,
	cost = 10000,
	name = "BROKEN",
	pos = { x = 9, y = 9 },
	set = "Joker",
	effect = "",
	cost_mult = 1.0,
	config = {},
	key = "j_broken",
}

MP.HOOKS.register_method_hook(Card, "Card", "init", "mp.compatibility.broken_center", {
	before = function(ctx)
		if G and G.P_CENTERS and not G.P_CENTERS["j_broken"] then
			G.P_CENTERS["j_broken"] = broken_center
		end
		if ctx.args and ctx.args[6] == nil then
			local default_center = (ctx.args[5] and G and G.P_CENTERS and G.P_CENTERS.c_base) or broken_center
			ctx.args[6] = default_center
			if (ctx.args.n or 0) < 6 then
				ctx.args.n = 6
			end
		end
	end,
})
