MP.REPLAY_BAKER = MP.REPLAY_BAKER or {}

local BAKER = MP.REPLAY_BAKER

local TO_CHANNEL = "mp_replay_bake_in"
local FROM_CHANNEL = "mp_replay_bake_out"
local LIVE_TO_CHANNEL = "mp_replay_live_bake_in"
local LIVE_FROM_CHANNEL = "mp_replay_live_bake_out"
local FRAME_BUDGET_SECONDS = 0.011
local MAX_PUMPS_PER_FRAME = 600
local MAX_TICKS_PER_ACTION = 600
local BAKE_MP_SPEED = 10000
local SAVE_SETTINGS_HOOK_KEY = "mp.replay_baker.preserve_speed"
local HIDE_WORLD_DRAW_HOOK_KEY = "mp.replay_baker.hide_world"

local state = {
	active = false,
	pumping = false,
	replay = nil,
	worker_thread = nil,
	use_thread = false,
	sync_records = nil,
	waiting_worker_finish = false,
	captured_steps = {},
	last_captured_step = -1,
	last_fed_step = 0,
	ticks_on_current_step = 0,
	broken_steps = {},
	recovered_checkpoints = {},
	decision_by_step = nil,
	next_force_keyframe = false,
	last_ui_update_at = 0,
	saved_speed = nil,
	saved_globals = nil,
	save_settings_guarded = false,
	hide_world_draw_guarded = false,
	saving_with_restored_speed = false,
	on_complete = nil,
	on_cancel = nil,
}

local live = {
	active = false,
	finishing = false,
	directory = nil,
	header_meta = nil,
	worker_thread = nil,
	use_thread = false,
	sync_records = nil,
	last_captured_step = -1,
	enemy_tracker = nil,
}

BAKER.active = false

local function now_seconds()
	if love and love.timer and love.timer.getTime then
		return love.timer.getTime()
	end
	return os.clock()
end

local function trace_replay(event, fields)
	if MP.UTILS and MP.UTILS.trace_replay then
		MP.UTILS.trace_replay(event, fields)
	end
end

local function get_channel(name)
	local balatro = MP.PLATFORM and MP.PLATFORM.BALATRO
	if balatro and balatro.get_thread_channel then
		return balatro.get_thread_channel(name)
	end
	if love and love.thread and love.thread.getChannel then
		return love.thread.getChannel(name)
	end
	return nil
end

local function install_save_settings_guard()
	if state.save_settings_guarded then
		return
	end
	if not (Game and type(Game.save_settings) == "function" and MP.HOOKS and MP.HOOKS.register_method_hook) then
		return
	end
	state.save_settings_guarded = MP.HOOKS.register_method_hook(
		Game,
		"Game",
		"save_settings",
		SAVE_SETTINGS_HOOK_KEY,
		{
			before = function()
				local saved = state.saved_speed
				if not (saved and G and type(G.SETTINGS) == "table") then
					return
				end
				state.saving_with_restored_speed = true
				G.SETTINGS.GAMESPEED = saved.gamespeed
				G.SETTINGS.mp_speed = saved.mp_speed
			end,
			after = function()
				if not state.saving_with_restored_speed then
					return
				end
				state.saving_with_restored_speed = false
				if state.active and state.saved_speed and G and type(G.SETTINGS) == "table" then
					G.SETTINGS.GAMESPEED = 4
					G.SETTINGS.mp_speed = BAKE_MP_SPEED
				end
			end,
		}
	) == true
end

local function uninstall_save_settings_guard()
	if state.save_settings_guarded and MP.HOOKS and MP.HOOKS.unregister_method_hook and Game then
		MP.HOOKS.unregister_method_hook(Game, "Game", "save_settings", SAVE_SETTINGS_HOOK_KEY)
	end
	state.save_settings_guarded = false
	state.saving_with_restored_speed = false
end

local function install_bake_draw_guard()
	if state.hide_world_draw_guarded then
		return
	end
	if not (Game and type(Game.draw) == "function" and MP.HOOKS and MP.HOOKS.register_method_hook) then
		return
	end
	state.hide_world_draw_guarded = MP.HOOKS.register_method_hook(
		Game,
		"Game",
		"draw",
		HIDE_WORLD_DRAW_HOOK_KEY,
		{
			before = function(ctx)
				if not BAKER.active or not (G and love and love.graphics) then
					return
				end
				ctx.skip_original = true
				ctx.results = { n = 0 }
				local self = ctx.self or G
				if G.FRAMES then
					G.FRAMES.DRAW = (G.FRAMES.DRAW or 0) + 1
				end
				if self ~= G and self.FRAMES then
					self.FRAMES.DRAW = (G.FRAMES and G.FRAMES.DRAW) or ((self.FRAMES.DRAW or 0) + 1)
				end
				if type(reset_drawhash) == "function" then
					reset_drawhash()
				end
				local white = (G.C and G.C.WHITE) or { 1, 1, 1, 1 }
				local scale = G.CANV_SCALE or 1
				if self.CANVAS then
					love.graphics.setCanvas({
						self.CANVAS,
						depthstencil = SMODS and SMODS.stencil_canvas or nil,
					})
				end
				love.graphics.push()
				if self.CANVAS then
					love.graphics.scale(scale)
				end
				love.graphics.setShader()
				love.graphics.clear(0.04, 0.05, 0.08, 1)
				love.graphics.setColor(white)
				local overlay = G.mp_replay_bake_overlay
				if overlay and not overlay.REMOVED and type(overlay.draw) == "function" then
					love.graphics.push()
					overlay:translate_container()
					overlay:draw()
					love.graphics.pop()
				end
				if self.CURSOR and type(self.CURSOR.draw) == "function" and self.CURSOR.T then
					love.graphics.push()
					self.CURSOR:translate_container()
					love.graphics.translate(
						-self.CURSOR.T.w * G.TILESCALE * G.TILESIZE * 0.5,
						-self.CURSOR.T.h * G.TILESCALE * G.TILESIZE * 0.5
					)
					self.CURSOR:draw()
					love.graphics.pop()
				end
				love.graphics.pop()
				if self.CANVAS then
					love.graphics.setCanvas()
					love.graphics.setShader()
					love.graphics.clear(0, 0, 0, 1)
					love.graphics.setColor(white)
					if scale ~= 1 then
						love.graphics.push()
						love.graphics.scale(1 / scale)
						love.graphics.draw(self.CANVAS, 0, 0)
						love.graphics.pop()
					else
						love.graphics.draw(self.CANVAS, 0, 0)
					end
				end
			end,
		}
	) == true
end

local function uninstall_bake_draw_guard()
	if state.hide_world_draw_guarded and MP.HOOKS and MP.HOOKS.unregister_method_hook and Game then
		MP.HOOKS.unregister_method_hook(Game, "Game", "draw", HIDE_WORLD_DRAW_HOOK_KEY)
	end
	state.hide_world_draw_guarded = false
end

local function install_silent_guards()
	install_save_settings_guard()
	install_bake_draw_guard()
	if G and type(G.SETTINGS) == "table" and not state.saved_speed then
		state.saved_speed = {
			gamespeed = G.SETTINGS.GAMESPEED,
			mp_speed = G.SETTINGS.mp_speed,
		}
		G.SETTINGS.GAMESPEED = 4
		G.SETTINGS.mp_speed = BAKE_MP_SPEED
		G.SETTINGS.paused = false
	end

	if state.saved_globals then
		return
	end
	local particles_cls = rawget(_G, "Particles")
	local saved = {
		play_sound = rawget(_G, "play_sound"),
		attention_text = rawget(_G, "attention_text"),
		card_eval_status_text = rawget(_G, "card_eval_status_text"),
		event_init = rawget(_G, "Event") and Event.init or nil,
		card_juice_up = rawget(_G, "Card") and Card.juice_up or nil,
		particles_draw = type(particles_cls) == "table" and particles_cls.draw or nil,
		particles_update = type(particles_cls) == "table" and particles_cls.update or nil,
		nuGC = rawget(_G, "nuGC"),
	}
	state.saved_globals = saved

	rawset(_G, "play_sound", function() end)
	rawset(_G, "attention_text", function() end)
	rawset(_G, "card_eval_status_text", function() end)
	if saved.nuGC then
		rawset(_G, "nuGC", function(...)
			if state.pumping then
				return
			end
			return saved.nuGC(...)
		end)
	end
	if saved.particles_draw and type(particles_cls) == "table" then
		particles_cls.draw = function() end
	end
	if saved.particles_update and type(particles_cls) == "table" then
		particles_cls.update = function() end
	end
	if saved.card_juice_up and rawget(_G, "Card") then
		Card.juice_up = function() end
	end
	if saved.event_init and rawget(_G, "Event") then
		Event.init = function(self, config)
			saved.event_init(self, config)
			if BAKER.active then
				-- Avoid 0/0 in Event:handle() ease normalization while keeping waits zero-delay.
				self.delay = self.trigger == "ease" and 0.0001 or 0
			end
		end
	end
end

local function remove_silent_guards()
	local saved = state.saved_globals
	if saved then
		rawset(_G, "play_sound", saved.play_sound)
		rawset(_G, "attention_text", saved.attention_text)
		rawset(_G, "card_eval_status_text", saved.card_eval_status_text)
		if saved.nuGC then
			rawset(_G, "nuGC", saved.nuGC)
		end
		local particles_cls = rawget(_G, "Particles")
		if saved.particles_draw and type(particles_cls) == "table" then
			particles_cls.draw = saved.particles_draw
		end
		if saved.particles_update and type(particles_cls) == "table" then
			particles_cls.update = saved.particles_update
		end
		if saved.card_juice_up and rawget(_G, "Card") then
			Card.juice_up = saved.card_juice_up
		end
		if saved.event_init and rawget(_G, "Event") then
			Event.init = saved.event_init
		end
		state.saved_globals = nil
	end

	local speed = state.saved_speed
	state.saved_speed = nil
	if speed and G and type(G.SETTINGS) == "table" then
		G.SETTINGS.GAMESPEED = speed.gamespeed
		G.SETTINGS.mp_speed = speed.mp_speed
	end
	uninstall_bake_draw_guard()
	uninstall_save_settings_guard()
end

local function extract_step_meta(step, action_type, is_decision)
	local game = G and G.GAME or nil
	local resets = game and game.round_resets or nil
	local blind = game and game.blind or nil
	local blind_key = blind and blind.config and blind.config.blind and blind.config.blind.key
		or (blind and blind.name)
		or nil
	local cur_round = game and game.current_round or nil
	return {
		step = tonumber(step) or 0,
		type = action_type,
		is_decision = is_decision == true,
		ante = resets and tonumber(resets.ante) or 1,
		round = game and tonumber(game.round) or 0,
		blind_key = blind_key,
		state = G and G.STATE or nil,
		dollars = game and tonumber(game.dollars) or nil,
		hands_left = cur_round and tonumber(cur_round.hands_left) or nil,
		discards_left = cur_round and tonumber(cur_round.discards_left) or nil,
	}
end

local function read_raw_mod_source(rel_path)
	local smods = MP.PLATFORM and MP.PLATFORM.SMODS
	if smods and type(smods.read_mod_file) == "function" then
		local text = smods.read_mod_file(rel_path)
		if type(text) == "string" and text ~= "" then
			return text
		end
	end
	local mod_path = MP and MP.path
	local nfs = rawget(_G, "NFS")
	if type(mod_path) == "string" and mod_path ~= "" and type(nfs) == "table" and type(nfs.read) == "function" then
		local ok, contents = pcall(nfs.read, mod_path .. "/" .. rel_path)
		if ok and type(contents) == "string" and contents ~= "" then
			return contents
		end
	end
	return nil
end

local function load_worker_source()
	local codec_source = read_raw_mod_source("multiplayer/runtime/replay_seek_pack.lua")
	local thread_wrapper = read_raw_mod_source("multiplayer/runtime/replay_bake_thread.lua")
	if type(codec_source) ~= "string" or type(thread_wrapper) ~= "string" then
		return nil
	end
	local loader = loadstring or load
	local chunk, err = loader(thread_wrapper, "replay_bake_thread_wrapper")
	if not chunk then
		trace_replay("bake_thread_compile_failed", { error = err, level = "warn" })
		return nil
	end
	local ok, thread_code = pcall(chunk)
	if not ok or type(thread_code) ~= "string" then
		return nil
	end
	return codec_source, thread_code
end

local function extract_initial_step_meta(initial_snapshot, initial_step)
	local run = initial_snapshot and initial_snapshot.run or nil
	local game = run and run.GAME or nil
	return {
		step = tonumber(initial_step) or 0,
		type = "START_RUN",
		is_decision = true,
		ante = game and game.round_resets and tonumber(game.round_resets.ante) or 1,
		round = game and tonumber(game.round) or 0,
		state = run and run.STATE or nil,
		dollars = game and tonumber(game.dollars) or nil,
	}
end

local function is_decision_action(action_type, action, enemy_tracker)
	local payload_action = action or { type = action_type }
	if MP.REPLAY and MP.REPLAY._is_decision_action then
		return MP.REPLAY._is_decision_action(payload_action, enemy_tracker)
	end
	local resolved_type = payload_action.type or action_type
	local contract = MP.REPLAY_CONTRACT
	local entry = contract and contract.get_event and contract.get_event(resolved_type)
	return not not (entry and entry.effect == "simulation")
end

local function spawn_worker_session(directory, header_meta, to_channel, from_channel, force_sync)
	if force_sync then
		return nil, false, {}
	end
	local balatro = MP.PLATFORM and MP.PLATFORM.BALATRO
	if not (type(love) == "table" and love.thread and balatro and balatro.create_thread and balatro.start_thread) then
		return nil, false, {}
	end
	local codec_source, thread_code = load_worker_source()
	if not (codec_source and thread_code) then
		return nil, false, {}
	end
	local thread = balatro.create_thread(thread_code)
	if not thread then
		return nil, false, {}
	end
	local in_ch = get_channel(to_channel)
	local out_ch = get_channel(from_channel)
	if in_ch and in_ch.clear then in_ch:clear() end
	if out_ch and out_ch.clear then out_ch:clear() end
	if not balatro.start_thread(thread, codec_source, to_channel, from_channel) then
		return nil, false, {}
	end
	in_ch:push({
		op = "init",
		directory = directory,
		header_meta = header_meta,
	})
	return thread, true, nil
end

local function start_worker(replay, header_meta, force_sync)
	local thread, use_thread, sync_records = spawn_worker_session(
		replay.directory,
		header_meta,
		TO_CHANNEL,
		FROM_CHANNEL,
		force_sync
	)
	state.worker_thread = thread
	state.use_thread = use_thread
	state.sync_records = sync_records
	return true
end

local function push_worker_step(target_state, to_channel, step, is_decision, meta, snapshot, force_keyframe)
	step = tonumber(step) or 0
	if target_state.captured_steps and target_state.captured_steps[step] then
		return false
	end
	if step <= (target_state.last_captured_step or -1) then
		return false
	end
	if target_state.captured_steps then
		target_state.captured_steps[step] = true
	end
	target_state.last_captured_step = math.max(target_state.last_captured_step or -1, step)
	if target_state.use_thread then
		local in_ch = get_channel(to_channel)
		if in_ch then
			in_ch:push({
				op = "step",
				step = step,
				is_decision = is_decision,
				meta = meta,
				snapshot = snapshot,
				force_keyframe = force_keyframe,
			})
			return true
		end
		return false
	elseif target_state.sync_records then
		target_state.sync_records[#target_state.sync_records + 1] = {
			step = step,
			is_decision = is_decision,
			meta = meta,
			snapshot = snapshot,
			force_keyframe = force_keyframe,
		}
		return true
	end
	return false
end

local function push_step(step, is_decision, meta, snapshot, force_keyframe)
	push_worker_step(state, TO_CHANNEL, step, is_decision, meta, snapshot, force_keyframe)
end

local function reset_state_fields()
	state.active = false
	BAKER.active = false
	state.pumping = false
	state.replay = nil
	state.worker_thread = nil
	state.use_thread = false
	state.sync_records = nil
	state.waiting_worker_finish = false
	state.captured_steps = {}
	state.last_captured_step = -1
	state.last_fed_step = 0
	state.ticks_on_current_step = 0
	state.broken_steps = {}
	state.recovered_checkpoints = {}
	state.decision_by_step = nil
	state.next_force_keyframe = false
	state.on_complete = nil
	state.on_cancel = nil
end

local function refresh_progress_ui(force)
	if not (MP.UI and MP.UI.update_replay_bake_overlay) then
		return
	end
	local now = now_seconds()
	if not force and (now - (state.last_ui_update_at or 0)) < 0.08 then
		return
	end
	state.last_ui_update_at = now
	MP.UI.update_replay_bake_overlay(BAKER.progress())
end

local function finish_cleanup(show_viewport)
	remove_silent_guards()
	if MP.UI and MP.UI.hide_replay_bake_overlay then
		MP.UI.hide_replay_bake_overlay()
	end
	if show_viewport and MP.UI and MP.UI.show_replay_viewport then
		MP.UI.show_replay_viewport()
	end
end

local function finalize_success(timeline)
	local replay = state.replay
	local callback = state.on_complete
	if replay and type(timeline) == "table" then
		replay.timeline = timeline
	end
	trace_replay("bake_completed", {
		replay_id = replay and replay.manifest and replay.manifest.id,
		steps = timeline and #(timeline.steps or {}) or 0,
		keyframes = timeline and #(timeline.keyframes or {}) or 0,
		broken = #(state.broken_steps or {}),
	})
	reset_state_fields()
	finish_cleanup(false)

	if MP.REPLAY and MP.REPLAY.is_playing and replay then
		MP.REPLAY.last_error = nil
		MP.REPLAY.finished = false
		MP.REPLAY.paused = true
		MP.REPLAY.clear_seek_target(true)
		if MP.REPLAY._restore_initial_after_bake then
			MP.REPLAY._restore_initial_after_bake()
		end
	end
	if type(callback) == "function" then
		pcall(callback, true, timeline)
	end
end

local function finalize_error(err_message)
	local replay = state.replay
	local callback = state.on_complete
	trace_replay("bake_failed", {
		replay_id = replay and replay.manifest and replay.manifest.id,
		error = tostring(err_message),
		level = "error",
	})
	if replay and replay.directory and MP.REPLAY_STORE and MP.REPLAY_STORE.delete_baked then
		MP.REPLAY_STORE.delete_baked(replay.directory)
	end
	reset_state_fields()
	finish_cleanup(true)
	if MP.REPLAY then
		MP.REPLAY.notice = "Timeline indexing failed; using fallback seek."
		MP.REPLAY.last_error = nil
		MP.REPLAY.paused = true
		if MP.REPLAY._restore_initial_after_bake then
			MP.REPLAY._restore_initial_after_bake()
		end
	end
	if type(callback) == "function" then
		pcall(callback, false, err_message)
	end
end

local function begin_worker_finish()
	local replay = state.replay
	local summary = {
		complete = true,
		broken_steps = #state.broken_steps > 0 and state.broken_steps or nil,
		recovered_checkpoints = #state.recovered_checkpoints > 0 and state.recovered_checkpoints or nil,
	}
	if state.use_thread then
		state.waiting_worker_finish = true
		local in_ch = get_channel(TO_CHANNEL)
		if in_ch then
			in_ch:push({ op = "finish", summary = summary })
		else
			finalize_error("Bake worker input channel vanished.")
		end
		return
	end

	local initial_step = replay and (tonumber(replay.manifest and replay.manifest.initial_step)
		or tonumber(replay.initial_snapshot and replay.initial_snapshot.step)) or 0
	local header_meta = {
		id = replay and replay.manifest and replay.manifest.id,
		initial_step = initial_step,
		initial_state_hash = replay and replay.manifest and replay.manifest.initial_state_hash,
		action_count = replay and type(replay.actions) == "table" and #replay.actions or 0,
	}
	local timeline, _, err = MP.REPLAY_STORE.write_baked_sync(
		replay.directory,
		header_meta,
		state.sync_records,
		summary
	)
	if not timeline then
		finalize_error(err or "Failed to write baked replay timeline.")
		return
	end
	finalize_success(timeline)
end

local function try_recover_next_checkpoint(failed_step, reason)
	local replay = state.replay
	if not (replay and type(replay.checkpoints) == "table" and MP.REPLAY_STORE and MP.REPLAY_STORE.read_checkpoint) then
		return false
	end
	local floor = tonumber(failed_step) or 0
	local candidate = nil
	for _, cp in ipairs(replay.checkpoints) do
		local cp_step = tonumber(cp and cp.step)
		if cp.position == "after_action" and cp_step and cp_step > floor then
			if not candidate or cp_step < tonumber(candidate.step) then
				candidate = cp
			end
		end
	end
	if not candidate then
		return false
	end

	local target_cp_step = tonumber(candidate.step)
	local snapshot, resolved_step = MP.REPLAY_STORE.read_checkpoint(replay, target_cp_step)
	if not snapshot or tonumber(resolved_step) ~= target_cp_step then
		return false
	end

	state.broken_steps[#state.broken_steps + 1] = { step = floor, error = tostring(reason or "bake_step_failed") }
	state.recovered_checkpoints[#state.recovered_checkpoints + 1] = target_cp_step
	MP.REPLAY.last_error = nil
	MP.REPLAY_EXECUTOR.clear()
	local ok = MP.REPLAY._restore_snapshot(snapshot, target_cp_step, { skip_wipe = true })
	if not ok then
		return false
	end
	state.last_fed_step = target_cp_step
	state.ticks_on_current_step = 0
	state.next_force_keyframe = true
	trace_replay("bake_recovered_checkpoint", {
		failed_step = floor,
		checkpoint_step = target_cp_step,
		reason = reason,
		level = "warn",
	})
	return true
end

local function pump_engine_once()
	state.pumping = true
	local ok, err = pcall(function()
		if G and type(G.SETTINGS) == "table" then
			G.SETTINGS.paused = false
			G.SETTINGS.mp_speed = BAKE_MP_SPEED
		end
		if G and G.TIMERS then
			G.TIMERS.REAL = (G.TIMERS.REAL or 0) + 0.02
			G.TIMERS.TOTAL = (G.TIMERS.TOTAL or 0) + 0.08
		end
		if G and type(G.update) == "function" then
			G:update(0.016)
		elseif G and G.E_MANAGER and type(G.E_MANAGER.update) == "function" then
			G.E_MANAGER:update(0.02, true)
		end
		if MP.REPLAY_EXECUTOR and MP.REPLAY_EXECUTOR.drain then
			MP.REPLAY_EXECUTOR.drain()
		end
	end)
	state.pumping = false
	if not ok then
		return false, err
	end
	return true
end

local function capture_current_settled_boundary(action_type, force_snapshot)
	local spectator = MP.SPECTATOR
	local current_step = tonumber(spectator and spectator.current_step) or 0
	if current_step <= state.last_captured_step then
		return
	end
	local replay = state.replay
	local actions = replay and replay.actions or {}
	local action = actions[math.max(1, (tonumber(MP.REPLAY.next_action_index) or 1) - 1)]
	local is_decision
	if state.decision_by_step then
		is_decision = state.decision_by_step[current_step] == true
	else
		is_decision = (MP.REPLAY._is_decision_action and action) and MP.REPLAY._is_decision_action(action) or false
	end
	local resolved_type = action_type or (action and action.type) or "STEP"
	local meta = extract_step_meta(current_step, resolved_type, is_decision or force_snapshot == true)
	local snapshot = nil
	if is_decision or force_snapshot or state.next_force_keyframe then
		local captured = MP.CANONICAL_STATE and MP.CANONICAL_STATE.capture(current_step, "after_action")
		if captured then
			snapshot = captured
		end
	end
	push_step(current_step, is_decision or force_snapshot == true, meta, snapshot, state.next_force_keyframe)
	state.next_force_keyframe = false
end

--- Begin upfront silent baking for an unbaked `replay`.
function BAKER.start(replay, options)
	options = options or {}
	if state.active then
		BAKER.cancel()
	end
	if type(replay) ~= "table" or type(replay.actions) ~= "table" or not replay.initial_snapshot then
		return false, "Invalid replay for upfront baking."
	end
	if type(replay.directory) ~= "string" or replay.directory == "" then
		return false, "Replay has no storage directory for baked timeline."
	end

	reset_state_fields()
	state.active = true
	BAKER.active = true
	state.replay = replay
	if MP.REPLAY and MP.REPLAY._build_decision_steps then
		state.decision_by_step = MP.REPLAY._build_decision_steps(replay.actions, replay.initial_snapshot)
	end
	state.on_complete = options.on_complete
	state.on_cancel = options.on_cancel

	local initial_step = tonumber(replay.manifest and replay.manifest.initial_step)
		or tonumber(replay.initial_snapshot and replay.initial_snapshot.step)
		or 0
	local header_meta = {
		id = replay.manifest and replay.manifest.id,
		initial_step = initial_step,
		initial_state_hash = replay.manifest and replay.manifest.initial_state_hash,
		action_count = #replay.actions,
	}

	install_silent_guards()
	start_worker(replay, header_meta, options.sync == true)

	local initial_meta = extract_initial_step_meta(replay.initial_snapshot, initial_step)
	push_step(initial_step, true, initial_meta, replay.initial_snapshot, true)
	state.last_fed_step = initial_step
	state.last_captured_step = initial_step

	if MP.UI and MP.UI.hide_replay_viewport then
		MP.UI.hide_replay_viewport()
	end
	if MP.UI and MP.UI.show_replay_bake_overlay then
		MP.UI.show_replay_bake_overlay(BAKER.progress())
	end

	local ok, err = MP.REPLAY._restore_snapshot(replay.initial_snapshot, initial_step, { skip_wipe = true })
	if not ok then
		finalize_error(err or "Could not initialize replay baking run.")
		return false, err
	end
	return true
end

function BAKER.is_active()
	return state.active == true
end

function BAKER.is_pumping()
	return state.pumping == true
end

function BAKER.progress()
	local replay = state.replay
	local total = replay and type(replay.actions) == "table" and #replay.actions or 0
	local current = tonumber(MP.SPECTATOR and MP.SPECTATOR.current_step) or state.last_captured_step or 0
	local ante = G and G.GAME and G.GAME.round_resets and tonumber(G.GAME.round_resets.ante) or 1
	return {
		active = state.active == true,
		waiting_worker = state.waiting_worker_finish == true,
		current = math.max(0, math.min(current, total)),
		total = total,
		percent = total > 0 and math.floor((math.min(current, total) / total) * 100) or 100,
		ante = ante,
	}
end

function BAKER.cancel()
	if not state.active then
		return
	end
	local replay = state.replay
	local on_cancel = state.on_cancel
	if state.use_thread then
		local in_ch = get_channel(TO_CHANNEL)
		if in_ch then
			pcall(function() in_ch:push({ op = "cancel" }) end)
		end
	end
	if replay and replay.directory and MP.REPLAY_STORE and MP.REPLAY_STORE.delete_baked then
		MP.REPLAY_STORE.delete_baked(replay.directory)
	end
	reset_state_fields()
	finish_cleanup(false)
	if type(on_cancel) == "function" then
		pcall(on_cancel)
	end
end

local function reset_live_fields()
	live.active = false
	live.finishing = false
	live.directory = nil
	live.header_meta = nil
	live.worker_thread = nil
	live.use_thread = false
	live.sync_records = nil
	live.last_captured_step = -1
	live.enemy_tracker = nil
end

local function check_live_worker_alive()
	if not (live.active and live.use_thread) then
		return live.active
	end
	if live.worker_thread and type(live.worker_thread.getError) == "function" then
		local thread_err = live.worker_thread:getError()
		if thread_err then
			trace_replay("live_bake_worker_error", { error = tostring(thread_err), level = "warn" })
			BAKER.cancel_live()
			return false
		end
	end
	local out_ch = get_channel(LIVE_FROM_CHANNEL)
	local msg = out_ch and out_ch:pop() or nil
	if type(msg) == "table" and msg.op == "done" and not msg.ok then
		trace_replay("live_bake_worker_failed", { error = tostring(msg.error), level = "warn" })
		BAKER.cancel_live()
		return false
	end
	return true
end

function BAKER.is_live_active()
	return live.active == true
end

function BAKER.begin_live(recording_info, initial_snapshot, options)
	options = options or {}
	if BAKER.LIVE_ENABLED == false
		or type(recording_info) ~= "table"
		or type(recording_info.directory) ~= "string"
		or recording_info.directory == ""
		or type(initial_snapshot) ~= "table" then
		return false
	end
	if live.active then
		BAKER.cancel_live()
	elseif live.finishing then
		BAKER.flush_live()
	end

	local initial_step = tonumber(recording_info.initial_step) or tonumber(initial_snapshot.step) or 0
	local header_meta = {
		id = recording_info.id,
		initial_step = initial_step,
		initial_state_hash = recording_info.initial_state_hash,
		action_count = tonumber(recording_info.action_count) or 0,
	}
	local thread, use_thread, sync_records = spawn_worker_session(
		recording_info.directory,
		header_meta,
		LIVE_TO_CHANNEL,
		LIVE_FROM_CHANNEL,
		options.sync == true
	)
	if not use_thread and options.sync ~= true then
		reset_live_fields()
		return false
	end

	live.active = true
	live.finishing = false
	live.directory = recording_info.directory
	live.header_meta = header_meta
	live.worker_thread = thread
	live.use_thread = use_thread
	live.sync_records = sync_records
	live.last_captured_step = -1
	live.enemy_tracker = (MP.REPLAY and MP.REPLAY._create_enemy_step_tracker)
		and MP.REPLAY._create_enemy_step_tracker(initial_snapshot) or {}

	local initial_meta = extract_initial_step_meta(initial_snapshot, initial_step)
	if not push_worker_step(live, LIVE_TO_CHANNEL, initial_step, true, initial_meta, initial_snapshot, true) then
		BAKER.cancel_live()
		return false
	end
	return true
end

function BAKER.push_live_step(step, action_type, pre_snapshot, action)
	if not check_live_worker_alive() then
		return false
	end
	step = tonumber(step) or 0
	if step <= (live.last_captured_step or -1) then
		return false
	end
	local is_decision = is_decision_action(action_type, action, live.enemy_tracker)
	local snapshot = pre_snapshot
	if is_decision and not snapshot then
		snapshot = MP.CANONICAL_STATE and MP.CANONICAL_STATE.capture(step, "after_action") or nil
		if not snapshot then
			BAKER.cancel_live()
			return false
		end
	elseif not is_decision then
		snapshot = nil
	end
	local resolved_type = (type(action) == "table" and action.type) or action_type or "STEP"
	local meta = extract_step_meta(step, resolved_type, is_decision)
	return push_worker_step(live, LIVE_TO_CHANNEL, step, is_decision, meta, snapshot, false)
end

function BAKER.finish_live(final_meta, options)
	if not live.active then
		return false
	end
	options = options or {}
	final_meta = type(final_meta) == "table" and final_meta or {}
	local header = live.header_meta or {}
	local summary = {
		complete = true,
		id = final_meta.id or header.id,
		initial_step = tonumber(final_meta.initial_step) or tonumber(header.initial_step) or 0,
		initial_state_hash = final_meta.initial_state_hash or header.initial_state_hash,
		action_count = tonumber(final_meta.action_count) or tonumber(header.action_count) or 0,
	}
	if live.use_thread then
		if not check_live_worker_alive() then
			return false
		end
		local in_ch = get_channel(LIVE_TO_CHANNEL)
		if not in_ch then
			BAKER.cancel_live()
			return false
		end
		in_ch:push({ op = "finish", summary = summary })
		live.active = false
		live.finishing = true
		if options.wait then
			return BAKER.flush_live()
		end
		return true
	end

	local dir = live.directory
	local records = live.sync_records
	reset_live_fields()
	if not (MP.REPLAY_STORE and MP.REPLAY_STORE.write_baked_sync and dir) then
		return false
	end
	local timeline = MP.REPLAY_STORE.write_baked_sync(dir, summary, records, summary)
	return timeline ~= nil
end

function BAKER.flush_live()
	if live.active or not live.finishing then
		return false
	end
	local dir = live.directory
	local thread = live.worker_thread
	if live.use_thread then
		if thread and type(thread.wait) == "function" then
			pcall(thread.wait, thread)
		end
		local out_ch = get_channel(LIVE_FROM_CHANNEL)
		local msg = out_ch and out_ch:pop() or nil
		if (thread and type(thread.getError) == "function" and thread:getError())
			or (type(msg) == "table" and msg.op == "done" and not msg.ok) then
			if dir and MP.REPLAY_STORE and MP.REPLAY_STORE.delete_baked then
				MP.REPLAY_STORE.delete_baked(dir)
			end
			reset_live_fields()
			return false
		end
	end
	reset_live_fields()
	return true
end

function BAKER.cancel_live()
	if not live.active and not live.finishing then
		return
	end
	local dir = live.directory
	local thread = live.worker_thread
	if live.use_thread then
		local in_ch = get_channel(LIVE_TO_CHANNEL)
		if in_ch then
			pcall(function() in_ch:push({ op = "cancel" }) end)
		end
		if thread and type(thread.wait) == "function" then
			pcall(thread.wait, thread)
		end
	end
	if dir and MP.REPLAY_STORE and MP.REPLAY_STORE.delete_baked then
		MP.REPLAY_STORE.delete_baked(dir)
	end
	reset_live_fields()
end

function BAKER.update(budget_seconds)
	if not state.active or state.pumping then
		return
	end

	if state.waiting_worker_finish then
		if state.worker_thread and type(state.worker_thread.getError) == "function" then
			local thread_err = state.worker_thread:getError()
			if thread_err then
				finalize_error(thread_err)
				return
			end
		end
		local out_ch = get_channel(FROM_CHANNEL)
		local msg = out_ch and out_ch:pop() or nil
		if type(msg) == "table" and msg.op == "done" then
			if msg.ok then
				finalize_success(msg.timeline)
			else
				finalize_error(msg.error or "Bake worker failed.")
			end
		end
		refresh_progress_ui(false)
		return
	end

	local budget = tonumber(budget_seconds) or FRAME_BUDGET_SECONDS
	local deadline = now_seconds() + budget
	local pumps = 0

	while state.active and not state.waiting_worker_finish and pumps < MAX_PUMPS_PER_FRAME do
		pumps = pumps + 1
		if MP.REPLAY.restore_pending then
			pump_engine_once()
		elseif MP.REPLAY.last_error then
			local failed_step = math.max(state.last_fed_step, tonumber(MP.SPECTATOR and MP.SPECTATOR.current_step) or 0)
			if not try_recover_next_checkpoint(failed_step, MP.REPLAY.last_error) then
				begin_worker_finish()
				break
			end
		elseif #(MP.REPLAY_EXECUTOR.queue or {}) == 0
			and (not MP.CANONICAL_STATE or MP.CANONICAL_STATE.is_stable_boundary()) then
			capture_current_settled_boundary(nil, state.next_force_keyframe)
			local fed = MP.REPLAY._feed_next_action({ suppress_terminal = true })
			if fed then
				local action_idx = math.max(1, (tonumber(MP.REPLAY.next_action_index) or 1) - 1)
				local action = state.replay and state.replay.actions and state.replay.actions[action_idx]
				state.last_fed_step = tonumber(action and action.sequence) or state.last_fed_step + 1
				state.ticks_on_current_step = 0
			elseif MP.REPLAY.last_error then
				local failed_step = math.max(state.last_fed_step, tonumber(MP.SPECTATOR and MP.SPECTATOR.current_step) or 0)
				if not try_recover_next_checkpoint(failed_step, MP.REPLAY.last_error) then
					begin_worker_finish()
					break
				end
			else
				begin_worker_finish()
				break
			end
		else
			state.ticks_on_current_step = state.ticks_on_current_step + 1
			if state.ticks_on_current_step > MAX_TICKS_PER_ACTION then
				MP.REPLAY.last_error = "Action #" .. tostring(state.last_fed_step) .. " did not settle during bake."
			else
				pump_engine_once()
			end
		end

		if now_seconds() >= deadline then
			break
		end
	end

	if state.saved_globals and state.saved_globals.nuGC then
		pcall(state.saved_globals.nuGC, 0.0005, 300, true)
	end
	if state.active and G and (not G.mp_replay_bake_overlay or G.mp_replay_bake_overlay.REMOVED)
		and MP.UI and MP.UI.show_replay_bake_overlay then
		MP.UI.show_replay_bake_overlay(BAKER.progress())
	else
		refresh_progress_ui(false)
	end
end

if MP.GAME_UPDATE_CYCLE and MP.GAME_UPDATE_CYCLE.register_after then
	MP.GAME_UPDATE_CYCLE.register_after("mp.replay.baker", function()
		if live.finishing and not state.pumping then
			local out_ch = get_channel(LIVE_FROM_CHANNEL)
			local done_msg = out_ch and out_ch.peek and out_ch:peek() or nil
			local stopped = live.worker_thread and type(live.worker_thread.isRunning) == "function"
				and not live.worker_thread:isRunning()
			if done_msg ~= nil or stopped then
				BAKER.flush_live()
			end
		end
		BAKER.update()
	end, 5)
end

return BAKER
