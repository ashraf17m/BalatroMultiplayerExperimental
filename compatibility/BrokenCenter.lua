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

local function remove_from_list(list, target)
	if type(list) ~= "table" then
		return
	end
	for i = #list, 1, -1 do
		if list[i] == target then
			table.remove(list, i)
		end
	end
end

local function cleanup_failed_card_init(card)
	if not (card and G) then
		return
	end
	remove_from_list(G.MOVEABLES, card)
	if G.I then
		remove_from_list(G.I.MOVEABLE, card)
		remove_from_list(G.I.CARD, card)
	end
end

--- Runs `card_init` and cleans partial global registrations before rethrowing on error.
function MP.UTILS.guarded_card_init(card_init, card, ...)
	local ok, err = pcall(card_init, card, ...)
	if not ok then
		cleanup_failed_card_init(card)
		error(err, 0)
	end
end

if Card and type(Card.init) == "function" and not Card._mp_init_cleanup_guarded then
	local raw_card_init = Card.init
	Card.init = function(self, ...)
		return MP.UTILS.guarded_card_init(raw_card_init, self, ...)
	end
	Card._mp_init_cleanup_guarded = true
end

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
