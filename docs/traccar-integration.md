# Traccar 연동 개요

오픈소스 GPS 서버 [Traccar](https://www.traccar.org/)가 버스 위치를 받아 **정류장 Geofence 진입/이탈 이벤트**를 만들고,
Rails가 그 이벤트를 받아 "버스가 어느 정류장에 있는가"를 기록한다. Rails는 GPS 좌표를 저장하지 않는다.

설계 결정과 근거는 `docs/design-event-driven-rewrite.md`, 실행 방법은 `docs/local-demo.md`.

## 역할 분담

| 구성 요소 | 하는 일 |
|---|---|
| 운전자 앱 (`driver_app`) | PIN으로 기기 등록, 운행 시작·종료(노선은 차량에 배정된 것), `traccar_client_sdk`로 GPS를 Traccar에 전송. 새 서버 API(`register`·`bus`·`trips/start`·`trips/end`)에 맞춰 구현했고 실기기 시험이 남아 있다 (`docs/future-improvements.md` 21번) |
| Traccar | 위치 수신, 기기가 속한 그룹의 Geofence 진입/이탈 판정, 이벤트를 Rails로 포워딩 |
| Rails | 노선·정류장·차량 관리와 Traccar 자원 동기화, 운행 관리, 이벤트 → 방문 기록, 승객 화면 |

## Traccar 자원과 Rails 모델의 대응

| Rails | Traccar | 만드는 곳 |
|---|---|---|
| `Route` | 기기 그룹 (`traccar_group_id`) | `RouteRegistration` |
| `Stop` | Geofence, 30m 정사각형 (`traccar_geofence_id`) | `StopRegistration` |
| `RouteStop` (노선에 정류장 추가) | 그룹 ↔ Geofence 권한 연결 | `RouteStopRegistration` |
| `Bus` | 기기 (`traccar_device_id`, 식별자 `traccar_unique_id`) | `BusRegistration` |
| `Bus`에 노선 배정(`buses.route_id`) | 기기를 그 노선의 그룹으로 이동 (배정을 풀면 그룹에서 뺌) | `BusRegistration` (노선 화면의 배정 포함) |
| `Trip` 시작·종료 | 없음 — Traccar를 부르지 않는다 | `TripStarter`, `TripFinisher` |

모든 등록·삭제는 Rails 변경과 Traccar 호출을 한 트랜잭션으로 묶는다. Traccar가 실패하면 Rails 변경도 취소된다.
운전자의 운행 시작·종료는 Traccar를 부르지 않으므로 Traccar 장애와 무관하게 동작한다.

## 이벤트 흐름

1. 관리자가 차량에 노선을 배정하면 기기가 그 노선 그룹으로 옮겨진다. 앱이 `POST /integrations/traccar/trips/start`로 운행을 시작하면 Rails가 배정된 노선으로 운행을 만든다.
2. 앱이 보낸 위치가 그 그룹에 연결된 Geofence에 들어가거나 나오면 Traccar가 `geofenceEnter`·`geofenceExit` 이벤트를 만든다.
3. Traccar가 `POST /integrations/traccar/events`로 이벤트를 포워딩한다 (`X-Ingest-Token` 인증).
4. `StopVisitRecorder`가 기기 → 버스, Geofence → 정류장을 찾아 진행 중인 운행에 방문 기록을 남기거나 닫는다.
5. 승객 화면은 운행별 최신 방문 기록으로 버스 위치를 계산한다 (`RouteBusStatuses`).

## 운전자 앱의 위치 전송

운전자 앱은 위치를 **Traccar에 직접** 보낸다. Rails는 좌표를 받지 않고 운행 시작·종료만 안다.

1. **PIN 등록**: Rails `register`가 `traccarServerUrl`(= `TRACCAR_SERVER_URL`)과 `deviceId`를 돌려주고, 앱이 휴대폰에 저장한다(`driver_registration.dart`). **저장된 주소를 다시 받아 오는 코드는 없다.** 주소를 바꾸면 등록된 기사 폰마다 PIN을 새로 받아 재등록해야 한다.
2. **운행 시작**: 앱이 Rails `trips/start`를 먼저 부르고, 성공하면 그때 처음 SDK를 `init`·`start`한다. 버튼을 누르기 전에는 GPS가 켜지지 않는다. 종료는 `trips/end`가 성공해야 SDK를 `stop`한다(서버가 기준).
3. **전송**: SDK(`traccar_client_sdk` 1.0.11)가 백그라운드에서 위치를 모아 `serverUrl`로 HTTP 요청을 보낸다. 형식은 OsmAnd 방식 파라미터(기기 ID, 시각, 위치, 배터리 등)다.
4. **판정**: Traccar가 위치로 Geofence 진입·이탈을 판정하고 Rails로 이벤트를 보낸다. 앱은 판정에 관여하지 않는다.

앱의 고정 설정(`lib/tracking_controller.dart`, 근거는 `driver_app/mvp-spec.md`): `accuracy: high`, `distanceMeters: 15`, `intervalSeconds: 10`, `heartbeatIntervalSeconds: 30`, `stopDetection: false`, `buffer`는 SDK 기본값(true). 앱은 `init()` 뒤 `setConfig`로 매번 덮어써서 옛 주소로 보내지 않게 한다.

**오프라인 동작** (SDK 공식 문서, 2026-10-31 확인): 보내지 못한 위치는 로컬 큐(SQLite, 앱·OS를 다시 시작해도 남음)에 쌓이고 5초~5분의 지수 백오프로 재시도해 연결이 돌아오면 **원래 시각 그대로** 보낸다.
- 터널·음영에서 모인 위치가 늦게 도착하면 그 사이 정류장 이벤트가 사라질 수 있다(`future-improvements.md` 18번).
- **서버를 껐다 켜면** 꺼지기 전 마지막 위치보다 새로운 위치가 몰려 오므로 옛 시각의 이벤트가 생길 수 있다. 운전자가 "종료"를 누른 뒤에는 앱이 위치를 보내지 않아 쌓이지 않는다([traccar-accessory.md](traccar-accessory.md) "껐다 켤 때의 위험").

**SDK 소스로 확인한 것** (`traccar-client-sdk` v1.0.11의 `HttpUploader.kt`, 2026-11-01. 플러그인 `traccar_client_sdk`는 이 네이티브 라이브러리를 감싼 얇은 래퍼다):
- 위치 한 건을 Ktor `submitForm(url = config.serverUrl, ...)`로 보낸다. **`serverUrl`을 그대로 URL로 쓰고**, 방식은 **POST, `application/x-www-form-urlencoded` 본문**이다(GET 쿼리가 아니다). 본문 항목은 `id`, `lat`, `lon`, `timestamp`(초), `accuracy`, `altitude`, `speed`(노트), `bearing`, `batt`, `charge`, `alarm`이다. Traccar의 OsmAnd 수신이 이 POST 폼을 받는다.
- **`https://` 주소로 보낼 수 있다.** 별도 앱 코드가 필요 없다. HTTP 엔진은 Android에서 Ktor `Android` 엔진(플랫폼 HTTP 스택), iOS에서 `Darwin` 엔진(URLSession)이고, 인증서·헤더·리다이렉트 설정이 따로 없어 **OS의 신뢰 저장소**를 쓴다. 주소에 경로가 붙어도 URL로 그대로 쓰인다.
- 응답이 **2xx가 아니면 실패**(`response.status.isSuccess()`)로 보고 큐에 남겨 재시도한다. 큐에서 버리는 조건은 보지 못했다.
- **로컬 끝까지 확인**: SDK와 같은 형식의 HTTPS POST 폼이 kamal-proxy(TLS, 자체 서명 인증서) → nginx → Traccar를 거쳐 200을 받고, 지오펜스에 진입한 위치가 `geofenceEnter` 이벤트로 Rails 대용 수신기에 도착했다. 등록되지 않은 기기는 400이다.
- 플랫폼: Android 플러그인 `minSdk = 24`(Android 7.0), iOS 15.0. **Let's Encrypt 인증서는 Android 7.1.1 이상에서만 신뢰된다**(공식 호환성 문서). Android 7.0 폰은 인증서 오류로 위치를 보내지 못한다. iOS는 10 이상이라 문제없다. 앱의 `minSdk`는 `flutter.minSdkVersion`(Flutter 기본값)이라 실제 값은 확인하지 못했다.

**확인하지 못한 것**: SDK가 HTTP(`http://`)로 보냈을 때의 301 리다이렉트를 POST에서 따라가는지(Ktor 기본 리다이렉트는 GET/HEAD만 따라간다고 알고 있으나 확인하지 못했다. 그래서 위치 수신 주소는 처음부터 `https://`로 준다), 실기기에서의 동작. 앱의 `adminUrl` 입력은 스킴이 없으면 `http://`를 붙인다(`driver_app/lib/api_client.dart`). 웹 서버가 HTTPS 전용이면 운전자가 `https://`를 직접 적어야 하고, 기본값을 `https://`로 바꾸는 것은 `driver_app` 후속 작업이다(`future-improvements.md` 29번). SDK `Config`에는 업로드마다 붙는 `headers`가 있으나 앱은 쓰지 않는다(`future-improvements.md` 2번).

## Traccar 설정

로컬 데모는 `docker/traccar/traccar.xml`, **운영은 `config/deploy.yml`의 accessory 환경변수**로 아래 항목을 설정한다. 운영의 환경변수 이름 규칙(camelCase를 `_`로 나눔: `web.serviceAccountToken` → `WEB_SERVICE_ACCOUNT_TOKEN`)과 구성은 [traccar-accessory.md](traccar-accessory.md).

| 키 | 용도 |
|---|---|
| `web.serviceAccountToken` | Rails가 Traccar API를 호출할 때 `Authorization: Bearer` 토큰으로 쓴다. 별도 사용자 계정이 필요 없다 |
| `event.forward.url` / `.type` / `.header` | 이벤트를 Rails로 JSON으로 포워딩하고 `X-Ingest-Token` 헤더를 붙인다 |
| `database.*` | 데모는 기본 H2. 운영에는 권장되지 않는다 |

Rails 쪽 접속 정보는 환경변수가 credentials보다 우선한다.

**운영에서는 아래 네 값이 모두 있어야 부팅한다**(`TRACCAR_API_BASE_URL`, `TRACCAR_API_TOKEN`, `TRACCAR_INGEST_TOKEN`, `TRACCAR_SERVER_URL`). 비었거나 `dev-` 토큰이거나 개발 서버 주소이면 `TraccarProductionCheck`가 부팅을 막는다. 이유와 한계는 `docs/deployment.md`의 "부팅 검사".

| 환경변수 | 의미 |
|---|---|
| `TRACCAR_API_BASE_URL`, `TRACCAR_API_TOKEN` | Traccar API 주소와 서비스 토큰 (토큰이 없으면 `TRACCAR_API_EMAIL`/`PASSWORD` 기본 인증) |
| `TRACCAR_INGEST_TOKEN` | 이벤트 수신 토큰. `traccar.xml`의 `event.forward.header`와 같아야 한다 |
| `TRACCAR_SERVER_URL` | 운전자 앱에 내려주는 위치 전송 주소 (Traccar의 5055 포트) |

## 알아둘 동작 (실측)

- 같은 쌍을 `POST /api/permissions`로 다시 연결해도 오류가 아니다. `DELETE /api/permissions`는 JSON 본문으로 해제한다.
- 서비스 토큰 계정은 목록 API(`GET /api/devices` 등)가 비어 있다. ID로 직접 조회하는 호출만 동작한다.
- 이벤트 페이로드의 필드 구성은 `docs/design-event-driven-rewrite.md` 6절.

### 늦게 도착한 위치의 지오펜스 이벤트

2026-12-06에 호스트 Rails와 `bin/traccar up`으로 기동한 Traccar 6.14.4에서 확인했다. [이 버전의 위치 버퍼 기본값](https://github.com/traccar/traccar/blob/v6.14.4/src/main/java/org/traccar/config/Keys.java#L348-L355)은 `server.buffering.threshold` 3,000ms이며, 로컬 설정에서 값을 바꾸지 않았다.

먼저 Rails와 시드를 실행할 셸에 `TRACCAR_API_BASE_URL=http://127.0.0.1:8082`, `TRACCAR_API_TOKEN=dev-traccar-api-token`, `TRACCAR_INGEST_TOKEN=dev-traccar-token`을 설정했다. 호스트에서 `bin/rails server -b 0.0.0.0 -p 34142`와 `RAILS_PORT=34142 bin/traccar up`을 실행했다. `bin/rails demo:seed`로 만든 1번 차량은 고성터미널이 포함된 노선에 배정되어 있었다. 세 경우를 시작하기 전에 한 번 영역 밖 위치를 보내, 차량이 정류장 밖에서 출발하는 상태를 만들었다. 각 경우에 같은 차량의 `deviceId`를 JSON 본문에 넣어 `POST /integrations/traccar/trips/start`로 새 운행을 시작했다. 5초를 기다리고 첫 전송 직전의 Unix 초에서 2초를 뺀 값으로 `t₀`를 정했다. 이때 `t₀`는 운행 시작 뒤의 시각이다.

OsmAnd 포트(`5055`)에 기기 ID(`id`), 위·경도(`lat`, `lon`), 위치 시각(`timestamp`)을 폼으로 POST했다. 고성터미널 영역 밖(`t₀`), 안(`t₁ = t₀ + 1초`), 밖(`t₂ = t₀ + 2초`)의 전송 순서를 비교했다. 모든 위치 요청은 HTTP 200을 받았다. 각 경우의 측정을 마친 뒤 같은 `deviceId`로 `POST /integrations/traccar/trips/end`를 호출해 운행을 닫았다.

아래 표는 같은 실험에서 각 조건을 한 차례씩 측정한 결과다.

| 위치가 도착한 순서 | Traccar 이벤트 보고서 | Rails로 온 이벤트 | Rails 방문 기록 |
|---|---|---:|---:|
| `t₀ → t₁ → t₂` (약 1초 간격) | 진입 1건, 이탈 1건 | 2건 | 진입·이탈이 모두 기록된 방문 1건 |
| `t₀ → t₂ → t₁` (약 1초 간격) | 진입 1건, 이탈 1건 | 2건 | 진입·이탈이 모두 기록된 방문 1건 |
| `t₀ → t₂`, 7초 뒤 `t₁` | 0건 | 0건 | 0건 |

`t₂`보다 약 1초 늦게 도착한 `t₁`은 `t₂`보다 먼저 처리됐다. 실험의 두 지연(약 1초와 7초)은 3,000ms 기본값의 양쪽에 있지만, 어느 시점까지 순서를 바로잡을 수 있는지는 측정하지 않았다. `t₂`가 처리된 뒤 도착한 `t₁`은 Traccar 위치 로그(`tmp/docker/volumes/traccar/logs/tracker-server.log`)에 남았지만, 이벤트 보고서와 Rails 로그에는 진입·이탈이 없었다. 마지막 위치 전송 후 5초 이상 기다려 Rails의 `stop_visits`와 해당 기기·정류장 영역 조회 권한이 있는 로컬 계정의 이벤트 보고서(`GET /api/reports/events`)를 확인했다. 실기기의 오프라인 큐나 서버 재시작은 이 실험의 범위에 포함하지 않았다.

## 보안

- 이벤트 수신 엔드포인트는 공유 토큰 헤더를 필수로 요구한다 (운영에서는 Traccar 호스트 IP 제한과 속도 제한을 함께 둔다).
- `traccar_unique_id`는 추측할 수 없는 값이어야 한다. OsmAnd는 이 식별자만 알면 위치를 주입할 수 있다.
- 운행 시작·종료 API가 이 식별자만으로 인증하는 점은 후속 과제다 (`docs/future-improvements.md` 2번).
- Traccar 서비스 토큰과 수신 토큰은 운영에서 Rails credentials나 환경변수로 관리하고 커밋하지 않는다.
