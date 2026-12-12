--[[
	Sentinel · Modules/Movement.luau
	서버 권위(server-authoritative) 이동 검사.
	  · Speed     : 표본 구간 평균 수평 속도 vs 허용치
	  · Teleport  : 한 프레임 이동 거리
	  · Fly       : 공중 상승 / 호버 / AirJump
	  · Noclip    : 벽 통과 (박스 겹침 + lastSafe→현재 레이캐스트)
	  · Fling     : 비정상 각속도/선속도 → 즉시 0으로 클램프

	위반 시 Rubberband 롤백을 수행하고, 보고는 report(player, area, check, detail, weight)로 넘깁니다.
]]

local RunService = game:GetService("RunService")
local Workspace = game:GetService("Workspace")

local Movement = {}
Movement.__index = Movement

local ZERO = Vector3.new(0, 0, 0)
local UP_OFFSET = Vector3.new(0, 2, 0)

local function isFiniteNumber(value)
	return type(value) == "number" and value == value and value ~= math.huge and value ~= -math.huge
end

local function isFiniteVector(vector)
	if typeof(vector) ~= "Vector3" then
		return false
	end
	return isFiniteNumber(vector.X) and isFiniteNumber(vector.Y) and isFiniteNumber(vector.Z)
end

local function isFiniteCFrame(cframe)
	local ok, components = pcall(function()
		return { cframe:GetComponents() }
	end)
	if not ok then
		return false
	end
	for index = 1, #components do
		if not isFiniteNumber(components[index]) then
			return false
		end
	end
	return true
end

local function horizontalOf(vector)
	return Vector3.new(vector.X, 0, vector.Z)
end

local function newRaycastParams(character)
	local params = RaycastParams.new()
	params.FilterType = Enum.RaycastFilterType.Exclude
	params.FilterDescendantsInstances = character and { character } or {}
	params.RespectCanCollide = true
	params.IgnoreWater = true
	return params
end

--=====================================================================
-- 생성 / 플레이어 관리
--=====================================================================

function Movement.new(config, report)
	local self = setmetatable({}, Movement)
	self.Config = config
	self.Report = report
	self.States = setmetatable({}, { __mode = "k" })
	self.Connection = nil
	return self
end

function Movement:Start()
	if self.Connection then
		return
	end
	self.Connection = RunService.Heartbeat:Connect(function(deltaTime)
		self:_step(deltaTime)
	end)
end

function Movement:Stop()
	if self.Connection then
		self.Connection:Disconnect()
		self.Connection = nil
	end
end

function Movement:AddPlayer(player)
	if self.States[player] then
		return
	end

	local state = {
		Player = player,
		Character = nil,
		Humanoid = nil,
		Root = nil,
		LastPosition = nil,
		LastSafeCFrame = nil,
		LastSafePosition = nil,
		LastSafeAt = 0,
		SampleElapsed = 0,
		SampleDistance = 0,
		AirTime = 0,
		HoverTime = 0,
		OverlapHits = 0,
		BypassUntil = 0,
	}
	self.States[player] = state

	player.CharacterAdded:Connect(function(character)
		task.spawn(function()
			self:_bindCharacter(state, character)
		end)
	end)
	player.CharacterRemoving:Connect(function()
		state.Character = nil
		state.Humanoid = nil
		state.Root = nil
	end)

	if player.Character then
		task.spawn(function()
			self:_bindCharacter(state, player.Character)
		end)
	end

	return state
end

function Movement:RemovePlayer(player)
	local state = self.States[player]
	if not state then
		return
	end
	self.States[player] = nil
end

function Movement:_bindCharacter(state, character)
	local humanoid = character:WaitForChild("Humanoid", 5)
	local root = character:WaitForChild("HumanoidRootPart", 5)
	if not humanoid or not root or not character.Parent then
		return
	end

	state.Character = character
	state.Humanoid = humanoid
	state.Root = root
	state.LastPosition = root.Position
	state.LastSafeCFrame = root.CFrame
	state.LastSafePosition = root.Position
	state.LastSafeAt = os.clock()
	state.SampleElapsed = 0
	state.SampleDistance = 0
	state.AirTime = 0
	state.HoverTime = 0
	state.OverlapHits = 0

	humanoid.Died:Connect(function()
		if state.Humanoid == humanoid then
			state.Character = nil
			state.Humanoid = nil
			state.Root = nil
			state.LastPosition = nil
		end
	end)
end

function Movement:SetBypass(player, seconds)
	local state = self.States[player]
	if not state then
		return false
	end

	local config = self.Config.Movement
	local duration = tonumber(seconds) or config.BypassDefaultSeconds
	if not isFiniteNumber(duration) or duration <= 0 then
		duration = config.BypassDefaultSeconds
	end
	duration = math.min(duration, config.BypassMaxSeconds)

	state.BypassUntil = math.max(state.BypassUntil, os.clock() + duration)

	local root = state.Root
	if root and root.Parent then
		state.LastPosition = root.Position
		state.LastSafeCFrame = root.CFrame
		state.LastSafePosition = root.Position
		state.LastSafeAt = os.clock()
	end
	return true
end

function Movement:IsBypassed(player)
	local state = self.States[player]
	return state ~= nil and os.clock() < state.BypassUntil
end

--=====================================================================
-- 롤백 / 보고
--=====================================================================

function Movement:Rollback(state, reason)
	local root = state.Root
	local humanoid = state.Humanoid
	if not root or not root.Parent or root.Anchored then
		return false
	end
	if humanoid and humanoid.Health <= 0 then
		return false
	end

	local target = state.LastSafeCFrame
	if not target or not isFiniteCFrame(target) then
		return false
	end

	local ok = pcall(function()
		root.CFrame = target
		root.AssemblyLinearVelocity = ZERO
		root.AssemblyAngularVelocity = ZERO
	end)

	if ok then
		state.LastPosition = root.Position
		state.SampleElapsed = 0
		state.SampleDistance = 0
		state.AirTime = 0
		state.HoverTime = 0
	end
	return ok
end

function Movement:_report(state, check, detail, weight)
	if self.Report then
		self.Report(state.Player, "Movement", check, detail, weight)
	end
end

--=====================================================================
-- 개별 검사
--=====================================================================

function Movement:_checkFling(state)
	local config = self.Config.Movement.Fling
	if not config.Enabled then
		return
	end

	local root = state.Root
	if not root or not root.Parent then
		return
	end

	local angular = root.AssemblyAngularVelocity
	local linear = root.AssemblyLinearVelocity
	if not isFiniteVector(angular) or not isFiniteVector(linear) then
		root.AssemblyAngularVelocity = ZERO
		root.AssemblyLinearVelocity = ZERO
		self:_report(state, "Fling", "속도 값이 유효하지 않습니다 (NaN/inf)", config.Weight)
		return
	end

	local angularSpeed = angular.Magnitude
	local linearSpeed = linear.Magnitude

	if angularSpeed > config.MaxAngularSpeed or linearSpeed > config.MaxLinearSpeed then
		root.AssemblyAngularVelocity = ZERO
		root.AssemblyLinearVelocity = Vector3.new(0, math.min(linear.Y, 0), 0)
		self:_report(
			state,
			"Fling",
			string.format("각속도 %.1f rad/s, 선속도 %.1f studs/s → 클램프", angularSpeed, linearSpeed),
			config.Weight
		)
	end
end

function Movement:_checkTeleport(state, distance, exempt)
	local config = self.Config.Movement.Teleport
	if not config.Enabled or exempt then
		return false
	end
	if distance <= config.MinViolationDistance or distance <= config.MaxStepDistance then
		return false
	end

	self:_report(state, "Teleport", string.format("한 프레임에 %.1f studs 이동", distance), config.Weight)
	self:Rollback(state, "Teleport")
	return true
end

function Movement:_checkNoclip(state, position, distance, exempt, now)
	local config = self.Config.Movement.Noclip
	if not config.Enabled or exempt then
		return false
	end

	local root = state.Root
	local character = state.Character
	if not root or not character then
		return false
	end

	local blocked = false
	local detail = nil

	-- (1) 캐릭터 중심이 콜라이더 내부에 있는지 (가장 확실한 신호)
	local overlapParams = OverlapParams.new()
	overlapParams.FilterType = Enum.RaycastFilterType.Exclude
	overlapParams.FilterDescendantsInstances = { character }
	overlapParams.RespectCanCollide = true

	local size = root.Size * 0.7
	local parts = Workspace:GetPartBoundsInBox(root.CFrame, size, overlapParams)
	if #parts > 0 then
		state.OverlapHits = state.OverlapHits + 1
		if state.OverlapHits >= 2 then
			blocked = true
			local part = parts[1]
			detail = string.format("%s 내부에 캐릭터가 위치", part:GetFullName())
		end
	else
		state.OverlapHits = 0
	end

	-- (2) lastSafe → 현재 위치 레이캐스트 (얇은 벽 통과)
	if not blocked and distance >= config.MinDistance then
		local origin = state.LastSafePosition
		if origin and (now - state.LastSafeAt) >= 0.1 then
			local offset = position - origin
			if offset.Magnitude >= config.MinDistance and offset.Magnitude <= config.MaxStepDistance then
				local result = Workspace:Raycast(origin + UP_OFFSET, offset, newRaycastParams(character))
				if result then
					local backDistance = (result.Position - position).Magnitude
					if backDistance <= 4 then
						blocked = true
						detail = string.format("%s 통과 (레이캐스트 거리 %.1f)", result.Instance:GetFullName(), offset.Magnitude)
					end
				end
			end
		end
	end

	if not blocked then
		return false
	end

	self:_report(state, "Noclip", detail or "벽 통과 감지", config.Weight)
	self:Rollback(state, "Noclip")
	return true
end

function Movement:_checkSpeed(state, deltaTime, humanoid)
	local config = self.Config.Movement.Speed
	if not config.Enabled then
		return
	end

	local lastPosition = state.LastPosition
	if not lastPosition then
		return
	end

	local horizontalDistance = horizontalOf(state.Root.Position - lastPosition).Magnitude
	state.SampleElapsed = state.SampleElapsed + deltaTime
	state.SampleDistance = state.SampleDistance + horizontalDistance

	if state.SampleElapsed < config.SampleTime then
		return
	end

	local measured = state.SampleDistance / state.SampleElapsed
	state.SampleElapsed = 0
	state.SampleDistance = 0

	local limit = humanoid.WalkSpeed * config.Tolerance + config.FlatMargin
	if config.MaxStudsPerSec > 0 then
		limit = math.min(limit, config.MaxStudsPerSec)
	end

	if measured > limit then
		self:_report(
			state,
			"Speed",
			string.format("%.1f studs/s (허용 %.1f, WalkSpeed %d)", measured, limit, humanoid.WalkSpeed),
			config.Weight
		)
	end
end

function Movement:_checkFly(state, deltaTime, onGround, exempt)
	local config = self.Config.Movement.Fly
	if not config.Enabled or exempt then
		state.AirTime = 0
		state.HoverTime = 0
		return false
	end

	local humanoid = state.Humanoid
	local root = state.Root
	if not humanoid or not root or not root.Parent then
		return false
	end
	if humanoid.SeatPart ~= nil then
		return false
	end

	if onGround then
		state.AirTime = 0
		state.HoverTime = 0
		return false
	end

	local stateType = humanoid:GetState()
	local previousAirTime = state.AirTime
	state.AirTime = previousAirTime + deltaTime

	-- 공중에서 Jumping 상태로 진입 = AirJump
	if stateType == Enum.HumanoidStateType.Jumping and previousAirTime > config.AirJumpGrace then
		self:_report(
			state,
			"Fly",
			string.format("AirJump (공중 %.2fs 후 재점프)", previousAirTime),
			config.AirJumpWeight
		)
		self:Rollback(state, "AirJump")
		return true
	end

	local origin = root.Position - Vector3.new(0, 3, 0)
	local hit = Workspace:Raycast(origin, Vector3.new(0, -config.GroundRayLength, 0), newRaycastParams(state.Character))
	local heightAboveGround = math.huge
	if hit then
		heightAboveGround = origin.Y - hit.Position.Y
	end

	local velocity = root.AssemblyLinearVelocity
	if not isFiniteVector(velocity) then
		return false
	end
	local rise = velocity.Y

	if rise > config.MaxRiseSpeed and heightAboveGround > config.HoverMinHeight then
		self:_report(
			state,
			"Fly",
			string.format("공중 상승 %.0f studs/s (지면 %.0f studs 아래)", rise, heightAboveGround),
			config.Weight
		)
		self:Rollback(state, "Fly")
		return true
	end

	if heightAboveGround > config.HoverMinHeight and math.abs(rise) < config.HoverMaxVerticalSpeed then
		state.HoverTime = state.HoverTime + deltaTime
		if state.HoverTime > config.HoverTime then
			self:_report(
				state,
				"Fly",
				string.format(
					"공중 호버 %.1fs (지면 %.0f studs 아래, 수직속도 %.1f)",
					state.HoverTime,
					heightAboveGround,
					rise
				),
				config.Weight
			)
			self:Rollback(state, "Hover")
			return true
		end
	else
		state.HoverTime = 0
	end

	return false
end

--=====================================================================
-- 메인 루프
--=====================================================================

function Movement:_step(deltaTime)
	local config = self.Config.Movement
	if not config.Enabled then
		return
	end

	local now = os.clock()
	local stale = nil

	for player, movementState in pairs(self.States) do
		if player.Parent == nil then
			stale = stale or {}
			stale[#stale + 1] = player
		else
			self:_stepState(movementState, deltaTime, now)
		end
	end

	if stale then
		for index = 1, #stale do
			self.States[stale[index]] = nil
		end
	end
end

function Movement:_stepState(state, deltaTime, now)
	local root = state.Root
	local humanoid = state.Humanoid
	if not root or not humanoid or not root.Parent or not humanoid.Parent then
		return
	end
	if humanoid.Health <= 0 then
		state.LastPosition = nil
		return
	end

	local position = root.Position
	if not isFiniteVector(position) or not isFiniteCFrame(root.CFrame) then
		self:_report(state, "Teleport", "캐릭터 좌표가 NaN/inf", self.Config.Movement.Teleport.Weight)
		self:Rollback(state, "InvalidPosition")
		state.LastPosition = nil
		return
	end

	-- AllowBypass 구간: 모든 이동 검사 생략
	if now < state.BypassUntil then
		state.LastPosition = position
		state.LastSafeCFrame = root.CFrame
		state.LastSafePosition = position
		state.LastSafeAt = now
		state.SampleElapsed = 0
		state.SampleDistance = 0
		state.AirTime = 0
		state.HoverTime = 0
		return
	end

	local lastPosition = state.LastPosition
	if not lastPosition then
		state.LastPosition = position
		state.LastSafeCFrame = root.CFrame
		state.LastSafePosition = position
		state.LastSafeAt = now
		return
	end

	local delta = position - lastPosition
	local distance = delta.Magnitude
	local stateType = humanoid:GetState()
	local floorMaterial = humanoid.FloorMaterial
	local onGround = floorMaterial ~= Enum.Material.Air
	local exempt = stateType == Enum.HumanoidStateType.Seated
		or stateType == Enum.HumanoidStateType.Swimming
		or stateType == Enum.HumanoidStateType.Climbing
		or stateType == Enum.HumanoidStateType.PlatformStanding
		or floorMaterial == Enum.Material.Water
		or humanoid.SeatPart ~= nil

	if not exempt then
		self:_checkFling(state)
	end

	if self:_checkTeleport(state, distance, exempt) then
		self:_rememberAfterRollback(state, now)
		return
	end

	if self:_checkNoclip(state, position, distance, exempt, now) then
		self:_rememberAfterRollback(state, now)
		return
	end

	if not exempt then
		self:_checkSpeed(state, deltaTime, humanoid)
	end

	if self:_checkFly(state, deltaTime, onGround, exempt) then
		self:_rememberAfterRollback(state, now)
		return
	end

	state.LastPosition = position
	if onGround and not exempt then
		state.LastSafeCFrame = root.CFrame
		if (now - state.LastSafeAt) >= self.Config.Movement.Noclip.SampleInterval then
			state.LastSafePosition = position
			state.LastSafeAt = now
		end
	end
end

function Movement:_rememberAfterRollback(state, now)
	local root = state.Root
	if root and root.Parent then
		state.LastPosition = root.Position
		state.LastSafeCFrame = root.CFrame
		state.LastSafePosition = root.Position
	end
	state.LastSafeAt = now
	state.SampleElapsed = 0
	state.SampleDistance = 0
end

return Movement
