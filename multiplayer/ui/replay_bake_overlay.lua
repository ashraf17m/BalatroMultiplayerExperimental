MP.UI = MP.UI or {}

local display = {
	title = "Indexing replay timeline...",
	status = "0%  •  Ante 1",
}

local function dynamic_text(key, scale, colour, maxw)
	return {
		n = G.UIT.O,
		config = {
			object = DynaText({
				string = { { ref_table = display, ref_value = key } },
				colours = { colour or G.C.UI.TEXT_LIGHT },
				scale = scale or 0.42,
				shadow = true,
				silent = true,
				pop_in = 0,
				maxw = maxw,
			}),
		},
	}
end

local function build_overlay_definition()
	return {
		n = G.UIT.ROOT,
		config = {
			align = "cm",
			colour = { 0.05, 0.06, 0.09, 0.92 },
			r = 0.16,
			padding = 0.25,
			minw = 6.2,
			minh = 2.4,
			emboss = 0.08,
			shadow = true,
		},
		nodes = {
			{
				n = G.UIT.C,
				config = { align = "cm", padding = 0.12 },
				nodes = {
					{
						n = G.UIT.R,
						config = { align = "cm", padding = 0.06 },
						nodes = { dynamic_text("title", 0.48, G.C.GOLD or G.C.UI.TEXT_LIGHT, 5.8) },
					},
					{
						n = G.UIT.R,
						config = { align = "cm", padding = 0.06 },
						nodes = { dynamic_text("status", 0.38, G.C.UI.TEXT_LIGHT, 5.8) },
					},
					{
						n = G.UIT.R,
						config = { align = "cm", padding = 0.1 },
						nodes = {
							{
								n = G.UIT.C,
								config = {
									align = "cm",
									padding = 0.08,
									r = 0.1,
									minw = 2.0,
									minh = 0.65,
									colour = G.C.RED,
									hover = true,
									can_collide = true,
									shadow = true,
									emboss = 0.08,
									button = "mp_replay_bake_cancel",
								},
								nodes = {
									{
										n = G.UIT.T,
										config = {
											text = "Cancel",
											scale = 0.4,
											colour = G.C.UI.TEXT_LIGHT,
											shadow = true,
										},
									},
								},
							},
						},
					},
				},
			},
		},
	}
end

function MP.UI.update_replay_bake_overlay(progress)
	if type(progress) ~= "table" then
		return
	end
	if progress.waiting_worker then
		display.title = "Finalizing timeline cache..."
		display.status = "100%  •  Saving keyframes"
	else
		display.title = "Indexing replay timeline..."
		display.status = string.format(
			"%d%%  •  Step %d / %d  •  Ante %d",
			tonumber(progress.percent) or 0,
			tonumber(progress.current) or 0,
			tonumber(progress.total) or 0,
			tonumber(progress.ante) or 1
		)
	end
end

function MP.UI.show_replay_bake_overlay(progress)
	if progress then
		MP.UI.update_replay_bake_overlay(progress)
	end
	if not (G and UIBox) then
		return
	end
	if G.mp_replay_bake_overlay and not G.mp_replay_bake_overlay.REMOVED then
		if MP.UI.bring_to_front then
			MP.UI.bring_to_front(G.mp_replay_bake_overlay)
		end
		return
	end
	local major = G.ROOM_ATTACH or G.ROOM
	if not major then
		return
	end
	G.mp_replay_bake_overlay = UIBox({
		definition = build_overlay_definition(),
		config = { align = "cm", offset = { x = 0, y = 0 }, major = major, bond = "Weak" },
	})
	if MP.UI.bring_to_front then
		MP.UI.bring_to_front(G.mp_replay_bake_overlay)
	end
end

function MP.UI.hide_replay_bake_overlay()
	if G and G.mp_replay_bake_overlay then
		pcall(function() G.mp_replay_bake_overlay:remove() end)
		G.mp_replay_bake_overlay = nil
	end
end

if G and G.FUNCS then
	G.FUNCS.mp_replay_bake_cancel = function()
		if MP.REPLAY and MP.REPLAY.leave then
			MP.REPLAY.leave()
		elseif MP.REPLAY_BAKER and MP.REPLAY_BAKER.cancel then
			MP.REPLAY_BAKER.cancel()
		end
	end
end

return MP.UI
