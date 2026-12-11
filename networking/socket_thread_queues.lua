return [[
local mainThreadHadMoreWork = false
local networkHadMoreWork = false

local mainThreadMessageQueue = function()
	local requestsPerCycle = 25
	while true do
		mainThreadHadMoreWork = false
		local drainedAll = false
		for _ = 1, requestsPerCycle do
			local msg = uiToNetworkChannel:pop()
			if msg then
				if msg == TESTING_STALL_READS_ON then
					testingStallServerReads = true
				elseif msg == TESTING_STALL_READS_OFF then
					testingStallServerReads = false
				elseif msg == "{\"action\":\"connect\"}" then
					Networking.connect()
				else
					sendToServer(msg .. "\n")
				end
			else
				drainedAll = true
				break
			end
		end

		mainThreadHadMoreWork = not drainedAll
		coroutine.yield()
	end
end
local mainThreadCoroutine = coroutine.create(mainThreadMessageQueue)

local networkPacketQueue = function()
	local packetsPerCycle = 25
	while true do
		networkHadMoreWork = false
		if testingStallServerReads then
			coroutine.yield()
		elseif Networking.Client and not isSocketClosed then
			local drainedSocket = false
			for _ = 1, packetsPerCycle do
				local data, readErr, partial = Networking.Client:receive("*a")
				local chunk = (type(data) == "string" and data ~= "" and data)
					or (type(partial) == "string" and partial ~= "" and partial)
					or nil

				if chunk then
					networkBuffer = networkBuffer .. chunk

					while true do
						local newlinePos = string.find(networkBuffer, "\n")
						if not newlinePos then break end

						local line = string.sub(networkBuffer, 1, newlinePos - 1)
						networkBuffer = string.sub(networkBuffer, newlinePos + 1)

						if line ~= "" then
							isRetry = false
							retryCount = 0
							timerCoroutine = coroutine.create(timer)

							if string.find(line, '"keepAlive"') and not string.find(line, 'Ack') then
								sendToServer('{"action":"keepAliveAck"}\n')
							end

							networkToUiChannel:push(line)
						end
					end
				end

				if readErr == "closed" then
					beginReconnect()
					drainedSocket = true
					break
				elseif not chunk then
					drainedSocket = true
					break
				end
			end

			if not drainedSocket and Networking.Client and not isSocketClosed then
				networkHadMoreWork = true
			end
			coroutine.yield()
		else
			coroutine.yield()
		end
	end
end
local networkCoroutine = coroutine.create(networkPacketQueue)
]]
