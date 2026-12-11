local function is_spectating()
	return not not (MP.SPECTATOR and MP.SPECTATOR.is_spectating)
end

local function send_end_game_summary_update()
	if is_spectating() then
		return false
	end
	if not (MP.LOBBY and MP.LOBBY.code and MP.GAME) then
		return false
	end
	if MP.NETWORKING_INTERNAL and MP.NETWORKING_INTERNAL.send_end_game_summary_update then
		return MP.NETWORKING_INTERNAL.send_end_game_summary_update()
	end
	return false
end

local function get_card_ability_name(card)
	return card and card.ability and card.ability.name or nil
end

local function get_card_set(card)
	return card and card.ability and card.ability.set
		or card and card.config and card.config.center and card.config.center.set
		or nil
end

local function get_card_center_key(card)
	return card and card.config and (card.config.center_key or (card.config.center and card.config.center.key))
		or nil
end

local function resolve_center_key(card)
	local key = get_card_center_key(card)
	if key and G and G.P_CENTERS and G.P_CENTERS[key] then
		return key
	end

	local center = card and card.config and card.config.center or nil
	if center and G and G.P_CENTERS then
		for center_key, center_def in pairs(G.P_CENTERS) do
			if center_def == center then return center_key end
		end
	end

	return key
end

local function is_voucher_card(card)
	return get_card_set(card) == "Voucher"
end

local function ensure_match_stats()
	if not ((MP.in_match_context and MP.in_match_context()) and MP.GAME) then return nil end

	MP.GAME.stats = MP.GAME.stats or {}
	local stats = MP.GAME.stats
	stats.reroll_count = tonumber(stats.reroll_count) or 0
	stats.reroll_cost_total = tonumber(stats.reroll_cost_total) or 0
	stats.total_money_spent = tonumber(stats.total_money_spent) or 0
	if type(stats.vouchers_bought) ~= "table" then stats.vouchers_bought = {} end
	return stats
end

local function add_money_spent(cost)
	local stats = ensure_match_stats()
	if not stats then return nil end

	cost = tonumber(cost) or 0
	if cost > 0 then stats.total_money_spent = stats.total_money_spent + cost end
	return stats, cost
end

local function original_returned_false(ctx)
	return ctx and ctx.results and ctx.results.n and ctx.results.n > 0 and ctx.results[1] == false
end

local function resolve_voucher_key(card)
	if not is_voucher_card(card) then return nil end

	return resolve_center_key(card) or get_card_ability_name(card) or "UNKNOWN"
end

local function can_afford_shop_card(card)
	if not (G and G.GAME and card) then return false end

	local cost = tonumber(card.cost) or 0
	return cost <= (tonumber(G.GAME.dollars) or 0) - (tonumber(G.GAME.bankrupt_at) or 0)
end

local function is_shop_use_purchase(card)
	local set = get_card_set(card)
	return G and G.STATE == G.STATES.SHOP and (set == "Voucher" or set == "Booster") and can_afford_shop_card(card)
end

local ease_dollars_ref = ease_dollars
function ease_dollars(mod, instant)
	local result = ease_dollars_ref(mod, instant)
	if instant or not (G and G.E_MANAGER and type(G.E_MANAGER.add_event) == "function" and Event) then
		if MP.sync_local_money_state then
			MP.sync_local_money_state()
		end
	else
		G.E_MANAGER:add_event(Event({
			trigger = "immediate",
			func = function()
				if MP.sync_local_money_state then
					MP.sync_local_money_state()
				end
				return true
			end,
		}))
	end
	return result
end

-- Certain Steamodded builds still call save_run while saving is disabled
-- In multiplayer runs this can crash when SMODS serializes transient hand data
local save_run_ref = save_run
function save_run(...)
	if G and G.F_NO_SAVING then
		if MP.RESUME and MP.RESUME.request_current_match_snapshot then
			MP.RESUME.request_current_match_snapshot()
		end
		return
	end
	return save_run_ref(...)
end

MP.HOOKS.register_method_hook(Card, "Card", "sell_card", "mp.game.trace_sold_card", {
	before = function(ctx, self)
		if is_spectating() then
			return
		end
		if MP.in_match_context and MP.in_match_context() and MP.ACTIONS and MP.ACTIONS.sold_joker then
			MP.ACTIONS.sold_joker()
		end
	end,
})

MP.HOOKS.register_method_hook(G.FUNCS, "G.FUNCS", "reroll_shop", "mp.game.trace_reroll_shop", {
	before = function(ctx, e)
		if is_spectating() then
			return
		end
		local cost = G.GAME and G.GAME.current_round and tonumber(G.GAME.current_round.reroll_cost) or 0

		local stats = ensure_match_stats()
		if stats then
			stats.reroll_count = stats.reroll_count + 1
			stats.reroll_cost_total = stats.reroll_cost_total + cost
			if cost > 0 then stats.total_money_spent = stats.total_money_spent + cost end
			-- Keep times-rerolled locally. Do not gzip-fanout an end-game
			-- summary on every shop reroll — spectators simulate the reroll.
		end
	end,
})

MP.HOOKS.register_method_hook(G.FUNCS, "G.FUNCS", "buy_from_shop", "mp.game.trace_buy_from_shop", {
	after = function(ctx, e)
		if is_spectating() then return end
		if original_returned_false(ctx) then return end

		local c1 = e and e.config and e.config.ref_table
		if c1 and c1:is(Card) then
			add_money_spent(c1.cost)
			send_end_game_summary_update()
		end
	end,
})

MP.HOOKS.register_method_hook(G.FUNCS, "G.FUNCS", "use_card", "mp.game.trace_use_card", {
	before = function(ctx, e)
		ctx.mp_shop_use_purchase = nil
		if is_spectating() then return end
		local ref_card = e and e.config and e.config.ref_table or nil
		if ref_card and ref_card:is(Card) and is_shop_use_purchase(ref_card) then
			ctx.mp_shop_use_purchase = {
				cost = ref_card.cost,
				voucher_key = resolve_voucher_key(ref_card),
			}
		end
	end,
	after = function(ctx)
		local purchase = ctx.mp_shop_use_purchase
		ctx.mp_shop_use_purchase = nil
		if not purchase or is_spectating() or original_returned_false(ctx) then return end

		local stats = add_money_spent(purchase.cost)
		if stats and purchase.voucher_key then
			stats.vouchers_bought[#stats.vouchers_bought + 1] = purchase.voucher_key
		end
		send_end_game_summary_update()
	end,
})

MP.HOOKS.register_method_hook(G.FUNCS, "G.FUNCS", "evaluate_round", "mp.game.end_pvp_context", {
	before = function(ctx)
		if MP.CANONICAL_STATE and MP.CANONICAL_STATE.before_evaluate_round
			and MP.CANONICAL_STATE.before_evaluate_round(ctx) then
			return
		end
		if G.after_pvp then
			G.after_pvp = nil
			MP.PLATFORM.SMODS.calculate_context({ mp_end_of_pvp = true })
		end
	end,
	after = function(ctx)
		if MP.CANONICAL_STATE and MP.CANONICAL_STATE.after_evaluate_round then
			MP.CANONICAL_STATE.after_evaluate_round()
		end
		if not (ctx and ctx.skip_original) then
			send_end_game_summary_update()
		end
	end,
})

for _, transition_fn in ipairs({ "cash_out", "select_blind", "skip_blind" }) do
	if G.FUNCS and G.FUNCS[transition_fn] then
		local hook_pos = transition_fn == "cash_out" and "after" or "before"
		MP.HOOKS.register_method_hook(G.FUNCS, "G.FUNCS", transition_fn, "mp.game.clear_eval_context_" .. transition_fn, {
			[hook_pos] = function()
				if MP.CANONICAL_STATE and MP.CANONICAL_STATE.clear_eval_context then
					MP.CANONICAL_STATE.clear_eval_context()
				end
			end,
		})
	end
end

MP.HOOKS.register_method_hook(Card, "Card", "remove", "mp.game.preserve_playing_card_ids", {
	before = function(ctx, self)
		ctx.mp_saved_playing_card_ids = nil
		if not (G and not G.in_delete_run and type(G.playing_cards) == "table") then
			return
		end
		if not (is_spectating() or (MP.in_match_context and MP.in_match_context())) then
			return
		end
		for i = 1, #G.playing_cards do
			if G.playing_cards[i] == self then
				-- deck_preview, view_deck, and start_run{savetext} sort G.playing_cards
				-- in-place; compact in canonical ascending playing_card order instead.
				table.sort(G.playing_cards, function(a, b)
					return (tonumber(a and a.playing_card) or 0) < (tonumber(b and b.playing_card) or 0)
				end)
				return
			end
		end
		local saved = {}
		for i = 1, #G.playing_cards do
			local card = G.playing_cards[i]
			if card then
				saved[card] = card.playing_card
			end
		end
		ctx.mp_saved_playing_card_ids = saved
	end,
	after = function(ctx)
		local saved = ctx and ctx.mp_saved_playing_card_ids
		if not saved then
			return
		end
		ctx.mp_saved_playing_card_ids = nil
		for card, playing_card in pairs(saved) do
			card.playing_card = playing_card
		end
	end,
})

