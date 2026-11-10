MP.UI = MP.UI or {}
MP.UI.REPLAY_MENU = MP.UI.REPLAY_MENU or {}

local MENU = MP.UI.REPLAY_MENU
local BALATRO = MP.PLATFORM and MP.PLATFORM.BALATRO or {}
local GREY = G.C.UI.BACKGROUND_INACTIVE
MENU.selected_saved_index = 1

local function text(value, scale, colour)
	return { n = G.UIT.T, config = {
		text = tostring(value),
		scale = scale or 0.4,
		colour = colour or G.C.UI.TEXT_LIGHT,
		shadow = true,
	} }
end

local function line(nodes, align, padding, minh)
	return {
		n = G.UIT.R,
		config = { align = align or "cl", padding = padding or 0, minh = minh },
		nodes = nodes,
	}
end

local function button(label, colour, callback)
	return {
		n = G.UIT.C,
		config = { align = "cm", padding = 0.05 },
		nodes = { UIBox_button({
			label = { label },
			colour = colour,
			button = callback,
			minw = 1.5,
			minh = 0.7,
			scale = 0.45,
			shadow = true,
		}) },
	}
end

local function section(title, body, detail, buttons)
	return {
		n = G.UIT.R,
		config = { align = "cl", padding = 0.1, r = 0.1, minh = 2.05, colour = G.C.BLACK, emboss = 0.05 },
		nodes = {
			{
				n = G.UIT.C,
				config = { align = "cl", padding = 0.05, minw = 4.8, minh = 1.45 },
				nodes = {
					line({ text(title, 0.4) }, "cl", 0.02),
					line(body, "cl", 0.02, 0.65),
					line(detail and { text(detail, 0.34, G.C.UI.TEXT_INACTIVE) } or {}, "cl", 0.02, 0.3),
				},
			},
			{
				n = G.UIT.C,
				config = { align = "cm", minw = 3.4, minh = 1.45 },
				nodes = { line(buttons or {}, "cm") },
			},
		},
	}
end

local function replay_details(replay)
	local metadata = replay.metadata or {}
	local when = tonumber(replay.saved_at or replay.created_at)
	return {
		player = metadata.player_name or "Player",
		date = when and os.date("%Y-%m-%d %H:%M", when) or "Unknown time",
		short_date = when and os.date("%d %b %H:%M", when) or "Unknown date",
		actions = tonumber(replay.action_count) or 0,
	}
end

local function player_name(details)
	local name = tostring(details.player)
	return #name > 20 and name:sub(1, 17) .. "..." or name
end

local function format_size(bytes)
	if type(bytes) ~= "number" or bytes < 0 then
		return "Size unavailable"
	end
	if bytes < 1024 then
		return string.format("%d B", bytes)
	end
	if bytes < 1024 * 1024 then
		return string.format("%.1f KB", bytes / 1024)
	end
	return string.format("%.1f MB", bytes / (1024 * 1024))
end

local function replay_label(replay, index)
	return string.format("#%d  •  %s", index, format_size(replay.size_bytes))
end

local function latest_panel()
	local latest, load_error
	if MP.REPLAY_STORE then
		latest, load_error = MP.REPLAY_STORE.load_latest()
	end
	if not latest then
		return section("LATEST MATCH", { text(load_error or "No recorded match yet.", 0.4) })
	end

	local details = replay_details({
		metadata = latest.metadata,
		created_at = latest.manifest.created_at,
		action_count = #latest.actions,
	})
	local status = latest.manifest.status or "completed"
	local detail = status ~= "completed" and (details.date .. "  •  PARTIAL")
		or string.format("%s  •  %d actions", details.date, details.actions)
	return section(
		"LATEST MATCH",
		{ text(player_name(details), 0.45) },
		detail,
		{
			button("WATCH", G.C.BLUE, "mp_replay_watch_latest"),
			button("SAVE", G.C.GREEN, "mp_replay_save_latest"),
		}
	)
end

local function saved_panel()
	MENU.saved_replays = MP.REPLAY_STORE and MP.REPLAY_STORE.list_saved() or {}
	local count = #MENU.saved_replays
	MENU.selected_saved_index = math.max(1, math.min(MENU.selected_saved_index or 1, math.max(1, count)))
	if count == 0 then
		return section("SAVED REPLAYS", { text("No saved replays yet.", 0.4) })
	end

	local options = {}
	for index, replay in ipairs(MENU.saved_replays) do
		options[#options + 1] = replay_label(replay, index)
	end
	return section("SAVED REPLAYS", {
		create_option_cycle({
			options = options,
			current_option = MENU.selected_saved_index,
			opt_callback = "mp_replay_select_saved",
			w = 4,
			scale = 0.8,
			text_scale = 0.45,
			colour = GREY,
			cycle_shoulders = false,
			no_pips = true,
		}),
	}, nil, {
		button("WATCH", G.C.BLUE, "mp_replay_watch_saved"),
		button("DELETE", G.C.RED, "mp_replay_delete_saved"),
	})
end

function MENU.create_overlay()
	local contents = { line({ text("REPLAYS", 0.6) }, "cm", 0.05) }
	if MENU.notice then
		contents[#contents + 1] = line({ text(MENU.notice, 0.4) }, "cm", 0.05)
	end
	contents[#contents + 1] = latest_panel()
	contents[#contents + 1] = saved_panel()

	return create_UIBox_generic_options({
		back_func = "exit_overlay_menu",
		minw = 8.8,
		padding = 0.1,
		contents = contents,
	})
end

function MENU.open(notice)
	MENU.notice = notice
	if G.OVERLAY_MENU then
		BALATRO.exit_overlay_menu()
	end
	BALATRO.set_paused(true)
	BALATRO.open_overlay_menu({ definition = MENU.create_overlay() })
end

function MENU.create_main_menu_button()
	return UIBox_button({
		id = "mp_main_replay",
		label = { "REPLAY" },
		colour = GREY,
		button = "mp_replay_open",
		minw = 2.9,
		minh = 1.15,
		scale = 0.5,
		col = true,
	})
end

local function selected_saved()
	return MENU.saved_replays and MENU.saved_replays[MENU.selected_saved_index or 1] or nil
end

BALATRO.set_ui_function("mp_replay_open", function()
	MENU.open()
end)

BALATRO.set_ui_function("mp_replay_watch_latest", function()
	BALATRO.exit_overlay_menu()
	local ok, err = MP.REPLAY.start_latest()
	if not ok then
		MENU.open(err or "The latest replay could not be opened.")
	end
end)

BALATRO.set_ui_function("mp_replay_save_latest", function()
	local id, err = MP.REPLAY_STORE.save_latest()
	MENU.open(id and "Replay saved permanently." or (err or "Could not save this replay."))
end)

BALATRO.set_ui_function("mp_replay_select_saved", function(args)
	MENU.selected_saved_index = tonumber(args and args.to_key) or MENU.selected_saved_index or 1
end)

BALATRO.set_ui_function("mp_replay_watch_saved", function()
	local replay = selected_saved()
	if not replay then
		return
	end
	BALATRO.exit_overlay_menu()
	local ok, err = MP.REPLAY.start_saved(replay.id)
	if not ok then
		MENU.open(err or "The saved replay could not be opened.")
	end
end)

BALATRO.set_ui_function("mp_replay_delete_saved", function()
	local replay = selected_saved()
	if not replay then
		MENU.open("Select a saved replay first.")
		return
	end
	local deleted, err = MP.REPLAY_STORE.delete_saved(replay.id)
	if deleted then
		MENU.selected_saved_index = math.max(1, MENU.selected_saved_index - 1)
		MENU.open("Saved replay deleted.")
	else
		MENU.open(err or "Could not delete this replay.")
	end
end)

return MENU
