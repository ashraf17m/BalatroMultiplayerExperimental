MP.UI = MP.UI or {}

local display = {
	progress = "",
	pause = "II",
	notice = "",
}

local function dynamic_text(key, scale, colour, maxw)
	return {
		n = G.UIT.O,
		config = {
			object = DynaText({
				string = {{ ref_table = display, ref_value = key }},
				colours = { colour or G.C.UI.TEXT_LIGHT },
				scale = scale or 0.45,
				shadow = true,
				silent = true,
				pop_in = 0,
				maxw = maxw,
			}),
		},
	}
end

-- Rounded, embossed controls in the mod's spectator-bar style. Keep every
-- button equal-sized instead of letting the label set its width.
local function square_button(label, callback, colour, tooltip)
	return {
		n = G.UIT.C,
		config = {
			align = "cm", padding = 0.02, r = 0.1, minw = 0.8, minh = 0.7,
			maxw = 0.8, maxh = 0.7, hover = true, can_collide = true,
			colour = colour, emboss = 0.1, shadow = true, button = callback,
			on_demand_tooltip = { text = { tooltip } },
		},
		nodes = { type(label) == "table" and label or {
			n = G.UIT.T,
			config = { text = label, scale = 0.45, colour = G.C.UI.TEXT_LIGHT, shadow = true },
		} },
	}
end

local function spacer()
	return { n = G.UIT.B, config = { w = 0.1, h = 0.01 } }
end

local function update_display()
	local replay = MP.REPLAY
	if not (replay and replay.data) then
		return
	end
	local current, total = replay.step_progress()
	local result = replay.finished and replay.data.manifest and replay.data.manifest.result
	display.progress = string.format("Step %d / %d%s%s", current, total,
		replay.finished and "  •  Finished" or "", result and (" (" .. result .. ")") or "")
	display.pause = replay.paused and ">" or "II"
	display.notice = replay.seek_target and "Seeking..." or (replay.notice or replay.last_error or "")
end

local function definition()
	return {
		n = G.UIT.ROOT,
		config = { align = "cm", colour = G.C.CLEAR },
		nodes = {{
			n = G.UIT.C,
			config = { align = "cm", colour = G.C.CLEAR },
			nodes = {
				{ n = G.UIT.R, config = { align = "cm", padding = 0.03 }, nodes = {
					dynamic_text("progress", 0.42, G.C.UI.TEXT_LIGHT, 4),
				} },
				{ n = G.UIT.R, config = { align = "cm", padding = 0.03 }, nodes = {
					square_button("<", "mp_replay_previous", G.C.PURPLE, "Previous action"),
					spacer(),
					square_button(dynamic_text("pause", 0.45, G.C.UI.TEXT_LIGHT, 0.7),
						"mp_replay_toggle_pause", G.C.BLUE, "Play / pause"),
					spacer(),
					square_button(">", "mp_replay_next", G.C.PURPLE, "Next action"),
				} },
				{ n = G.UIT.R, config = { align = "cm", minh = 0.35 }, nodes = {
					dynamic_text("notice", 0.32, G.C.UI.TEXT_LIGHT, 4),
				} },
			},
		}},
	}
end

local function replay_anchor()
	if MP and MP.shared then
		return MP.shared, { x = 0, y = 1.35 }
	end
	-- A recording without shared cards has no MP.shared CardArea. Match the
	-- control position relative to consumables instead of the Jokers.
	if G and G.consumeables then
		local transform = G.consumeables.T
		return G.consumeables, {
			x = 0.25 * (transform.w or 0),
			y = 2 * (transform.h or 0) + 1.75,
		}
	end
	return (G and (G.jokers or G.ROOM_ATTACH)), { x = 0, y = 1.35 }
end

function MP.UI.show_replay_viewport()
	if not (G and G.STAGE == G.STAGES.RUN) then
		return
	end
	update_display()
	if G.mp_replay_bar and not G.mp_replay_bar.REMOVED then
		MP.UI.bring_to_front(G.mp_replay_bar)
		return
	end
	local major, offset = replay_anchor()
	if not major then
		return
	end
	G.mp_replay_bar = UIBox({
		definition = definition(),
		config = { align = "bm", offset = offset, major = major, bond = "Weak" },
	})
	MP.UI.bring_to_front(G.mp_replay_bar)
end

function MP.UI.hide_replay_viewport()
	if G and G.mp_replay_bar then
		pcall(function() G.mp_replay_bar:remove() end)
		G.mp_replay_bar = nil
	end
end

local function set_notice(message)
	if MP.REPLAY then
		MP.REPLAY.notice = message
	end
	update_display()
end

G.FUNCS.mp_replay_previous = function()
	local ok, err = MP.REPLAY.previous()
	if not ok and err then set_notice(err) end
end

G.FUNCS.mp_replay_next = function()
	local ok, err = MP.REPLAY.next()
	if not ok and err then set_notice(err) end
end

G.FUNCS.mp_replay_toggle_pause = function()
	MP.REPLAY.toggle_pause()
	update_display()
end

G.FUNCS.mp_replay_leave = function()
	MP.REPLAY.leave()
end

if MP.GAME_UPDATE_CYCLE and MP.GAME_UPDATE_CYCLE.register_after then
	MP.GAME_UPDATE_CYCLE.register_after("mp.ui.replay_viewport", function()
		local active = MP.REPLAY and MP.REPLAY.is_playing
			and MP.SPECTATOR and MP.SPECTATOR.is_spectating
			and G and G.STAGE == G.STAGES.RUN
		if active then
			MP.UI.show_replay_viewport()
		elseif G and G.mp_replay_bar then
			MP.UI.hide_replay_viewport()
		end
	end, 25)
end
