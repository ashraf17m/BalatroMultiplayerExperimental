SMODS.Back({
	key = "gradient",
	config = {},
	atlas = "mp_decks",
	pos = { x = 0, y = 1 },
	apply = function(self)
		G.GAME.modifiers.mp_gradient = true
	end,
	mp_credits = { art = { "aura!", "Ganpan140" }, code = { "Toneblock" } },
})

MP.GRADIENT = MP.GRADIENT or {}
local Gradient = MP.GRADIENT

local function error_with_traceback(err)
	local bt = MP and MP.UTILS and MP.UTILS.build_traceback
	return bt and bt(err) or tostring(err)
end

local function gradient_active()
	return G and G.GAME and G.GAME.modifiers and G.GAME.modifiers.mp_gradient
end

local function normal_rank(rank)
	if type(rank) ~= "number" then
		return nil
	end
	if rank < 2 or rank > 14 then
		return nil
	end
	return rank
end

local function shift_rank(rank, step)
	if rank == 14 and step == 1 then
		return 2
	end
	if rank == 2 and step == -1 then
		return 14
	end
	return normal_rank(rank + step)
end

function Gradient.active()
	return gradient_active()
end

function Gradient.real_rank(card)
	if not (card and card.base) then
		return nil
	end
	if card.ability and card.ability.effect == "Stone Card" and not card.vampired then
		return nil
	end
	return normal_rank(card.base.id)
end

function Gradient.ranks(card, options)
	local rank = Gradient.real_rank(card)
	if not rank then
		return {}
	end

	if not gradient_active() then
		return { rank }
	end

	options = options or {}
	local ranks = {}
	local seen = {}
	local candidates = {
		shift_rank(rank, -1),
		rank,
		shift_rank(rank, 1),
	}

	for _, candidate in ipairs(candidates) do
		if candidate and not seen[candidate] and not (options.gradient_only and candidate == rank) then
			seen[candidate] = true
			ranks[#ranks + 1] = candidate
		end
	end

	return ranks
end

local function matches_normalized_rank(card, rank, gradient_only, active)
	local card_rank = Gradient.real_rank(card)
	if not card_rank then
		return false
	end

	if not active then
		return card_rank == rank
	end

	if not gradient_only and card_rank == rank then
		return true
	end

	return shift_rank(card_rank, -1) == rank or shift_rank(card_rank, 1) == rank
end

function Gradient.matches_rank(card, rank, options)
	rank = normal_rank(rank)
	if not rank then
		return false
	end

	return matches_normalized_rank(card, rank, options and options.gradient_only, gradient_active())
end

function Gradient.matches_any_rank(card, ranks, options)
	for _, rank in ipairs(ranks or {}) do
		if Gradient.matches_rank(card, rank, options) then
			return true
		end
	end

	return false
end

local FACE_RANKS = { 11, 12, 13 }

function Gradient.is_face(card, from_boss, options)
	if card and card.debuff and not from_boss then
		return false
	end
	if next(find_joker("Pareidolia")) then
		return true
	end
	return Gradient.matches_any_rank(card, FACE_RANKS, options)
end

function Gradient.count_rank(cards, rank)
	rank = normal_rank(rank)
	if not rank or not cards then
		return 0
	end

	local active = gradient_active()
	local count = 0
	for _, card in pairs(cards) do
		if matches_normalized_rank(card, rank, false, active) then
			count = count + 1
		end
	end
	return count
end

Gradient.virtual_ranks = Gradient.virtual_ranks or {}
Gradient.generic_rank_depth = Gradient.generic_rank_depth or 0

local unpack_values = table.unpack or unpack

local function pack_result(...)
	return { n = select("#", ...), ... }
end

local function track_side_effects(func)
	local event_manager = G and G.E_MANAGER
	local original_add_event = event_manager and event_manager.add_event
	local original_dollars = G and G.GAME and G.GAME.dollars
	local added_events = 0

	if type(original_add_event) == "function" then
		event_manager.add_event = function(manager, ...)
			added_events = added_events + 1
			return original_add_event(manager, ...)
		end
	end

	local ok, result = xpcall(func, function(err)
		return error_with_traceback(err)
	end)

	if type(original_add_event) == "function" then
		event_manager.add_event = original_add_event
	end

	if not ok then
		error(result)
	end

	local dollars_changed = original_dollars ~= nil and G and G.GAME and G.GAME.dollars ~= original_dollars
	return result, added_events > 0 or dollars_changed
end

local gradient_calculate_joker_ref = Card.calculate_joker

local function with_virtual_rank(card, rank, func)
	local previous = Gradient.virtual_ranks[card]
	Gradient.virtual_ranks[card] = rank

	local ok, result = xpcall(func, function(err)
		return error_with_traceback(err)
	end)

	if previous == nil then
		Gradient.virtual_ranks[card] = nil
	else
		Gradient.virtual_ranks[card] = previous
	end

	if not ok then
		error(result)
	end
	return result
end

local function add_unique_card(cards, card)
	if not card then
		return
	end
	for _, existing in ipairs(cards) do
		if existing == card then
			return
		end
	end
	cards[#cards + 1] = card
end

local function context_rank_cards(context)
	local cards = {}

	add_unique_card(cards, context.other_card)

	if context.destroying_card and context.full_hand and #context.full_hand == 1 then
		add_unique_card(cards, context.full_hand[1])
	end

	if context.cardarea == G.jokers and context.scoring_hand then
		for _, card in ipairs(context.scoring_hand) do
			add_unique_card(cards, card)
		end
	end

	return cards
end

local function calculate_with_virtual_ranks(joker, context)
	Gradient.generic_rank_depth = Gradient.generic_rank_depth + 1

	local ok, result = xpcall(function()
		local function call_original()
			local result, had_side_effect = track_side_effects(function()
				return pack_result(gradient_calculate_joker_ref(joker, context))
			end)
			result.had_side_effect = had_side_effect
			return result
		end

		local real_result = call_original()
		if real_result.had_side_effect or (real_result.n > 0 and real_result[1] ~= nil) then
			return real_result
		end

		for _, card in ipairs(context_rank_cards(context)) do
			for _, rank in ipairs(Gradient.ranks(card, { gradient_only = true })) do
				local virtual_result = with_virtual_rank(card, rank, call_original)
				if virtual_result.had_side_effect or (virtual_result.n > 0 and virtual_result[1] ~= nil) then
					return virtual_result
				end
			end
		end

		return pack_result()
	end, function(err)
		return error_with_traceback(err)
	end)

	Gradient.generic_rank_depth = math.max(0, Gradient.generic_rank_depth - 1)
	if not ok then
		error(result)
	end

	return result
end

local gradient_get_id_ref = Card.get_id
function Card:get_id()
	local id = gradient_get_id_ref(self)
	local virtual_rank = Gradient.virtual_ranks[self]
	if virtual_rank and gradient_active() then
		return virtual_rank
	end
	return id
end

local gradient_is_face_ref = Card.is_face
function Card:is_face(from_boss)
	local existing = gradient_is_face_ref(self, from_boss)
	if existing or not gradient_active() then
		return existing
	end
	if Gradient.is_face(self, from_boss, { gradient_only = true }) then
		return true
	end
end

function Card:calculate_joker(context, ...)
	if not gradient_active() or Gradient.generic_rank_depth > 0 or not (context and self and self.ability) then
		return gradient_calculate_joker_ref(self, context, ...)
	end

	local result = calculate_with_virtual_ranks(self, context)
	if result and (result.n or 0) > 0 then
		return unpack_values(result, 1, result.n)
	end
end

local gradient_card_update_ref = Card.update
local nine_tally_frame_cache = {
	frame = nil,
	cards = nil,
	count = nil,
}

function Card:update(dt)
	gradient_card_update_ref(self, dt)
	local ability = self and self.ability
	if ability and type(ability.nine_tally) == "number" and gradient_active() then
		local cards = G and G.playing_cards or nil
		local frame = MP and MP.GAME_UPDATE_CYCLE and MP.GAME_UPDATE_CYCLE.frame or nil
		if frame and nine_tally_frame_cache.frame == frame and nine_tally_frame_cache.cards == cards then
			ability.nine_tally = nine_tally_frame_cache.count
		else
			local tally = Gradient.count_rank(cards, 9)
			if frame then
				nine_tally_frame_cache.frame = frame
				nine_tally_frame_cache.cards = cards
				nine_tally_frame_cache.count = tally
			end
			ability.nine_tally = tally
		end
	end
end
