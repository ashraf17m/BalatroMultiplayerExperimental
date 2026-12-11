MP.COMPAT = MP.COMPAT or {}
MP.COMPAT.THE_ORDER = MP.COMPAT.THE_ORDER or {}

local THE_ORDER = MP.COMPAT.THE_ORDER

function THE_ORDER.with_zero_ante(callback)
	local round_resets = G and G.GAME and G.GAME.round_resets
	local original_ante = round_resets.ante
	local previous_real_ante = round_resets.mp_real_ante
	round_resets.ante = 0
	-- Preserve the pre-zeroed ante so challenge hooks (e.g. mp_eeeee) still key off real ante.
	round_resets.mp_real_ante = original_ante

	local ok, result = pcall(callback)
	round_resets.ante = original_ante
	round_resets.mp_real_ante = previous_real_ante

	if not ok then
		error(result, 0)
	end

	return result
end

function THE_ORDER.build_rank_order()
	local value_order = {}
	for index, rank in ipairs(MP.PLATFORM.SMODS.get_rank_buffer()) do
		value_order[rank] = index
	end
	return value_order
end

function THE_ORDER.uses_competitive_voucher_queue()
	return MP.should_use_the_order() or MP.is_major_league_ruleset()
end

function MP.ante_based()
	if MP.should_use_the_order() then
		return 0
	end
	return G.GAME.round_resets.ante
end

-- Keep pack-variant rolls on the captured RNG chain so replay/spectator simulation agrees.
function MP.pack_variant(seed_key)
	if MP.in_match_context() then
		return pseudorandom(pseudoseed(seed_key), 1, 2)
	end
	return math.random(1, 2)
end

function MP.order_round_based(ante_based)
	if MP.should_use_the_order() then
		local round_resets = G and G.GAME and G.GAME.round_resets
		local blind = G and G.GAME and G.GAME.blind
		local blind_key = blind and blind.config and blind.config.blind and blind.config.blind.key or ""
		local blind_on_deck = G and G.GAME and G.GAME.blind_on_deck or ""
		return (round_resets and round_resets.ante or 0) .. blind_key .. blind_on_deck
	end
	if ante_based then
		return MP.ante_based()
	end
	return ""
end

function MP.sorted_hand_list(current_hand)
	if not current_hand then
		current_hand = "NULL"
	end
	local _poker_hands = {}
	local done = false
	local order = 1
	while not done do
		done = true
		for key, hand in pairs(G.GAME.hands) do
			if hand.order == order then
				order = order + 1
				done = false
				if hand.visible and key ~= current_hand then
					_poker_hands[#_poker_hands + 1] = key
				end
			end
		end
	end
	return _poker_hands
end
