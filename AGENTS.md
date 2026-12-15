# AGENTS.md — 내 버스는 언제 올까? (where-is-my-bus)

소규모 BIS 버스정보시스템. 시골·도서 지역 노선버스의 위치를 **정류장 단위**로 알려 준다.

## 구조

| 경로 | 내용 |
|---|---|
| `/`(루트) | 관리자, 승객용 웹 애플리케이션 (Rails 8.1, Ruby 4.0.10 — `.tool-versions`/`.ruby-version` 고정) |
| `driver_app/` | 버스 운전자용 Flutter 앱. Rails와 별도로 빌드·배포되며 `integrations/traccar/*` API 계약으로 강결합 |
| `docs/` | 설계, 정책 문서 (아래 "문서 지도") |

기술 스택: SQLite(prod도 파일 DB), Hotwire + importmap, Tailwind CSS 4, Solid Queue/Cache/Cable, Kamal, Propshaft, 인증은 Rails 8 내장(Devise 없음). 스타일은 `rubocop-rails-omakase`(커스텀 규칙 없음).

## 핵심 아키텍처 (한 줄 요약)

운전자는 앱으로 위치를 **Traccar**로 보내고, Traccar가 정류장 **Geofence 진입/이탈 이벤트**를 Rails(`POST /integrations/traccar/events`)로 포워딩하면 Rails가 `stop_visits`에 방문을 기록한다. **Rails는 GPS 좌표를 저장하지 않는다.** 승객 화면의 "약 N분 후 도착"은 좌표가 아니라 방문 기록(`stop_visits`)의 구간 소요 시간 중앙값으로 계산한다(`SegmentTimes`, `docs/design-realtime-eta.md`).

```
Route ─< RouteStop >─ Stop          (정류장은 독립 객체, 여러 노선이 공유)
Route ─< Bus                        (buses.route_id: 차량 1대에 노선 1개 배정)
Bus ─< Trip ─< StopVisit >─ Stop    (Trip.ended_at nil = 진행 중, 버스당 1개)
User ─< Session                     (role: member / operator)
Region ─< Stop                      (정류장은 지역에 속함. Region은 자기참조 트리: 시도/시군구(일반구 포함)/읍면동/리)
노선의 지역은 저장하지 않고 정류장에서 파생한다 (Route → Region 관계 없음)
```

레이어: `controllers/admin/`(운영자 CRUD) · `controllers/integrations/`(앱·Traccar 머신 간 API) · `services/`(Traccar 동기화 `Traccar*`, `*Registration`, 운행·방문 `Trip*`/`StopVisitRecorder`/`RouteBusStatuses`) · `presenters/arrival_presenter.rb`(승객 화면). 승객 화면은 5초 폴링(`arrival_polling_controller.js`).

## 문서 구성

| 구분 | 문서 |
|---|---|
| Traccar 자원 대응, 이벤트 흐름, 설정, 실측 동작, 보안 | `docs/traccar-integration.md` |
| 설계 결정과 근거, 이벤트 페이로드(6절) | `docs/design-event-driven-rewrite.md` |
| 데이터 모델 변경 목적 / ERD | `docs/data-model-rewrite.md`, `docs/erd.md` |
| 로컬 데모 실행(compose, bin/dev), 운전자 앱 로컬 시험 | `docs/local-demo.md` |
| 운영 배포(Kamal), 백업, 마이그레이션 | `docs/deployment.md` |
| 서버 스펙(EC2 구성, 가격, 메모리 실측), Ubuntu 서버 설치 | `docs/server-spec.md`, `docs/server-setup-ubuntu.md` |
| Traccar를 같은 서버에 Kamal accessory로 올리기, 위치 수신·관리 화면 HTTPS 이름 구성 | `docs/traccar-accessory.md` |
| H3 공간 인덱스 기반 판정 제안(검토용, 미결정) | `docs/proposal-h3-spatial-index.md` |
| 제품 요구사항, 정책 초안, 남은 과제 | `docs/product_requirements.md`, `docs/policy-draft.md`, `docs/future-improvements.md` |
| 정책을 기록하는 영속 문서(주제별 한 파일). 지금은 지역(Region) 정책·설계 결정 | `docs/policies/` (`region.md`) |
| 지역 CSV 준비 스크립트 | `script/regions/README.md` |
| 운전자 앱 | `driver_app/README.md`, `driver_app/mvp-spec.md`, `driver_app/ISSUE.md` |

Traccar 연동·`driver_app` 코드를 고칠 때는 프로젝트 스킬 `traccar-sync`, `driver-app`(`.claude/skills/`)을 먼저 쓴다. 두 스킬은 재작성 이후 구조 기준이다.

## 문서 규칙

코드를 바꿀 때 문서도 같이 고친다. 문서마다 무엇을 적고 언제 고치는지는 아래와 같다.

| 문서 | 무엇을 적는가 | 언제 고치는가 |
|---|---|---|
| 정책 문서(`docs/policies/`) | 정책, 설계 결정과 그 이유. 기준이 되는 문서 | 정책이 바뀔 때. 설계 문서를 합칠 때 |
| 설계 문서(`docs/plans/`) | 구현 전 설계. 임시 문서 | 구현을 마치면 정책 문서에 합치고 **삭제** |
| 연동·계약 문서(`docs/traccar-integration.md`, `driver_app/ISSUE.md`) | 외부와의 계약, 이벤트 흐름 | 구조나 API 계약이 바뀔 때 |
| `README.md`, 스킬(`traccar-sync`, `driver-app`) | 사용법, 작업 지침 | 해당 내용이 바뀔 때 |
| 이 파일 | 구조, 명령, 관례, 함정 | 구조가 바뀌거나 새 함정이 생길 때 |

이 파일은 매 세션 읽으므로 길수록 비용이 들고, 다른 문서와 내용이 겹치면 한쪽이 낡아 서로 어긋난다. 새 내용을 넣기 전에 다른 문서에 이미 있는지 먼저 본다. 있으면 표·절차·수치·근거는 그 문서에 두고, 이 파일에는 한 줄 요약과 문서 경로만 적는다.

## 인증·권한

- `Authentication` concern이 **전역** `require_authentication` — 공개 컨트롤러는 `allow_unauthenticated_access`로 명시적 해제(`StopsController`, `ArrivalsController`, `PagesController` 등).
- `Admin::BaseController`가 operator를 강제 — admin 컨트롤러는 `Admin::` 네임스페이스와 이 상속을 유지한다.
- `integrations/*`는 `ActionController::API`(세션 없음). 이벤트 수신은 `X-Ingest-Token`(timing-safe), 앱 API는 `deviceId`(= `buses.traccar_unique_id`)로 버스를 식별한다.
- 레이아웃 3종: `admin` / `service`(승객) / `application`(기타).

## 개발·테스트 명령

```bash
bin/setup                           # 초기 세팅
bin/dev                             # Rails + Tailwind watch + 로컬 Traccar 컨테이너(Procfile.dev, TRACCAR=0이면 제외)
bin/traccar [up|down|status|logs|reset]  # 호스트 개발용 Traccar. reset 뒤 bin/rails traccar:sync로 다시 등록
bin/pull-server-data                # 실서버 백업 스냅샷을 tmp/production-<시각>으로 내려받는다(--fresh는 서버에서 새 백업 생성). 대체 절차·주의점: docs/deployment.md
bin/rails traccar:create_admin      # Traccar 웹 화면 관리자 계정 생성(서비스 토큰, 운영은 bin/kamal app exec로. docs/deployment.md)
docker compose up -d --build        # Rails + 로컬 Traccar 데모 (docs/local-demo.md)
bin/rails "demo:drive[1번]"         # 시뮬레이터로 버스 한 대 운행 (compose 안이면 docker compose exec rails ...)
bin/rails db:prepare                # 스키마 준비 (운영에는 시드 데이터가 없다)
bin/rails test                      # Minitest (fixtures :all, WebMock). 단일 파일: bin/rails test test/services/xxx_test.rb
bin/ci                              # rubocop + gem/importmap audit + brakeman (CI와 같은 구성, 테스트 제외)
```

- 테스트 헬퍼 `sign_in_as(user)`는 실제 `POST /session`을 거친다. Traccar API는 WebMock으로 stub한다.
- ⚠️ **CI(GitHub Actions)에는 테스트 잡이 없다** — brakeman / bundler-audit / importmap audit / rubocop만 돈다. 테스트는 로컬에서 직접 돌려야 검증된다. `driver_app`은 CI가 아예 무시하므로(`paths-ignore`) 로컬에서 `flutter test`·`flutter analyze`가 필수다.
- ⚠️ bundler-audit 결과는 **advisory DB가 오래되면 CI와 달라진다** — 로컬에서 `bundle exec bundle-audit update` 후 확인한다.
- Traccar 접속 설정은 **환경변수 → credentials 순서**(`TRACCAR_API_BASE_URL`/`TOKEN`, `TRACCAR_INGEST_TOKEN`, `TRACCAR_SERVER_URL`). 로컬 기본값은 `compose.yaml`의 `environment`에 있다. 표는 `docs/traccar-integration.md`.

## 배포

Rails와 Traccar를 한 서버에 Kamal(`config/deploy.yml`)로 배포한다. Traccar는 accessory(`docs/traccar-accessory.md`)이고 설정은 환경변수, 토큰은 배포 PC의 환경변수나 `.env.deploy`(`.kamal/secrets`가 읽는다)다. 이미지는 **GHCR**(`ghcr.io/code-for-korea/where-is-my-bus`)에 처음엔 비공개로 올리고 점검 뒤 공개로 바꿀 예정이라, 비밀값·개발 자료가 들어가지 않도록 `.dockerignore`를 관리한다. 서버는 SSH 별칭 `web01.where-is-my-bus`(배포 PC의 `~/.ssh/config`에 IP·사용자를 둔다, `docs/deployment.md` "SSH 별칭")다. `RAILS_MASTER_KEY`는 `.kamal/secrets`가 `config/credentials/production.key`에서 주입하고(키는 git·이미지에 없음), 운영 설정은 `production.yml.enc`에 둔다. SQLite는 컨테이너 밖 호스트 디렉터리에 두고 `bin/backup-storage`로 백업하고(cron 매일 03:10), Traccar H2는 `bin/backup-traccar`로 정지→복사→재시작 백업한다(cron 매일 03:25, 2026-11-12 실서버 검증). 둘 다 `/opt/where-is-my-bus/`에 복사해 둔다. **첫 배포의 위치 수신은 임시로 평문 HTTP 5055이고 HTTPS(서브도메인 `traccar.`·`admin.traccar.` + nginx, 관리 화면은 브라우저 인증)는 필수 후속 작업이다**(`docs/deployment.md`, `docs/traccar-accessory.md`). 운영에는 시드 데이터가 없고(데모 데이터는 `bin/rails demo:seed`, 운영에서는 abort), Traccar 설정이 비었거나 개발용이면 부팅이 실패한다(`lib/traccar_production_check.rb`, `docs/deployment.md` "부팅 검사"). Solid Queue는 Puma 안에서 구동(`SOLID_QUEUE_IN_PUMA`). 배포는 `bin/deploy`(`.env.deploy`, gh 로그인, 입력 순으로 레지스트리 이름·토큰을 받아 `bin/kamal`을 실행)로 한다. 절차는 `docs/deployment.md`. 서버 배포·iOS 실기기 시험은 아직 하지 않았다.

## 알려진 함정

1. **GPS 없음, ETA는 방문 기록 기반** — 좌표 저장, 좌표 기반 ETA 계산, `RouteProgress`/`RouteBusSelector`는 재작성(#23)에서 제거됐다. 현재 ETA(#36)는 좌표 없이 `stop_visits`로만 계산하고, 표본이 부족하면 내지 않고 "N개 정류장 남음"으로 폴백한다(`SegmentTimes`, `docs/design-realtime-eta.md`). 새 UI가 위치를 보여야 하면 `StopVisit`·`RouteBusStatuses`·`ArrivalPresenter`를 쓴다. 좋아요·영어 화면도 없다(지역 `Region`은 2026-11 다시 생겼고, 옛 Region/Area 계층과 다르다).
2. **이벤트 수신은 항상 200-ack** — 인증 실패(`401`)만 예외. 알 수 없는 단말·지오펜스·운행 없음 등은 `status: ignored` + `reason`으로 200 응답한다. 4xx를 주면 Traccar 포워딩 재시도가 폭주한다(`StopVisitRecorder`).
3. **Route/Stop/Bus 등록은 Traccar 호출과 한 트랜잭션** — Traccar 실패 시 Rails 변경도 취소(`*Registration`, `TraccarRegistration`). 단 **외부 HTTP는 롤백되지 않아** Traccar에만 남는 orphan이 생길 수 있다. 복구는 admin의 `sync_group`/`sync_geofence`/`sync_device`. 운전자의 운행 시작·종료(`Trip*`)는 Traccar를 부르지 않는다. 상세는 `docs/traccar-integration.md`.
4. **운행 중에는 차량의 노선을 바꿀 수 없다**(`Bus#route_unchanged_during_trip`). 노선·정류장·차량에는 `restrict_with_error` 삭제 제약이 있다(배정된 차량이 있는 노선, 방문 기록이 있는 정류장, 운행 기록이 있는 차량은 지울 수 없다).
5. **PIN은 1회용이고 `buses.pin`은 전역 unique** — register API가 PIN만으로 버스를 특정한다. 성공 시 조건부 UPDATE(`pin_registered_at`)로 원자적 소모, IP별 첫 실패 후 15분 안에 5번 틀리면 남은 시간 동안 등록 제한(`Rails.cache`). 기기 교체는 admin "PIN 재발급"(`Bus#regenerate_pin!`). PIN은 자동 발급 6자리(검증은 4~6자리 허용), `traccar_unique_id`는 hex 12자.
6. **`deviceId`가 사실상 비밀번호** — 운행 시작·종료 API는 이것만으로 인증한다. 첫 배포는 이 값이 평문 5055로 오가므로 HTTPS 전환이 필수다. 기기별 토큰은 후속 과제(`docs/future-improvements.md` 2번).
7. **운전자가 종료를 누르지 않으면 Trip이 계속 열린다** — 자동 종료 기준은 미정(`docs/policy-draft.md`).
8. **첫 가입자가 자동 operator** — `User#assign_operator_if_first_user`가 `User.count.zero?`로 판정하므로 동시 가입 race가 있고 DB 제약이 없다. 가입 폼은 role을 받지 않는다.
9. **이미지 변환 없음** — `image_processing` gem과 `libvips`는 쓰지 않아 제거했고(`config.active_storage.variant_processor = :disabled`), 첨부 파일과 Active Storage 테이블도 없다. 이미지 변환이나 첨부가 필요해지면 gem, Dockerfile의 `libvips`, 이 설정, 테이블을 함께 되돌려야 한다(`docs/deployment.md` "이미지 크기와 레지스트리 무료 한도").
10. **지역(`Region`)** — 정류장은 지역(레벨 ≥ 2)이 필수지만 1단계 배포라 `stops.region_id`는 nullable이고 지역 없는 기존 정류장은 저장된다(NOT NULL은 후속 배포, `docs/deployment.md` "지역(Region) 도입 배포" 5번). 부모 레벨은 자식보다 낮아야 한다(`parent.level < child.level`). 한국 지역은 `bin/rails "regions:import[CSV 경로]"`로 적재하며 새 코드만 추가한다. 데이터 파일은 커밋하지 않고 CSV는 `script/regions/`로 만든다.

## 코딩 관례

- 커밋 메시지: `feat:`, `fix:`, `chore:`, `docs:` 접두어 + 한국어 설명.
- UI 문구·주석은 한국어 기본.
- RuboCop omakase 스타일 준수.
