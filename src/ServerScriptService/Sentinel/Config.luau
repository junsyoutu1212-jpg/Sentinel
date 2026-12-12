--[[
	Sentinel · Config.luau
	중앙 설정 파일. 밸런싱이 필요하면 이 파일만 수정하면 됩니다.
	All tunable values for Sentinel live here.

	제재 단계 (Escalation) — "확실하지 않으면 킥"
	  Tier 1 · Rollback : 이동/물리 위반만 되돌리고 점수 누적 + Discord 로그 (제재 없음)
	  Tier 2 · Kick     : Score >= KickThreshold  →  player:Kick()  (밴하지 않음)
	  Tier 3 · Ban      : Score >= BanThreshold   →  Players:BanAsync() + 즉시 로그
]]

local Config = {}

--==============================================================
-- Discord 웹훅 (Cloudflare Workers 프록시 URL 지원)
--==============================================================
Config.WebhookUrl = "" -- 예: "https://sentinel-webhook.example.workers.dev"
Config.WebhookUsername = "Sentinel"
Config.WebhookAvatarUrl = "" -- 비워두면 기본 아바타
Config.WebhookBatchInterval = 4 -- 초. 일반 위반은 모아서 전송
Config.WebhookMaxQueue = 200 -- 큐 최대 길이 (초과 시 가장 오래된 항목 폐기)
Config.WebhookMaxEmbedsPerMessage = 10 -- Discord 1회 전송 최대 embed 수
Config.WebhookSecret = "" -- 비어 있지 않으면 X-Sentinel-Secret 헤더로 전송 (Workers에서 검증)
Config.LogStartup = true -- 서버 시작 시 "Sentinel online" 1회 전송
Config.LogToOutput = true -- Studio Output / 서버 Developer Console(F9)에도 [Sentinel] 로그 출력
Config.LogBypass = false -- AllowBypass 사용 기록도 로그로 남길지

--==============================================================
-- 제재 / 점수 (Punishment · Escalation)
--==============================================================
-- ActionMode: 최종 단계에서 실제로 무엇을 할지 결정합니다.
--   "Ban"  = BanThreshold 도달 시 Players:BanAsync (권장)
--   "Kick" = 밴 대신 킥만 (관찰 모드)
--   "Log"  = 아무도 내보내지 않고 로그만 (테스트 모드)
Config.ActionMode = "Ban"

Config.KickThreshold = 5 -- Tier 2: 이 점수 이상이면 킥
Config.BanThreshold = 10 -- Tier 3: 이 점수 이상이면 밴
Config.KicksBeforeBan = 2 -- 같은 세션에서 N회 킥당한 뒤 다시 위반(KickThreshold의 60% 이상)하면 밴 (0 = 사용 안 함)
Config.BanDurationDays = -1 -- -1 = 영구 밴
Config.ApplyToStudio = false -- Studio에서는 절대 밴하지 않음 (개발자 보호)
Config.ViolationDecayPerSec = 0.5 -- 점수 자연 감소량 (초당)
Config.ReportCooldown = 1.5 -- 같은 검사가 같은 플레이어를 다시 보고하기까지의 최소 간격(초)
Config.ScoreCap = 50 -- 점수 상한 (오버플로 방지)

Config.KickMessage = "[Sentinel] 비정상적인 동작이 감지되어 서버에서 제외되었습니다.\n감지 항목: %s\n잠시 후 다시 접속해 주세요."
Config.BanMessage = "[Sentinel] 비정상적인 동작이 감지되어 서버에서 제재되었습니다.\n감지 항목: %s"
Config.BanDisplayReason = "[Sentinel] 자동 제재: 비정상적인 동작 감지 (%s)"
Config.BanPrivateReason = "Sentinel anti-cheat violation: %s / score %.1f"

--==============================================================
-- Movement (서버 Heartbeat 이동 검사)
--==============================================================
Config.Movement = {
	Enabled = true,
	BypassDefaultSeconds = 5, -- AllowBypass(player) 기본 시간
	BypassMaxSeconds = 60, -- AllowBypass 최대 허용 시간

	Speed = {
		Enabled = true,
		Weight = 2,
		Tolerance = 1.35, -- humanoid.WalkSpeed × 이 값까지 허용
		FlatMargin = 6, -- 추가 여유(studs/s). 랙/점프 보정
		MaxStudsPerSec = 0, -- 0 = 비활성. 하드 상한을 두려면 예: 60
		SampleTime = 0.6, -- 초. 이 구간 평균 속도로 판정
	},

	Teleport = {
		Enabled = true,
		Weight = 4,
		MaxStepDistance = 18, -- 한 프레임 이동이 이 값(studs)을 넘으면 텔레포트
		MinViolationDistance = 12, -- 최소 위반 거리 (작은 순간이동 무시)
	},

	Fly = {
		Enabled = true,
		Weight = 3,
		AirJumpWeight = 3,
		MaxRiseSpeed = 58, -- 수직 상승 속도 상한 (studs/s)
		HoverMaxVerticalSpeed = 6, -- 이 이하로 수직 이동하며 공중에 떠 있으면 호버
		HoverMinHeight = 10, -- 지면에서 이만큼 떠 있어야 호버로 판정
		HoverTime = 1.2, -- 초. 호버 지속 시간
		GroundRayLength = 96, -- 지면 탐색 레이캐스트 길이
		AirJumpGrace = 0.35, -- 공중에서 Jumping 상태 진입 허용 시간(초)
	},

	Noclip = {
		Enabled = true,
		Weight = 4,
		MinDistance = 3, -- 이보다 짧은 이동은 레이캐스트 검사 생략
		SampleInterval = 0.4, -- 초. lastSafe 지점 갱신 주기
	},

	Fling = {
		Enabled = true,
		Weight = 2,
		MaxAngularSpeed = 40, -- rad/s
		MaxLinearSpeed = 300, -- studs/s
	},
}

--==============================================================
-- Character (Godmode / Humanoid / Hitbox 변조)
--==============================================================
Config.Character = {
	Enabled = true,
	CheckInterval = 0.5, -- 초. 폴링 주기

	HumanoidRemoved = { Weight = 8 }, -- Humanoid 삭제/제거 (확실한 신호 → 점수 크게)
	HealthTamper = { Enabled = true, Weight = 6 },
	MaxHealthChange = { Enabled = true, Weight = 4 },
	Size = { Enabled = true, Weight = 6, Tolerance = 0.2 },
	Hitbox = { Enabled = true, Weight = 5 },
	WalkSpeed = { Enabled = true, Weight = 2, Max = 40 },
	JumpPower = { Enabled = true, Weight = 2, Max = 60 },
	MissingHumanoidHits = 2, -- 연속 N회 폴링에서 Humanoid가 없으면 위반 처리
}

--==============================================================
-- RemoteGuard (원격 이벤트 레이트리밋 + NaN/inf/타입 검증)
--==============================================================
Config.RemoteGuard = {
	Enabled = true,
	DefaultMaxPerSec = 30, -- Wrap 시 maxPerSec 생략하면 이 값
	Burst = 5, -- 순간 허용 버스트
	NaNWeight = 3, -- NaN / inf / 잘못된 타입
	RateWeight = 2, -- 레이트리밋 초과
	MaxTableDepth = 4, -- 인자 테이블 재귀 검사 깊이
	MaxTableKeys = 200,
	MaxStringLength = 4000,
}

--==============================================================
-- Combat (Reach / 쿨다운 검증)
--==============================================================
Config.Combat = {
	Enabled = true,
	DefaultMaxReach = 12, -- studs
	ReachTolerance = 2.5, -- 핑/애니메이션 보정
	ReachWeight = 2,
	DefaultCooldown = 0.35,
	CooldownTolerance = 0.08, -- 초. 이 정도는 봐줌
	CooldownWeight = 1,
}

return Config
