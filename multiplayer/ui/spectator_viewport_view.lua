MP.UI = MP.UI or {}


local function get_alive_players()
	if MP.SPECTATOR and MP.SPECTATOR.get_spectatable_players then
		return MP.SPECTATOR.get_spectatable_players()
	end
	return {}
end

local function get_target_index(alive_players, target_id)
	for i, player in ipairs(alive_players) do
		if player.id == target_id then
			return i
		end
	end
	return 1
end

local function bring_to_front(uibox)
	local ui_boxes = G and G.I and G.I.UIBOX or nil
	if not (ui_boxes and uibox) then return end
	local count = #ui_boxes
	if count == 0 or ui_boxes[count] == uibox then return end
	for i = count - 1, 1, -1 do
		if ui_boxes[i] == uibox then
			table.remove(ui_boxes, i)
			ui_boxes[count] = uibox
			break
		end
	end
end

-- Final placements for the two switcher parts, recorded with the F4 UI Mover
-- tool and baked in here. Both anchor to MP.shared (the phantom joker area)
-- with middle horizontal alignment, so X stays at the area's exact center;
-- Y values are the user's tuned placement.
local SWITCHER_PART_DEFAULTS = {
	name = { align = "tm", offset = { x = 0, y = 3.76 } },
	arrows = { align = "bm", offset = { x = 0, y = 1.3 } },
}

local function build_spectator_name_definition(target_player_id, target_username)
	local alive = get_alive_players()
	local current = #alive > 0 and alive[get_target_index(alive, target_player_id)] or nil
	local name = (current and (current.username or "Player"))
		or target_username
		or (MP.SPECTATOR and MP.SPECTATOR.target_username)
		or "Player"

	return {
		n = G.UIT.ROOT,
		config = { align = "cm", padding = 0.02, colour = G.C.CLEAR },
		nodes = {
			{
				n = G.UIT.R,
				config = { align = "cm" },
				nodes = {
					{
						n = G.UIT.C,
						config = { align = "cm", minw = 2.6, minh = 0.6, r = 0.1, padding = 0.05, colour = G.C.PURPLE, emboss = 0.1, shadow = true, hover = true, can_collide = true },
						nodes = {
							{
								n = G.UIT.O,
								config = {
									object = DynaText({
										string = name,
										colours = { G.C.UI.TEXT_LIGHT },
										pop_in = 0,
										pop_in_rate = 8,
										reset_pop_in = true,
										shadow = true,
										float = true,
										silent = true,
										bump = true,
										scale = 0.45,
										-- Shrink long names to fit the fixed panel instead
										-- of letting the panel grow with the text.
										maxw = 2.4,
										non_recalc = true,
									}),
								},
							},
						},
					},
				},
			},
		},
	}
end

local function build_spectator_arrows_definition()
	local function cycle_arrow(label, button_name)
		return {
			n = G.UIT.C,
			config = { align = "cm", r = 0.1, minw = 0.7, minh = 0.6, hover = true, colour = G.C.PURPLE, shadow = true, button = button_name },
			nodes = {
				{ n = G.UIT.T, config = { text = label, scale = 0.45, colour = G.C.UI.TEXT_LIGHT } },
			},
		}
	end

	return {
		n = G.UIT.ROOT,
		config = { align = "cm", padding = 0.02, colour = G.C.CLEAR },
		nodes = {
			{
				n = G.UIT.R,
				config = { align = "cm" },
				nodes = {
					cycle_arrow("<", "mp_spectator_prev_target"),
					{ n = G.UIT.B, config = { w = 0.9, h = 0.01 } },
					cycle_arrow(">", "mp_spectator_next_target"),
				},
			},
		},
	}
end

local function spectator_switcher_major()
	return (MP and MP.shared) or G.jokers or G.consumeables or G.ROOM_ATTACH
end

local function create_spectator_part_box(definition, part)
	local defaults = SWITCHER_PART_DEFAULTS[part]
	return UIBox({
		definition = definition,
		config = {
			align = defaults.align,
			offset = { x = defaults.offset.x, y = defaults.offset.y },
			major = spectator_switcher_major(),
			bond = "Weak",
		},
	})
end

MP.UI.bring_to_front = bring_to_front

function MP.UI.bring_spectator_bars_to_front()
	bring_to_front(G.mp_spectator_bar)
	bring_to_front(G.mp_spectator_bar_arrows)
end

function MP.UI.show_spectator_viewport(target_player_id, target_username)
	if not (G and G.STAGE == G.STAGES.RUN and (G.jokers or G.ROOM_ATTACH)) then
		return
	end

	target_player_id = target_player_id or (MP.SPECTATOR and MP.SPECTATOR.target_player_id)
	target_username = target_username or (MP.SPECTATOR and MP.SPECTATOR.target_username)

	local alive = get_alive_players()
	if #alive == 0 and not (target_player_id and target_player_id ~= "") then
		return
	end

	if G.mp_spectator_bar and not G.mp_spectator_bar.REMOVED
		and MP.UI.spectator_viewport_target_id == target_player_id then
		MP.UI.bring_spectator_bars_to_front()
		return
	end

	MP.UI.hide_spectator_viewport()

	G.mp_spectator_bar = create_spectator_part_box(build_spectator_name_definition(target_player_id, target_username), "name")
	G.mp_spectator_bar_arrows = create_spectator_part_box(build_spectator_arrows_definition(), "arrows")
	MP.UI.spectator_viewport_target_id = target_player_id

	MP.UI.bring_spectator_bars_to_front()
end

function MP.UI.hide_spectator_viewport()
	for _, bar in ipairs({ G.mp_spectator_bar, G.mp_spectator_bar_arrows }) do
		if bar then
			pcall(function()
				bar:remove()
			end)
		end
	end
	G.mp_spectator_bar = nil
	G.mp_spectator_bar_arrows = nil
	MP.UI.spectator_viewport_target_id = nil
end

-- Spectator target cycling (name and < > buttons)

G.FUNCS = G.FUNCS or {}

local function cycle_spectator_target(delta)
	local alive = get_alive_players()
	if #alive == 0 then
		return
	end

	local current_target_id = (MP.SPECTATOR and MP.SPECTATOR.queued_watch and MP.SPECTATOR.queued_watch.id)
		or (MP.SPECTATOR and MP.SPECTATOR.target_player_id)
	local current_index = get_target_index(alive, current_target_id)
	local target = alive[((current_index - 1 + delta) % #alive) + 1]
	if not target or (current_target_id == target.id) then
		return
	end
	if MP.SPECTATOR and MP.SPECTATOR.start_spectating then
		MP.SPECTATOR.start_spectating(target.id, target.username)
	end
end

function G.FUNCS.mp_spectator_prev_target()
	cycle_spectator_target(-1)
end

function G.FUNCS.mp_spectator_next_target()
	cycle_spectator_target(1)
end

local disabled_input_nodes = setmetatable({}, { __mode = "k" })

local INTERACTABLE_STATES = { "collide", "click", "hover" }

local function disable_node_input(node)
	if not (node and node.states) then
		return
	end
	if disabled_input_nodes[node] == nil then
		local previous = {}
		for _, state_name in ipairs(INTERACTABLE_STATES) do
			local state = node.states[state_name]
			if state then
				previous[state_name] = state.can
				state.can = false
			end
		end
		disabled_input_nodes[node] = previous
	else
		for _, state_name in ipairs(INTERACTABLE_STATES) do
			local state = node.states[state_name]
			if state and state.can then
				state.can = false
			end
		end
	end
end

local function is_deck_inspect_ui(box)
	if not (box and G and G.deck) then
		return false
	end
	local children = G.deck.children
	if children and (box == children.view_deck or box == children.peek_deck or box == children.area_uibox) then
		return true
	end
	return box.config and box.config.major == G.deck
end

local SPECTATOR_HUD_BUTTONS = {
	run_info = true,
	options = true,
	lobby_info = true,
}

local function is_spectator_hud_button(node)
	if not (node and node.config) then
		return false
	end
	if SPECTATOR_HUD_BUTTONS[node.config.button] then
		return true
	end
	local owner = node.config.button_UIE
	return owner and owner.config and SPECTATOR_HUD_BUTTONS[owner.config.button]
end

local function restrict_hud_buttons(node)
	if not node then
		return
	end
	if node.config and (node.config.button or node.config.button_UIE) and not is_spectator_hud_button(node) then
		disable_node_input(node)
	end
	if node.children then
		for _, child in pairs(node.children) do
			restrict_hud_buttons(child)
		end
	end
end

local function is_spectator_or_replay_input_blocked()
	return not (G and G.OVERLAY_MENU)
		and MP ~= nil
		and ((MP.SPECTATOR and MP.SPECTATOR.is_spectating) or (MP.REPLAY and MP.REPLAY.is_playing))
end

local function ensure_third_party_spectator_guards()
	if Handy and not Handy._mp_spectator_guarded then
		Handy._mp_spectator_guarded = true
		if Handy.controller and type(Handy.controller.should_prevent) == "function" then
			local orig_should_prevent = Handy.controller.should_prevent
			Handy.controller.should_prevent = function(...)
				if is_spectator_or_replay_input_blocked() then
					return true
				end
				return orig_should_prevent(...)
			end
		end
		if type(Handy.is_in_run) == "function" then
			local orig_is_in_run = Handy.is_in_run
			Handy.is_in_run = function(...)
				if is_spectator_or_replay_input_blocked() then
					return false
				end
				return orig_is_in_run(...)
			end
		end
	end

	local dp_core = package and package.loaded and package.loaded["debugplus.core"]
	if dp_core and not dp_core._mp_spectator_guarded then
		dp_core._mp_spectator_guarded = true
		for _, fn_name in ipairs({ "handleKeys", "handleSpawn" }) do
			local orig_fn = dp_core[fn_name]
			if type(orig_fn) == "function" then
				dp_core[fn_name] = function(...)
					if is_spectator_or_replay_input_blocked() then
						return
					end
					return orig_fn(...)
				end
			end
		end
	end
end

local function restore_bar_interactable_states(bar)
	if not (bar and bar.states) then
		return
	end
	for _, state_name in ipairs(INTERACTABLE_STATES) do
		local state = bar.states[state_name]
		if state and not state.can then
			state.can = true
		end
	end
end

local function isolate_spectator_input()
	ensure_third_party_spectator_guards()
	if not G or G.OVERLAY_MENU then
		return
	end
	if G.I and G.I.UIBOX then
		local dbg_overlay = MP and MP.TESTING and MP.TESTING.SPECTATOR_DEBUGGER and MP.TESTING.SPECTATOR_DEBUGGER.overlay_node or nil
		for _, box in ipairs(G.I.UIBOX) do
			if
				box ~= G.mp_spectator_bar
				and box ~= G.mp_spectator_bar_arrows
				and box ~= G.mp_replay_bar
				and box ~= G.mp_replay_bake_overlay
				and box ~= dbg_overlay
				and box ~= G.HUD
				and not is_deck_inspect_ui(box)
			then
				disable_node_input(box)
			end
		end
	end
	if G.I and G.I.CARDAREA then
		for _, area in ipairs(G.I.CARDAREA) do
			if area ~= G.deck then
				disable_node_input(area)
			end
		end
	end
	restore_bar_interactable_states(G.mp_spectator_bar)
	restore_bar_interactable_states(G.mp_spectator_bar_arrows)
	restore_bar_interactable_states(G.mp_replay_bar)
	restore_bar_interactable_states(G.mp_replay_bake_overlay)
	restore_bar_interactable_states(G.HUD)
	if G.HUD and G.HUD.UIRoot then
		restrict_hud_buttons(G.HUD.UIRoot)
	end
end

function MP.UI.restore_spectator_input()
	for node, previous in pairs(disabled_input_nodes) do
		if node and not node.REMOVED and node.states then
			for _, state_name in ipairs(INTERACTABLE_STATES) do
				local state = node.states[state_name]
				if state and previous[state_name] ~= nil then
					state.can = previous[state_name]
				end
			end
		end
	end
	disabled_input_nodes = setmetatable({}, { __mode = "k" })
end

if MP.GAME_UPDATE_CYCLE and MP.GAME_UPDATE_CYCLE.register_after then
	MP.GAME_UPDATE_CYCLE.register_after("mp.ui.spectator_viewport", function()
		if MP.SPECTATOR and MP.SPECTATOR.is_spectating and G and G.STAGE == G.STAGES.RUN then
			isolate_spectator_input()
			local offline_replay = MP.REPLAY and MP.REPLAY.is_playing
			if not offline_replay then
				if MP.SPECTATOR.flush_queued_watch then
					MP.SPECTATOR.flush_queued_watch()
				end
				if MP.SPECTATOR.flush_pending_snapshot then
					MP.SPECTATOR.flush_pending_snapshot()
				end
				if MP.SPECTATOR.ensure_target_valid then
					MP.SPECTATOR.ensure_target_valid()
				end
			end
			if MP.CANONICAL_STATE and MP.CANONICAL_STATE.flush_deferred_areas then
				MP.CANONICAL_STATE.flush_deferred_areas()
			end
			if MP.REPLAY_EXECUTOR then
				MP.REPLAY_EXECUTOR.drain()
			end
			if MP.SPECTATOR.ensure_post_pack_ui then
				MP.SPECTATOR.ensure_post_pack_ui()
			end
			if MP.SPECTATOR.remove_stale_eval_surfaces then
				MP.SPECTATOR.remove_stale_eval_surfaces()
			end

			if not offline_replay and (G.jokers or G.consumeables) then
				if not G.mp_spectator_bar or G.mp_spectator_bar.REMOVED then
					MP.UI.show_spectator_viewport(MP.SPECTATOR.target_player_id, MP.SPECTATOR.target_username)
				else
					MP.UI.bring_spectator_bars_to_front()
				end
			end
		elseif not MP.SPECTATOR or not MP.SPECTATOR.is_spectating or not G or G.STAGE ~= G.STAGES.RUN then
			if G and G.mp_spectator_bar then
				MP.UI.hide_spectator_viewport()
			end
			if next(disabled_input_nodes) ~= nil then
				MP.UI.restore_spectator_input()
			end
		end
	end, 20)
end

return MP.UI
