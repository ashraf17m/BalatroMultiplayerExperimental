-- Executor readiness policy, driven by the contract registry.
--
-- Replaces the old hardcoded sim_busy exception lists (IDLE_HAND_SHARED_EVENTS,
-- OPPONENT_PRESENTATION_EVENTS, the HAND_PLAYED phase-action carve-out and the
-- queue-head promotion hack). Each event's readiness class is declared on its
-- registry entry (see replay_contract/events.lua); this module turns that class
-- plus the live engine phase into a single busy/not-busy decision.
--
-- The engine-specific stable-boundary test is supplied by the caller as
-- `engine_busy`, so this module owns POLICY while the playback engine owns the
-- engine measurement. That keeps the same canonical/fallback boundary check the
-- engine already uses, without duplicating it here.
MP.REPLAY_READINESS = MP.REPLAY_READINESS or {}

local READINESS = MP.REPLAY_READINESS

local CLASS_BY_ID = {}
for _, entry in ipairs(MP.REPLAY_CONTRACT and MP.REPLAY_CONTRACT.EVENTS or {}) do
	CLASS_BY_ID[entry.id] = entry.readiness or "stable"
end

local function class_of(action_type)
	return CLASS_BY_ID[action_type] or "stable"
end

-- Returns true when the action must wait, false when it may apply now.
--   action_type     the event being considered
--   queue_head_type the type of the current queue head (for phase promotion), or nil
--   engine_busy     function() -> true when the engine has not reached a stable boundary
function READINESS.is_busy(action_type, queue_head_type, engine_busy)
	local class = class_of(action_type)

	-- Presentation events mutate only the HUD projection, never the simulation;
	-- they apply the instant they arrive, regardless of engine phase.
	if class == "presentation" then
		return false
	end

	-- A server-resolved blind can legitimately idle in HAND_PLAYED. Only events
	-- declared idle_hand, or the recorded phase_transition out of that idle, may
	-- cross that boundary. If a phase_transition is already at the queue head,
	-- the following action is promoted with it (the old head-of-line rule, now
	-- expressed via the registry rather than a hardcoded type list).
	if G and G.STATES and G.STATE == G.STATES.HAND_PLAYED and class ~= "idle_hand" then
		local phase_action = class == "phase_transition"
		if queue_head_type and class_of(queue_head_type) == "phase_transition" then
			phase_action = true
		end
		if not phase_action then
			return true
		end
	end

	return engine_busy()
end

return READINESS