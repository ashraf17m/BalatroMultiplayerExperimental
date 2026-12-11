MP.UI = MP.UI or {}
MP.UI.REPLAY_MENU = MP.UI.REPLAY_MENU or {}

local MENU = MP.UI.REPLAY_MENU
local BALATRO = MP.PLATFORM and MP.PLATFORM.BALATRO or {}
local UI_UTILS = MP.UI and MP.UI.UTILS or {}
local PAGE_SIZE = 5

MENU.library_page = MENU.library_page or 1
MENU.page_replays = MENU.page_replays or {}

local function set_ui_function(name, fn)
	if BALATRO.set_ui_function then
		return BALATRO.set_ui_function(name, fn)
	end
	if G then
		G.FUNCS = G.FUNCS or {}
		G.FUNCS[name] = fn
	end
end

local function ui_colour(key, fallback)
	local ui = G and G.C and G.C.UI or nil
	return (ui and ui[key]) or fallback or (G and G.C and G.C.WHITE) or { 1, 1, 1, 1 }
end

local function button_grey()
	return ui_colour("BACKGROUND_INACTIVE", G and G.C and G.C.GREY)
end

local function tint(colour, delta)
	local base = colour or G.C.BLACK
	if delta and delta < 0 and type(darken) == "function" then
		return darken(base, -delta)
	end
	if delta and delta > 0 and type(lighten) == "function" then
		return lighten(base, delta)
	end
	return base
end

local function text(value, scale, colour)
	local cfg = { scale = scale or 0.4, colour = colour or ui_colour("TEXT_LIGHT"), shadow = true }
	if UI_UTILS.create_text_node then
		return UI_UTILS.create_text_node(tostring(value or ""), cfg)
	end
	cfg.text = tostring(value or "")
	return { n = G.UIT.T, config = cfg }
end

local function row(nodes, align, padding, extra)
	local cfg = { align = align or "cl", padding = padding or 0.05 }
	for k, v in pairs(extra or {}) do cfg[k] = v end
	return UI_UTILS.create_row and UI_UTILS.create_row(cfg, nodes) or { n = G.UIT.R, config = cfg, nodes = nodes }
end

local function col(nodes, align, padding, extra)
	local cfg = { align = align or "cm", padding = padding or 0 }
	for k, v in pairs(extra or {}) do cfg[k] = v end
	return UI_UTILS.create_column and UI_UTILS.create_column(cfg, nodes) or { n = G.UIT.C, config = cfg, nodes = nodes }
end

local function button(label, colour, callback, minw, id)
	return col({
		UIBox_button({
			id = id,
			label = { label },
			colour = colour,
			button = callback,
			minw = minw or 1.45,
			minh = 0.62,
			scale = 0.4,
			hover = true,
			shadow = true,
		}),
	}, "cm", 0.04)
end

local function replay_kind(replay)
	if replay.kind then return replay.kind end
	local metadata = replay.metadata or (replay.manifest and replay.manifest.metadata) or {}
	return metadata.kind or "multiplayer"
end

local function replay_metadata(replay)
	return replay.metadata or (replay.manifest and replay.manifest.metadata) or {}
end

local function sp_enabled()
	return MP.RECORDER and MP.RECORDER.singleplayer_recording_enabled
		and MP.RECORDER.singleplayer_recording_enabled() == true
end

local function format_mode(replay)
	local meta = replay_metadata(replay)
	local raw = tostring(meta.game_mode or "")
	if replay_kind(replay) == "singleplayer" or raw == "solo" then
		return "Solo"
	end
	if raw == "" then
		return "Match"
	end
	local key = raw:match("^gamemode_mp_") and raw or ("gamemode_mp_" .. raw)
	local gm = MP.Gamemodes and (MP.Gamemodes[raw] or MP.Gamemodes[key]) or nil
	if type(gm) == "table" and type(gm.name) == "string" and gm.name ~= "" then
		return gm.name
	end
	local clean = raw:gsub("^gamemode_mp_", ""):gsub("_", " ")
	return (clean:gsub("^%l", string.upper))
end

local function format_time(replay)
	local manifest = replay.manifest or {}
	local when = tonumber(replay.completed_at or replay.saved_at or replay.created_at
		or manifest.completed_at or manifest.saved_at or manifest.created_at)
	return (when and when > 0) and os.date("%d %b %H:%M", when) or "Unknown time"
end

local function format_size(bytes)
	local n = tonumber(bytes)
	if not n or n < 0 then
		return "Size N/A"
	end
	if n < 1024 then
		return string.format("%d B", math.floor(n))
	end
	if n < 1024 * 1024 then
		return string.format("%.1f KB", n / 1024)
	end
	return string.format("%.2f MB", n / (1024 * 1024))
end

local function entry_card(title, info_text, buttons, id)
	local empty = not info_text
	return row({
		col({
			row({
				col({
					row({ text(title, 0.4, empty and ui_colour("TEXT_INACTIVE") or ui_colour("TEXT_LIGHT")) }, "cl", 0.02, { maxw = 5.8 }),
					info_text and row({ text(info_text, 0.34, G.C.JOKER_GREY or ui_colour("TEXT_INACTIVE")) }, "cl", 0.02, { maxw = 5.8 }) or nil,
				}, "cl", 0.02, { minw = 5.9 }),
				col({ row(buttons or {}, "cr", 0) }, "cr", 0, { minw = 3.2 }),
			}, "cm", 0.02),
		}, "cm", 0.08, {
			id = id,
			r = 0.08,
			minw = 9.4,
			colour = tint(G.C.BLACK, -0.2),
		}),
	}, "cm", 0.04)
end

local function replay_summary_lines(title, replay)
	local mode = format_mode(replay)
	local when = format_time(replay)
	local size = format_size(replay.size_bytes)
	if title then
		return string.format("%s  -  %s", title, mode), string.format("%s  |  %s", when, size)
	end
	return mode, string.format("%s  |  %s", when, size)
end

local function latest_row(kind, title)
	local manifest = MP.REPLAY_STORE and MP.REPLAY_STORE.latest_info(kind)
	if not manifest then
		return entry_card(title .. "  -  No recording yet", nil, {}, "mp_replay_latest_" .. kind)
	end
	local headline, details = replay_summary_lines(title, {
		manifest = manifest,
		metadata = manifest.metadata,
		kind = kind,
		created_at = manifest.created_at,
		completed_at = manifest.completed_at,
		size_bytes = manifest.size_bytes,
	})
	local watch_cb = kind == "singleplayer" and "mp_replay_watch_latest_sp" or "mp_replay_watch_latest_mp"
	local save_cb = kind == "singleplayer" and "mp_replay_save_latest_sp" or "mp_replay_save_latest_mp"
	return entry_card(headline, details, {
		button("WATCH", G.C.BLUE, watch_cb, 1.45, "mp_replay_watch_latest_" .. kind),
		button("SAVE", G.C.GREEN, save_cb, 1.35, "mp_replay_save_latest_" .. kind),
	}, "mp_replay_latest_" .. kind)
end

local function library_section()
	local all = MP.REPLAY_STORE and MP.REPLAY_STORE.list_saved() or {}
	local enabled = sp_enabled()
	local filtered = {}
	for _, replay in ipairs(all) do
		if replay_kind(replay) ~= "singleplayer" or enabled then
			filtered[#filtered + 1] = replay
		end
	end

	local pages = UI_UTILS.get_page_count and UI_UTILS.get_page_count(#filtered, PAGE_SIZE)
		or math.max(1, math.ceil(#filtered / PAGE_SIZE))
	MENU.library_page = UI_UTILS.clamp_runtime_page
		and UI_UTILS.clamp_runtime_page(MENU, pages, "library_page")
		or math.max(1, math.min(MENU.library_page or 1, pages))

	local start_index = (MENU.library_page - 1) * PAGE_SIZE + 1
	MENU.page_replays = {}
	local rows = {
		row({ text("SAVED REPLAYS", 0.35, G.C.JOKER_GREY or ui_colour("TEXT_INACTIVE")) }, "cl", 0.03),
	}

	for offset = 0, PAGE_SIZE - 1 do
		local replay = filtered[start_index + offset]
		if replay then
			MENU.page_replays[#MENU.page_replays + 1] = replay
			local slot = #MENU.page_replays
			local headline, details = replay_summary_lines(nil, replay)
			rows[#rows + 1] = entry_card(headline, details, {
				button("WATCH", G.C.BLUE, "mp_replay_watch_row_" .. slot, 1.45, "mp_replay_watch_row_" .. slot),
				button("DELETE", G.C.RED, "mp_replay_delete_row_" .. slot, 1.45, "mp_replay_delete_row_" .. slot),
			}, "mp_replay_saved_row_" .. slot)
		end
	end

	if #MENU.page_replays == 0 then
		rows[#rows + 1] = entry_card("No saved replays yet.", nil, {}, "mp_replay_empty_saved")
	end

	if pages > 1 then
		rows[#rows + 1] = UI_UTILS.create_pager and UI_UTILS.create_pager({
			page = MENU.library_page,
			page_count = pages,
			text = MENU.library_page .. " / " .. pages,
			prev_button = "mp_replay_page_prev",
			next_button = "mp_replay_page_next",
			prev_colour = button_grey(),
			next_colour = button_grey(),
			button_minw = 0.75,
			button_minh = 0.62,
			button_scale = 0.4,
			text_scale = 0.38,
			label_padding = 0.1,
			padding = 0.04,
			gap = 0.04,
		}) or row({
			button("<", button_grey(), "mp_replay_page_prev", 0.75),
			col({ text(MENU.library_page .. " / " .. pages, 0.38) }, "cm", 0.1),
			button(">", button_grey(), "mp_replay_page_next", 0.75),
		}, "cm", 0.04)
	end

	return row({
		col(rows, "cm", 0.03, { r = 0.1, minw = 9.7, padding = 0.12, colour = G.C.BLACK, emboss = 0.05 }),
	}, "cm", 0.05)
end

local function recording_toggle()
	local smods = MP.PLATFORM and MP.PLATFORM.SMODS
	local config = smods and smods.get_config and smods.get_config(MP)
	if not config or type(create_toggle) ~= "function" then
		return nil
	end
	config.replay = config.replay or {}
	if config.replay.record_singleplayer == nil then
		config.replay.record_singleplayer = false
	end
	return row({
		create_toggle({
			id = "mp_replay_record_singleplayer_toggle",
			label = "Record single-player runs",
			ref_table = config.replay,
			ref_value = "record_singleplayer",
			callback = function()
				if MP.save_current_config then MP.save_current_config() end
				MENU.library_page = 1
				MENU.open()
			end,
		}),
	}, "cm", 0.05)
end

function MENU.create_overlay()
	local latest_nodes = {
		row({ text("LATEST REPLAY", 0.35, G.C.JOKER_GREY or ui_colour("TEXT_INACTIVE")) }, "cl", 0.03),
		latest_row("multiplayer", "Latest MP"),
	}
	if sp_enabled() then
		latest_nodes[#latest_nodes + 1] = latest_row("singleplayer", "Latest Solo")
	end

	local contents = {
		row({ text("REPLAYS", 0.65, G.C.WHITE or ui_colour("TEXT_LIGHT")) }, "cm", 0.06),
	}
	if MENU.notice and MENU.notice ~= "" then
		contents[#contents + 1] = row({
			col({ text(MENU.notice, 0.38) }, "cm", 0.08, {
				id = "mp_replay_notice_banner",
				r = 0.08,
				minw = 9.7,
				colour = tint(G.C.BLACK, -0.2),
			}),
		}, "cm", 0.04)
	end

	contents[#contents + 1] = row({
		col(latest_nodes, "cm", 0.03, { r = 0.1, minw = 9.7, padding = 0.12, colour = G.C.BLACK, emboss = 0.05 }),
	}, "cm", 0.05)
	contents[#contents + 1] = library_section()

	local toggle_node = recording_toggle()
	if toggle_node then
		contents[#contents + 1] = toggle_node
	end

	return create_UIBox_generic_options({
		back_func = "exit_overlay_menu",
		minw = 9.9,
		padding = 0.12,
		contents = contents,
	})
end

function MENU.open(notice)
	MENU.notice = notice
	local already_open = G and G.OVERLAY_MENU ~= nil
	if already_open and BALATRO.exit_overlay_menu then
		BALATRO.exit_overlay_menu()
	end
	if BALATRO.set_paused then
		BALATRO.set_paused(true)
	end
	if BALATRO.open_overlay_menu then
		BALATRO.open_overlay_menu({
			definition = MENU.create_overlay(),
			config = already_open and { offset = { x = 0, y = 0 } } or nil,
		})
	end
end

function MENU.create_main_menu_button()
	return UIBox_button({
		id = "mp_main_replay",
		label = { "REPLAY" },
		colour = button_grey(),
		button = "mp_replay_open",
		minw = 2.9,
		minh = 1.15,
		scale = 0.5,
		col = true,
	})
end

set_ui_function("mp_replay_open", function()
	MENU.open()
end)

local function start_playback(loader, arg, fallback_error)
	if BALATRO.exit_overlay_menu then
		BALATRO.exit_overlay_menu()
	end
	local ok, err = loader(arg)
	if not ok then
		MENU.open(err or fallback_error)
	end
end

local function save_latest(kind)
	local id, err = MP.REPLAY_STORE.save_latest(nil, kind)
	MENU.open(id and "Replay saved permanently." or (err or "Could not save this replay."))
end

set_ui_function("mp_replay_watch_latest_mp", function()
	start_playback(MP.REPLAY.start_latest, "multiplayer", "The latest replay could not be opened.")
end)
set_ui_function("mp_replay_watch_latest_sp", function()
	start_playback(MP.REPLAY.start_latest, "singleplayer", "The latest replay could not be opened.")
end)
set_ui_function("mp_replay_save_latest_mp", function() save_latest("multiplayer") end)
set_ui_function("mp_replay_save_latest_sp", function() save_latest("singleplayer") end)

set_ui_function("mp_replay_page_prev", function()
	MENU.library_page = math.max(1, (MENU.library_page or 1) - 1)
	MENU.open()
end)
set_ui_function("mp_replay_page_next", function()
	MENU.library_page = (MENU.library_page or 1) + 1
	MENU.open()
end)

local function watch_row(slot)
	local replay = MENU.page_replays[slot]
	if replay then
		start_playback(MP.REPLAY.start_saved, replay.id, "The saved replay could not be opened.")
	end
end

local function delete_row(slot)
	local replay = MENU.page_replays[slot]
	if not replay then return end
	local deleted, err = MP.REPLAY_STORE.delete_saved(replay.id)
	if deleted then
		MENU.open("Saved replay deleted.")
	else
		MENU.open(err or "Could not delete this replay.")
	end
end

for slot = 1, PAGE_SIZE do
	set_ui_function("mp_replay_watch_row_" .. slot, function() watch_row(slot) end)
	set_ui_function("mp_replay_delete_row_" .. slot, function() delete_row(slot) end)
end

return MENU
