local function rework_glass(layers, extra, xmult)
	MP.ReworkCenter("m_glass", {
		layers = layers,
		config = { Xmult = xmult or 1.5, extra = extra },
	})
end

rework_glass("standard", 4, 1.5)
rework_glass("sandbox", 3, 1.5)
rework_glass("classic", 4, 1.5)
rework_glass("glass_vanilla", 4, 2)
rework_glass("glass_standard", 4, 1.5)
rework_glass("glass_legacy", 4, 1.5)
rework_glass("glass_experimental", 4, 2)

local function register_display_glass(key, extra)
	SMODS.Enhancement({
		key = key,
		config = { extra = { Xmult = 1.5, extra = extra }, mp_sticker_balanced = true },
		pos = { x = 5, y = 1 },
		no_collection = MP.should_hide_collection_item(),
		shatters = true,
		loc_vars = function(self, info_queue, card)
			local num, denom = SMODS.get_probability_vars(card, 1, card.ability.extra.extra, "glass")
			return {
				vars = {
					card.ability.extra.Xmult,
					num,
					denom,
				},
			}
		end,
		in_pool = function(self, args)
			return false
		end,
	})
end

-- These are fixed-value glass cards for ruleset descriptions, so they should
-- not inherit the vanilla X2 display.
register_display_glass("display_glass", 4)
register_display_glass("sandbox_display_glass", 3)
