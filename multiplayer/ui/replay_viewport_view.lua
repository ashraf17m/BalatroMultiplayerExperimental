MP.UI = MP.UI or {}

local display = {
	progress = "",
	pause = "II",
	notice = "",
}

local TIMELINE_WIDTH = 2.6
local TRACK_HEIGHT = 0.08
local THUMB_WIDTH = 0.16
local THUMB_HEIGHT = 0.28

local last_display_state = {}
local drag_state = {
	active = false,
	target_step = nil,
	target_index = nil,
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
				non_recalc = true,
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
	if drag_state.active and drag_state.target_index ~= nil and total > 0 then
		current = drag_state.target_index
	end
	local finished = not not replay.finished
	local result = finished and replay.data.manifest and replay.data.manifest.result or nil
	local paused = not not replay.paused
	local notice = replay.seek_target and "Seeking..." or (replay.notice or replay.last_error or "")

	if
		last_display_state.current == current
		and last_display_state.total == total
		and last_display_state.finished == finished
		and last_display_state.result == result
		and last_display_state.paused == paused
		and last_display_state.notice == notice
	then
		return
	end

	last_display_state.current = current
	last_display_state.total = total
	last_display_state.finished = finished
	last_display_state.result = result
	last_display_state.paused = paused
	last_display_state.notice = notice

	display.progress = string.format("%d / %d%s%s", current, total,
		finished and "  •  Finished" or "", result and (" (" .. result .. ")") or "")
	display.pause = paused and ">" or "II"
	display.notice = notice
end

local function resolve_timeline_track(node)
	if type(node) ~= "table" then return nil end
	if node.config and node.config.id == "mp_replay_timeline_track" then
		return node
	end
	if node.UIBox and type(node.UIBox.get_UIE_by_ID) == "function" then
		local by_id = node.UIBox:get_UIE_by_ID("mp_replay_timeline_track")
		if by_id then return by_id end
	end
	return node.parent
end

local function timeline_target_from_element(node)
	local e = resolve_timeline_track(node) or node
	local replay = MP.REPLAY
	local ordered = replay and replay.step_sequences and replay.step_sequences() or nil
	local total = ordered and #ordered or 0
	if total <= 0 or not e then
		return 0, 0, nil, 0
	end
	local thumb = e.children and e.children[2] or nil
	local room_x = (G and G.ROOM and G.ROOM.T and G.ROOM.T.x) or 0
	local base_x = (e.T and e.T.x) or (e.parent and e.parent.T and e.parent.T.x) or 0
	local width = math.max(0.01, (e.T and e.T.w) or TIMELINE_WIDTH)
	local thumb_w = (thumb and thumb.config and (thumb.config.minw or thumb.config.w))
		or (thumb and thumb.T and thumb.T.w)
		or THUMB_WIDTH
	local travel = math.max(0.01, width - thumb_w)
	local cursor_x = (G and G.CURSOR and G.CURSOR.T and G.CURSOR.T.x) or (room_x + base_x)
	local ratio = (cursor_x - base_x - room_x - (thumb_w * 0.5)) / travel
	if ratio < 0 then ratio = 0 elseif ratio > 1 then ratio = 1 end
	local index = math.floor(ratio * total + 0.5)
	if index < 0 then index = 0 elseif index > total then index = total end
	return index, total, ordered[index], index / total
end

local function shift_node_x(node, dx)
	if not node then return end
	if node.role and node.role.offset then
		node.role.offset.x = (node.role.offset.x or 0) + dx
	end
	if node.T then node.T.x = (node.T.x or 0) + dx end
	if node.VT then node.VT.x = (node.VT.x or 0) + dx end
	if node.children then
		for _, child in pairs(node.children) do
			shift_node_x(child, dx)
		end
	end
end

local function pin_node_y_to_role(node)
	if not (node and node.role and node.role.offset and node.role.major) then return end
	local major = node.role.major
	local off_y = node.role.offset.y or 0
	if major.T and node.T then node.T.y = major.T.y + off_y end
	if node.VT then
		local m_vy = (major.VT and major.VT.y) or (major.T and major.T.y) or 0
		node.VT.y = m_vy + off_y
	end
	if node.children then
		for _, child in pairs(node.children) do
			pin_node_y_to_role(child)
		end
	end
end

local function apply_timeline_visuals(e, line, thumb, ratio)
	if not (e and thumb) then return end
	local clamped = math.max(0, math.min(1, ratio or 0))
	local track_w = (e.T and e.T.w and e.T.w > 0) and e.T.w or TIMELINE_WIDTH
	local thumb_w = (thumb.config and (thumb.config.minw or thumb.config.w))
		or (thumb.T and thumb.T.w)
		or THUMB_WIDTH
	local travel_w = math.max(0.01, track_w - thumb_w)
	local thumb_x = travel_w * clamped

	if thumb.role and thumb.role.offset and line and line.role and line.role.offset then
		local dx = (line.role.offset.x + thumb_x) - (thumb.role.offset.x or 0)
		if math.abs(dx) > 0.0001 then
			shift_node_x(thumb, dx)
		end
		pin_node_y_to_role(thumb)
	else
		local base_x = (e.T and e.T.x) or 0
		local base_vx = (e.VT and e.VT.x) or base_x
		if thumb.T then thumb.T.x = base_x + thumb_x end
		if thumb.VT then thumb.VT.x = base_vx + thumb_x end
	end
end

local function timeline_bar()
	local grey = (G and G.C and (G.C.GREY or G.C.JOKER_GREY)) or { 0.37, 0.45, 0.47, 1 }
	return {
		n = G.UIT.C,
		config = { align = "cm", minw = TIMELINE_WIDTH, minh = THUMB_HEIGHT, padding = 0, colour = G.C.CLEAR },
		nodes = {{
			n = G.UIT.C,
			config = {
				id = "mp_replay_timeline_track",
				align = "cl",
				padding = 0,
				minw = TIMELINE_WIDTH,
				w = TIMELINE_WIDTH,
				no_overflow = "h",
				minh = THUMB_HEIGHT,
				colour = G.C.CLEAR,
				collideable = true,
				can_collide = true,
				func = "mp_replay_timeline_update",
				insta_func = true,
				refresh_movement = true,
			},
			nodes = {
				{
					n = G.UIT.B,
					config = {
						id = "mp_replay_timeline_line",
						w = TIMELINE_WIDTH,
						h = TRACK_HEIGHT,
						r = 0.04,
						colour = grey,
						refresh_movement = true,
					},
				},
				{
					n = G.UIT.C,
					config = {
						id = "mp_replay_timeline_thumb",
						align = "cm",
						padding = 0,
						minw = THUMB_WIDTH,
						maxw = THUMB_WIDTH,
						minh = THUMB_HEIGHT,
						maxh = THUMB_HEIGHT,
						r = 0.05,
						colour = G.C.WHITE,
						shadow = true,
						collideable = true,
						can_collide = true,
						refresh_movement = true,
					},
					nodes = {},
				},
			},
		}},
	}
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
					dynamic_text("progress", 0.40, G.C.UI.TEXT_LIGHT, 3.2),
				} },
				{ n = G.UIT.R, config = { align = "cm", padding = 0.04 }, nodes = {
					timeline_bar(),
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
					dynamic_text("notice", 0.32, G.C.UI.TEXT_LIGHT, 3.2),
				} },
			},
		}},
	}
end

local function replay_anchor()
	if G and G.ROOM_ATTACH then
		local room_w = (G.ROOM_ATTACH.T and G.ROOM_ATTACH.T.w) or G.TILE_W or 20
		local card_w = G.CARD_W or (2.4 * 35 / 41)
		local card_h = G.CARD_H or (2.4 * 47 / 41)
		local consumeable_h = 0.95 * card_h
		-- Anchor in the upper-right area beneath the phantom/shared card slot
		-- using G.ROOM_ATTACH rather than MP.shared or G.consumeables so run
		-- restores and phantom card changes never shift or detach the controls.
		local shared_center_x = room_w - 2.85 - 0.1 - 1.1 * card_w + 0.2 + (2.3 * card_w) * 0.75
		local target_center_x = shared_center_x + 0.35
		local target_top_y = (consumeable_h * 2) + 1.35
		return G.ROOM_ATTACH, {
			align = "tmi",
			offset = {
				x = target_center_x - (0.5 * room_w),
				y = target_top_y,
			},
		}
	end
	return (G and (G.jokers or G.consumeables)), {
		align = "bm",
		offset = { x = 0, y = 1.35 },
	}
end

function MP.UI.show_replay_viewport()
	if not (G and G.STAGE == G.STAGES.RUN) then
		return
	end
	update_display()
	local major, anchor_cfg = replay_anchor()
	if not major then
		return
	end
	if G.mp_replay_bar and not G.mp_replay_bar.REMOVED then
		local cur_major = G.mp_replay_bar.role and G.mp_replay_bar.role.major
		if cur_major == nil or cur_major == major then
			MP.UI.bring_to_front(G.mp_replay_bar)
			return
		end
		MP.UI.hide_replay_viewport()
	end
	G.mp_replay_bar = UIBox({
		definition = definition(),
		config = {
			align = anchor_cfg.align,
			offset = anchor_cfg.offset,
			major = major,
			bond = "Weak",
		},
	})
	MP.UI.bring_to_front(G.mp_replay_bar)
end

function MP.UI.hide_replay_viewport()
	last_display_state = {}
	drag_state = { active = false, target_step = nil, target_index = nil }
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

local function noop_drag() end

local function commit_timeline_scrub(node)
	local e = resolve_timeline_track(node) or node
	local line = e and e.children and e.children[1]
	local thumb = e and e.children and e.children[2]
	local commit_step = drag_state.target_step
	local _, total, target_step, ratio = timeline_target_from_element(e)
	if total > 0 and target_step ~= nil then
		commit_step = target_step
	end
	drag_state.active = false
	drag_state.target_step = nil
	drag_state.target_index = nil
	if thumb then apply_timeline_visuals(e, line, thumb, ratio) end
	if commit_step ~= nil and MP.REPLAY and MP.REPLAY.seek_to then
		local ok, err = MP.REPLAY.seek_to(commit_step)
		if not ok and err then set_notice(err) end
	end
	update_display()
end

local function bind_slider_drag_handlers(node)
	if type(node) ~= "table" or node._mp_timeline_bound then return end
	node._mp_timeline_bound = true
	node.drag = noop_drag
	node.stop_drag = commit_timeline_scrub
end

G.FUNCS.mp_replay_timeline_update = function(e)
	local line = e and e.children and e.children[1]
	local thumb = e and e.children and e.children[2]
	if not thumb then return end
	if e.states and e.states.drag then e.states.drag.can = true end
	if thumb.states and thumb.states.drag then thumb.states.drag.can = true end
	bind_slider_drag_handlers(e)
	bind_slider_drag_handlers(thumb)

	local drag_target = G and G.CONTROLLER and G.CONTROLLER.dragging and G.CONTROLLER.dragging.target
	if drag_target and (drag_target == e or drag_target == line or drag_target == thumb) then
		local index, _, target_step, ratio = timeline_target_from_element(e)
		drag_state.active = true
		drag_state.target_step = target_step
		drag_state.target_index = index
		apply_timeline_visuals(e, line, thumb, ratio)
		update_display()
		return
	end

	if drag_state.active then
		commit_timeline_scrub(e)
	end

	local replay = MP.REPLAY
	local current, total = 0, 0
	if replay and replay.step_sequences and replay.restore_pending
		and (replay._queued_seek_step ~= nil or replay._restoring_step ~= nil) then
		local ordered = replay.step_sequences()
		local target_seq = replay._queued_seek_step or replay._restoring_step
		total = ordered and #ordered or 0
		for i = 1, total do
			if ordered[i] <= target_seq then
				current = i
			end
		end
	elseif replay and replay.step_progress then
		current, total = replay.step_progress()
	end
	apply_timeline_visuals(e, line, thumb, total > 0 and (current / total) or 0)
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
		local baking = MP.REPLAY_BAKER and MP.REPLAY_BAKER.active
		local active = MP.REPLAY and MP.REPLAY.is_playing
			and MP.SPECTATOR and MP.SPECTATOR.is_spectating
			and G and G.STAGE == G.STAGES.RUN
		if baking then
			if G and G.mp_replay_bar then
				MP.UI.hide_replay_viewport()
			end
			if MP.UI.show_replay_bake_overlay and not (MP.REPLAY_BAKER.is_pumping and MP.REPLAY_BAKER.is_pumping()) then
				MP.UI.show_replay_bake_overlay()
			end
		elseif active then
			MP.UI.show_replay_viewport()
		elseif G and G.mp_replay_bar then
			MP.UI.hide_replay_viewport()
		end
	end, 25)
end
