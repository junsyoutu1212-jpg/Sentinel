--[[
	Sentinel · Modules/Combat.luau
	전투 검증.
	  · Reach    : 공격자 RootPart → 대상 위치 거리 vs maxReach (+ 핑 보정)
	  · Cooldown : 액션별 최소 간격 검사

	사용 예
	  if not Sentinel.ValidateReach(player, targetPart, 12) then return end
	  if not Sentinel.CheckCooldown(player, "Melee", 0.35) then return end
]]

local Combat = {}
Combat.__index = Combat

local function resolvePoint(value)
	if typeof(value) == "Vector3" then
		return value
	elseif typeof(value) == "CFrame" then
		return value.Position
	elseif typeof(value) == "Instance" then
		if value:IsA("BasePart") then
			return value.Position
		elseif value:IsA("Model") then
			local ok, pivot = pcall(function()
				return value:GetPivot()
			end)
			if ok then
				return pivot.Position
			end
			local root = value:FindFirstChild("HumanoidRootPart")
			if root and root:IsA("BasePart") then
				return root.Position
			end
		end
	end
	return nil
end

local function resolvePlayer(value)
	if typeof(value) == "Instance" and value:IsA("Player") then
		return value
	elseif typeof(value) == "Instance" and value:IsA("Model") then
		return game:GetService("Players"):GetPlayerFromCharacter(value)
	end
	return nil
end

local function resolveCharacterPoint(attacker)
	if typeof(attacker) == "Instance" and attacker:IsA("Player") then
		local character = attacker.Character
		if not character then
			return nil
		end
		local root = character:FindFirstChild("HumanoidRootPart")
		if root and root:IsA("BasePart") then
			return root.Position
		end
		return resolvePoint(character)
	end
	return resolvePoint(attacker)
end

function Combat.new(config, report)
	local self = setmetatable({}, Combat)
	self.Config = config
	self.Report = report
	self.Timers = setmetatable({}, { __mode = "k" })
	return self
end

function Combat:_report(player, check, detail, weight)
	if self.Report and player then
		self.Report(player, "Combat", check, detail, weight)
	end
end

--- 공격자와 대상 사이 거리가 maxReach 이내인지 검증합니다. (true = 정상)
function Combat:ValidateReach(attacker, targetPosition, maxReach)
	local config = self.Config.Combat
	if not config.Enabled then
		return true
	end

	local origin = resolveCharacterPoint(attacker)
	local target = resolvePoint(targetPosition)
	if not origin or not target then
		return true -- 검증할 수 없으면 통과 (오탐 방지)
	end

	local reach = tonumber(maxReach) or config.DefaultMaxReach
	local allowed = reach + (config.ReachTolerance or 2.5)
	local distance = (origin - target).Magnitude

	if distance <= allowed then
		return true
	end

	local player = resolvePlayer(attacker)
	self:_report(
		player,
		"Reach",
		string.format("%.1f studs (허용 %.1f, 요청 %.1f)", distance, allowed, reach),
		config.ReachWeight
	)
	return false
end

--- 액션 쿨다운을 검사하고 기록합니다. (true = 실행 가능)
function Combat:CheckCooldown(player, action, cooldown)
	local config = self.Config.Combat
	if not config.Enabled then
		return true
	end

	local key = player
	if key == nil then
		key = "global"
	end
	local actionKey = tostring(action or "default")
	local timers = self.Timers[key]
	if not timers then
		timers = {}
		self.Timers[key] = timers
	end

	local now = os.clock()
	local interval = math.max((tonumber(cooldown) or config.DefaultCooldown) - (config.CooldownTolerance or 0), 0)
	local last = timers[actionKey]

	if last and (now - last) < interval then
		self:_report(
			player,
			"Cooldown",
			string.format("%s: %.3fs 간격 (허용 %.2fs)", actionKey, now - last, interval),
			config.CooldownWeight
		)
		return false
	end

	timers[actionKey] = now
	return true
end

function Combat:Reset(player)
	if player then
		self.Timers[player] = nil
	else
		self.Timers = setmetatable({}, { __mode = "k" })
	end
end

return Combat
