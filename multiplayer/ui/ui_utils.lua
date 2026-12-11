MP.UI.UTILS = {}
local BALATRO = MP.PLATFORM and MP.PLATFORM.BALATRO or {}

-- Creates a text node
function MP.UI.UTILS.create_text_node(text, config)
	config = config or {}
	config.text = text
	return { n = G.UIT.T, config = config }
end

-- Creates a row container
function MP.UI.UTILS.create_row(config, nodes)
	config = config or {}
	return { n = G.UIT.R, config = config, nodes = nodes or {} }
end

-- Creates a column container
local function create_column(config, nodes)
	config = config or {}
	return { n = G.UIT.C, config = config, nodes = nodes or {} }
end

MP.UI.UTILS.create_column = create_column

-- Safely localizes a key, returning fallback if missing or unresolved.
function MP.UI.UTILS.safe_localize(key, fallback)
	if type(localize) ~= "function" then
		return fallback
	end
	local ok, result = pcall(localize, key)
	if ok and type(result) == "string" and result ~= "" and result ~= key and result ~= "ERROR" then
		return result
	end
	return fallback
end

function MP.UI.create_spacer(size, row)
	size = size or 0.2

	return row and {
		n = G.UIT.R,
		config = {
			align = "cm",
			minh = size,
		},
		nodes = {},
	} or {
		n = G.UIT.C,
		config = {
			align = "cm",
			minw = size,
		},
		nodes = {},
	}
end

function MP.UI.UTILS.resolve_enabled_flag(args)
	local enabled_table = args.enabled_ref_table or {}
	return enabled_table[args.enabled_ref_value]
end

-- Creates an object node
function MP.UI.UTILS.create_object_node(object, config)
	config = config or {}
	config.object = object
	return { n = G.UIT.O, config = config }
end

local TEAM_ROW_BLIND_ICON = {
	Small = { icon_kind = "small", blind_key = "bl_small", label_key = "k_mp_team_ready_row_Small", fallback = "Small Blind" },
	Big = { icon_kind = "big", blind_key = "bl_big", label_key = "k_mp_team_ready_row_Big", fallback = "Big Blind" },
	Boss = { icon_kind = "random", label_key = "k_mp_team_ready_row_Boss", fallback = "Boss Blind" },
}

local STATIC_BLIND_ICON = {
	small = { atlas = "blind_chips", pos = { x = 0, y = 0 } },
	big = { atlas = "blind_chips", pos = { x = 0, y = 1 } },
	random = { atlas = "blind_chips", pos = { x = 0, y = 30 } },
	pvp = { atlas = "mp_player_blind_col", pos = { x = 0, y = 22 } },
}

local function split_location(location_str)
	local location = tostring(location_str or "")
	local split_location, split_value = location:match("^([^-]+)%-(.*)$")
	if split_location then
		return split_location, split_value or ""
	end
	return location, ""
end

local function get_dictionary_value(key)
	return G.localization.misc.dictionary[key]
end

local function get_localized_blind_name(blind_key, fallback)
	if not blind_key or blind_key == "" then
		return fallback
	end

	local loc_name = localize and localize({ type = "name_text", key = blind_key, set = "Blind" }) or "ERROR"
	if loc_name ~= "ERROR" then
		return loc_name
	end

	local blind_def = (G and G.P_BLINDS and G.P_BLINDS[blind_key]) or nil
	return (blind_def and blind_def.name) or fallback or blind_key
end

local function text_mentions_pvp(value)
	local text = tostring(value or ""):lower()
	return text ~= "" and text:find("pvp", 1, true) ~= nil
end

local function is_pvp_blind_identity(blind_value, options)
	local value = tostring(blind_value or ""):lower()
	if value == "bl_mp_nemesis" or value == "pvp" or value == "bl_pvp" or value == "pvp blind" then
		return true
	end

	local opts = options or {}
	if opts.location_type == "loc_ready" then
		return true
	end

	return opts.location_type == "loc_playing"
		and (text_mentions_pvp(opts.fallback_text) or text_mentions_pvp(opts.full_text))
end

local function get_team_row_label(row_key)
	local icon_spec = TEAM_ROW_BLIND_ICON[row_key]
	if not icon_spec then
		return tostring(row_key or "")
	end
	return get_dictionary_value(icon_spec.label_key) or icon_spec.fallback
end

local function get_icon_location_prefix(location_type, icon_spec)
	if location_type == "loc_ready" and icon_spec and icon_spec.icon_kind == "pvp" then
		local ready_text = get_dictionary_value(location_type)
		local prefix = ready_text and ready_text:gsub("%s*[Pp][Vv][Pp]%s*$", "") or nil
		if prefix and prefix ~= "" and prefix ~= ready_text then
			return prefix .. " "
		end
		return "Ready for "
	end
	if location_type == "loc_selecting" and icon_spec then
		local selecting_text = get_dictionary_value(location_type) or "Selecting"
		local prefix = selecting_text:gsub("%s*[Aa]%s+[Bb]lind%s*$", "")
		return prefix ~= "" and prefix or selecting_text
	end
	if location_type == "loc_ready_for_team_row" then
		return get_dictionary_value(location_type) or "Ready for "
	end
	if location_type == "loc_ready_to_skip_for_team_row" then
		return get_dictionary_value(location_type) or "ready to skip "
	end
	return get_dictionary_value(location_type) or location_type or "Unknown"
end

local function get_pvp_display_blind_key(options)
	local opts = options or {}
	if opts.pvp_blind_key then
		return opts.pvp_blind_key
	end
	if opts.player and opts.player.blind_col and MP.UTILS and MP.UTILS.blind_col_numtokey then
		return MP.UTILS.blind_col_numtokey(opts.player.blind_col)
	end
	if MP.GAME and MP.UTILS and MP.UTILS.get_pvp_blind_key then
		return MP.UTILS.get_pvp_blind_key()
	end
	return nil
end

local function get_boss_display_blind_key()
	local boss_key = (G and G.GAME and G.GAME.round_resets and G.GAME.round_resets.blind_choices and G.GAME.round_resets.blind_choices["Boss"]) or nil
	if boss_key and boss_key ~= "bl_mp_nemesis" and (G and G.P_BLINDS and G.P_BLINDS[boss_key]) then
		return boss_key
	end
	return nil
end

local function resolve_blind_icon_spec(blind_value, options)
	if is_pvp_blind_identity(blind_value, options) then
		return {
			icon_kind = "pvp",
			pvp_blind_key = get_pvp_display_blind_key(options),
			icon_label = "PvP",
		}
	end

	if not blind_value or blind_value == "" then
		return nil
	end

	local team_icon = TEAM_ROW_BLIND_ICON[blind_value]
	if team_icon then
		local boss_blind_key = blind_value == "Boss" and get_boss_display_blind_key() or nil
		return {
			icon_kind = boss_blind_key and nil or team_icon.icon_kind,
			blind_key = boss_blind_key or team_icon.blind_key,
			icon_label = get_team_row_label(blind_value),
		}
	end

	if blind_value:match("^bl_") then
		local blind_def = (G and G.P_BLINDS and G.P_BLINDS[blind_value]) or nil
		if blind_def then
			return {
				blind_key = blind_value,
				icon_label = get_localized_blind_name(blind_value, blind_def.name),
			}
		end
	end

	return nil
end

function MP.UI.UTILS.resolve_location_display(location_str, fallback_text, options)
	local full_text = fallback_text
	if MP.UTILS and MP.UTILS.resolve_location_text then
		local _, resolved_text = MP.UTILS.resolve_location_text(location_str)
		full_text = resolved_text
	end
	full_text = full_text or "Unknown"

	local location_type, blind_value = split_location(location_str)
	local icon_options = {}
	for key, value in pairs(options or {}) do
		icon_options[key] = value
	end
	icon_options.location_type = location_type
	icon_options.fallback_text = fallback_text
	icon_options.full_text = full_text
	local icon_spec = resolve_blind_icon_spec(blind_value, icon_options)
	if not icon_spec then
		return {
			raw_location = location_str,
			location_type = location_type,
			blind_value = blind_value,
			text = full_text,
			full_text = full_text,
		}
	end

	local prefix_text = get_icon_location_prefix(location_type, icon_spec)
	return {
		raw_location = location_str,
		location_type = location_type,
		blind_value = blind_value,
		text = prefix_text,
		full_text = full_text,
		icon_kind = icon_spec.icon_kind,
		blind_key = icon_spec.blind_key,
		pvp_blind_key = icon_spec.pvp_blind_key,
		icon_label = icon_spec.icon_label,
	}
end

function MP.UI.UTILS.create_location_blind_icon_object(location_display, size)
	local display = location_display or {}
	local icon_size = size or 0.45
	local atlas_key
	local pos

	if display.icon_kind == "pvp" then
		local pvp_blind = display.pvp_blind_key and (G and G.P_BLINDS and G.P_BLINDS[display.pvp_blind_key]) or nil
		atlas_key = "player_blind_col"
		pos = pvp_blind and pvp_blind.pos or nil
	end

	if display.blind_key and display.blind_key ~= "bl_mp_nemesis" then
		local blind_def = (G and G.P_BLINDS and G.P_BLINDS[display.blind_key]) or nil
		if blind_def then
			atlas_key = blind_def.atlas or "blind_chips"
			pos = blind_def.pos
		end
	end

	if not (atlas_key and pos) then
		local static_icon = STATIC_BLIND_ICON[display.icon_kind or ""]
		if static_icon then
			atlas_key = static_icon.atlas
			pos = static_icon.pos
		end
	end

	return MP.UI.BlindChip and MP.UI.BlindChip.create_animated
		and MP.UI.BlindChip.create_animated(atlas_key, pos, icon_size, { shadow_height = 0.05 * icon_size })
		or nil
end

function MP.UI.UTILS.replace_config_object(uie, next_object, options)
	options = options or {}
	if not (uie and uie.config and next_object) then
		return false
	end

	local previous_object = uie.config.object
	uie.config.object = next_object
	next_object.parent = uie

	if previous_object and previous_object ~= next_object and previous_object.remove then
		previous_object:remove()
	end

	if options.recalculate_object ~= false and next_object.recalculate then
		next_object:recalculate()
	end
	if options.recalculate_uie and uie.recalculate then
		uie:recalculate()
	end

	local recalculate_target = options.recalculate_target
	if recalculate_target and recalculate_target.recalculate then
		recalculate_target:recalculate()
	elseif options.recalculate_ui_box ~= false and uie.UIBox and uie.UIBox.recalculate then
		uie.UIBox:recalculate()
	end

	return true
end

local function build_overlay_message_rows(message)
	local message_table = MP.UTILS.string_split(message, "\n")
	local message_rows = {
		MP.UI.UTILS.create_row({ align = "cm", padding = 0.2 }, {
			MP.UI.UTILS.create_text_node("MULTIPLAYER", {
				scale = 0.8,
				colour = G.C.UI.TEXT_LIGHT,
			}),
		}),
	}

	for _, v in ipairs(message_table) do
		table.insert(
			message_rows,
			MP.UI.UTILS.create_row({ align = "cm", padding = 0.1 }, {
				MP.UI.UTILS.create_text_node(v, {
					scale = 0.6,
					colour = G.C.UI.TEXT_LIGHT,
				}),
			})
		)
	end

	return message_rows
end

local function open_overlay_message_rows(message_rows, no_back)
	BALATRO.set_paused(true)

	BALATRO.open_overlay_menu({
		definition = create_UIBox_generic_options({
			no_back = no_back,
			no_esc = no_back,
			contents = {
				create_column({ align = "cm", padding = 0.2 }, message_rows),
			},
		}),
	})
end

--- Overlay with a DynaText countdown timer
--- @param message string Static message lines (newline-separated)
--- @param countdown_table table Table with a "display" key that gets updated externally
--- @param no_back boolean If true, disables back/esc buttons
function MP.UI.UTILS.overlay_message_countdown(message, countdown_table, no_back)
	local message_rows = build_overlay_message_rows(message)

	-- Countdown row using DynaText with ref_table for live updates
	table.insert(
		message_rows,
		MP.UI.UTILS.create_row({ align = "cm", padding = 0.2 }, {
			MP.UI.UTILS.create_object_node(
				DynaText({
					string = {{ ref_table = countdown_table, ref_value = "display" }},
					colours = { G.C.UI.TEXT_LIGHT },
					shadow = true,
					silent = true,
					scale = 0.7,
					pop_in = 0,
				})
			),
		})
	)

	open_overlay_message_rows(message_rows, no_back)
end

-- Localizes a game location string (e.g. "loc_playing-bl_small" -> "Playing Small Blind")
function MP.UI.localize_location(location_str)
	local _, location_text = MP.UTILS.resolve_location_text(location_str)
	return location_text
end

-- Overlay message helper
function MP.UI.UTILS.overlay_message(message, no_back)
	local main_menu_play_ui = MP.UI and MP.UI.MAIN_MENU_PLAY or nil
	if
		main_menu_play_ui
		and main_menu_play_ui.is_browse_lobbies_overlay_open
		and main_menu_play_ui.is_browse_lobbies_overlay_open()
		and main_menu_play_ui.show_browse_lobbies_notice
		and main_menu_play_ui.show_browse_lobbies_notice(message)
	then
		return
	end

	open_overlay_message_rows(build_overlay_message_rows(message), no_back)
end

local function normalize_button_label(label)
	if type(label) == "table" then
		return label
	end
	if label == nil then
		return {}
	end
	return { tostring(label) }
end

function MP.UI.Disableable_Button(args)
	local enabled = MP.UI.UTILS.resolve_enabled_flag(args)
	args.colour = args.colour or G.C.RED
	args.text_colour = args.text_colour or G.C.UI.TEXT_LIGHT
	args.disabled_text = args.disabled_text or args.label
	args.label = normalize_button_label(not enabled and args.disabled_text or args.label)

	local button_component = UIBox_button(args)
	local button_node = button_component.nodes[1]
	local text_node = button_node.nodes[1].nodes[1]

	button_node.config.button = enabled and args.button or nil
	button_node.config.hover = enabled
	button_node.config.shadow = enabled
	button_node.config.colour = enabled and args.colour or G.C.UI.BACKGROUND_INACTIVE
	text_node.colour = enabled and args.text_colour or G.C.UI.TEXT_INACTIVE
	text_node.shadow = enabled
	return button_component
end

function MP.UI.Disableable_Option_Cycle(args)
	local enabled = MP.UI.UTILS.resolve_enabled_flag(args)
	local cycle_args = {}
	for key, value in pairs(args or {}) do
		cycle_args[key] = value
	end
	if args then
		args._mp_effective_cycle_args = cycle_args
	end

	if not enabled then
		cycle_args.options = { cycle_args.options[cycle_args.current_option] }
		cycle_args.current_option = 1
	end

	return create_option_cycle(cycle_args)
end

function MP.UI.Disableable_Toggle(args)
	local enabled = MP.UI.UTILS.resolve_enabled_flag(args)

	local toggle_component = create_toggle(args)
	local toggle_node = toggle_component.nodes[2].nodes[1].nodes[1]

	toggle_node.config.id = args.id
	toggle_node.config.button = enabled and "toggle_button" or nil
	toggle_node.config.button_dist = enabled and 0.2 or nil
	toggle_node.config.hover = enabled and true or false
	toggle_node.config.toggle_callback = enabled and args.callback or nil
	return toggle_component
end

function MP.UI.BackgroundGrouping(text, nodes, config)
	config = config or {}
	config.text_scale = config.text_scale or 0.33
	return {
		n = config.col and G.UIT.C or G.UIT.R,
		config = { align = "cm", padding = 0.05, r = 0.1, colour = G.C.UI.TRANSPARENT_DARK },
		nodes = {
			{ n = G.UIT.R, config = { align = "cm" }, nodes = nodes },
			{
				n = G.UIT.R,
				config = { align = "cm", padding = 0.05 },
				nodes = {
					{
						n = G.UIT.T,
						config = { text = text, colour = lighten(G.C.L_BLACK, 0.5), scale = config.text_scale },
					},
				},
			},
		},
	}
end

MP.UI.BlindChip = {}

-- Creates a blind AnimatedSprite with dissolve shader steps and mp/vanilla atlas fallbacks.
function MP.UI.BlindChip.create_animated(atlas_key, pos, size, opts)
	opts = opts or {}
	local sprite_size = size or 1.4
	local get_atlas = BALATRO.get_animation_atlas
	local atlas = get_atlas and atlas_key and get_atlas(atlas_key) or nil
	if not atlas and atlas_key == "player_blind_col" and get_atlas then
		atlas = get_atlas("mp_player_blind_col")
	elseif not atlas and atlas_key == "mp_player_blind_col" and get_atlas then
		atlas = get_atlas("player_blind_col")
	end
	if not atlas and opts.fallback_atlas and get_atlas then
		atlas = get_atlas(opts.fallback_atlas)
	end
	local sprite_ctor = BALATRO.create_animated_sprite or (type(AnimatedSprite) == "function" and AnimatedSprite)
	if not (atlas and pos and sprite_ctor) then
		return nil
	end
	local blind_chip = sprite_ctor(0, 0, sprite_size, sprite_size, atlas, pos)
	if blind_chip and blind_chip.define_draw_steps then
		blind_chip:define_draw_steps({
			{ shader = "dissolve", shadow_height = opts.shadow_height or 0.05 },
			{ shader = "dissolve" },
		})
	end
	return blind_chip
end

function MP.UI.BlindChip.custom(atlas, x, y)
	return MP.UI.BlindChip.create_animated(atlas, { x = x, y = y }, 1.4)
end

function MP.UI.BlindChip.small()
	return MP.UI.BlindChip.custom("blind_chips", 0, 0)
end

function MP.UI.BlindChip.big()
	return MP.UI.BlindChip.custom("blind_chips", 0, 1)
end

function MP.UI.BlindChip.random()
	return MP.UI.BlindChip.custom("blind_chips", 0, 30)
end

function MP.UI.BlindChip.pvp()
	return MP.UI.BlindChip.custom("mp_player_blind_col", 0, 22)
end

function MP.UI.UTILS.get_page_count(item_count, page_size)
	return math.max(1, math.ceil((tonumber(item_count) or 0) / page_size)), page_size
end

function MP.UI.UTILS.get_runtime_page(runtime, field)
	return math.max(1, math.floor(tonumber(runtime and runtime[field or "players_page"]) or 1))
end

function MP.UI.UTILS.set_runtime_page(runtime, page, field)
	if runtime then
		runtime[field or "players_page"] = math.max(1, math.floor(tonumber(page) or 1))
	end
end

function MP.UI.UTILS.clamp_runtime_page(runtime, page_count, field)
	local page = math.min(MP.UI.UTILS.get_runtime_page(runtime, field), page_count)
	MP.UI.UTILS.set_runtime_page(runtime, page, field)
	return page
end

function MP.UI.UTILS.wrap_page(page, page_count)
	if page_count <= 1 then
		return 1
	end
	return ((page - 1) % page_count) + 1
end

-- Builds a standardized "< page / page_count >" pagination row.
function MP.UI.UTILS.create_pager(spec)
	spec = spec or {}
	local page = tonumber(spec.page) or 1
	local page_count = tonumber(spec.page_count) or 1
	if page_count <= 1 and not spec.show_single_page then
		return nil
	end

	local gap = spec.gap or 0.08
	local label_text = spec.text or (tostring(page) .. "/" .. tostring(page_count))
	local make_button = spec.button_builder
	if not make_button then
		if spec.use_row_layout and MP.UI.ROW_LAYOUT and MP.UI.ROW_LAYOUT.create_button_from_spec then
			make_button = function(btn)
				return MP.UI.ROW_LAYOUT.create_button_from_spec(btn)
			end
		else
			make_button = function(btn)
				return create_column({ align = "cm", padding = btn.col_padding or 0 }, {
					UIBox_button(btn),
				})
			end
		end
	end

	local function nav_btn(label, button, colour)
		return make_button({
			label = { label },
			button = button,
			minw = spec.button_minw or 0.52,
			minh = spec.button_minh or 0.34,
			scale = spec.button_scale or 0.38,
			colour = colour,
			hover = true,
			shadow = spec.button_shadow == nil and true or spec.button_shadow,
		})
	end

	return {
		n = G.UIT.R,
		config = { align = "cm", padding = spec.padding or 0.02, minw = spec.row_minw, colour = spec.row_colour or G.C.CLEAR },
		nodes = {
			nav_btn("<", spec.prev_button, spec.prev_colour or G.C.RED),
			{ n = G.UIT.B, config = { w = gap, h = 0.01 } },
			create_column({
				align = "cm",
				minw = spec.label_minw or 1.0,
				minh = spec.label_minh,
				padding = spec.label_padding or 0.02,
				r = spec.tray_r,
				colour = spec.tray_colour or G.C.CLEAR,
				line_emboss = spec.tray_emboss,
			}, {
				MP.UI.UTILS.create_text_node(label_text, {
					scale = spec.text_scale or 0.35,
					colour = spec.text_colour or (G and G.C and G.C.UI and G.C.UI.TEXT_LIGHT) or (G and G.C and G.C.WHITE),
					shadow = true,
				}),
			}),
			{ n = G.UIT.B, config = { w = gap, h = 0.01 } },
			nav_btn(">", spec.next_button, spec.next_colour or G.C.GREEN),
		},
	}
end
