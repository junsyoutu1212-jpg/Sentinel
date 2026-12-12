--[[
	Sentinel · init.server.luau
	서버 권위 안티치트 코어.

	흐름
	  각 모듈(Movement/Character/RemoteGuard/Combat)이 위반을 감지
	    → report(player, area, check, detail, weight)
	    → 점수 누적 (ViolationDecayPerSec 로 자연 감소)
	    → Tier 1 Rollback : 모듈이 물리 위반을 되돌린 뒤 로그만
	    → Tier 2 Kick     : Score >= KickThreshold  → player:Kick()
	    → Tier 3 Ban      : Score >= BanThreshold   → Players:BanAsync() (Studio 예외)

	외부 API : _G.Sentinel
]]

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")

local Config = require(script:WaitForChild("Config"))
local DiscordLogger = require(script:WaitForChild("DiscordLogger"))
local Modules = script:WaitForChild("Modules")

local Movement = require(Modules:WaitForChild("Movement"))
local Character = require(Modules:WaitForChild("Character"))
local RemoteGuard = require(Modules:WaitForChild("RemoteGuard"))
local Combat = require(Modules:WaitForChild("Combat"))

DiscordLogger.Init(Config)

local VERSION = "1.0.0"

local scores = setmetatable({}, { __mode = "k" })
local history = {} -- [UserId] = { Kicks, LastKick, LastSeen } (서버 세션 내 재접속 추적)

local report -- forward declaration (모듈에 콜백으로 넘김)
local movement
local character
local combat

--=====================================================================
-- 출력 (Studio Output / Developer Console F9)
--=====================================================================

local function logOutput(level, message)
	if not Config.LogToOutput then
		return
	end
	local line = "[Sentinel] " .. message
	if level == "warn" then
		warn(line)
	else
		print(line)
	end
end

local function describePlayer(player)
	return string.format("%s (@%s | %d)", player.DisplayName, player.Name, player.UserId)
end

local function tierLabel(tier)
	if tier == "Ban" then
		return "BAN"
	elseif tier == "Kick" then
		return "KICK"
	end
	return "ROLLBACK"
end

--=====================================================================
-- 상태 관리
--=====================================================================

local function registerPlayer(player)
	local existing = scores[player]
	if existing then
		return existing
	end

	local record = history[player.UserId]
	if not record then
		record = { Kicks = 0, LastKick = 0, LastSeen = os.clock() }
		history[player.UserId] = record
	end
	record.LastSeen = os.clock()

	local state = {
		Player = player,
		Score = 0,
		Kicks = record.Kicks,
		LastReport = {},
		LastTier = nil,
		History = record,
	}
	scores[player] = state

	movement:AddPlayer(player)
	character:AddPlayer(player)

	return state
end

local function unregisterPlayer(player)
	local state = scores[player]
	if not state then
		return
	end

	movement:RemovePlayer(player)
	character:RemovePlayer(player)
	combat:Reset(player)
	scores[player] = nil

	if state.History then
		state.History.LastSeen = os.clock()
	end
end

--=====================================================================
-- Discord / Output 로그
--=====================================================================

local function logViolation(state, area, check, detail, weight, tier)
	local player = state.Player
	local color = DiscordLogger.Colors[tier] or DiscordLogger.Colors.Rollback

	DiscordLogger.Log({
		Title = string.format("[%s] %s · %s", tier, area, check),
		Description = detail or "",
		Color = color,
		Fields = {
			{ name = "Player", value = describePlayer(player), inline = true },
			{
				name = "Score",
				value = string.format("%.1f / kick %.1f / ban %.1f", state.Score, Config.KickThreshold, Config.BanThreshold),
				inline = true,
			},
			{ name = "Weight", value = tostring(weight), inline = true },
			{ name = "Place", value = string.format("%s (%d)", game.Name, game.PlaceId), inline = true },
			{ name = "Server", value = game.JobId ~= "" and game.JobId or "studio", inline = true },
		},
		Immediate = (tier == "Ban" or tier == "Kick"),
	})

	logOutput(
		(tier == "Rollback") and "print" or "warn",
		string.format(
			"%s | %s | %s/%s | %s | 점수 %.1f",
			tierLabel(tier),
			describePlayer(player),
			area,
			check,
			tostring(detail),
			state.Score
		)
	)
end

local function logSystem(title, description)
	DiscordLogger.Log({
		Title = title,
		Description = description,
		Color = DiscordLogger.Colors.Info,
	})
	logOutput("print", title .. " | " .. description)
end

--=====================================================================
-- 제재 실행
--=====================================================================

local function kickPlayer(state, check, detail)
	local player = state.Player
	state.History.Kicks = state.History.Kicks + 1
	state.History.LastKick = os.clock()
	state.Kicks = state.History.Kicks

	logOutput(
		"warn",
		string.format(
			"KICK | %s | %s | %s | 점수 %.1f",
			describePlayer(player),
			check,
			tostring(detail),
			state.Score
		)
	)

	if player.Parent then
		pcall(function()
			player:Kick(string.format(Config.KickMessage, check))
		end)
	end

	DiscordLogger.Flush()
end

local function banPlayer(state, check, detail)
	local player = state.Player

	if RunService:IsStudio() and not Config.ApplyToStudio then
		logOutput("warn", string.format("STUDIO 안전장치 | 밴 대신 킥 | %s | %s", describePlayer(player), check))
		kickPlayer(state, check, tostring(detail) .. " (Studio: ban suppressed)")
		return false
	end

	local displayReason = string.format(Config.BanDisplayReason, check)
	local privateReason = string.format(Config.BanPrivateReason, check, state.Score)

	local ok, err = pcall(function()
		Players:BanAsync({
			UserIds = { player.UserId },
			ApplyToStudio = Config.ApplyToStudio,
			Duration = Config.BanDurationDays,
			DisplayReason = displayReason,
			PrivateReason = privateReason,
			ExcludeAltAccounts = false,
		})
	end)

	if not ok then
		logOutput("warn", string.format("BAN 실패 (%s) | 킥으로 대체 | %s", tostring(err), describePlayer(player)))
		kickPlayer(state, check, detail)
		return false
	end

	logOutput(
		"warn",
		string.format(
			"BAN | %s | %s | %s | 점수 %.1f | 기간 %s일",
			describePlayer(player),
			check,
			tostring(detail),
			state.Score,
			tostring(Config.BanDurationDays)
		)
	)

	if player.Parent then
		pcall(function()
			player:Kick(string.format(Config.BanMessage, check))
		end)
	end

	DiscordLogger.Flush()
	return true
end

--=====================================================================
-- 보고 / 에스컬레이션
--=====================================================================

report = function(player, area, check, detail, weight)
	if not player or not player.Parent then
		return "Ignored"
	end

	local state = scores[player]
	if not state then
		return "Ignored"
	end

	local now = os.clock()
	local key = tostring(area) .. ":" .. tostring(check)
	local last = state.LastReport[key]
	if last and (now - last) < Config.ReportCooldown then
		return state.LastTier or "Rollback"
	end
	state.LastReport[key] = now

	local gain = tonumber(weight) or 1
	state.Score = math.min(Config.ScoreCap, state.Score + gain)

	local tier = "Rollback"
	if Config.ActionMode ~= "Log" then
		if state.Score >= Config.BanThreshold then
			tier = "Ban"
		elseif
			Config.KicksBeforeBan > 0
			and state.History.Kicks >= Config.KicksBeforeBan
			and state.Score >= (Config.KickThreshold * 0.6)
		then
			-- 반복 위반자: 같은 세션에서 이미 여러 번 킥당한 뒤 다시 위반 → 밴
			tier = "Ban"
		elseif state.Score >= Config.KickThreshold then
			tier = "Kick"
		end

		if tier == "Ban" and Config.ActionMode == "Kick" then
			tier = "Kick"
		end
	end

	state.LastTier = tier
	logViolation(state, area, check, detail, weight, tier)

	if tier == "Ban" then
		banPlayer(state, key, detail)
	elseif tier == "Kick" then
		kickPlayer(state, key, detail)
	end

	return tier
end

--=====================================================================
-- 모듈 초기화
--=====================================================================

movement = Movement.new(Config, function(...)
	return report(...)
end)
character = Character.new(Config, function(...)
	return report(...)
end)
combat = Combat.new(Config, function(...)
	return report(...)
end)
RemoteGuard.Init(Config, function(...)
	return report(...)
end)

movement:Start()
character:Start()

--=====================================================================
-- 플레이어 추적
--=====================================================================

local function onPlayerAdded(player)
	registerPlayer(player)
	logOutput("print", string.format("추적 시작 | %s", describePlayer(player)))
end

local function onPlayerRemoving(player)
	unregisterPlayer(player)
end

Players.PlayerAdded:Connect(onPlayerAdded)
Players.PlayerRemoving:Connect(onPlayerRemoving)

for _, player in ipairs(Players:GetPlayers()) do
	task.spawn(onPlayerAdded, player)
end

--=====================================================================
-- 점수 감소 / 기록 정리
--=====================================================================

local pruneAccumulator = 0

RunService.Heartbeat:Connect(function(deltaTime)
	for _, state in pairs(scores) do
		if state.Score > 0 then
			state.Score = math.max(0, state.Score - (Config.ViolationDecayPerSec * deltaTime))
		end
	end

	pruneAccumulator = pruneAccumulator + deltaTime
	if pruneAccumulator < 60 then
		return
	end
	pruneAccumulator = 0

	local now = os.clock()
	for userId, record in pairs(history) do
		if now - record.LastSeen > 3600 then
			history[userId] = nil
		end
	end
end)

--=====================================================================
-- 공개 API (_G.Sentinel)
--=====================================================================

local Sentinel = {}
Sentinel.Version = VERSION
Sentinel.Config = Config

--- 지정한 시간(초) 동안 해당 플레이어의 이동 검사를 건너뜁니다 (대시/텔레포트 스킬용).
function Sentinel.AllowBypass(player, seconds)
	if not player or not player.Parent then
		return false
	end
	if not scores[player] then
		registerPlayer(player)
	end
	local result = movement:SetBypass(player, seconds)
	if Config.LogBypass then
		logOutput(
			"print",
			string.format(
				"BYPASS | %s | %s초",
				describePlayer(player),
				tostring(seconds or Config.Movement.BypassDefaultSeconds)
			)
		)
	end
	return result
end

--- 수동으로 위반을 추가합니다. (커스텀 검사에서 사용)
function Sentinel.AddViolation(player, check, detail, weight)
	return report(player, "API", check or "Manual", detail, weight)
end

--- RemoteEvent 감시 (기존 핸들러 유지). 차단까지 필요하면 BindRemote 사용.
function Sentinel.WrapRemote(remote, maxPerSec, validator)
	return RemoteGuard.Wrap(remote, maxPerSec, validator)
end

--- RemoteEvent/RemoteFunction 핸들러를 Sentinel이 감싸서 위반 호출을 차단합니다. (권장)
function Sentinel.BindRemote(remote, maxPerSec, validator, handler)
	return RemoteGuard.Bind(remote, maxPerSec, validator, handler)
end

--- 공격 거리(Reach) 검증. true = 정상.
function Sentinel.ValidateReach(attacker, targetPosition, maxReach)
	return combat:ValidateReach(attacker, targetPosition, maxReach)
end

--- 쿨다운 검증. true = 실행 가능.
function Sentinel.CheckCooldown(player, action, cooldown)
	return combat:CheckCooldown(player, action, cooldown)
end

function Sentinel.GetScore(player)
	local state = scores[player]
	return state and state.Score or 0
end

function Sentinel.Rollback(player)
	local state = movement.States[player]
	if state then
		return movement:Rollback(state, "Manual")
	end
	return false
end

function Sentinel.FlushLogs()
	DiscordLogger.Flush()
end

function Sentinel.GetStatus()
	local status = DiscordLogger.GetStatus()
	status.Version = VERSION
	status.ActionMode = Config.ActionMode
	status.KickThreshold = Config.KickThreshold
	status.BanThreshold = Config.BanThreshold
	return status
end

_G.Sentinel = Sentinel
_G.GetSentinel = function()
	return Sentinel
end

if Config.LogStartup then
	task.defer(function()
		logSystem(
			"Sentinel online",
			string.format(
				"v%s | mode %s | kick %.1f / ban %.1f | Studio 밴 %s | 웹훅 %s",
				VERSION,
				Config.ActionMode,
				Config.KickThreshold,
				Config.BanThreshold,
				Config.ApplyToStudio and "허용" or "차단",
				Config.WebhookUrl ~= "" and "연결됨" or "미설정"
			)
		)
	end)
end
