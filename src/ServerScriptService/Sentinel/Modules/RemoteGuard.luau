--[[
	Sentinel · Modules/RemoteGuard.luau
	원격 이벤트(RemoteEvent/RemoteFunction) 보호.

	  · 레이트리밋 : 플레이어별 토큰 버킷 (maxPerSec + Burst)
	  · 인자 검증  : NaN / inf / 잘못된 타입 / 과도하게 깊은 테이블 거부

	사용법
	  -- (A) 기존 핸들러를 그대로 두고 감시만 (핸들러는 게임 코드에 있음)
	  Sentinel.WrapRemote(remote, 20, function(player, amount) return type(amount) == "number" end)

	  -- (B) 핸들러까지 Sentinel이 감싸고, 위반 호출은 실행하지 않음 (권장)
	  RemoteGuard.Bind(remote, 20, validator, function(player, ...) ... end)

	주의: (A)는 감시/기록만 하며 이미 연결된 게임 핸들러의 실행을 막을 수 없습니다.
	      호출 자체를 차단해야 하면 (B)를 사용하세요.
]]

local RemoteGuard = {}

local Config = nil
local Report = nil

local function isFiniteNumber(value)
	return type(value) == "number" and value == value and value ~= math.huge and value ~= -math.huge
end

local function limits()
	local config = Config and Config.RemoteGuard or {}
	return {
		Depth = config.MaxTableDepth or 4,
		Keys = config.MaxTableKeys or 200,
		StringLength = config.MaxStringLength or 4000,
	}
end

--=====================================================================
-- 인자 검증
--=====================================================================

local function isSafeValue(value, depth, bound)
	if depth > bound.Depth then
		return false, "테이블 깊이 초과"
	end

	local valueType = typeof(value)

	if valueType == "number" then
		if not isFiniteNumber(value) then
			return false, "NaN/inf 숫자"
		end
		return true
	elseif valueType == "string" then
		if #value > bound.StringLength then
			return false, "문자열 길이 초과"
		end
		return true
	elseif valueType == "boolean" or valueType == "nil" then
		return true
	elseif valueType == "Vector3" then
		return isFiniteNumber(value.X) and isFiniteNumber(value.Y) and isFiniteNumber(value.Z), "NaN/inf Vector3"
	elseif valueType == "Vector2" then
		return isFiniteNumber(value.X) and isFiniteNumber(value.Y), "NaN/inf Vector2"
	elseif valueType == "CFrame" then
		local ok, components = pcall(function()
			return { value:GetComponents() }
		end)
		if not ok then
			return false, "손상된 CFrame"
		end
		for index = 1, #components do
			if not isFiniteNumber(components[index]) then
				return false, "NaN/inf CFrame"
			end
		end
		return true
	elseif valueType == "Color3" then
		return isFiniteNumber(value.R) and isFiniteNumber(value.G) and isFiniteNumber(value.B), "NaN/inf Color3"
	elseif valueType == "Instance" then
		return true
	elseif valueType == "table" then
		local count = 0
		for key, item in pairs(value) do
			count = count + 1
			if count > bound.Keys then
				return false, "테이블 키 개수 초과"
			end
			local keyType = typeof(key)
			if keyType ~= "string" and keyType ~= "number" then
				return false, "허용되지 않는 테이블 키 타입"
			end
			local keySafe = isSafeValue(key, depth + 1, bound)
			if not keySafe then
				return false, "테이블 키 값 이상"
			end
			local valueSafe, reason = isSafeValue(item, depth + 1, bound)
			if not valueSafe then
				return false, reason
			end
		end
		return true
	end

	return false, "허용되지 않는 인자 타입: " .. tostring(valueType)
end

function RemoteGuard.IsSafeValue(value)
	local safe, reason = isSafeValue(value, 0, limits())
	return safe, reason
end

--- 가변 인자를 검사합니다. (safe, reason)
function RemoteGuard.ValidateArgs(...)
	local bound = limits()
	local count = select("#", ...)
	for index = 1, count do
		local safe, reason = isSafeValue(select(index, ...), 0, bound)
		if not safe then
			return false, string.format("인자 #%d: %s", index, tostring(reason))
		end
	end
	return true
end

--=====================================================================
-- 가드
--=====================================================================

function RemoteGuard.Init(config, report)
	Config = config
	Report = report
end

local function guardConfig()
	return Config and Config.RemoteGuard or {}
end

local function violate(guard, player, check, detail, weight)
	guard.Violations = guard.Violations + 1
	if Report then
		Report(player, "RemoteGuard", check, detail, weight)
	end
end

--- 토큰 버킷 + 인자 검증. 허용되면 true.
function RemoteGuard._admit(guard, player, ...)
	local config = guardConfig()
	if config.Enabled == false then
		return true
	end

	local now = os.clock()
	local bucket = guard.Buckets[player]
	if not bucket then
		bucket = { Tokens = guard.MaxPerSec, Last = now }
		guard.Buckets[player] = bucket
	end

	local elapsed = math.max(now - bucket.Last, 0)
	bucket.Last = now
	bucket.Tokens = math.min(guard.MaxPerSec + (config.Burst or 5), bucket.Tokens + elapsed * guard.MaxPerSec)

	if bucket.Tokens < 1 then
		violate(
			guard,
			player,
			"RateLimit",
			string.format(
				"%s: %.1f calls/sec (허용 %d)",
				guard.Remote.Name,
				guard.Calls / math.max(now - guard.CreatedAt, 0.001),
				guard.MaxPerSec
			),
			config.RateWeight or 2
		)
		return false
	end

	bucket.Tokens = bucket.Tokens - 1
	guard.Calls = guard.Calls + 1

	local safe, reason = RemoteGuard.ValidateArgs(...)
	if not safe then
		violate(guard, player, "ArgValidation", guard.Remote.Name .. ": " .. tostring(reason), config.NaNWeight or 3)
		return false
	end

	if guard.Validator then
		local ok, valid, validatorReason = pcall(guard.Validator, player, ...)
		if ok then
			if valid == false then
				violate(
					guard,
					player,
					"InvalidArgument",
					string.format("%s: %s", guard.Remote.Name, tostring(validatorReason or "검증 실패")),
					2
				)
				return false
			end
		else
			warn("[Sentinel] RemoteGuard validator error (" .. guard.Remote.Name .. "): " .. tostring(valid))
		end
	end

	return true
end

local function createGuard(remote, maxPerSec, validator, handler)
	local guard = {
		Remote = remote,
		MaxPerSec = tonumber(maxPerSec) or guardConfig().DefaultMaxPerSec or 30,
		Validator = validator,
		Buckets = setmetatable({}, { __mode = "k" }),
		Violations = 0,
		Calls = 0,
		CreatedAt = os.clock(),
		Connections = {},
	}

	function guard:Destroy()
		for index = 1, #self.Connections do
			self.Connections[index]:Disconnect()
		end
		self.Connections = {}
		if self.Remote and self.Remote:IsA("RemoteFunction") then
			pcall(function()
				self.Remote.OnServerInvoke = nil
			end)
		end
	end

	function guard:Reset(player)
		if player then
			self.Buckets[player] = nil
		else
			self.Buckets = setmetatable({}, { __mode = "k" })
		end
	end

	if remote:IsA("RemoteEvent") then
		local connection = remote.OnServerEvent:Connect(function(player, ...)
			if not RemoteGuard._admit(guard, player, ...) then
				return
			end
			if handler then
				local ok, err = pcall(handler, player, ...)
				if not ok then
					warn("[Sentinel] RemoteGuard handler error (" .. remote.Name .. "): " .. tostring(err))
				end
			end
		end)
		guard.Connections[#guard.Connections + 1] = connection
	elseif remote:IsA("RemoteFunction") then
		if not handler then
			warn("[Sentinel] RemoteGuard.Wrap: RemoteFunction " .. remote.Name .. " 감시만으로는 호출을 막을 수 없습니다. RemoteGuard.Bind를 사용하세요.")
			return guard
		end
		local previous = remote.OnServerInvoke
		if previous ~= nil then
			warn("[Sentinel] RemoteGuard.Bind: " .. remote.Name .. " 의 기존 OnServerInvoke를 교체합니다.")
		end
		remote.OnServerInvoke = function(player, ...)
			if not RemoteGuard._admit(guard, player, ...) then
				return nil
			end
			local ok, result = pcall(handler, player, ...)
			if ok then
				return result
			end
			warn("[Sentinel] RemoteGuard handler error (" .. remote.Name .. "): " .. tostring(result))
			return nil
		end
	else
		warn("[Sentinel] RemoteGuard: " .. tostring(remote) .. " 는 RemoteEvent가 아닙니다.")
	end

	return guard
end

--- 기존 핸들러를 유지한 채 레이트리밋/인자 검증만 수행합니다.
function RemoteGuard.Wrap(remote, maxPerSec, validator)
	if typeof(remote) ~= "Instance" then
		error("RemoteGuard.Wrap: remote must be an Instance", 2)
	end
	return createGuard(remote, maxPerSec, validator, nil)
end

--- Sentinel이 핸들러를 감싸서, 위반 호출은 실행하지 않습니다. (권장)
function RemoteGuard.Bind(remote, maxPerSec, validator, handler)
	if typeof(remote) ~= "Instance" then
		error("RemoteGuard.Bind: remote must be an Instance", 2)
	end
	if type(handler) ~= "function" then
		error("RemoteGuard.Bind: handler must be a function", 2)
	end
	return createGuard(remote, maxPerSec, validator, handler)
end

return RemoteGuard
