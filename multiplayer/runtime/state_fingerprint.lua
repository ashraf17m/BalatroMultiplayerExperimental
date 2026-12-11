MP.STATE_FINGERPRINT = MP.STATE_FINGERPRINT or {}

local FINGERPRINT = MP.STATE_FINGERPRINT
FINGERPRINT.VERSION = 3

-- Canonical replay state includes logical timers, participant locations, and the
-- action boundary itself. Presentation filtering belongs to snapshot capture,
-- not to a hash function silently discarding simulation fields.

local KEY_TYPE_ORDER = { boolean = 1, number = 2, string = 3 }
local STRING_ESCAPES = {
	['"'] = '\\"',
	["\\"] = "\\\\",
	["\b"] = "\\b",
	["\f"] = "\\f",
	["\n"] = "\\n",
	["\r"] = "\\r",
	["\t"] = "\\t",
}

local function encode_string(value)
	return '"' .. string.gsub(value, '[%z\1-\31\\"]', function(char)
		return STRING_ESCAPES[char] or string.format("\\u%04x", string.byte(char))
	end) .. '"'
end

local function encode_number(value)
	if value ~= value then
		return "@nan"
	elseif value == math.huge then
		return "@inf"
	elseif value == -math.huge then
		return "@-inf"
	end
	local encoded = string.format("%.17g", value)
	return encoded == "-0" and "0" or encoded
end

local function key_less(left, right)
	local left_type, right_type = type(left), type(right)
	local left_order = KEY_TYPE_ORDER[left_type] or 99
	local right_order = KEY_TYPE_ORDER[right_type] or 99
	if left_order ~= right_order then
		return left_order < right_order
	end
	if left_type == "number" or left_type == "string" then
		return left < right
	end
	if left_type == "boolean" then
		return left == false and right == true
	end
	return tostring(left) < tostring(right)
end

local function array_length(value)
	local count, maximum = 0, 0
	for key in pairs(value) do
		if type(key) ~= "number" or key < 1 or key % 1 ~= 0 then
			return nil
		end
		count = count + 1
		maximum = math.max(maximum, key)
	end
	if maximum ~= count then
		return nil
	end
	return count
end

local function encode_value(value, seen, depth)
	local value_type = type(value)
	if value_type == "nil" then
		return "nil"
	elseif value_type == "boolean" then
		return value and "true" or "false"
	elseif value_type == "number" then
		return encode_number(value)
	elseif value_type == "string" then
		return encode_string(value)
	elseif value_type ~= "table" then
		error("Unsupported state value type: " .. value_type, 0)
	end
	if depth > 64 then
		error("State nesting exceeds 64 levels", 0)
	end
	if seen[value] then
		error("Cyclic state cannot be fingerprinted", 0)
	end
	seen[value] = true

	local parts = {}
	local length = array_length(value)
	if length then
		for index = 1, length do
			parts[#parts + 1] = encode_value(value[index], seen, depth + 1)
		end
		seen[value] = nil
		return "[" .. table.concat(parts, ",") .. "]"
	end

	local keys = {}
	for key in pairs(value) do
		keys[#keys + 1] = key
	end
	table.sort(keys, key_less)
	for _, key in ipairs(keys) do
		parts[#parts + 1] = encode_value(key, seen, depth + 1)
			.. "=" .. encode_value(value[key], seen, depth + 1)
	end
	seen[value] = nil
	return "{" .. table.concat(parts, ",") .. "}"
end

function FINGERPRINT.encode(value)
	local ok, encoded = pcall(encode_value, value, {}, 0)
	if not ok then
		return nil, tostring(encoded)
	end
	return encoded
end

function FINGERPRINT.encode_snapshot(snapshot)
	if type(snapshot) ~= "table" then
		return nil, "A canonical state table is required."
	end
	-- Position describes the storage/verification operation, not simulation.
	-- The same state can be an initial snapshot or the pre-action boundary;
	-- step and every gameplay field still participate in the hash.
	local hashable = {}
	for key, value in pairs(snapshot) do
		if key ~= "position" then hashable[key] = value end
	end
	return FINGERPRINT.encode(hashable)
end

function FINGERPRINT.hash_snapshot(snapshot)
	local encoded, err = FINGERPRINT.encode_snapshot(snapshot)
	if not encoded then
		return nil, err
	end
	if not (love and love.data and type(love.data.hash) == "function") then
		return nil, "LÖVE SHA-256 hashing is unavailable."
	end
	local ok, digest = pcall(love.data.hash, "sha256", encoded)
	if not ok or type(digest) ~= "string" then
		return nil, "Could not hash the canonical board state: " .. tostring(digest)
	end
	local hex = string.gsub(digest, ".", function(char)
		return string.format("%02x", string.byte(char))
	end)
	return "sha256:" .. hex, encoded
end

function FINGERPRINT.capture_snapshot(step, position)
	if not (MP.CANONICAL_STATE and MP.CANONICAL_STATE.capture) then
		return nil, "Canonical state capture is unavailable."
	end
	return MP.CANONICAL_STATE.capture(step or 0, position or "verification")
end

function FINGERPRINT.capture(step, position)
	local snapshot, capture_err = FINGERPRINT.capture_snapshot(step, position)
	if not snapshot then return nil, capture_err end
	local hash, encoded_or_err = FINGERPRINT.hash_snapshot(snapshot)
	if not hash then return nil, encoded_or_err end
	return hash, encoded_or_err, snapshot
end

return FINGERPRINT
