return [[
local SEEK_PACK, TO_CHANNEL, FROM_CHANNEL = ...

if not (type(love) == "table" and love.filesystem) then require("love.filesystem") end
if not (type(love) == "table" and love.data) then pcall(require, "love.data") end
if not (type(love) == "table" and love.thread) then require("love.thread") end

if type(SEEK_PACK) == "string" then
	local loader = loadstring or load
	local chunk, err = loader(SEEK_PACK, "replay_seek_pack_thread")
	if not chunk then
		love.thread.getChannel(FROM_CHANNEL):push({
			op = "done",
			ok = false,
			error = "Failed to compile replay seek pack codec: " .. tostring(err),
		})
		return
	end
	SEEK_PACK = chunk()
end

local in_ch = love.thread.getChannel(TO_CHANNEL)
local out_ch = love.thread.getChannel(FROM_CHANNEL)

local writer = nil
local blob_file = nil
local blobs_path = nil
local timeline_path = nil

local function close_blob_file()
	if blob_file then
		pcall(function() blob_file:flush() end)
		pcall(function() blob_file:close() end)
		blob_file = nil
	end
end

local function cleanup_partial_files()
	close_blob_file()
	if timeline_path then
		pcall(love.filesystem.remove, timeline_path)
	end
	if blobs_path then
		pcall(love.filesystem.remove, blobs_path)
	end
end

local function fail_worker(message)
	cleanup_partial_files()
	out_ch:push({ op = "done", ok = false, error = tostring(message or "Bake worker failed.") })
end

while true do
	local msg = in_ch:demand()
	if type(msg) == "table" then
		if msg.op == "init" then
			local dir = msg.directory
			if type(dir) ~= "string" or dir == "" then
				fail_worker("Invalid replay directory for bake worker.")
				break
			end
			love.filesystem.createDirectory(dir)
			blobs_path = dir .. "/" .. SEEK_PACK.BLOBS_FILENAME
			timeline_path = dir .. "/" .. SEEK_PACK.TIMELINE_FILENAME
			pcall(love.filesystem.remove, timeline_path)
			pcall(love.filesystem.remove, blobs_path)

			local file, open_err = love.filesystem.newFile(blobs_path, "w")
			if not file then
				fail_worker("Could not open seek blobs file: " .. tostring(open_err))
				break
			end
			blob_file = file
			writer = SEEK_PACK.create_writer(dir, msg.header_meta)
		elseif msg.op == "step" then
			if not (writer and blob_file) then
				fail_worker("Bake step received before initialization.")
				break
			end
			local call_ok, ok, err = pcall(
				SEEK_PACK.writer_push_step,
				writer,
				msg.step,
				msg.is_decision,
				msg.meta,
				msg.snapshot,
				msg.force_keyframe,
				function(chunk)
					local written, write_err = blob_file:write(chunk)
					if not written then
						return false, write_err
					end
					return true
				end
			)
			if not call_ok then
				fail_worker(ok)
				break
			elseif not ok then
				fail_worker(err)
				break
			end
		elseif msg.op == "finish" then
			if not (writer and blob_file) then
				fail_worker("Bake finish received before initialization.")
				break
			end
			close_blob_file()
			local timeline = SEEK_PACK.writer_build_timeline(writer, msg.summary)
			local packed_ok, timeline_blob = pcall(SEEK_PACK.pack_blob, timeline)
			if not packed_ok or type(timeline_blob) ~= "string" then
				fail_worker("Failed to pack timeline index: " .. tostring(timeline_blob))
				break
			end
			local wrote, write_err = love.filesystem.write(timeline_path, timeline_blob)
			if wrote == false then
				fail_worker("Failed to write timeline index: " .. tostring(write_err))
				break
			end
			out_ch:push({ op = "done", ok = true, timeline = timeline })
			break
		elseif msg.op == "cancel" or msg.op == "quit" then
			cleanup_partial_files()
			out_ch:push({ op = "cancelled", ok = true })
			break
		end
	end
end
]]
