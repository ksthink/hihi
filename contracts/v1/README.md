# 데이터 계약 v1

웹·iOS·관리자가 **함께 읽고 쓰는 데이터의 모양**이다. 한쪽이 모양을 바꾸면 다른 쪽이 조용히 깨진다.
v1 은 2026-12-30 시점에 **실제로 쓰이고 있는 모양을 그대로** 고정한 것이다 — 이상적인 설계가 아니라 현실의 기록이다.

- 기계가 읽는 정의: [`schemas/`](schemas/) (JSON Schema 2020-12 부분집합)
- 실제 예시: [`golden/`](golden/) — 2026-12-30 R2·Supabase 배포본 사본. 트랙만 합성(공개 저장소라 실제 위치 기록을 넣지 않는다)
- 검사: `python3 scripts/contract_check.py` — push 마다 CI 가 돈다(`scripts/ci_check.py` 6번)

## 1. 계약 목록

| 계약 | 스키마 | 만드는 쪽 | 읽는 쪽 |
|---|---|---|---|
| 팩 `routes.geojson` | `routes` | `draft_store.to_pack()` | 웹 `app.js` · iOS `Course.swift` |
| 팩 `spots.geojson` | `spots` | `draft_store.to_pack()` | 웹 `app.js` · iOS `gen-style.mjs` 지도 표현식 |
| 팩 `contours.geojson` | `contours` | `make_contours_copernicus.py` | 웹 `app.js` · iOS `gen-style.mjs` |
| 팩 `base.pmtiles` | — (바이너리) | `publish_pack.py` (`kr-base.pmtiles` 를 산 bbox 로 extract, maxzoom 14) | 웹·iOS MapLibre |
| config `spot-display.json` · `poi-display.json` | `display` | `admin_server._norm_display_cfg()` | 웹(실행 시 fetch) · iOS(`gen-style.mjs` 가 **빌드 때** 굽기) |
| config `curations.json` | `curations` | `admin_server._norm_curations()` | 웹 `app.js` · iOS `Curation.swift` |
| Supabase `mountains` (카탈로그) | `catalog` | `publish_pack.publish()` upsert | 웹 `loadCatalog` · iOS `Mountain.swift`·`CatalogStore.swift` |
| Supabase `climb_records.track` | `track` | 웹 `saveClimb` · iOS `AuthStore.swift` | 앱·웹 기록 탭 · 관리자 등반 기록 탭 |
| Supabase 테이블·컬럼 전체 | `golden/supabase-columns.json` | `supabase/schema.sql` | 웹·iOS·관리자 |

위치: 팩은 R2 `packs/<산코드>/`, config 는 R2 `config/`, 둘 다 `Cache-Control: no-cache`(`r2_lib.py`).
산 식별자는 어디서나 **산림청 산코드 9자리**(수동 등록은 `9xxxxxxxx`).

## 2. 지키는 것 — CI 가 막는 변화

1. **생산자가 계약에 없는 필드를 내면 실패한다.** 팩·config 의 객체는 `additionalProperties: false` 다.
   새 필드가 필요하면 스키마를 먼저 고친다(= 계약 변경, §3).
2. **필수 필드가 빠지거나 타입·값 범위가 바뀌면 실패한다.** 예: `difficulty` 는 `초급|중급|고급` 만.
3. **iOS 가 계약에 없는 필드를 디코딩하면 실패한다.** `Course`·`Mountain`·`Curation`·`CurationItem`·
   `ClimbInsert`·`TrackJSON`·`DiagJSON`·`ElevStat` 의 필드와 `CatalogStore` 의 select 목록을 읽어 대조한다.
   웹 `saveClimb` 이 넣는 컬럼도 본다.
4. **`supabase/schema.sql` 의 테이블·컬럼(순서 포함)이 바뀌면 실패한다.**
5. **저장소의 지금 초안으로 만든 팩**(`to_pack`)과 **저장소의 config** 가 스키마를 지켜야 한다 —
   관리자에서 만든 데이터가 곧 앱 화면이기 때문이다.

CI 가 **못 보는 것**: `base.pmtiles` 내용, 웹이 팩 속성을 읽는 방식(지도 표현식 `["get", …]`),
실제 DB 에만 있고 `schema.sql` 에 없는 컬럼(공개 키로는 확인 불가), R2 의 배포본(CI 는 저장소만 본다).

## 3. 계약을 바꾸는 법

**밖에 이미 v1 데이터가 있다.** 바꾸기 전에 이것부터 떠올린다:
- 사용자 기기에 저장된 오프라인 팩 — 받은 시점에 멈춰 있다. `pack_version` 이 오를 때까지 옛 모양 그대로.
- Supabase `climb_records` 의 기존 트랙 — 2026-07 이전 기록은 점이 3원소다(아래 §4).
- 이미 설치된 앱 빌드 — TestFlight 를 갱신하지 않은 기기는 옛 디코더로 새 데이터를 읽는다.

그래서:
- **옵셔널 필드 추가**는 비파괴다. 스키마에 넣고, 소비 측은 "키 없음"을 허용하게 만든다.
- **필드 삭제·이름 변경·타입 변경·필수화**는 파괴적이다. `contracts/v2/` 를 새로 만들고,
  v1 을 계속 읽는 기간 또는 마이그레이션을 함께 설계한다. v1 디렉터리는 고치지 않는다.
- 어느 쪽이든 **웹·iOS 양쪽 반영이 전제**다(CLAUDE.md 필수 규칙). iOS 는 맥북에서만 고칠 수 있다.

## 4. 소비 측 호환 규칙 (v1 에서 이미 지키고 있는 것)

- 트랙 점은 **길이로 구분**한다 — 4원소 `[경도, 위도, 고도|null, unix초]`(현행), 3원소 `[경도, 위도, unix초]`(구형).
- `track.points` 가 비어 있을 수 있다(iOS 는 GPS 를 거의 못 받아도 진단 `meta` 가 있으면 저장). **길이 ≥ 2 를 확인**한다.
- `track` 컬럼 자체가 null 일 수 있다(웹은 2점 미만이면 null).
- `track.meta` 는 버전(`v` 1~4)마다 키가 늘었다 — **키 없음을 허용**한다. `bat_*` 는 기기 전체 소모, `-1` = 미측정.
- `pack_size_kb` 0 = 발행 전. 소비 측은 용량 줄을 뺀다.
- 표시설정 `zoom` 은 소수일 수 있다(13.5). `null` = 끔. 스팟별 `disp_zoom` 99 = 끔.
- 기호 문자열은 **BMP(U+FFFF 이하)** 만 — 번들 글리프가 거기까지다.

## 5. 알려진 어긋남 (2026-12-30 고정 시점)

계약을 고정하면서 확인한, **계약 자체는 지키지만 어긋나 있는 것들**이다. 고치는 일은 이 문서의 범위 밖이다.

1. **iOS `Course` 가 `peak`·`surface` 를 디코딩한다.** v1 생산자는 내지 않는다(옛 팩 형식의 흔적, 옵셔널이라 무해).
   검사기의 `CONSUMER_ONLY` 에 예외로 적어 두었다 — v2 에서 정리.
2. **카탈로그 `region` 이 정식 주소인 산이 둘** — 가리왕산 `강원도 정선군 정선읍 회동리`, 덕숭산
   `충청남도 예산군 덕산면 대치리`(`golden/catalog.json`). 대기질 API 는 이 값으로 권역을 고르므로
   **두 산은 미세먼지 예보 등급이 비어 나온다**(2026-12-30 실제 응답 확인). 저장소의 초안은 `강원 정선`·`충남 예산`
   으로 이미 고쳐져 있어, **재발행하면 카탈로그가 초안 값으로 덮인다**(`publish()` 가 draft 의 region 을 upsert).
3. **R2 의 `config/curations.json` ≠ 저장소 `admin_data/curations.json`.** R2 에는 "가을산은 억새꽃" 묶음 1개가
   있고, 저장소는 2026-09-05 이후 비어 있다. EC2 에서 편집 후 커밋하지 않은 것으로 보인다(맥북에서 확인 불가).
   기준 파일에는 R2 쪽을 넣었다 — 항목 종류 셋(course·spot·free)을 다 보여주는 유일한 실제 예시라서.
4. **카탈로그에 있는 민둥산(`900000001`, 2026-09-17 발행)의 초안이 저장소에 없다.** 같은 이유로 보인다.
   그래서 CI 의 "생산 쪽" 검사는 이 산을 보지 못한다.

## 6. 기준 파일 다시 뜨기

기준 파일은 **v1 의 예시**다. 데이터가 바뀌었다고 갱신하지 않는다 — 스키마가 바뀔 때(= v2)만 새로 뜬다.
뜬 방법(재현용):

```bash
# 팩 (공개 R2)
curl -o golden/packs/113050202/routes.geojson https://hihi.metaphr.dev/packs/113050202/routes.geojson
# config
curl -o golden/config/curations.json https://hihi.metaphr.dev/config/curations.json
# 카탈로그 (앱에 들어 있는 공개 키 — iOS Config.swift)
curl "https://durnojryhhsajnlwvdzt.supabase.co/rest/v1/mountains?select=*&published=eq.true&order=sort_order" -H "apikey: <공개 키>"
```

2026-12-30 확인: 세 산의 R2 `routes`·`spots` 는 저장소 초안의 `to_pack()` 결과와 **완전히 같았다**.
