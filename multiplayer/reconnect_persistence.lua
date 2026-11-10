MP.RECONNECT_PERSISTENCE = MP.RECONNECT_PERSISTENCE or {}

local RECONNECT_PERSISTENCE = MP.RECONNECT_PERSISTENCE
local SNAPSHOT_SCHEMA_VERSION = 1
local RESUME_SLOT_FILENAMES = { "mp_resume_a.jkr", "mp_resume_b.jkr" }
local LEGACY_RESUME_FILENAMES = { "mp_resume_run.jkr", "mp_resume_meta.jkr" }

local function get_balatro()
	return (MP.PLATFORM and MP.PLATFORM.BALATRO) or {}
end

local function get_profile_prefix()
	local profile = (G and G.SETTINGS and G.SETTINGS["profile"] or 1)
	return tostring(profile) .. "/"
end

local function get_resume_slot_path(slot_index)
	return get_profile_prefix() .. RESUME_SLOT_FILENAMES[slot_index]
end

function RECONNECT_PERSISTENCE.decode_saved_table(path)
	local balatro = get_balatro()
	if not balatro.read_saved_table then
		return nil, "Saved-data reading is unavailable."
	end

	local ok, saved_table, err = pcall(balatro.read_saved_table, path)
	if not ok then
		return nil, tostring(saved_table)
	end
	return saved_table, err
end

function RECONNECT_PERSISTENCE.write_saved_table(path, data)
	local balatro = get_balatro()
	return balatro.write_saved_table and balatro.write_saved_table(path, data)
end

local function is_valid_snapshot_envelope(envelope)
	return type(envelope) == "table"
		and envelope.schema_version == SNAPSHOT_SCHEMA_VERSION
		and type(envelope.snapshot_id) == "string"
		and envelope.snapshot_id ~= ""
		and type(envelope.revision) == "number"
		and envelope.revision >= 1
		and envelope.revision % 1 == 0
		and type(envelope.saved_at) == "number"
		and type(envelope.run_snapshot) == "table"
		and type(envelope.meta_snapshot) == "table"
		and type(envelope.meta_snapshot.lobby_code) == "string"
		and envelope.meta_snapshot.lobby_code ~= ""
		and type(envelope.meta_snapshot.reconnect_token) == "string"
		and envelope.meta_snapshot.reconnect_token ~= ""
end

local function load_snapshot_slot(slot_index)
	local envelope, err = RECONNECT_PERSISTENCE.decode_saved_table(get_resume_slot_path(slot_index))
	if not is_valid_snapshot_envelope(envelope) then
		return nil, err or "Saved match data is invalid or incomplete."
	end
	return envelope
end

local function load_snapshot_slots()
	local slots = {}
	for slot_index = 1, #RESUME_SLOT_FILENAMES do
		local envelope, err = load_snapshot_slot(slot_index)
		slots[slot_index] = {
			envelope = envelope,
			error = err,
		}
	end
	return slots
end

local function is_newer_snapshot(candidate, current)
	if not current then
		return true
	end
	if candidate.revision ~= current.revision then
		return candidate.revision > current.revision
	end
	return candidate.saved_at > current.saved_at
end

local function select_latest_snapshot(slots)
	local latest_index = nil
	for slot_index, slot in ipairs(slots) do
		if slot.envelope and is_newer_snapshot(slot.envelope, latest_index and slots[latest_index].envelope or nil) then
			latest_index = slot_index
		end
	end
	return latest_index, latest_index and slots[latest_index].envelope or nil
end

local function load_latest_snapshot()
	local slots = load_snapshot_slots()
	local latest_index, latest = select_latest_snapshot(slots)
	if not latest then
		return nil, "No valid saved match was found."
	end
	return latest, nil, latest_index, slots
end

local function make_snapshot_id()
	-- The table address distinguishes saves within one second without touching gameplay RNG.
	return tostring(os.time()) .. "-" .. tostring({})
end

function RECONNECT_PERSISTENCE.load_saved_resume_run_snapshot()
	local latest, err = load_latest_snapshot()
	if not latest then
		return nil, err
	end
	return latest.run_snapshot
end

function RECONNECT_PERSISTENCE.load_saved_resume_meta_snapshot()
	local latest, err = load_latest_snapshot()
	if not latest then
		return nil, err
	end
	return latest.meta_snapshot
end

function RECONNECT_PERSISTENCE.save_resume_snapshots(run_snapshot, meta_snapshot)
	if type(run_snapshot) ~= "table" or type(meta_snapshot) ~= "table" then
		return false
	end

	local slots = load_snapshot_slots()
	local latest_index, latest = select_latest_snapshot(slots)
	local target_index = latest_index == 1 and 2 or 1
	local revision = latest and latest.revision + 1 or 1
	local snapshot_id = make_snapshot_id()
	local envelope = {
		schema_version = SNAPSHOT_SCHEMA_VERSION,
		snapshot_id = snapshot_id,
		revision = revision,
		saved_at = os.time(),
		run_snapshot = run_snapshot,
		meta_snapshot = meta_snapshot,
	}

	if not RECONNECT_PERSISTENCE.write_saved_table(get_resume_slot_path(target_index), envelope) then
		return false
	end

	local written = load_snapshot_slot(target_index)
	return not not (written and written.snapshot_id == snapshot_id and written.revision == revision)
end

function RECONNECT_PERSISTENCE.save_resume_meta_snapshot(meta_snapshot)
	local latest = load_latest_snapshot()
	if not latest then
		return false
	end
	return RECONNECT_PERSISTENCE.save_resume_snapshots(latest.run_snapshot, meta_snapshot)
end

function RECONNECT_PERSISTENCE.has_saved_resume()
	return load_latest_snapshot() ~= nil
end

function RECONNECT_PERSISTENCE.clear_saved_resume_files()
	local balatro = get_balatro()
	if balatro and balatro.remove_file then
		for _, filename in ipairs(RESUME_SLOT_FILENAMES) do
			balatro.remove_file(get_profile_prefix() .. filename)
		end
		for _, filename in ipairs(LEGACY_RESUME_FILENAMES) do
			balatro.remove_file(get_profile_prefix() .. filename)
		end
	end
	return true
end

return RECONNECT_PERSISTENCE
