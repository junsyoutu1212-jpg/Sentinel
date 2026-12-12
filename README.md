# Sentinel

서버 권위(server-authoritative) 방식의 Roblox 안티치트.
모든 검사는 **서버에서만** 실행되며, 클라이언트는 검사 코드를 받지도, 수정할 수도 없습니다.

- **Movement** — Speed · Teleport · Fly/AirJump · Noclip · Fling
- **Character** — Godmode/Humanoid 변조 · Hitbox/Size 변조 · WalkSpeed/JumpPower 상한
- **RemoteGuard** — 원격 이벤트 레이트리밋 + `NaN`/`inf`/타입 검증
- **Combat** — 공격 거리(Reach) · 쿨다운 검증
- **Discord 웹훅 로깅** — Cloudflare Workers 프록시 호환, `X-Sentinel-Secret` 헤더 인증
- **자동 제재** — `Rollback` → `Kick` → `Players:BanAsync` 3단계
- **Roblox 로그** — Studio Output / 서버 Developer Console(F9)에 `[Sentinel]` 로그 출력
- **Rojo 지원** — GitHub → Studio 동기화

---

## 1. 제재 단계 (Escalation)

| Tier | 조건 (기본값) | 동작 |
| --- | --- | --- |
| **Tier 1 · Rollback** | `Score < 5` | 물리 위반(이동/플링 등)을 즉시 되돌림 + 점수 누적 + Discord/Output 로그. **내보내지 않음** |
| **Tier 2 · Kick** | `Score >= KickThreshold (5)` | `player:Kick()` + 로그. **밴하지 않음** |
| **Tier 3 · Ban** | `Score >= BanThreshold (10)` 또는 `KicksBeforeBan`회 킥 후 다시 위반(3점 이상) | `Players:BanAsync()` + **즉시** Discord 로그 |

> **"확실하지 않으면 킥"** — 신뢰도가 낮은 단일 신호(속도 스파이크, 순간 렉 등)만으로는 절대 밴하지 않습니다.
> 밴은 `BanThreshold`에 도달하거나, 같은 서버 세션에서 이미 여러 번 킥당한 반복 위반자에게만 적용됩니다.
> `Config.ActionMode = "Kick"` 또는 `"Log"`로 두면 밴 없이 관찰만 할 수 있습니다.

점수는 `ViolationDecayPerSec`(기본 0.5/초)로 계속 감소하므로, 한 번의 실수는 몇 초 안에 사라집니다.

기본 가중치:

| 검사 | 가중치 | 검사 | 가중치 |
| --- | --- | --- | --- |
| Speed | 2 | Humanoid 삭제 | 8 |
| Teleport | 4 | Health/MaxHealth 변조 | 6 |
| Fly / AirJump | 3 | Hitbox 크기·파트 변조 | 5~6 |
| Noclip | 4 | Remote NaN/inf | 3 |
| Fling | 2 | Remote 레이트리밋 | 2 |
| Reach | 2 | 쿨다운 | 1 |

---

## 2. 파일 구조

```
default.project.json                        Rojo 프로젝트
src/ServerScriptService/Sentinel/
  init.server.luau                          메인 Script (점수·에스컬레이션·Ban·API)
  Config.luau                               모든 설정값
  DiscordLogger.luau                        웹훅 배치 전송
  Modules/
    Movement.luau                           Speed/Teleport/Fly/Noclip/Fling
    Character.luau                          Godmode/Hitbox/Humanoid
    RemoteGuard.luau                        레이트리밋 + 인자 검증
    Combat.luau                             Reach + 쿨다운
```

전부 `ServerScriptService` 아래에만 존재합니다. `ReplicatedStorage`나 `StarterPlayer`에 두는 파일은 없습니다.

---

## 3. 설치

### A. Rojo (권장)

```bash
rojo serve
```

1. Studio에서 **Rojo** 플러그인 → **Connect**
2. `ServerScriptService/Sentinel` 이 자동 생성됩니다 (`Script` + 자식 `ModuleScript`들)

### B. 수동 설치

1. `ServerScriptService` 아래에 **Script**를 만들고 이름을 `Sentinel`로 변경
2. `src/ServerScriptService/Sentinel/init.server.luau` 내용을 붙여넣기
3. 같은 Script의 자식으로:
   - `ModuleScript` **Config** ← `Config.luau`
   - `ModuleScript` **DiscordLogger** ← `DiscordLogger.luau`
   - `Folder` **Modules** 안에 `ModuleScript` **Movement / Character / RemoteGuard / Combat**

### HTTP 활성화

Studio → **Game Settings → Security → Allow HTTP Requests** 를 켜야 웹훅이 전송됩니다.

---

## 4. 주요 설정 (`Config.luau`)

| 항목 | 기본값 | 설명 |
| --- | --- | --- |
| `WebhookUrl` | `""` | Discord 웹훅 또는 Cloudflare Workers 프록시 URL. 비우면 로깅 비활성 |
| `WebhookSecret` | `""` | 설정 시 `X-Sentinel-Secret` 헤더로 전송 → Workers에서 인증 |
| `WebhookBatchInterval` | `4` | 일반 로그 배치 주기(초). Kick/Ban은 즉시 전송 |
| `ActionMode` | `"Ban"` | `"Ban"` / `"Kick"` / `"Log"` |
| `KickThreshold` | `5` | Tier 2 킥 기준 점수 |
| `BanThreshold` | `10` | Tier 3 밴 기준 점수 |
| `KicksBeforeBan` | `2` | 같은 서버 세션에서 N회 킥 후 다시 위반(3점 이상)하면 밴 (0 = 사용 안 함) |
| `BanDurationDays` | `-1` | -1 = 영구 |
| `ApplyToStudio` | `false` | **false면 Studio에서 절대 밴하지 않음** (개발자 보호) |
| `ViolationDecayPerSec` | `0.5` | 초당 점수 감소 |
| `ReportCooldown` | `1.5` | 같은 검사 재보고 최소 간격(초) — 로그 폭주·순간 과점수 방지 |
| `LogToOutput` | `true` | Studio Output / F9 콘솔에 `[Sentinel]` 로그 출력 |
| `LogStartup` | `true` | 시작 시 1회 요약 로그 |

세부 임계값은 `Config.Movement`, `Config.Character`, `Config.RemoteGuard`, `Config.Combat` 아래에 있습니다.

---

## 5. Discord 웹훅

Roblox에서 `discord.com` 직접 호출이 차단되는 환경이 많으므로 **Cloudflare Workers 프록시**를 권장합니다.

### Worker 예시

```js
export default {
  async fetch(request, env) {
    if (request.method !== "POST") {
      return new Response("Method Not Allowed", { status: 405 });
    }
    // Config.WebhookSecret 과 같은 값
    if (request.headers.get("X-Sentinel-Secret") !== env.SENTINEL_SECRET) {
      return new Response("Unauthorized", { status: 401 });
    }
    const body = await request.text();
    if (body.length > 60000) {
      return new Response("Payload Too Large", { status: 413 });
    }
    const response = await fetch(env.DISCORD_WEBHOOK, {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body,
    });
    return new Response(await response.text(), { status: response.status });
  },
};
```

```bash
wrangler secret put SENTINEL_SECRET   # 임의의 긴 문자열
wrangler secret put DISCORD_WEBHOOK   # https://discord.com/api/webhooks/...
wrangler deploy
```

### Config

```lua
Config.WebhookUrl = "https://sentinel-webhook.<계정>.workers.dev"
Config.WebhookSecret = "<SENTINEL_SECRET 과 동일한 값>"
```

`WebhookSecret`이 비어 있으면 헤더를 보내지 않으므로, Worker를 공개 URL로 두지 마세요.

---

## 6. API

`init.server.luau`가 `_G.Sentinel`로 API를 노출합니다. 다른 서버 Script에서 바로 사용할 수 있습니다.

```lua
local Sentinel = _G.Sentinel -- 또는 _G.GetSentinel()

-- 대시/텔레포트 스킬: 잠깐 이동 검사를 면제 (최대 Config.Movement.BypassMaxSeconds)
Sentinel.AllowBypass(player, 1.5)

-- 공격 거리 검증 (true = 정상)
if not Sentinel.ValidateReach(player, targetPart, 12) then
    return
end

-- 쿨다운 검증 (true = 실행 가능)
if not Sentinel.CheckCooldown(player, "Melee", 0.35) then
    return
end

-- 원격 이벤트: 기존 핸들러를 유지한 채 감시만
Sentinel.WrapRemote(remote, 20, function(player, amount)
    return type(amount) == "number"
end)

-- 원격 이벤트: Sentinel이 핸들러를 감싸고 위반 호출을 차단 (권장)
Sentinel.BindRemote(remote, 20, nil, function(player, amount)
    -- amount 는 이미 NaN/inf/타입 검증을 통과한 값
end)

-- 커스텀 검사에서 직접 위반 추가
Sentinel.AddViolation(player, "CustomCheck", "설명", 3)

-- 현재 점수 / 수동 롤백 / 로그 즉시 전송
local score = Sentinel.GetScore(player)
Sentinel.Rollback(player)
Sentinel.FlushLogs()
```

> `WrapRemote`는 **감시·기록 전용**입니다. 이미 연결된 게임 핸들러의 실행을 막을 수는 없으므로,
> 호출 자체를 차단해야 하는 원격은 `BindRemote`를 사용하세요.

---

## 7. 보안 설계

- **서버 전용**: 모든 안티치트 모듈은 `ServerScriptService` 아래에만 있습니다. 클라이언트는 이 코드를 복제받지 않으며 `require` 할 수 없습니다.
- **서버 권위 판정**: 위치·속도·크기·Health·원격 호출은 전부 서버가 관찰한 값으로 판정합니다. 클라이언트가 보낸 값을 신뢰하지 않습니다.
- **입력 검증**: `RemoteGuard`가 `NaN`/`inf`, 비정상 타입, 과도한 테이블 깊이/키 수, 과도한 문자열 길이를 거부합니다.
- **웹훅 인증**: `WebhookSecret` → `X-Sentinel-Secret` 헤더. Worker가 불일치 요청을 401로 거절합니다.
- **로그 위조 방지**: 로그는 서버에서만 생성되고, 웹훅 URL·시크릿은 서버 스크립트 안에만 존재합니다.
- **BanAsync**는 서버에서만 호출되며, `ApplyToStudio = false`로 Studio 테스트 중 개발자가 밴되는 것을 막습니다.

---

## 8. Studio 안전장치

`Config.ApplyToStudio = false`(기본값)이면:

- 실제 게임 서버에서는 `Players:BanAsync()`로 밴
- **Studio에서는 밴 대신 킥** — 개발자 계정이 잠기는 사고를 방지

밴 동작까지 Studio에서 확인해야 할 때만 `true`로 바꾸고, 테스트 후 반드시 되돌리세요.

---

## 9. 오탐 튜닝

| 상황 | 조정 |
| --- | --- |
| 대시·블링크 스킬 | 스킬 시작 시 `Sentinel.AllowBypass(player, 1)` |
| 컨베이어·이동 발판 | `Movement.Speed.FlatMargin` ↑ |
| 매우 빠른 탈것 | `Movement.Teleport.MaxStepDistance` ↑, `Seated`는 자동 예외 |
| 긴 낙하 맵, 낙하산 | `Movement.Fly.GroundRayLength` ↑, `HoverTime` ↑ |
| 체력 업그레이드 시스템 | `Character.MaxHealthChange.Enabled = false` |
| 무기별 사거리 | `Sentinel.ValidateReach(player, target, 무기사거리)` 로 개별 지정 |

---

## 10. 성능

- 플레이어당 Heartbeat 상수 시간 검사 + 0.5초 주기 폴링
- Discord 로그는 4초 배치, Kick/Ban만 즉시 전송 (요청 폭주 방지)
- 코드량을 늘리는 것보다 임계값 튜닝이 탐지율에 더 크게 기여합니다. 서버 부하를 고려해 필요한 검사만 켜세요.

---

## 11. 한계

- 서버가 볼 수 없는 순수 클라이언트 치트(ESP, 에임봇 오버레이 등)는 이 프로젝트의 대상이 아닙니다.
- 즉사기·데미지 핵은 게임 로직에서 `ValidateReach` + `CheckCooldown` + 서버 데미지 계산을 함께 써야 막힙니다.
- `Players:BanAsync`는 체험(place) 소유 계정과 적절한 API 권한이 필요합니다.

---

MIT License
