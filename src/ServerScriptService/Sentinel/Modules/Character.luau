--[[
	Sentinel · Modules/Character.luau
	캐릭터/Humanoid 변조 검사.
	  · Godmode 계열 : Humanoid 삭제, Health/MaxHealth 조작, Dead 상태 위장
	  · Hitbox 변조   : HumanoidRootPart 크기, 신체 파트 CanCollide/Transparency/Massless 변경
	  · 이동 변조     : WalkSpeed / JumpPower 상한 초과

	변조가 확인되면 원래 값으로 복구한 뒤 report(player, "Character", check, detail, weight)로 보고합니다.
]]

local RunService = game:GetService("RunService")

local Character = {}
Character.__index = Character

local MAX_TRACKED_PARTS = 60
local RESPAWN_COOLDOWN = 5

local function isFiniteNumber(value)
	return type(value) == "number" and value == value and value ~= math.huge and value ~= -math.huge
end

local function recordParts(character)
	local records = {}
	local count = 0
	for _, descendant in ipairs(character:GetDescendants()) do
		if descendant:IsA("BasePart") then
			records[descendant] = {
				CanCollide = descendant.CanCollide,
				Transparency = descendant.Transparency,
				Massless = descendant.Massless,
			}
			count = count + 1
			if count >= MAX_TRACKED_PARTS then
				break
			end
		end
	end
	return records
end

--=====================================================================
-- 생성 / 플레이어 관리
--=====================================================================

function Character.new(config, report)
	local self = setmetatable({}, Character)
	self.Config = config
	self.Report = report
	self.States = setmetatable({}, { __mode = "k" })
	self.Connection = nil
	self.Accumulator = 0
	return self
end

function Character:Start()
	if self.Connection then
		return
	end
	self.Connection = RunService.Heartbeat:Connect(function(deltaTime)
		if not self.Config.Character.Enabled then
			return
		end
		self.Accumulator = self.Accumulator + deltaTime
		local interval = self.Config.Character.CheckInterval
		if self.Accumulator < interval then
			return
		end
		self.Accumulator = 0
		self:_poll()
	end)
end

function Character:Stop()
	if self.Connection then
		self.Connection:Disconnect()
		self.Connection = nil
	end
end

function Character:AddPlayer(player)
	if self.States[player] then
		return
	end

	local state = {
		Player = player,
		Character = nil,
		Humanoid = nil,
		Root = nil,
		InitialSize = nil,
		InitialMaxHealth = nil,
		InitialWalkSpeed = nil,
		InitialJumpPower = nil,
		Parts = {},
		MissingHits = 0,
		LastRespawn = 0,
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
		state.Parts = {}
		state.MissingHits = 0
	end)

	if player.Character then
		task.spawn(function()
			self:_bindCharacter(state, player.Character)
		end)
	end

	return state
end

function Character:RemovePlayer(player)
	self.States[player] = nil
end

function Character:_bindCharacter(state, character)
	local humanoid = character:WaitForChild("Humanoid", 5)
	local root = character:WaitForChild("HumanoidRootPart", 5)
	if not humanoid or not root or not character.Parent then
		return
	end

	state.Character = character
	state.Humanoid = humanoid
	state.Root = root
	state.InitialSize = root.Size
	state.InitialMaxHealth = humanoid.MaxHealth
	state.InitialWalkSpeed = humanoid.WalkSpeed
	state.InitialJumpPower = humanoid.JumpPower
	state.Parts = recordParts(character)
	state.MissingHits = 0
end

--=====================================================================
-- 보고
--=====================================================================

function Character:_report(state, check, detail, weight)
	if self.Report then
		self.Report(state.Player, "Character", check, detail, weight)
	end
end

--=====================================================================
-- 검사
--=====================================================================

function Character:_poll()
	local stale = nil

	for player, state in pairs(self.States) do
		if player.Parent == nil then
			stale = stale or {}
			stale[#stale + 1] = player
		else
			self:_checkState(state)
		end
	end

	if stale then
		for index = 1, #stale do
			self.States[stale[index]] = nil
		end
	end
end

function Character:_checkState(state)
	local player = state.Player
	local character = player.Character
	if not character or not character.Parent then
		return
	end

	local config = self.Config.Character
	local humanoid = character:FindFirstChildOfClass("Humanoid")
	local root = character:FindFirstChild("HumanoidRootPart")

	-- 1) Humanoid 삭제/제거
	if not humanoid then
		if root then
			state.MissingHits = state.MissingHits + 1
			if state.MissingHits >= config.MissingHumanoidHits then
				self:_report(state, "HumanoidRemoved", "캐릭터에 Humanoid가 없습니다", config.HumanoidRemoved.Weight)
				self:_respawn(state)
				state.MissingHits = 0
			end
		end
		return
	end
	state.MissingHits = 0

	if humanoid.Health <= 0 then
		return
	end

	-- 2) Health / MaxHealth 조작
	if config.HealthTamper.Enabled then
		if not isFiniteNumber(humanoid.Health) or not isFiniteNumber(humanoid.MaxHealth) then
			self:_report(state, "HealthTamper", "Health/MaxHealth 값이 NaN/inf", config.HealthTamper.Weight)
			humanoid.MaxHealth = state.InitialMaxHealth or 100
			humanoid.Health = humanoid.MaxHealth
		elseif humanoid.Health > humanoid.MaxHealth + 0.01 then
			self:_report(
				state,
				"HealthTamper",
				string.format("Health %.1f > MaxHealth %.1f", humanoid.Health, humanoid.MaxHealth),
				config.HealthTamper.Weight
			)
			humanoid.Health = humanoid.MaxHealth
		end
	end

	if config.MaxHealthChange.Enabled and state.InitialMaxHealth then
		if math.abs(humanoid.MaxHealth - state.InitialMaxHealth) > 0.01 then
			self:_report(
				state,
				"HealthTamper",
				string.format("MaxHealth %s → %s", tostring(state.InitialMaxHealth), tostring(humanoid.MaxHealth)),
				config.MaxHealthChange.Weight
			)
			humanoid.MaxHealth = state.InitialMaxHealth
		end
	end

	-- 3) Dead 상태 위장 (Health > 0 인데 Dead 상태)
	if humanoid:GetState() == Enum.HumanoidStateType.Dead then
		self:_report(state, "Godmode", "Health > 0 인데 Dead 상태 (무적 위장)", config.HealthTamper.Weight)
		pcall(function()
			humanoid:ChangeState(Enum.HumanoidStateType.GettingUp)
		end)
	end

	if not root or not root.Parent then
		return
	end

	-- 4) Hitbox 크기 변조
	if config.Size.Enabled and state.InitialSize then
		local size = root.Size
		local difference = math.max(
			math.abs(size.X - state.InitialSize.X),
			math.abs(size.Y - state.InitialSize.Y),
			math.abs(size.Z - state.InitialSize.Z)
		)
		if difference > config.Size.Tolerance then
			self:_report(
				state,
				"HitboxTamper",
				string.format(
					"HumanoidRootPart Size %s → %s",
					tostring(state.InitialSize),
					tostring(size)
				),
				config.Size.Weight
			)
			pcall(function()
				root.Size = state.InitialSize
			end)
		end
	end

	-- 5) 신체 파트 변조 (무적/히트박스 회피)
	if config.Hitbox.Enabled then
		local tampered = nil
		local dead = nil
		for part, record in pairs(state.Parts) do
			if part.Parent == nil then
				dead = dead or {}
				dead[#dead + 1] = part
			elseif part.CanCollide ~= record.CanCollide then
				tampered = tampered or {}
				tampered[#tampered + 1] = part.Name .. " CanCollide"
				part.CanCollide = record.CanCollide
			elseif part.Transparency > record.Transparency + 0.35 then
				tampered = tampered or {}
				tampered[#tampered + 1] = part.Name .. " Transparency"
				part.Transparency = record.Transparency
			elseif part.Massless ~= record.Massless then
				tampered = tampered or {}
				tampered[#tampered + 1] = part.Name .. " Massless"
				part.Massless = record.Massless
			end
		end

		if dead then
			for index = 1, #dead do
				state.Parts[dead[index]] = nil
			end
		end

		if tampered then
			self:_report(state, "HitboxTamper", table.concat(tampered, ", "), config.Hitbox.Weight)
		end
	end

	-- 6) WalkSpeed / JumpPower 상한
	if config.WalkSpeed.Enabled and humanoid.WalkSpeed > config.WalkSpeed.Max then
		self:_report(
			state,
			"Speed",
			string.format("Humanoid.WalkSpeed %d (상한 %d)", humanoid.WalkSpeed, config.WalkSpeed.Max),
			config.WalkSpeed.Weight
		)
		humanoid.WalkSpeed = state.InitialWalkSpeed or 16
	end

	if config.JumpPower.Enabled and humanoid.UseJumpPower and humanoid.JumpPower > config.JumpPower.Max then
		self:_report(
			state,
			"JumpPower",
			string.format("Humanoid.JumpPower %d (상한 %d)", humanoid.JumpPower, config.JumpPower.Max),
			config.JumpPower.Weight
		)
		humanoid.JumpPower = state.InitialJumpPower
	end
end

function Character:_respawn(state)
	local player = state.Player
	local now = os.clock()
	if now - state.LastRespawn < RESPAWN_COOLDOWN then
		return
	end
	state.LastRespawn = now
	pcall(function()
		player:LoadCharacter()
	end)
end

return Character
