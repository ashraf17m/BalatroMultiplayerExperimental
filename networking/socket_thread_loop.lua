return [[
local mainThreadCoroutineFailed = false
local networkCoroutineFailed = false
local SOCKET_IDLE_TIMEOUT = 0.01
local readWaitList = {}
local writeWaitList = {}
local getSocketTime = socket.gettime or os.clock
local lastLoopTime = getSocketTime()

local function reportCoroutineFailure(name, err)
	local message = string.format("%s coroutine failed: %s", name, tostring(err))
	pushNetworkUiAction("error", message)
end

local function resumeThreadCoroutine(name, coroutineRef, alreadyFailed)
	if alreadyFailed then
		return true
	end

	local ok, err = coroutine.resume(coroutineRef)
	if not ok then
		reportCoroutineFailure(name, err)
		return true
	end

	return false
end

local function waitForSocketActivity()
	if mainThreadHadMoreWork or networkHadMoreWork then
		return
	end

	if Networking.Client and not isSocketClosed and socket.select then
		readWaitList[1] = Networking.Client
		local sendWait = nil
		if outgoingBuffer ~= "" then
			writeWaitList[1] = Networking.Client
			sendWait = writeWaitList
		end
		local ok = pcall(socket.select, readWaitList, sendWait, SOCKET_IDLE_TIMEOUT)
		readWaitList[1] = nil
		writeWaitList[1] = nil
		if ok then
			return
		end
	end

	socket.sleep(SOCKET_IDLE_TIMEOUT)
end

while true do
	local now = getSocketTime()
	local loopDt = math.max(0, now - lastLoopTime)
	lastLoopTime = now

	mainThreadCoroutineFailed = resumeThreadCoroutine("ui-to-network", mainThreadCoroutine, mainThreadCoroutineFailed)
	networkCoroutineFailed = resumeThreadCoroutine("network-to-ui", networkCoroutine, networkCoroutineFailed)

	if not isSocketClosed then
		flushServerOutgoingBuffer()
	end

	if isReconnecting then
		reconnectTimer = reconnectTimer - loopDt
		if reconnectTimer <= 0 then
			reconnectAttempt = reconnectAttempt + 1
			if reconnectAttempt <= maxReconnectAttempts then
				local delay = reconnectDelays[reconnectAttempt] or reconnectDelays[#reconnectDelays]

				if not Networking.connect() then
					reconnectTimer = delay
				end
				-- Do not subtract blocking connect latency from the post-failure cooldown.
				lastLoopTime = getSocketTime()
			else
				isReconnecting = false
				pushDisconnectedAction()
			end
		end
	end

	if not isSocketClosed and coroutine.status(timerCoroutine) ~= "dead" then
		coroutine.resume(timerCoroutine, keepAliveInitialTimeout)
	elseif not isSocketClosed then
		isRetry = true

		if retryCount > keepAliveRetryCount then
			beginReconnect()
		end

		if isRetry then
			retryCount = retryCount + 1
			sendToServer("{\"action\":\"keepAlive\"}\n")
			timerCoroutine = coroutine.create(timer)
			coroutine.resume(timerCoroutine, keepAliveRetryTimeout)
		end
	end

	waitForSocketActivity()
end
]]
