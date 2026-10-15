MP.RECONNECT_PERSISTENCE = MP.RECONNECT_PERSISTENCE or {}

local RECONNECT_PERSISTENCE = MP.RECONNECT_PERSISTENCE
local function get_balatro()
	return (MP.PLATFORM and MP.PLATFORM.BALATRO) or {}
end

local RESUME_RUN_FILENAME = "mp_resume_run.jkr"
local RESUME_META_FILENAME = "mp_resume_meta.jkr"

local function get_profile_prefix()
	local profile = (G and G.SETTINGS and G.SETTINGS["profile"] or 1)
	return tostring(profile) .. "/"
end

function RECONNECT_PERSISTENCE.get_resume_run_path()
	return get_profile_prefix() .. RESUME_RUN_FILENAME
end

function RECONNECT_PERSISTENCE.get_resume_meta_path()
	return get_profile_prefix() .. RESUME_META_FILENAME
end

function RECONNECT_PERSISTENCE.decode_saved_table(path)
	local balatro = get_balatro()
	return balatro.read_saved_table and balatro.read_saved_table(path)
end

function RECONNECT_PERSISTENCE.write_saved_table(path, data)
	local balatro = get_balatro()
	return balatro.write_saved_table and balatro.write_saved_table(path, data)
end

function RECONNECT_PERSISTENCE.load_saved_resume_run_snapshot()
	return RECONNECT_PERSISTENCE.decode_saved_table(RECONNECT_PERSISTENCE.get_resume_run_path())
end

function RECONNECT_PERSISTENCE.load_saved_resume_meta_snapshot()
	return RECONNECT_PERSISTENCE.decode_saved_table(RECONNECT_PERSISTENCE.get_resume_meta_path())
end

function RECONNECT_PERSISTENCE.save_resume_snapshots(run_snapshot, meta_snapshot)
	local run_ok = RECONNECT_PERSISTENCE.write_saved_table(RECONNECT_PERSISTENCE.get_resume_run_path(), run_snapshot)
	local meta_ok = RECONNECT_PERSISTENCE.write_saved_table(RECONNECT_PERSISTENCE.get_resume_meta_path(), meta_snapshot)
	return not not (run_ok and meta_ok and RECONNECT_PERSISTENCE.has_saved_resume())
end

function RECONNECT_PERSISTENCE.save_resume_meta_snapshot(meta_snapshot)
	local meta_ok = RECONNECT_PERSISTENCE.write_saved_table(RECONNECT_PERSISTENCE.get_resume_meta_path(), meta_snapshot)
	local balatro = get_balatro()
	return not not (meta_ok and balatro.file_exists and balatro.file_exists(RECONNECT_PERSISTENCE.get_resume_meta_path()))
end

function RECONNECT_PERSISTENCE.has_saved_resume()
	local balatro = get_balatro()
	if not (balatro and balatro.file_exists) then
		return false
	end
	return balatro.file_exists(RECONNECT_PERSISTENCE.get_resume_run_path())
		and balatro.file_exists(RECONNECT_PERSISTENCE.get_resume_meta_path())
end

function RECONNECT_PERSISTENCE.clear_saved_resume_files()
	local balatro = get_balatro()
	if balatro and balatro.remove_file then
		balatro.remove_file(RECONNECT_PERSISTENCE.get_resume_run_path())
		balatro.remove_file(RECONNECT_PERSISTENCE.get_resume_meta_path())
	end
	return true
end

return RECONNECT_PERSISTENCE
