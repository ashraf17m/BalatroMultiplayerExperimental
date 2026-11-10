MP.REPLAY_STORE = MP.REPLAY_STORE or {}

local STORE = MP.REPLAY_STORE
local json = require("json")

local FORMAT_VERSION = 2
STORE.FORMAT_VERSION = FORMAT_VERSION
local ROOT_DIRECTORY = "mp_replays"
local LATEST_MANIFEST = "latest.jkr"
local TEMPORARY_DIRECTORY = "temporary"
local SAVED_DIRECTORY = "saved"
local ACTIONS_FILENAME = "actions.jsonl"
local SETTLEMENTS_FILENAME = "settlements.jsonl"
local INITIAL_SNAPSHOT_FILENAME = "initial.jkr"
local REPLAY_MANIFEST_FILENAME = "replay.jkr"
local MANIFEST_WRITE_INTERVAL = 50

local active_recording = nil

local function filesystem()
	return love and love.filesystem or nil
end

local function profile_root()
	local profile = G and G.SETTINGS and G.SETTINGS.profile or 1
	return tostring(profile) .. "/" .. ROOT_DIRECTORY
end

local function temporary_root()
	return profile_root() .. "/" .. TEMPORARY_DIRECTORY
end

local function saved_root()
	return profile_root() .. "/" .. SAVED_DIRECTORY
end

local function latest_manifest_path()
	return profile_root() .. "/" .. LATEST_MANIFEST
end

local function balatro()
	return MP.PLATFORM and MP.PLATFORM.BALATRO or {}
end

local function trace_replay(event, fields)
	if MP.UTILS and MP.UTILS.trace_gameplay then
		MP.UTILS.trace_gameplay("replay", event, fields)
	end
end

local function is_valid_id(id)
	return type(id) == "string" and #id <= 100 and id:match("^[%w%-]+$") ~= nil
end

local function make_recording_id()
	local actor = tostring(G and G.MP_ID or "local"):gsub("[^%w%-]", ""):sub(1, 32)
	local process = tostring({}):gsub("[^%w]", "")
	local elapsed = love and love.timer and love.timer.getTime and love.timer.getTime() or 0
	local fraction = math.floor((elapsed % 1) * 1000000000)
	return string.format("%d-%s-%s-%09d", os.time(), actor, process, fraction):sub(1, 100)
end

local function read_table(path)
	local reader = balatro().read_saved_table
	if not reader then
		return nil, "Saved-data reading is unavailable."
	end
	local ok, value, err = pcall(reader, path)
	if not ok then
		return nil, tostring(value)
	end
	return value, err
end

local function write_table(path, value)
	local writer = balatro().write_saved_table
	if not writer then
		return false
	end
	local ok, written = pcall(writer, path, value)
	return ok and written == true
end

local function ensure_directory(path)
	local fs = filesystem()
	if not (fs and fs.createDirectory) then
		return false
	end
	local ok, result = pcall(fs.createDirectory, path)
	return ok and result ~= false
end

local function remove_tree(path)
	local fs = filesystem()
	if not (fs and fs.getDirectoryItems and fs.getInfo and fs.remove) then
		return false
	end
	local info_ok, info = pcall(fs.getInfo, path)
	if not info_ok then
		return false
	end
	if not info then
		return true
	end

	local success = true
	if info.type == "directory" then
		local items_ok, items = pcall(fs.getDirectoryItems, path)
		if not items_ok then
			return false
		end
		for _, name in ipairs(items or {}) do
			if not remove_tree(path .. "/" .. name) then
				success = false
			end
		end
	end
	local remove_ok, removed = pcall(fs.remove, path)
	if not remove_ok or removed == false then
		success = false
	end
	local check_ok, remaining = pcall(fs.getInfo, path)
	return success and check_ok and not remaining
end

local function directory_size(path)
	local fs = filesystem()
	if not (fs and fs.getInfo and fs.getDirectoryItems) then
		return nil
	end
	local info_ok, info = pcall(fs.getInfo, path)
	if not info_ok or not info or info.type ~= "directory" then
		return nil
	end
	local items_ok, items = pcall(fs.getDirectoryItems, path)
	if not items_ok or type(items) ~= "table" then
		return nil
	end

	local total = 0
	for _, name in ipairs(items) do
		local child_path = path .. "/" .. name
		local child_ok, child = pcall(fs.getInfo, child_path)
		if not child_ok or not child then
			return nil
		end
		if child.type == "directory" then
			local size = directory_size(child_path)
			if size == nil then
				return nil
			end
			total = total + size
		elseif child.type == "file" and type(child.size) == "number" and child.size >= 0 then
			total = total + child.size
		else
			return nil
		end
	end
	return total
end

local function read_manifest(path)
	local manifest = read_table(path)
	if type(manifest) ~= "table" then return nil end
	if manifest.format_version ~= FORMAT_VERSION then
		return nil, "Unsupported replay format version: " .. tostring(manifest.format_version) .. ". This installation reads version " .. tostring(FORMAT_VERSION) .. "."
	end
	if not is_valid_id(manifest.id) then return nil, "Invalid replay manifest." end
	return manifest
end

local function active_manifest_path()
	return active_recording and (active_recording.directory .. "/" .. REPLAY_MANIFEST_FILENAME) or nil
end

local function active_recording_is_accessible()
	local path = active_manifest_path()
	local manifest = path and read_manifest(path)
	return not not (manifest and manifest.id == active_recording.id)
end

local function write_active_manifest()
	if not active_recording then
		return false
	end
	active_recording.manifest.action_count = active_recording.action_count
	active_recording.manifest.settled_count = active_recording.settled_count or 0
	active_recording.manifest.updated_at = os.time()
	return write_table(active_manifest_path(), active_recording.manifest)
end

local function fail_active_recording(message)
	if not active_recording then
		return false
	end
	active_recording.failed = true
	active_recording.manifest.status = "error"
	active_recording.manifest.error = tostring(message or "Replay storage failed.")
	trace_replay("recording_failed", {
		replay_id = active_recording.id, step = active_recording.action_count,
		error = active_recording.manifest.error, level = "error",
	})
	write_active_manifest()
	return false
end

local function prune_temporary_recordings()
	local fs = filesystem()
	if not (fs and fs.getDirectoryItems) then
		return
	end
	local ok, items = pcall(fs.getDirectoryItems, temporary_root())
	if not ok then
		return
	end
	for _, id in ipairs(items or {}) do
		if is_valid_id(id) and (not active_recording or id ~= active_recording.id) then
			local directory = temporary_root() .. "/" .. id
			local manifest = read_manifest(directory .. "/" .. REPLAY_MANIFEST_FILENAME)
			-- Another process may still be writing a recording. Finished or
			-- interrupted temporary replays are safe to replace.
			if manifest and manifest.status ~= "recording" then
				remove_tree(directory)
			end
		end
	end
end

function STORE.begin_match(metadata)
	local fs = filesystem()
	if not (fs and fs.write and fs.append) then
		return nil, "Replay storage is unavailable."
	end

	local id = make_recording_id()
	local directory = temporary_root() .. "/" .. id
	if not ensure_directory(directory) then
		return nil, "Could not create the replay directory."
	end

	local actions_path = directory .. "/" .. ACTIONS_FILENAME
	local settlements_path = directory .. "/" .. SETTLEMENTS_FILENAME
	for _, path in ipairs({ actions_path, settlements_path }) do
		local ok, written = pcall(fs.write, path, "")
		if not ok or written == false then
			remove_tree(directory)
			return nil, "Could not create the replay journals."
		end
	end

	active_recording = {
		id = id,
		directory = directory,
		actions_path = actions_path,
		settlements_path = settlements_path,
		action_count = 0,
		settled_count = 0,
		event_ids = {},
		action_types = {},
		completed_steps = {},
		manifest = {
			format_version = FORMAT_VERSION,
			id = id,
			created_at = os.time(),
			status = "recording",
			metadata = type(metadata) == "table" and metadata or {},
			checkpoints = {},
		},
	}
	if not write_active_manifest() then
		remove_tree(directory)
		active_recording = nil
		return nil, "Could not create the replay manifest."
	end
	-- Establish the replacement before removing any finished predecessor.
	prune_temporary_recordings()
	return id
end

local function append_journal_line(path, encoded, failure)
	local fs = filesystem()
	local info_ok, info = pcall(fs.getInfo, path)
	if not info_ok or not info then return false end
	local ok, appended = pcall(fs.append, path, encoded .. "\n")
	if not ok or appended == false then return fail_active_recording(failure) end
	return true
end

function STORE.append_action(encoded_action)
	if not active_recording or active_recording.failed then return false end
	if type(encoded_action) ~= "string" or encoded_action == "" then
		return fail_active_recording("Invalid replay action.")
	end
	local decoded_ok, action = pcall(json.decode, encoded_action)
	local expected_step = active_recording.action_count + 1
	if not decoded_ok or type(action) ~= "table" or action.format ~= "mpe.action_replay"
		or action.formatVersion ~= FORMAT_VERSION or action.sequence ~= expected_step
		or type(action.eventId) ~= "string" or action.eventId == "" or type(action.type) ~= "string"
		or type(action.matchId) ~= "string" or type(action.actorId) ~= "string"
		or type(action.source) ~= "string" or type(action.payloadSchema) ~= "string"
		or type(action.payload) ~= "table" or type(action.boundary) ~= "string"
		or (active_recording.match_id and active_recording.match_id ~= action.matchId) then
		return fail_active_recording("Invalid or out-of-order replay action envelope.")
	end
	if not append_journal_line(active_recording.actions_path, encoded_action, "Could not append a replay action.") then
		return false
	end
	active_recording.action_count = expected_step
	active_recording.match_id = active_recording.match_id or action.matchId
	active_recording.event_ids[expected_step] = action.eventId
	active_recording.action_types[expected_step] = action.type
	if expected_step % MANIFEST_WRITE_INTERVAL == 0 then write_active_manifest() end
	return true
end

function STORE.complete_action(encoded_completion)
	if not active_recording or active_recording.failed then return false end
	local decoded_ok, completion = pcall(json.decode, encoded_completion)
	local step = decoded_ok and type(completion) == "table" and tonumber(completion.sequence) or nil
	if not step or step < 1 or step > active_recording.action_count or step % 1 ~= 0
		or completion.format ~= "mpe.action_replay" or completion.formatVersion ~= FORMAT_VERSION
		or completion.settled ~= true or completion.matchId ~= active_recording.match_id
		or active_recording.event_ids[step] ~= completion.eventId
		or active_recording.action_types[step] ~= completion.type then
		return fail_active_recording("Invalid replay settlement marker.")
	end
	if active_recording.completed_steps[step] then return true end
	if not append_journal_line(active_recording.settlements_path, encoded_completion, "Could not append a replay settlement.") then
		return false
	end
	active_recording.completed_steps[step] = true
	active_recording.settled_count = active_recording.settled_count + 1
	return true
end

local function hash_snapshot(snapshot)
	local fingerprint = MP.STATE_FINGERPRINT
	if not (fingerprint and fingerprint.hash_snapshot) then
		return nil, "Replay state verification is unavailable."
	end
	return fingerprint.hash_snapshot(snapshot)
end

-- Integrity belongs to the persisted representation, which is what playback
-- reads. The game's save serializer can normalize tables and numeric values.
local function write_snapshot(path, snapshot, expected_step, position, write_error)
	if not (MP.CANONICAL_STATE and MP.CANONICAL_STATE.validate) then
		return nil, "Canonical replay state validation is unavailable."
	end
	local valid, err = MP.CANONICAL_STATE.validate(snapshot)
	if not valid then return nil, err end
	if snapshot.position ~= position then
		return nil, "The replay snapshot has an invalid boundary position: " .. tostring(snapshot.position)
	end
	if not write_table(path, snapshot) then return nil, write_error end
	local persisted = read_table(path)
	if type(persisted) ~= "table" or tonumber(persisted.step) ~= expected_step
		or persisted.position ~= position then
		return nil, "The saved replay snapshot could not be read at the same action boundary."
	end
	valid, err = MP.CANONICAL_STATE.validate(persisted)
	if not valid then return nil, "The persisted replay snapshot is invalid: " .. tostring(err) end
	return hash_snapshot(persisted)
end

function STORE.capture_initial_snapshot(snapshot, metadata)
	if not active_recording or active_recording.failed or type(snapshot) ~= "table" then
		return false
	end
	if not active_recording_is_accessible() then
		active_recording = nil
		return false
	end
	local initial_step = tonumber(snapshot.step)
	if not initial_step or initial_step < 0 or initial_step % 1 ~= 0 then
		return fail_active_recording("The initial replay snapshot has an invalid action boundary.")
	end
	local state_hash, hash_err = write_snapshot(
		active_recording.directory .. "/" .. INITIAL_SNAPSHOT_FILENAME,
		snapshot,
		initial_step,
		"initial",
		"Could not save the initial replay state."
	)
	if not state_hash then
		return fail_active_recording(hash_err)
	end
	active_recording.manifest.initial_snapshot = INITIAL_SNAPSHOT_FILENAME
	-- Server events can arrive before Game:start_run. Their effects are already
	-- represented here, so the snapshot is the first boundary of this recording,
	-- even when it follows one or more journaled actions.
	active_recording.manifest.initial_step = initial_step
	active_recording.manifest.initial_state_hash = state_hash
	if type(metadata) == "table" then
		for key, value in pairs(metadata) do
			active_recording.manifest.metadata[key] = value
		end
	end
	return write_active_manifest()
end

function STORE.capture_checkpoint(step, snapshot, position)
	if not active_recording or active_recording.failed or type(snapshot) ~= "table" then
		return false, "Replay recording is not active."
	end
	if not active_recording_is_accessible() then
		active_recording = nil
		return false, "The replay recording is no longer accessible."
	end
	step = tonumber(step)
	position = position or "after_action"
	if not step or step < 1 or step % 1 ~= 0 or step > active_recording.action_count
		or position ~= "after_action" then
		return fail_active_recording("The replay checkpoint must follow a recorded action.")
	end
	if tonumber(snapshot.step) ~= step then
		return fail_active_recording("The replay checkpoint has the wrong action boundary.")
	end
	-- A retry after a manifest/checkpoint write failure must not append a
	-- duplicate manifest entry for an already durable checkpoint.
	for _, existing in ipairs(active_recording.manifest.checkpoints) do
		if tonumber(existing.step) == step and existing.position == position then return true end
	end
	local filename = "checkpoint_" .. tostring(step) .. ".jkr"
	local state_hash, hash_err = write_snapshot(
		active_recording.directory .. "/" .. filename,
		snapshot,
		step,
		position,
		"Could not save a replay checkpoint."
	)
	if not state_hash then return fail_active_recording(hash_err) end
	active_recording.manifest.checkpoints[#active_recording.manifest.checkpoints + 1] = {
		step = step, path = filename, position = position, state_hash = state_hash,
	}
	return write_active_manifest()
end

function STORE.finish_match(result, status)
	if not active_recording then
		return false
	end
	if not active_recording_is_accessible() then
		active_recording = nil
		return false
	end
	local recording = active_recording
	recording.manifest.action_count = recording.action_count
	recording.manifest.settled_count = recording.settled_count
	recording.manifest.completed_at = os.time()
	recording.manifest.updated_at = recording.manifest.completed_at
	recording.manifest.status = recording.failed and "error" or (status or "completed")
	recording.manifest.result = result
	local written = write_table(recording.directory .. "/" .. REPLAY_MANIFEST_FILENAME, recording.manifest)
	if written then
		active_recording = nil
	end
	return written
end

local function read_journal(directory, filename, label, validate)
	local fs = filesystem()
	if not (fs and fs.read) then return nil, "Replay reading is unavailable." end
	local ok, contents = pcall(fs.read, directory .. "/" .. filename)
	if not ok or type(contents) ~= "string" then return nil, "The replay " .. label .. " journal is missing." end
	local normalized = contents:gsub("\r\n", "\n")
	local records, position, truncated = {}, 1, false
	while position <= #normalized do
		local newline = normalized:find("\n", position, true)
		local line = normalized:sub(position, newline and newline - 1 or #normalized)
		if line ~= "" then
			local decoded_ok, record = pcall(json.decode, line)
			if not decoded_ok or not validate(record, #records + 1) then
				if newline then return nil, "The replay contains an invalid complete " .. label .. "." end
				truncated = true
				break
			end
			records[#records + 1] = record
		end
		if not newline then break end
		position = newline + 1
	end
	return records, nil, truncated
end

local function valid_action_envelope(action, expected_step)
	if type(action) ~= "table" or action.format ~= "mpe.action_replay"
		or action.formatVersion ~= FORMAT_VERSION or action.sequence ~= expected_step
		or type(action.eventId) ~= "string" or type(action.matchId) ~= "string"
		or type(action.actorId) ~= "string" or type(action.source) ~= "string"
		or type(action.type) ~= "string" or type(action.payloadSchema) ~= "string"
		or type(action.payload) ~= "table" or type(action.boundary) ~= "string" then return false end
	local contract = MP.REPLAY_CONTRACT
	local entry = contract and contract.get_event and contract.get_event(action.type)
	return not entry or (entry.coverage == "recorded" and entry.origin == action.source
		and entry.payload_schema == action.payloadSchema and entry.boundary == action.boundary)
end

local function read_actions(directory)
	return read_journal(directory, ACTIONS_FILENAME, "action", valid_action_envelope)
end

local function read_settlements(directory)
	return read_journal(directory, SETTLEMENTS_FILENAME, "settlement", function(marker)
		return type(marker) == "table" and marker.format == "mpe.action_replay"
			and marker.formatVersion == FORMAT_VERSION and marker.settled == true
			and type(marker.sequence) == "number" and marker.sequence >= 1 and marker.sequence % 1 == 0
			and type(marker.eventId) == "string" and type(marker.matchId) == "string"
			and type(marker.type) == "string"
	end)
end

local function verify_snapshot(snapshot, expected_hash, expected_step)
	if type(snapshot) ~= "table" then
		return false, "The replay snapshot is missing."
	end
	if expected_step ~= nil and tonumber(snapshot.step) ~= expected_step then
		return false, "The replay snapshot belongs to a different action boundary."
	end
	if expected_hash ~= nil then
		if type(expected_hash) ~= "string" or expected_hash == "" then
			return false, "The replay snapshot has an invalid integrity fingerprint."
		end
		local actual_hash, err = hash_snapshot(snapshot)
		if not actual_hash then
			return false, err
		end
		if actual_hash ~= expected_hash then
			return false, "The replay snapshot failed its integrity check."
		end
	end
	return true
end

local function load_replay(manifest, directory)
	local actions, err, truncated = read_actions(directory)
	if not actions then return nil, err end
	local settlements, settlement_err, settlements_truncated = read_settlements(directory)
	if not settlements then return nil, settlement_err end
	local by_step = {}
	for _, action in ipairs(actions) do action.settled = false; by_step[action.sequence] = action end
	for _, marker in ipairs(settlements) do
		local action = by_step[marker.sequence]
		if not action or action.eventId ~= marker.eventId or action.type ~= marker.type
			or action.matchId ~= marker.matchId or action.settled then
			return nil, "The replay settlement does not match its accepted action."
		end
		action.settled = true
		action.settledVerification = marker.verification
	end
	local replay = {
		manifest = manifest, metadata = manifest.metadata or {}, actions = actions,
		checkpoints = manifest.checkpoints or {}, directory = directory,
	}
	if manifest.initial_snapshot then
		if type(manifest.initial_snapshot) ~= "string"
			or not manifest.initial_snapshot:match("^[%w_%-]+%.jkr$") then
			return nil, "Invalid replay starting state."
		end
		replay.initial_snapshot = read_table(directory .. "/" .. manifest.initial_snapshot)
		if not (MP.CANONICAL_STATE and MP.CANONICAL_STATE.validate) then
			return nil, "Canonical replay state validation is unavailable."
		end
		local valid, validation_err = MP.CANONICAL_STATE.validate(replay.initial_snapshot)
		if not valid then return nil, validation_err end
		if replay.initial_snapshot.position ~= "initial" then return nil, "Invalid initial snapshot position." end
		local initial_step = tonumber(replay.initial_snapshot.step)
		if not initial_step or initial_step < 0 or initial_step % 1 ~= 0 or initial_step > #actions then
			return nil, "The replay has an invalid initial action boundary."
		end
		if manifest.initial_step ~= nil and tonumber(manifest.initial_step) ~= initial_step then
			return nil, "The replay's initial action boundary does not match its manifest."
		end
		manifest.initial_step = initial_step
		local verified, verify_err = verify_snapshot(replay.initial_snapshot, manifest.initial_state_hash, initial_step)
		if not verified then return nil, verify_err end
	end
	if manifest.status == "recording" or truncated or settlements_truncated then manifest.status = "interrupted" end
	if truncated or settlements_truncated then manifest.warning = "An incomplete final journal entry was excluded." end
	manifest.action_count = #actions
	manifest.settled_count = #settlements
	return replay
end

local function latest_recording()
	local fs = filesystem()
	local best_manifest, best_directory, latest_error
	if fs and fs.getDirectoryItems then
		local ok, items = pcall(fs.getDirectoryItems, temporary_root())
		if ok then
			for _, id in ipairs(items or {}) do
				if is_valid_id(id) then
					local directory = temporary_root() .. "/" .. id
					local manifest, manifest_err = read_manifest(directory .. "/" .. REPLAY_MANIFEST_FILENAME)
					latest_error = manifest_err or latest_error
					if manifest then
						local better = not best_manifest
						if best_manifest then
							local recording = manifest.status == "recording"
							local best_recording = best_manifest.status == "recording"
							local timestamp = tonumber(manifest.completed_at or manifest.updated_at or manifest.created_at) or 0
							local best_timestamp = tonumber(best_manifest.completed_at or best_manifest.updated_at or best_manifest.created_at) or 0
							better = (best_recording and not recording)
								or (recording == best_recording and (timestamp > best_timestamp
									or (timestamp == best_timestamp and manifest.id > best_manifest.id)))
						end
						if better then best_manifest, best_directory = manifest, directory end
					end
				end
			end
		end
	end
	if best_manifest then return best_manifest, best_directory end
	local legacy, legacy_err = read_manifest(latest_manifest_path())
	if legacy then return legacy, temporary_root() .. "/" .. legacy.id end
	return nil, nil, legacy_err or latest_error
end

local function trace_load_failure(source, replay_id, replay, err)
	if not replay then
		trace_replay("load_failed", {
			source = source, replay_id = replay_id, error = err, level = "error",
		})
	end
	return replay, err
end

function STORE.load_latest()
	local manifest, directory, read_err = latest_recording()
	if not manifest then return nil, read_err or "No recent match was found." end
	return trace_load_failure("latest", manifest.id, load_replay(manifest, directory))
end

function STORE.load_saved(id)
	if not is_valid_id(id) then return nil, "Invalid replay ID." end
	local directory = saved_root() .. "/" .. id
	local manifest, read_err = read_manifest(directory .. "/" .. REPLAY_MANIFEST_FILENAME)
	if not manifest then return nil, read_err or "Saved replay not found." end
	return trace_load_failure("saved", id, load_replay(manifest, directory))
end

-- A checkpoint numbered N contains the canonical state after N complete actions.
function STORE.read_checkpoint(replay, target_step)
	if type(replay) ~= "table" or type(replay.manifest) ~= "table" then return nil, "Invalid replay." end
	local id = replay.manifest.id
	local temporary = temporary_root() .. "/" .. tostring(id)
	local saved = saved_root() .. "/" .. tostring(id)
	if not is_valid_id(id) or (replay.directory ~= temporary and replay.directory ~= saved) then
		return nil, "Invalid replay directory."
	end
	local initial_step = tonumber(replay.initial_snapshot and replay.initial_snapshot.step) or 0
	target_step = math.max(initial_step, math.floor(tonumber(target_step) or 0))
	local selected
	for _, checkpoint in ipairs(replay.checkpoints or {}) do
		if checkpoint.position == "after_action" then
			local step = tonumber(checkpoint.step)
			if not step or step < 1 or step % 1 ~= 0 then return nil, "Invalid replay checkpoint boundary." end
			if step <= target_step and step >= initial_step
				and (not selected or step > tonumber(selected.step)) then selected = checkpoint end
		end
	end
	if not selected then
		if not replay.initial_snapshot then return nil, "The replay has no canonical starting state." end
		local verified, err = verify_snapshot(replay.initial_snapshot, replay.manifest.initial_state_hash, initial_step)
		if not verified then return nil, err end
		return replay.initial_snapshot, initial_step
	end
	if type(selected.path) ~= "string" or not selected.path:match("^[%w_%-]+%.jkr$") then
		return nil, "Invalid replay checkpoint."
	end
	local snapshot = read_table(replay.directory .. "/" .. selected.path)
	local selected_step = tonumber(selected.step)
	local valid, validation_err = MP.CANONICAL_STATE.validate(snapshot)
	if not valid then return nil, validation_err end
	if snapshot.position ~= "after_action" then return nil, "Invalid replay checkpoint position." end
	local verified, err = verify_snapshot(snapshot, selected.state_hash, selected_step)
	if not verified then return nil, err end
	return snapshot, selected_step
end

local function copy_file(source, destination)
	local fs = filesystem()
	if not (fs and fs.read and fs.write) then
		return false
	end
	local read_ok, contents = pcall(fs.read, source)
	if not read_ok or type(contents) ~= "string" then
		return false
	end
	local write_ok, written = pcall(fs.write, destination, contents)
	return write_ok and written ~= false
end

function STORE.save_latest(expected_id)
	local manifest, source = latest_recording()
	if not manifest then
		return nil, "No recent match was found."
	end
	if expected_id ~= nil and manifest.id ~= expected_id then
		return nil, "A newer match has replaced this temporary replay."
	end
	if manifest.status == "recording" then
		return nil, "Finish the match before saving its replay."
	end

	local destination = saved_root() .. "/" .. manifest.id
	local destination_manifest = destination .. "/" .. REPLAY_MANIFEST_FILENAME
	if read_manifest(destination_manifest) then
		return manifest.id
	end
	if not ensure_directory(destination) then
		return nil, "Could not create the saved replay directory."
	end

	local filenames = { ACTIONS_FILENAME, SETTLEMENTS_FILENAME, manifest.initial_snapshot }
	for _, checkpoint in ipairs(manifest.checkpoints or {}) do
		filenames[#filenames + 1] = checkpoint.path
	end
	for _, filename in ipairs(filenames) do
		if type(filename) ~= "string" or filename:find("/", 1, true)
			or not copy_file(source .. "/" .. filename, destination .. "/" .. filename) then
			remove_tree(destination)
			return nil, "Could not copy the complete replay."
		end
	end

	local saved_manifest = {}
	for key, value in pairs(manifest) do
		saved_manifest[key] = value
	end
	saved_manifest.saved_at = os.time()
	if saved_manifest.status == "recording" then
		saved_manifest.status = "interrupted"
	end
	if not write_table(destination_manifest, saved_manifest) then
		remove_tree(destination)
		return nil, "Could not save the replay manifest."
	end
	return manifest.id
end

function STORE.list_saved()
	local fs = filesystem()
	if not (fs and fs.getDirectoryItems) then
		return {}
	end
	local ok, items = pcall(fs.getDirectoryItems, saved_root())
	if not ok then
		return {}
	end
	local replays = {}
	for _, id in ipairs(items or {}) do
		if is_valid_id(id) then
			local directory = saved_root() .. "/" .. id
			local manifest = read_manifest(directory .. "/" .. REPLAY_MANIFEST_FILENAME)
			if manifest then
				replays[#replays + 1] = {
					id = id,
					created_at = manifest.created_at,
					saved_at = manifest.saved_at,
					status = manifest.status,
					result = manifest.result,
					action_count = manifest.action_count or 0,
					metadata = manifest.metadata or {},
					size_bytes = directory_size(directory),
				}
			end
		end
	end
	table.sort(replays, function(a, b)
		local a_saved = tonumber(a.saved_at) or 0
		local b_saved = tonumber(b.saved_at) or 0
		if a_saved ~= b_saved then
			return a_saved > b_saved
		end
		return a.id < b.id
	end)
	return replays
end

function STORE.delete_saved(id)
	if not is_valid_id(id) then
		return false, "Invalid replay ID."
	end
	local path = saved_root() .. "/" .. id
	if not read_manifest(path .. "/" .. REPLAY_MANIFEST_FILENAME) then
		return false, "Saved replay not found."
	end
	if not remove_tree(path) then
		return false, "The replay files could not be completely removed."
	end
	return true
end

return STORE
