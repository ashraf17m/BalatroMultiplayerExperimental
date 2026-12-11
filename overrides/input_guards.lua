MP.PLAY_LOCK = MP.PLAY_LOCK or { LIMIT = 10 }

local PLAY_LOCK = MP.PLAY_LOCK
local STAKE_PAGE_KEY = "stake_choice"
local pending_lock = nil

local function current_time_seconds()
	if love and love.timer and type(love.timer.getTime) == "function" then
		return love.timer.getTime()
	end
	return os.clock()
end

function PLAY_LOCK.reset()
	pending_lock = nil
end

function PLAY_LOCK.is_enabled()
	if not (MP and MP.in_multiplayer_session and MP.in_multiplayer_session()) then
		return false
	end
	if MP.is_offline_replay and MP.is_offline_replay() then
		return false
	end
	if MP.SPECTATOR and MP.SPECTATOR.is_spectating then
		return false
	end
	return true
end

function PLAY_LOCK.should_block()
	if not PLAY_LOCK.is_enabled() then
		return false
	end
	local game = G and G.GAME or nil
	return pending_lock ~= nil
		and pending_lock.game == game
		and (current_time_seconds() - pending_lock.at) < (tonumber(PLAY_LOCK.LIMIT) or 10)
end

function PLAY_LOCK.arm()
	if not PLAY_LOCK.is_enabled() then
		return
	end
	local lock = {
		game = G and G.GAME or nil,
		at = current_time_seconds(),
	}
	pending_lock = lock
	if G and G.E_MANAGER and type(G.E_MANAGER.add_event) == "function" and Event then
		G.E_MANAGER:add_event(Event({
			func = function()
				if pending_lock == lock then
					pending_lock = nil
				end
				return true
			end,
		}))
	end
end

function MP.UTILS.blocks_stake_double_click(page_key, in_lobby)
	if in_lobby == nil then
		in_lobby = not not (MP and MP.LOBBY and MP.LOBBY.code)
	end
	return page_key == STAKE_PAGE_KEY and in_lobby == true
end

function MP.UTILS.install_run_select_guard()
	local run_select = SMODS and SMODS.RunSelect
	local functions = run_select and run_select.Functions
	if not (functions and type(functions.double_click_advance) == "function") then
		return false
	end
	if functions._mp_double_click_guarded then
		return true
	end
	local advance_ref = functions.double_click_advance
	functions.double_click_advance = function(page_def, ...)
		if MP.UTILS.blocks_stake_double_click(page_def and page_def.key) then
			return
		end
		return advance_ref(page_def, ...)
	end
	functions._mp_double_click_guarded = true
	return true
end

if MP.HOOKS and MP.HOOKS.register_method_hook and G and G.FUNCS and G.FUNCS.play_cards_from_highlighted then
	MP.HOOKS.register_method_hook(G.FUNCS, "G.FUNCS", "play_cards_from_highlighted", "mp.input_guards.play_lock", {
		before = function(ctx)
			if PLAY_LOCK.should_block() then
				ctx.skip_original = true
				ctx.results = { n = 1, [1] = false }
				return
			end
			pending_lock = nil
		end,
		after = function(ctx)
			if ctx and ctx.skip_original then
				return
			end
			PLAY_LOCK.arm()
		end,
	})
end

MP.UTILS.install_run_select_guard()
