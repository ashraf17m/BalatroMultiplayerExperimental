local has_mp = type(_G.MP) == "table"
local SEEK_PACK = (has_mp and _G.MP.REPLAY_SEEK_PACK) or {}
if has_mp then
	_G.MP.REPLAY_SEEK_PACK = SEEK_PACK
end

SEEK_PACK.VERSION = 1
SEEK_PACK.KEYFRAME_INTERVAL = 12
SEEK_PACK.TIMELINE_FILENAME = "timeline.jkr"
SEEK_PACK.BLOBS_FILENAME = "seek_blobs.bin"

local COMPRESSED_TAG = "MPD1"
local RAW_TAG = "MPR0"
local NO_CHANGE = {}

local function clone_value(value, seen)
	if type(value) ~= "table" then
		return value
	end
	seen = seen or {}
	if seen[value] then
		error("Cannot clone cyclic value in replay seek pack.", 0)
	end
	seen[value] = true
	local out = {}
	for key, child in pairs(value) do
		out[key] = clone_value(child, seen)
	end
	seen[value] = nil
	return out
end
SEEK_PACK.clone_value = clone_value

local function is_atomic_marker(value)
	return type(value) == "table" and rawget(value, "__mp_type") ~= nil
end

local function values_equal(left, right)
	if left == right then
		return true
	end
	if type(left) == "number" and type(right) == "number" then
		return left ~= left and right ~= right
	end
	if type(left) ~= "table" or type(right) ~= "table" then
		return false
	end
	for key, value in pairs(left) do
		if not values_equal(value, right[key]) then
			return false
		end
	end
	for key in pairs(right) do
		if left[key] == nil then
			return false
		end
	end
	return true
end

local function is_plain_seq_array(tbl)
	if type(tbl) ~= "table" then
		return false
	end
	local count = #tbl
	local seen = 0
	for key in pairs(tbl) do
		if type(key) ~= "number" or key < 1 or key > count or key % 1 ~= 0 then
			return false
		end
		seen = seen + 1
	end
	return seen == count
end

local function card_uid(card)
	if type(card) ~= "table" then
		return nil
	end
	if card.unique_val__saved_ID ~= nil and card.sort_id ~= nil then
		return tostring(card.unique_val__saved_ID) .. ":" .. tostring(card.sort_id)
	end
	return nil
end

local function identity_uid(entry)
	if type(entry) ~= "table" then
		return nil
	end
	if entry.engine_id ~= nil and entry.sort_id ~= nil then
		return tostring(entry.engine_id) .. ":" .. tostring(entry.sort_id)
	end
	return nil
end

local function index_area_entries(container, get_list_fn, uid_fn)
	local pool = {}
	if type(container) ~= "table" then
		return pool
	end
	for area_name, area in pairs(container) do
		local list = get_list_fn(area)
		if type(list) == "table" then
			for idx, item in ipairs(list) do
				local uid = uid_fn(item)
				if uid ~= nil then
					if pool[uid] == nil then
						pool[uid] = { area = area_name, idx = idx, value = item }
					else
						pool[uid] = false
					end
				end
			end
		end
	end
	return pool
end

local function build_move_pools(base_snapshot)
	if type(base_snapshot) ~= "table" then
		return nil
	end
	local card_areas = type(base_snapshot.run) == "table" and base_snapshot.run.cardAreas or nil
	local card_identity = base_snapshot.card_identity
	if type(card_areas) ~= "table" and type(card_identity) ~= "table" then
		return nil
	end
	return {
		cards = index_area_entries(card_areas, function(area)
			return type(area) == "table" and area.cards or nil
		end, card_uid),
		identities = index_area_entries(card_identity, function(area)
			return area
		end, identity_uid),
	}
end

local function same_order_uids(base_list, curr_list, uid_fn)
	if type(base_list) ~= "table" or type(curr_list) ~= "table" or #base_list ~= #curr_list then
		return false
	end
	for i = 1, #curr_list do
		local cuid = uid_fn(curr_list[i])
		local buid = uid_fn(base_list[i])
		if cuid == nil or cuid ~= buid then
			return false
		end
	end
	return true
end

local diff_node

local function diff_moved_array(base_list, curr_list, pool_by_uid, uid_fn, list_kind)
	local raw_patch = diff_node(base_list, curr_list)
	if raw_patch == NO_CHANGE then
		return NO_CHANGE
	end
	if not (pool_by_uid and is_plain_seq_array(curr_list) and #curr_list > 0) then
		return raw_patch
	end
	if same_order_uids(base_list, curr_list, uid_fn) then
		return raw_patch
	end

	local items = {}
	local matched = 0
	for i = 1, #curr_list do
		local item = curr_list[i]
		local uid = uid_fn(item)
		local ref = uid and pool_by_uid[uid] or nil
		if ref then
			matched = matched + 1
			local patch = diff_node(ref.value, item)
			if patch == NO_CHANGE then
				items[i] = { ref.area, ref.idx }
			else
				items[i] = { ref.area, ref.idx, patch }
			end
		else
			items[i] = { false, clone_value(item) }
		end
	end
	if matched == 0 then
		return raw_patch
	end
	return {
		__mp_moved_list = true,
		kind = list_kind,
		items = items,
	}
end

diff_node = function(base, curr, pools, scope)
	if base == curr then
		return NO_CHANGE
	end
	if type(base) == "number" and type(curr) == "number" and base ~= base and curr ~= curr then
		return NO_CHANGE
	end
	if type(base) ~= "table" or type(curr) ~= "table" or is_atomic_marker(base) or is_atomic_marker(curr) then
		if is_atomic_marker(base) and is_atomic_marker(curr) and values_equal(base, curr) then
			return NO_CHANGE
		end
		return clone_value(curr)
	end

	if pools and scope == "cards" then
		return diff_moved_array(base, curr, pools.cards, card_uid, "card")
	elseif pools and scope == "identity_area" then
		return diff_moved_array(base, curr, pools.identities, identity_uid, "id")
	end

	local deleted = {}
	for key in pairs(base) do
		if curr[key] == nil then
			deleted[#deleted + 1] = key
		end
	end

	local set = {}
	local has_set = false
	for key, child in pairs(curr) do
		local next_scope = nil
		if pools then
			if scope == "root" then
				if key == "run" then
					next_scope = "run"
				elseif key == "card_identity" then
					next_scope = "card_identity"
				end
			elseif scope == "run" and key == "cardAreas" then
				next_scope = "cardAreas"
			elseif scope == "cardAreas" then
				next_scope = "area"
			elseif scope == "area" and key == "cards" then
				next_scope = "cards"
			elseif scope == "card_identity" then
				next_scope = "identity_area"
			end
		end
		if base[key] == nil then
			if next_scope == "cards" or next_scope == "identity_area" then
				local moved = diff_node(nil, child, pools, next_scope)
				if moved ~= NO_CHANGE then
					set[key] = moved
					has_set = true
				end
			else
				set[key] = clone_value(child)
				has_set = true
			end
		else
			local child_diff = diff_node(base[key], child, next_scope and pools or nil, next_scope)
			if child_diff ~= NO_CHANGE then
				set[key] = child_diff
				has_set = true
			end
		end
	end

	if #deleted == 0 and not has_set then
		return NO_CHANGE
	end

	return {
		__mp_delta = true,
		set = has_set and set or nil,
		del = #deleted > 0 and deleted or nil,
	}
end

--- Compute a structural patch turning `base` into `curr`.
--- Returns `nil` when both snapshots are structurally equal.
function SEEK_PACK.diff_table(base, curr)
	if base == nil then
		return clone_value(curr)
	end
	local pools = build_move_pools(base)
	local patch = diff_node(base, curr, pools, pools and "root" or nil)
	if patch == NO_CHANGE then
		return nil
	end
	return patch
end

local function collect_moved_refs(node, refs)
	if type(node) ~= "table" then
		return
	end
	if rawget(node, "__mp_moved_list") == true then
		local bucket = node.kind == "id" and "identities" or "cards"
		local by_area = refs[bucket]
		for _, entry in ipairs(node.items or {}) do
			local area = entry[1]
			local idx = entry[2]
			if type(area) == "string" and type(idx) == "number" then
				by_area[area] = by_area[area] or {}
				by_area[area][idx] = true
			end
		end
		return
	end
	if rawget(node, "__mp_delta") == true and type(node.set) == "table" then
		for _, child in pairs(node.set) do
			collect_moved_refs(child, refs)
		end
	end
end

local function snapshot_referenced_pools(target, delta)
	local refs = { cards = {}, identities = {} }
	collect_moved_refs(delta, refs)
	if next(refs.cards) == nil and next(refs.identities) == nil then
		return nil
	end
	local pre = { cards = {}, identities = {} }
	local card_areas = type(target) == "table" and type(target.run) == "table" and target.run.cardAreas or nil
	if type(card_areas) == "table" then
		for area_name, indices in pairs(refs.cards) do
			local src_cards = type(card_areas[area_name]) == "table" and card_areas[area_name].cards or nil
			if type(src_cards) == "table" then
				local cloned = {}
				for idx in pairs(indices) do
					if src_cards[idx] ~= nil then
						cloned[idx] = clone_value(src_cards[idx])
					end
				end
				pre.cards[area_name] = cloned
			end
		end
	end
	local identities = type(target) == "table" and target.card_identity or nil
	if type(identities) == "table" then
		for area_name, indices in pairs(refs.identities) do
			local src_list = identities[area_name]
			if type(src_list) == "table" then
				local cloned = {}
				for idx in pairs(indices) do
					if src_list[idx] ~= nil then
						cloned[idx] = clone_value(src_list[idx])
					end
				end
				pre.identities[area_name] = cloned
			end
		end
	end
	return pre
end

local apply_node

local function apply_moved_list(delta, pre_pools)
	local pool = pre_pools and (delta.kind == "id" and pre_pools.identities or pre_pools.cards) or nil
	local out = {}
	for i, entry in ipairs(delta.items or {}) do
		local area = entry[1]
		if area == false then
			out[i] = clone_value(entry[2])
		else
			local idx = entry[2]
			local src = pool and pool[area] and pool[area][idx]
			if type(src) ~= "table" then
				error("Missing source card for moved replay delta list: " .. tostring(area) .. "[" .. tostring(idx) .. "]", 0)
			end
			local restored = clone_value(src)
			if entry[3] ~= nil then
				restored = apply_node(restored, entry[3], nil)
			end
			out[i] = restored
		end
	end
	return out
end

apply_node = function(target, delta, pre_pools)
	if delta == nil then
		return target
	end
	if type(delta) ~= "table" then
		return clone_value(delta)
	end
	if rawget(delta, "__mp_moved_list") == true then
		return apply_moved_list(delta, pre_pools)
	end
	if rawget(delta, "__mp_delta") ~= true then
		return clone_value(delta)
	end
	if type(target) ~= "table" then
		target = {}
	end
	if type(delta.del) == "table" then
		for _, key in ipairs(delta.del) do
			target[key] = nil
		end
	end
	if type(delta.set) == "table" then
		for key, child_delta in pairs(delta.set) do
			target[key] = apply_node(target[key], child_delta, pre_pools)
		end
	end
	return target
end

--- Reconstruct a snapshot by applying `delta` onto a private copy of `base`.
function SEEK_PACK.apply_delta(base, delta)
	local copy = clone_value(base)
	if delta == nil then
		return copy
	end
	local pre_pools = snapshot_referenced_pools(copy, delta)
	return apply_node(copy, delta, pre_pools)
end

--- Apply `delta` in-place onto an already-private snapshot copy.
function SEEK_PACK.apply_delta_in_place(snapshot_copy, delta)
	if delta == nil then
		return snapshot_copy
	end
	local pre_pools = snapshot_referenced_pools(snapshot_copy, delta)
	return apply_node(snapshot_copy, delta, pre_pools)
end

local function serialize_number(value)
	if value ~= value then
		return "(0/0)"
	elseif value == math.huge then
		return "(1/0)"
	elseif value == -math.huge then
		return "(-1/0)"
	end
	local formatted = string.format("%.17g", value)
	return formatted == "-0" and "0" or formatted
end

local KEY_ORDER = { boolean = 1, number = 2, string = 3 }

local function sort_keys(tbl)
	local keys = {}
	for key in pairs(tbl) do
		keys[#keys + 1] = key
	end
	table.sort(keys, function(a, b)
		local ta, tb = type(a), type(b)
		if ta ~= tb then
			return (KEY_ORDER[ta] or 99) < (KEY_ORDER[tb] or 99)
		end
		if ta == "number" or ta == "string" then
			return a < b
		end
		return (a == false and b == true)
	end)
	return keys
end

local function write_lua_value(buf, value, seen, depth)
	local vt = type(value)
	if vt == "nil" then
		buf[#buf + 1] = "nil"
	elseif vt == "boolean" then
		buf[#buf + 1] = value and "true" or "false"
	elseif vt == "number" then
		buf[#buf + 1] = serialize_number(value)
	elseif vt == "string" then
		buf[#buf + 1] = string.format("%q", value)
	elseif vt == "table" then
		if depth > 140 then
			error("Replay seek pack nesting exceeds 140 levels.", 0)
		end
		if seen[value] then
			error("Replay seek pack cannot serialize cyclic tables.", 0)
		end
		seen[value] = true
		buf[#buf + 1] = "{"
		local array_len = #value
		local written = {}
		for i = 1, array_len do
			if i > 1 then
				buf[#buf + 1] = ","
			end
			write_lua_value(buf, value[i], seen, depth + 1)
			written[i] = true
		end
		local first_extra = (array_len == 0)
		for _, key in ipairs(sort_keys(value)) do
			if not written[key] then
				if not first_extra then
					buf[#buf + 1] = ","
				end
				first_extra = false
				local kt = type(key)
				if kt == "string" and key:match("^[%a_][%w_]*$") then
					buf[#buf + 1] = key .. "="
				elseif kt == "string" then
					buf[#buf + 1] = "[" .. string.format("%q", key) .. "]="
				elseif kt == "number" then
					buf[#buf + 1] = "[" .. serialize_number(key) .. "]="
				elseif kt == "boolean" then
					buf[#buf + 1] = "[" .. (key and "true" or "false") .. "]="
				else
					error("Unsupported key type in replay seek pack: " .. kt, 0)
				end
				write_lua_value(buf, value[key], seen, depth + 1)
			end
		end
		buf[#buf + 1] = "}"
		seen[value] = nil
	else
		error("Unsupported value type in replay seek pack: " .. vt, 0)
	end
end

function SEEK_PACK.encode_table(value)
	local buf = { "return " }
	write_lua_value(buf, value, {}, 0)
	return table.concat(buf)
end

function SEEK_PACK.decode_table(raw)
	if type(raw) ~= "string" or raw == "" then
		return nil, "Empty serialized replay pack."
	end
	local loader = loadstring or load
	local chunk, load_err = loader(raw, "replay_seek_pack")
	if not chunk then
		return nil, "Failed to parse replay seek pack: " .. tostring(load_err)
	end
	if setfenv then
		setfenv(chunk, {})
	end
	local ok, decoded = pcall(chunk)
	if not ok then
		return nil, "Failed to evaluate replay seek pack: " .. tostring(decoded)
	end
	return decoded
end

local function love_data()
	if type(love) == "table" and love.data then
		return love.data
	end
	local ok, mod = pcall(require, "love.data")
	return ok and mod or nil
end

function SEEK_PACK.pack_blob(value)
	local raw = SEEK_PACK.encode_table(value)
	local data_api = love_data()
	if data_api and type(data_api.compress) == "function" then
		local ok, compressed = pcall(data_api.compress, "string", "deflate", raw, 1)
		if ok and type(compressed) == "string" then
			return COMPRESSED_TAG .. compressed
		end
	end
	return RAW_TAG .. raw
end

function SEEK_PACK.unpack_blob(blob)
	if type(blob) ~= "string" or #blob < 4 then
		return nil, "Invalid replay seek blob."
	end
	local tag = blob:sub(1, 4)
	local payload = blob:sub(5)
	if tag == COMPRESSED_TAG then
		local data_api = love_data()
		if not (data_api and type(data_api.decompress) == "function") then
			return nil, "Compressed replay seek pack requires love.data.decompress."
		end
		local ok, raw = pcall(data_api.decompress, "string", "deflate", payload)
		if not ok or type(raw) ~= "string" then
			return nil, "Failed to decompress replay seek blob."
		end
		return SEEK_PACK.decode_table(raw)
	elseif tag == RAW_TAG then
		return SEEK_PACK.decode_table(payload)
	end
	return nil, "Unsupported replay seek blob format."
end

--- Strip static fields stored once in the timeline header so keyframes/deltas stay small.
function SEEK_PACK.strip_shared_header(snapshot)
	local stripped = clone_value(snapshot)
	local header = nil
	if type(stripped.identity) == "table" then
		header = { identity = clone_value(stripped.identity) }
		stripped.identity = nil
	end
	return stripped, header
end

function SEEK_PACK.attach_shared_header(snapshot, header)
	if type(snapshot) ~= "table" or type(header) ~= "table" then
		return snapshot
	end
	if snapshot.identity == nil and type(header.identity) == "table" then
		snapshot.identity = clone_value(header.identity)
	end
	return snapshot
end

function SEEK_PACK.create_writer(directory, header_meta)
	local interval = SEEK_PACK.KEYFRAME_INTERVAL
	local writer = {
		directory = directory,
		keyframe_interval = interval,
		shared_header = nil,
		entries = {},
		entries_by_step = {},
		keyframes = {},
		meta_list = {},
		blobs_buffer = {},
		blob_offset = 0,
		last_snapshot = nil,
		last_keyframe_step = nil,
		last_keyframe_snapshot = nil,
		last_ante = nil,
		last_round = nil,
		decision_since_kf = 0,
		header_meta = header_meta or {},
	}
	return writer
end

local function should_emit_keyframe(writer, step, meta, force_keyframe)
	if force_keyframe or not writer.last_keyframe_snapshot then
		return true
	end
	if writer.decision_since_kf >= writer.keyframe_interval then
		return true
	end
	if type(meta) == "table" then
		if meta.ante ~= nil and writer.last_ante ~= nil and meta.ante ~= writer.last_ante then
			return true
		end
		if meta.round ~= nil and writer.last_round ~= nil and meta.round ~= writer.last_round then
			return true
		end
	end
	return false
end

--- Append one settled step (or recovery checkpoint) to an active seek-pack writer.
--- Calls `append_blob(chunk)` if provided so streaming disk writers avoid large RAM buffers.
function SEEK_PACK.writer_push_step(writer, step, is_decision, meta, snapshot, force_keyframe, append_blob)
	step = tonumber(step)
	if not step then
		return false, "Invalid step number for seek pack."
	end
	meta = type(meta) == "table" and clone_value(meta) or {}
	meta.step = step
	meta.is_decision = is_decision == true

	local existing = writer.entries_by_step[step]
	if existing then
		writer.meta_list[existing.meta_index] = meta
		return true
	end

	writer.meta_list[#writer.meta_list + 1] = meta
	local meta_index = #writer.meta_list

	if type(snapshot) ~= "table" then
		writer.entries_by_step[step] = { step = step, meta_index = meta_index, snapshot_kind = "none" }
		return true
	end

	local stripped, extracted_header = SEEK_PACK.strip_shared_header(snapshot)
	if not writer.shared_header and extracted_header then
		writer.shared_header = extracted_header
	end

	local emit_kf = should_emit_keyframe(writer, step, meta, force_keyframe)
	local blob_value, kind, base_step, prev_step
	if emit_kf then
		kind = "kf"
		blob_value = stripped
		base_step = step
		prev_step = nil
		writer.decision_since_kf = 0
		writer.last_keyframe_step = step
		writer.last_keyframe_snapshot = stripped
	else
		kind = "delta"
		prev_step = writer.last_snapshot and writer.last_snapshot_step or writer.last_keyframe_step
		local base = writer.last_snapshot or writer.last_keyframe_snapshot
		blob_value = SEEK_PACK.diff_table(base, stripped)
		base_step = writer.last_keyframe_step
		writer.decision_since_kf = writer.decision_since_kf + 1
	end

	local encoded_blob = SEEK_PACK.pack_blob({ v = blob_value })
	local offset = writer.blob_offset
	local length = #encoded_blob
	if append_blob then
		local ok, err = append_blob(encoded_blob)
		if ok == false then
			return false, err or "Failed to write seek pack blob."
		end
	else
		writer.blobs_buffer[#writer.blobs_buffer + 1] = encoded_blob
	end
	writer.blob_offset = offset + length

	if type(meta) == "table" then
		if meta.ante ~= nil then writer.last_ante = meta.ante end
		if meta.round ~= nil then writer.last_round = meta.round end
	end
	writer.last_snapshot = stripped
	writer.last_snapshot_step = step

	local entry = {
		step = step,
		meta_index = meta_index,
		kind = kind,
		base_step = base_step,
		prev_step = prev_step,
		offset = offset,
		length = length,
	}
	writer.entries[#writer.entries + 1] = entry
	writer.entries_by_step[step] = entry
	if kind == "kf" then
		writer.keyframes[#writer.keyframes + 1] = step
	end
	return true
end

function SEEK_PACK.writer_build_timeline(writer, summary)
	summary = summary or {}
	return {
		format_version = SEEK_PACK.VERSION,
		id = summary.id or writer.header_meta.id,
		initial_step = tonumber(summary.initial_step) or tonumber(writer.header_meta.initial_step) or 0,
		initial_state_hash = summary.initial_state_hash or writer.header_meta.initial_state_hash,
		action_count = tonumber(summary.action_count) or tonumber(writer.header_meta.action_count) or 0,
		created_at = os.time(),
		keyframe_interval = writer.keyframe_interval,
		blob_bytes = writer.blob_offset,
		shared_header = writer.shared_header,
		steps = writer.meta_list,
		entries = writer.entries,
		keyframes = writer.keyframes,
		broken_steps = summary.broken_steps,
		recovered_checkpoints = summary.recovered_checkpoints,
		complete = summary.complete ~= false,
	}
end

--- Synchronous fallback builder (used when love.thread is unavailable, e.g. CLI smoke tests).
function SEEK_PACK.build_sync(directory, header_meta, records, write_file_fn, summary)
	local writer = SEEK_PACK.create_writer(directory, header_meta)
	local chunks = {}
	for _, record in ipairs(records or {}) do
		local ok, err = SEEK_PACK.writer_push_step(
			writer,
			record.step,
			record.is_decision,
			record.meta,
			record.snapshot,
			record.force_keyframe,
			function(chunk)
				chunks[#chunks + 1] = chunk
				return true
			end
		)
		if not ok then
			return nil, err
		end
	end
	local timeline = SEEK_PACK.writer_build_timeline(writer, summary)
	local timeline_blob = SEEK_PACK.pack_blob(timeline)
	local blobs_data = table.concat(chunks)
	if write_file_fn then
		local ok_blobs, err_blobs = write_file_fn(directory .. "/" .. SEEK_PACK.BLOBS_FILENAME, blobs_data)
		if ok_blobs == false then
			return nil, err_blobs or "Could not write seek_blobs.bin."
		end
		local ok_tl, err_tl = write_file_fn(directory .. "/" .. SEEK_PACK.TIMELINE_FILENAME, timeline_blob)
		if ok_tl == false then
			return nil, err_tl or "Could not write timeline.jkr."
		end
	end
	return timeline, blobs_data, timeline_blob
end

--- Reconstruct the canonical snapshot for `target_step` using `read_slice(offset, length)`.
--- Optional `cache` (`{ base_step, base_snapshot, last_step, last_snapshot }`) avoids
--- redundant disk reads and keyframe decompression across nearby/repeated seeks.
function SEEK_PACK.reconstruct_step(timeline, target_step, read_slice, cache)
	if type(timeline) ~= "table" or type(timeline.entries) ~= "table" then
		return nil, "Invalid baked replay timeline."
	end
	target_step = tonumber(target_step)
	if not target_step then
		return nil, "Invalid seek step."
	end

	local by_step = timeline._entries_by_step
	if not by_step then
		by_step = {}
		for index, entry in ipairs(timeline.entries) do
			entry._index = index
			by_step[entry.step] = entry
		end
		timeline._entries_by_step = by_step
	end

	local target_entry = by_step[target_step]
	if not target_entry or not target_entry.kind then
		return nil, "Step #" .. tostring(target_step) .. " has no baked snapshot."
	end

	local base_entry = by_step[target_entry.base_step]
	if not base_entry or base_entry.kind ~= "kf" then
		return nil, "Missing base keyframe for step #" .. tostring(target_step) .. "."
	end

	if type(cache) == "table" and cache.last_step == target_entry.step and type(cache.last_snapshot) == "table" then
		return SEEK_PACK.attach_shared_header(clone_value(cache.last_snapshot), timeline.shared_header)
	end

	-- Walk backward along prev_step chain to assemble minimal delta chain.
	-- Stop early if our cached snapshot already sits on this ancestor chain.
	local chain = {}
	local cursor = target_entry
	local guard = 0
	local reuse_last = false
	while cursor and cursor.step ~= base_entry.step do
		if type(cache) == "table" and cache.base_step == base_entry.step
			and cache.last_step == cursor.step and type(cache.last_snapshot) == "table" then
			reuse_last = true
			break
		end
		guard = guard + 1
		if guard > 512 then
			return nil, "Baked delta chain exceeded maximum depth."
		end
		chain[#chain + 1] = cursor
		if not cursor.prev_step then
			break
		end
		cursor = by_step[cursor.prev_step]
	end
	if not reuse_last and (not cursor or cursor.step ~= base_entry.step) then
		return nil, "Broken delta chain for step #" .. tostring(target_step) .. "."
	end

	local state
	if reuse_last then
		state = clone_value(cache.last_snapshot)
	elseif type(cache) == "table" and cache.base_step == base_entry.step and type(cache.base_snapshot) == "table" then
		state = clone_value(cache.base_snapshot)
	else
		local kf_raw, kf_slice_err = read_slice(base_entry.offset, base_entry.length)
		if not kf_raw then
			return nil, kf_slice_err or "Failed to read keyframe slice."
		end
		local kf_box, kf_err = SEEK_PACK.unpack_blob(kf_raw)
		if type(kf_box) ~= "table" or type(kf_box.v) ~= "table" then
			return nil, kf_err or "Failed to unpack keyframe snapshot."
		end
		state = kf_box.v
		if type(cache) == "table" then
			cache.base_step = base_entry.step
			cache.base_snapshot = clone_value(state)
		end
	end

	for i = #chain, 1, -1 do
		local delta_entry = chain[i]
		local d_raw, d_slice_err = read_slice(delta_entry.offset, delta_entry.length)
		if not d_raw then
			return nil, d_slice_err or "Failed to read delta slice."
		end
		local d_box, d_err = SEEK_PACK.unpack_blob(d_raw)
		if type(d_box) ~= "table" then
			return nil, d_err or "Failed to unpack delta slice."
		end
		state = SEEK_PACK.apply_delta_in_place(state, d_box.v)
	end

	if type(cache) == "table" then
		cache.last_step = target_entry.step
		cache.last_snapshot = clone_value(state)
	end

	return SEEK_PACK.attach_shared_header(state, timeline.shared_header)
end

return SEEK_PACK
