local BALATRO = MP.PLATFORM and MP.PLATFORM.BALATRO or {}

local function has_blind_hud_context()
	return (MP.LOBBY and MP.LOBBY.code) or (MP.REPLAY and MP.REPLAY.is_playing)
end

local function clear_coop_blind_base(self)
	if self then
		self.mp_coop_base_chips = nil
		self.mp_coop_scaled_chips = nil
	end
	if MP.GAME then
		MP.GAME.coop_blind_target_chips = nil
	end
end

local function get_server_coop_blind_amount()
	return MP.GAME and MP.GAME.coop_blind_server_target_chips or nil
end

local to_score_number = BALATRO.to_score_number or function(v) return tonumber(v) end

local function get_scaled_coop_blind_amount(self)
	if not (MP.is_coop_blind and MP.is_coop_blind()) then
		return nil
	end

	if not (self and self.chips ~= nil) then
		return nil
	end

	local server_amount = to_score_number(get_server_coop_blind_amount())
	local base_amount = to_score_number(self.mp_coop_base_chips) or to_score_number(self.chips)
	if base_amount == nil then
		return nil
	end
	if not self.mp_coop_base_chips then
		self.mp_coop_base_chips = base_amount
	end
	local current_ante = (G and G.GAME and G.GAME.round_resets and (G.GAME.round_resets.blind_ante or G.GAME.round_resets.ante)) or nil
	local blind_mult = self.config and self.config.blind and self.config.blind.mult or nil
	local used_server_target = server_amount ~= nil
	local scaled_amount = used_server_target and server_amount
		or MP.scale_coop_blind_amount and MP.scale_coop_blind_amount(base_amount, current_ante, blind_mult)
		or base_amount
	scaled_amount = to_score_number(scaled_amount)
	if scaled_amount == nil then
		return nil
	end
	self.mp_coop_scaled_chips = scaled_amount
	if MP.GAME then
		MP.GAME.coop_blind_target_chips = scaled_amount
	end
	return scaled_amount, used_server_target
end

local function apply_coop_blind_score_scaling(self)
	local scaled_amount, used_server_target = get_scaled_coop_blind_amount(self)
	if not scaled_amount then
		clear_coop_blind_base(self)
		return false
	end

	local chip_text = number_format(scaled_amount)
	if BALATRO.set_current_blind_score and BALATRO.set_current_blind_score(scaled_amount, chip_text) then
		return used_server_target
	end

	self.chips = scaled_amount
	self.chip_text = chip_text
	return used_server_target
end

MP.HOOKS.register_method_hook(Blind, "Blind", "draw", "mp.blind_hud.hide_floating_icon", {
	before = function(ctx, self)
		if self.hide_floating_icon then
			ctx.skip_original = true
			return
		end

		if self.boss_animatedSprite and (not self.states or self.states.visible ~= false) then
			local sprite = self.children and self.children.animatedSprite
			if sprite then
				local sep = 0.7
				sprite.VT.x = sprite.VT.x - sep
				sprite:draw_shader("dissolve", 0.05)
				sprite:draw_shader("dissolve")
				sprite.VT.x = sprite.VT.x + sep

				self.boss_animatedSprite.VT.x = sprite.VT.x + sep
				self.boss_animatedSprite.VT.y = sprite.VT.y
				self.boss_animatedSprite.VT.r = sprite.VT.r
				self.boss_animatedSprite.VT.scale = sprite.VT.scale
				self.boss_animatedSprite:draw_shader("dissolve", 0.05)
				self.boss_animatedSprite:draw_shader("dissolve")

				ctx.skip_original = true
				return
			end
		end
	end,
})

local get_blind_main_colour_ref = get_blind_main_colour
function get_blind_main_colour(type)
	local blind_choices = (G and G.GAME and G.GAME.round_resets and G.GAME.round_resets.blind_choices or nil)
	local is_pvp_blind = (blind_choices and blind_choices[type] == "bl_mp_nemesis") or type == "bl_mp_nemesis"
	if is_pvp_blind then
		type = MP.UTILS.get_pvp_blind_key()
	end

	return get_blind_main_colour_ref(type)
end

MP.HOOKS.register_method_hook(Blind, "Blind", "change_colour", "mp.blind_hud.nemesis_small_colour", {
	before = function(ctx, self)
		local small = false
		local blind_key = self and self.config and self.config.blind and self.config.blind.key or nil
		if blind_key == "bl_mp_nemesis" then
			local pvp_blind_key = MP.UTILS.get_pvp_blind_key()
			if pvp_blind_key == "bl_small" or pvp_blind_key == "bl_big" then
				small = true
			end
		end

		ctx.mp_blind_hud_original_boss = self.boss
		if small then
			self.boss = false
		end
	end,
	after = function(ctx, self)
		self.boss = ctx.mp_blind_hud_original_boss
		ctx.results = { n = 0 }
	end,
})

MP.HOOKS.register_method_hook(Blind, "Blind", "alert_debuff", "mp.spectator.skip_switch_debuff_alert", {
	before = function(ctx)
		-- Snapshot set_blind always calls alert_debuff (silent only skips juice).
		-- That queues the big "Face another player / boss effect" attention_text
		-- over the play area. Spectators must not see it on a target switch.
		if MP.SPECTATOR and MP.SPECTATOR.is_spectating and MP.SPECTATOR.applying_snapshot then
			ctx.skip_original = true
			ctx.results = { n = 0 }
		end
	end,
})

MP.HOOKS.register_method_hook(Blind, "Blind", "set_blind", "mp.blind_hud.nemesis_state", {
	after = function(ctx, self)
		local blind = ctx.args and ctx.args[1] or nil
		local reset = ctx.args and ctx.args[2] or nil
		local blind_key = (blind and blind.key) or (self and self.name) or nil
		local is_pvp_blind = blind_key == "bl_mp_nemesis"
		local is_pvp_round = is_pvp_blind
			or not not (G.GAME and G.GAME.round_resets and G.GAME.round_resets.pvp_blind_choices and G.GAME.round_resets.pvp_blind_choices[G.GAME.blind_on_deck])
		local is_dual_pvp_boss = is_pvp_round and not is_pvp_blind and not not (self.boss or (blind and blind.boss))
		if not is_pvp_blind and not is_dual_pvp_boss then
			self.pvp = nil
			if blind then
				if not reset then
					clear_coop_blind_base(self)
				end
				local uses_server_coop_target = apply_coop_blind_score_scaling(self)
				if MP.is_all_boss_blinds_enabled and MP.is_all_boss_blinds_enabled() then
					local blind_on_deck = G.GAME and G.GAME.blind_on_deck
					if MP.is_all_boss_normal_scaling_enabled and MP.is_all_boss_normal_scaling_enabled() and not uses_server_coop_target then
						if blind_on_deck == "Small" then
							self.chips = math.floor(self.chips * 0.5)
						elseif blind_on_deck == "Big" then
							self.chips = math.floor(self.chips * 0.75)
						end
						self.chip_text = number_format and number_format(self.chips) or tostring(self.chips)
					end
					if MP.is_all_boss_normal_rewards_enabled and MP.is_all_boss_normal_rewards_enabled() then
						if blind_on_deck == "Small" then self.dollars = 3
						elseif blind_on_deck == "Big" then self.dollars = 4 end
						if G.GAME and G.GAME.current_round then
							G.GAME.current_round.dollars_to_be_earned = self.dollars > 0 and (string.rep(localize("$"), self.dollars) .. "") or ""
						end
					end
				end
			elseif not reset then
				clear_coop_blind_base(self)
			end
			if self.boss_animatedSprite then
				self.boss_animatedSprite:remove()
				self.boss_animatedSprite = nil
			end
			self.hide_floating_icon = false
			if has_blind_hud_context() and MP.UI.reset_blind_HUD
				and not (MP.SPECTATOR and MP.SPECTATOR.applying_snapshot) then
				MP.UI.reset_blind_HUD()
			end
			return
		end

		if is_dual_pvp_boss then
			local boss_atlas_key = (blind and blind.atlas) or "blind_chips"
			local boss_atlas = BALATRO.get_animation_atlas(boss_atlas_key) or BALATRO.get_animation_atlas("blind_chips")
			local boss_pos = (blind and blind.pos) or (G.P_BLINDS and G.P_BLINDS.bl_small and G.P_BLINDS.bl_small.pos) or { x = 0, y = 0 }
			if self.boss_animatedSprite then
				self.boss_animatedSprite:remove()
			end
			self.boss_animatedSprite = BALATRO.create_animated_sprite(self.T.x, self.T.y, self.T.w, self.T.h, boss_atlas, boss_pos)
			BALATRO.apply_multiplayer_blind_sprite(MP.UTILS.get_pvp_blind_key())
		elseif self.boss_animatedSprite then
			self.boss_animatedSprite:remove()
			self.boss_animatedSprite = nil
		end

		if is_pvp_round then
			self.pvp = true
			if MP.UI and MP.UI.get_pvp_score_to_beat then
				local score_int, score_text = MP.UI.get_pvp_score_to_beat()
				if score_int then
					self.chips = (MP.INSANE_INT and MP.INSANE_INT.to_safe_number(score_int)) or 0
					self.chip_text = score_text or tostring(self.chips)
				end
			end
		end

		if
			(MP.is_ffa_mode and MP.is_ffa_mode())
			or (MP.is_duels_mode and MP.is_duels_mode())
			or (MP.is_teams_mode and MP.is_teams_mode())
		then
			if MP.UI.update_blind_HUD then
				MP.UI.update_blind_HUD()
			end
			self.hide_floating_icon = true
		end

		local boss = true
		local showdown = false
		local pvp_blind_key = MP.UTILS.get_pvp_blind_key()
		if pvp_blind_key == "bl_small" or pvp_blind_key == "bl_big" then
			boss = false
		end
		if pvp_blind_key == "bl_final_heart" then
			showdown = true
		end
		G.ARGS.spin.real = (G.SETTINGS.reduced_motion and 0 or 1) * (boss and (showdown and 0.5 or 0.25) or 0)
	end,
})

MP.HOOKS.register_method_hook(Blind, "Blind", "defeat", "mp.blind_hud.clean_boss_sprite", {
	after = function(ctx, self)
		if self and self.boss_animatedSprite then
			self.boss_animatedSprite:remove()
			self.boss_animatedSprite = nil
		end
	end,
})

local ease_background_colour_blind_ref = ease_background_colour_blind
function ease_background_colour_blind(state, blind_override)
	local current_blind = (G and G.GAME and G.GAME.blind) or nil
	local blind_name = blind_override or (current_blind and current_blind.name) or "Small Blind"
	blind_name = (blind_name == "" and "Small Blind" or blind_name)
	if blind_name == "bl_mp_nemesis" then
		blind_override = MP.UTILS.get_pvp_blind_key()
		local pvp_blind = G.P_BLINDS and G.P_BLINDS[blind_override]
		if pvp_blind then
			blind_override = pvp_blind.name
		end
	end

	return ease_background_colour_blind_ref(state, blind_override)
end

local add_round_eval_row_ref = add_round_eval_row
function add_round_eval_row(config)
	local current_blind = (G and G.GAME and G.GAME.blind) or nil
	local current_blind_key = current_blind and current_blind.config and current_blind.config.blind and current_blind.config.blind.key or current_blind and current_blind.name or nil
	if config.name == "blind1" and current_blind_key == "bl_mp_nemesis" and not (MP.SPECTATOR and MP.SPECTATOR.is_spectating) then
		local opponents = MP.OPPONENTS or {}
		local enemy_view = opponents.get_primary_enemy_state and opponents.get_primary_enemy_state()
		if current_blind then
			local score_text = nil
			if MP.UI and MP.UI.get_pvp_score_to_beat then
				local _, pvp_text = MP.UI.get_pvp_score_to_beat()
				if pvp_text and pvp_text ~= "" and pvp_text ~= "0" then
					score_text = pvp_text
				end
			end
			if not score_text and enemy_view then
				local etext = enemy_view.score_text or (MP.INSANE_INT and MP.INSANE_INT.to_string(enemy_view.score))
				if etext and etext ~= "" and etext ~= "0" then
					score_text = etext
				end
			end
			if score_text then
				current_blind.chip_text = score_text
			end

			local copy_fn = copy_table or function(t) local r = {} for k, v in pairs(t) do r[k] = v end return r end
			local pvp_blind_key = MP.UTILS and MP.UTILS.get_pvp_blind_key and MP.UTILS.get_pvp_blind_key() or "bl_small"
			if G.P_BLINDS and G.P_BLINDS[pvp_blind_key] then
				current_blind.pos = copy_fn(G.P_BLINDS[pvp_blind_key].pos)
			end
			if current_blind.config and current_blind.config.blind then
				current_blind.config.blind.atlas = "mp_player_blind_col"
			end
		end

		if MP.CANONICAL_STATE and MP.CANONICAL_STATE.record_eval_row then
			MP.CANONICAL_STATE.record_eval_row(config)
		end
		add_round_eval_row_ref(config)
		return
	end

	if MP.CANONICAL_STATE and MP.CANONICAL_STATE.record_eval_row then
		MP.CANONICAL_STATE.record_eval_row(config)
	end
	add_round_eval_row_ref(config)
end

MP.HOOKS.register_method_hook(Blind, "Blind", "disable", "mp.blind_hud.pvp_disable_guard", {
	before = function(ctx, self)
		if MP.is_pvp_boss() then
			ctx.skip_original = true
			ctx.results = { n = 0 }
			return
		end
		if MP.is_server_resolved_blind and MP.is_server_resolved_blind() then
			ctx.mp_coop_blind_guard = {
				chips = self and self.chips or nil,
				chip_text = self and self.chip_text or nil,
				hands_left = G and G.GAME and G.GAME.current_round and G.GAME.current_round.hands_left or nil,
			}
		end
	end,
	after = function(ctx, self)
		local guard = ctx.mp_coop_blind_guard
		if not guard or not self then
			return
		end
		-- Server-resolved co-op blinds own target chips and round hand counts.
		if guard.chips ~= nil then
			self.chips = guard.chips
		end
		if guard.chip_text ~= nil then
			self.chip_text = guard.chip_text
		end
		if guard.hands_left ~= nil and G and G.GAME and G.GAME.current_round then
			local cur_hands = tonumber(G.GAME.current_round.hands_left) or 0
			if cur_hands > guard.hands_left then
				G.GAME.current_round.hands_left = guard.hands_left
			end
		end
	end,
})

G.FUNCS = G.FUNCS or {}
local hud_blind_debuff_ref = G.FUNCS.HUD_blind_debuff
G.FUNCS.HUD_blind_debuff = function(e)
	if MP.UI and MP.UI.using_standings_blind_hud and MP.UI.using_standings_blind_hud() then
		return
	end
	if not (e and e.UIBox and G.HUD_blind == e.UIBox) then
		return
	end
	if hud_blind_debuff_ref then
		return hud_blind_debuff_ref(e)
	end
end
