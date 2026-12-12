--[[
	Sentinel · DiscordLogger.luau
	Discord 웹훅 / Cloudflare Workers 프록시로 위반 로그를 전송합니다.

	· 일반 로그는 WebhookBatchInterval(기본 4초)마다 모아서 전송합니다.
	· Ban / Kick 은 즉시 전송합니다 (Flush).
	· 모든 HTTP 요청은 pcall로 감싸 서버 스레드를 보호합니다.
	· WebhookSecret 이 설정되어 있으면 X-Sentinel-Secret 헤더를 붙여 보냅니다.
]]

local HttpService = game:GetService("HttpService")

local DiscordLogger = {}

local Config = nil
local Queue = {}
local Running = false
local DroppedCount = 0
local LastError = nil

local COLOR = {
	Rollback = 0x5865F2, -- blurple
	Kick = 0xF1C40F, -- yellow
	Ban = 0xED4245, -- red
	Info = 0x57F287, -- green
}

local MAX_TITLE = 240
local MAX_DESCRIPTION = 3500
local MAX_FIELD_VALUE = 1000
local MAX_QUEUE = 200

local function truncate(text, limit)
	text = tostring(text or "")
	if #text <= limit then
		return text
	end
	return string.sub(text, 1, limit - 3) .. "..."
end

--=====================================================================
-- 전송
--=====================================================================

local function buildPayload(entries)
	local embeds = {}
	for index = 1, #entries do
		local entry = entries[index]
		local fields = {}
		local sourceFields = entry.Fields or {}
		for fieldIndex = 1, #sourceFields do
			local field = sourceFields[fieldIndex]
			fields[#fields + 1] = {
				name = truncate(field.name or "-", 200),
				value = truncate(field.value or "-", MAX_FIELD_VALUE),
				inline = field.inline == true,
			}
		end
		embeds[index] = {
			title = truncate(entry.Title or "Sentinel", MAX_TITLE),
			description = truncate(entry.Description or "", MAX_DESCRIPTION),
			color = entry.Color or COLOR.Info,
			timestamp = entry.Timestamp or DateTime.now():ToIsoDate(),
			footer = { text = "Sentinel · server-authoritative anti-cheat" },
			fields = fields,
		}
	end

	local payload = {
		username = truncate(Config and Config.WebhookUsername or "Sentinel", 80),
		embeds = embeds,
		allowed_mentions = { parse = {} },
	}
	if Config and Config.WebhookAvatarUrl and Config.WebhookAvatarUrl ~= "" then
		payload.avatar_url = Config.WebhookAvatarUrl
	end
	return payload
end

local function sendPayload(payload)
	if not Config or Config.WebhookUrl == "" then
		return false, "WebhookUrl is empty"
	end

	local body = HttpService:JSONEncode(payload)
	local headers = {
		["Content-Type"] = "application/json",
	}
	if Config.WebhookSecret and Config.WebhookSecret ~= "" then
		headers["X-Sentinel-Secret"] = Config.WebhookSecret
	end

	local attempts = 0
	while attempts < 3 do
		attempts = attempts + 1
		local ok, result = pcall(function()
			return HttpService:RequestAsync({
				Url = Config.WebhookUrl,
				Method = "POST",
				Headers = headers,
				Body = body,
				Compress = false,
			})
		end)

		if ok and type(result) == "table" then
			if result.Success then
				return true
			end
			local status = tonumber(result.StatusCode) or 0
			local message = "HTTP " .. tostring(status) .. " " .. tostring(result.StatusMessage or "")
			LastError = message
			if status == 429 or status >= 500 then
				task.wait(math.min(2 * attempts, 5))
			else
				-- 400/401/403/404: 설정 문제. 재시도해도 같으므로 중단.
				return false, message
			end
		else
			local message = tostring(result)
			LastError = message
			if string.find(message, "429", 1, true) or string.find(message, "Too Many Requests", 1, true) then
				task.wait(math.min(2 * attempts, 5))
			elseif string.find(message, "Http requests are not enabled", 1, true) then
				return false, "HttpService requests are disabled (Game Settings > Security)"
			else
				return false, message
			end
		end
	end

	return false, LastError or "rate limited"
end

--=====================================================================
-- 공개 API
--=====================================================================

function DiscordLogger.Init(config)
	Config = config
	if Running then
		return
	end
	Running = true

	task.spawn(function()
		while Running do
			task.wait(Config.WebhookBatchInterval or 4)
			DiscordLogger.Flush()
		end
	end)
end

--- 로그를 큐에 넣습니다. entry.Immediate == true 이면 바로 전송합니다.
function DiscordLogger.Log(entry)
	if not Config or not entry then
		return
	end
	if Config.WebhookUrl == "" then
		return
	end

	local limit = Config.WebhookMaxQueue or MAX_QUEUE
	while #Queue >= limit do
		table.remove(Queue, 1)
		DroppedCount = DroppedCount + 1
	end

	Queue[#Queue + 1] = entry

	if entry.Immediate then
		task.spawn(DiscordLogger.Flush)
	end
end

--- 큐에 쌓인 로그를 가능한 만큼 전송합니다.
function DiscordLogger.Flush()
	if not Config or Config.WebhookUrl == "" then
		Queue = {}
		return
	end

	local maxEmbeds = Config.WebhookMaxEmbedsPerMessage or 10
	local guard = 0
	while #Queue > 0 and guard < 20 do
		guard = guard + 1

		local batch = {}
		while #Queue > 0 and #batch < maxEmbeds do
			batch[#batch + 1] = table.remove(Queue, 1)
		end

		local ok, err = sendPayload(buildPayload(batch))
		if not ok then
			-- 실패한 배치는 버립니다 (무한 재시도로 서버가 막히는 것을 방지).
			warn("[Sentinel] Discord webhook failed: " .. tostring(err))
			break
		end
	end
end

function DiscordLogger.GetStatus()
	return {
		Queued = #Queue,
		Dropped = DroppedCount,
		LastError = LastError,
		Enabled = Config ~= nil and Config.WebhookUrl ~= "",
	}
end

function DiscordLogger.Stop()
	Running = false
	DiscordLogger.Flush()
end

DiscordLogger.Colors = COLOR

return DiscordLogger
