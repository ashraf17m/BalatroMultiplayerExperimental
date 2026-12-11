-- Pure HUD phase projection. One policy, derived from the replay contract's
-- HUD_PHASES table, used identically by live play, replay, spectating,
-- reconnect and seeking. It maps the engine phase to a row/panel policy and
-- nothing else: it never decides whether a round was won or lost, and it never
-- mutates simulation state. Row rendering stays in shared_score_hud_view.lua.
MP.HUD_PROJECTION = MP.HUD_PROJECTION or {}

local PROJECTION = MP.HUD_PROJECTION

local function phases()
	return (MP.REPLAY_CONTRACT and MP.REPLAY_CONTRACT.HUD_PHASES) or {}
end

local function is_pack_state(states, state)
	return state == states.TAROT_PACK
		or state == states.PLANET_PACK
		or state == states.SPECTRAL_PACK
		or state == states.STANDARD_PACK
		or state == states.BUFFOON_PACK
		or state == states.SMODS_BOOSTER_OPENED
end

local function phase_for_state(states, state)
	for _, ph in ipairs(phases()) do
		for _, name in ipairs(ph.engine_states) do
			if states[name] ~= nil and states[name] == state then
				return ph
			end
		end
	end
	return nil
end

-- Returns the contract HUD phase policy for the current engine state, or nil
-- outside a run. Packs resolve through PACK_INTERRUPT (the interrupted phase),
-- never through the latest location packet.
function PROJECTION.current()
	local states = G and G.STATES
	if not (states and G and G.GAME) then return nil end
	local state = G.STATE
	if is_pack_state(states, state) then
		local interrupt = tonumber(G.GAME.PACK_INTERRUPT) or G.GAME.PACK_INTERRUPT
		local resolved = interrupt and phase_for_state(states, interrupt)
		if resolved then return resolved end
	end
	return phase_for_state(states, state)
end

-- The row policy: "score" | "location" | "interrupted_phase" | "hidden".
function PROJECTION.row()
	local ph = PROJECTION.current()
	return ph and ph.row or "hidden"
end

-- The panel policy: "preserve" | "restore" | "remove".
function PROJECTION.panel()
	local ph = PROJECTION.current()
	return ph and ph.panel or "preserve"
end

return PROJECTION