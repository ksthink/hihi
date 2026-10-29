import SwiftUI
import UIKit   // 지도 컨트롤 커스텀 아이콘(UIImage template)

// 탐험 탭 — 지도 + 검색 + 바텀시트(산 소개). 웹 index.html #app(탐험) 구성 재현.
// 코스 목록·스파크라인·날씨·국가지점번호는 후속 슬라이스(M1-S3/M2-S2)에서 카드에 채운다.
struct ExploreView: View {
    @ObservedObject var catalog: CatalogStore
    @ObservedObject var climb: ClimbStore        // 선택 코스를 등반 탭과 공유
    @ObservedObject var auth: AuthStore          // 등반 종료 시 기록 저장
    var onExitRoute: () -> Void = {}             // 루트 보기 닫기 → 기록 탭 복귀(ContentView 배선)
    @Environment(\.colorScheme) private var scheme
    @AppStorage("hiheight-theme") private var themePref = "system"
    // 기저 모드: 지형 전용(기본) ⇄ OSM 전체 basemap. 웹 baseMode 와 동일 개념.
    // 스타일 파일명으로 반영 → 토글 시 basemap-{theme}[-osm].json 리소스를 교체 로드.
    @AppStorage("hiheight-basemode") private var baseMode = "terrain"

    @State private var locateTick = 0
    @State private var headingOn = false                             // 나침반(헤딩) 추적 중 — 위치 버튼 강조
    @State private var courseFitTick = 0              // 코스 탭 → 지도 fitBounds
    // 스팟 큐레이션 카드 진입 — 그 좌표로 지도 이동(줌 최소 14.6). tick 증가로 1회 실행.
    @State private var spotFitTick = 0
    @State private var spotTarget: [Double]?
    @State private var metersPerPoint: Double = 0     // 커스텀 스케일바 축척
    @Binding var searching: Bool                     // 검색 모드 — ContentView 가 하단 네비바 숨김에 사용
    @State private var query = ""
    @FocusState private var searchFocused: Bool     // 펼침 시 입력창 자동 포커스
    private var hasQuery: Bool { !query.trimmingCharacters(in: .whitespaces).isEmpty }
    @State private var attrExpanded = false          // 저작권 ⓘ — 탭 시 옆으로 펼침(팝업 대체)
    @State private var detent: SheetDetent = .peek     // 바텀시트 2단계(지도 ⇄ 목록)
    @State private var sheetDrag: CGFloat = 0           // 드래그 실시간 오프셋(+아래 -위)
    @State private var courses: [Course] = []
    @State private var info: MountainInfo?
    @State private var weather: [WeatherHour] = []
    @State private var air: AirQuality?               // 미세먼지 — 실황 수치 + 내일 등급
    @State private var airGradeByDay: [String: String] = [:]   // 날짜→등급 — 칩이 사전 조회만 하게(setAir 가 갱신)
    @State private var showAirStation = false         // 측정소 상세 시트(핀·캡션 탭)
    // info·weather 가 담고 있는 산. 코스보다 늦게 도착하므로(날씨 2s+), 산이 바뀌었는데
    // 이전 산 값이 새 산 정보처럼 잠깐 보이는 것을 막는 데 쓴다. 같은 산 재진입이면
    // 값을 유지해 깜빡임을 피한다.
    @State private var loadedInfoCode: String?
    @StateObject private var packs = PackStore.shared    // 오프라인 팩 다운로드/설치 상태
    @StateObject private var net = NetworkMonitor.shared  // 온라인/오프라인 — 하이브리드 base 전환
    @State private var deletePackTarget: Mountain?        // 저장된 지도 삭제 확인 대상
    @State private var dlConfirm: Mountain?               // 지도 다운 확인 창 대상 — 웹은 있는데 앱만 없었다
    @State private var dlLoginHint = false                // 지도 다운 — 비로그인 시 로그인 안내
    @State private var showEndConfirm = false             // 등반 종료 오터치 방지 확인 팝업
    @State private var showNav = false                    // 내비(지도 없는 방향·거리 화면)
    @StateObject private var settings = ClimbSettings.shared   // 등반 배터리 모드(IOS.md §7-5)
    @State private var showShortConfirm = false           // 100m 이하 짧은 등반 저장 확인 팝업
    @State private var endCode = ""                       // 팝업에 제시할 랜덤 2자리 확인번호
    // 기록 루트 보기 전용 모드 — climb.routeRecord 가 있으면 진입(등반 중이 아닐 때).
    @State private var routeShowCourses = false           // 정규 코스 표시 토글(기본 꺼짐)
    @State private var routeOverlap: [[[Double]]]? = nil  // 코스와 겹치는 걸은 구간(계산 캐시, nil=미계산)
    @State private var routeCursor: [Double]? = nil       // 고도 프로필에서 고른 지점 [lng,lat](지도 마커)
    @State private var routeCardH: CGFloat = 300          // 루트 카드 실측 높이(컨트롤·스케일 여백)
    @State private var routePhotos: [RoutePhotoGroup] = []  // 그 산행 중 찍은 사진 묶음(기기 사진 보관함에서)
    @State private var openPhotoGroup: RoutePhotoGroup?     // 지도에서 누른 사진 마커 → 보기 화면
    @State private var gpxFile: GPXFile?                  // GPX 공유 시트(item 기반 — 값이 준비돼야 뜸)

    // 루트 보기 모드 여부 — 기록 탭에서 "루트"를 탭해 들어온 상태(등반 중이면 우선).
    private var inRoute: Bool { climb.routeRecord != nil && !climb.tracking }
    // 산이름 | 코스명 (루트 보기 상단·GPX 파일명용)
    private var routeMountainName: String? {
        climb.routeRecord?.mountain_id.flatMap { id in catalog.mountains.first { $0.id == id }?.name }
    }
    private var routeTitle: String {
        let course = climb.routeRecord?.course_name ?? ""
        return [routeMountainName, course.isEmpty ? nil : course].compactMap { $0 }.joined(separator: " | ")
    }

    // 국가지점번호 — 등반 중(GPS 위치 기준)에만 표시. 탐험(지도) 상태에선 숨김.
    private var npnCode: String? {
        guard climb.tracking, let c = climb.currentCoord else { return nil }
        return NPN.code(lat: c.latitude, lon: c.longitude)
    }

    private var results: [Mountain] {
        let q = query.trimmingCharacters(in: .whitespaces)
        return q.isEmpty ? catalog.mountains
             : catalog.mountains.filter { $0.name.contains(q) || $0.id.hasPrefix(q) }
    }

    var body: some View {
        let t = Theme(scheme: scheme)
        GeometryReader { geo in
            // 바텀시트 peek 를 "전체 화면 높이" 비율로 — 모든 기기에서 동일 비율(웹 참조 ~32%).
            // geo.size.height 는 상단 노치·하단 네비/안전영역이 빠진 축소값이라, 안전영역을 더해
            // 실제 화면 높이로 환산해야 기기 간 비율이 일정하다. 스케일바·컨트롤·fitBounds·저작권도 이 값 기준.
            let fullH = geo.size.height + geo.safeAreaInsets.top + geo.safeAreaInsets.bottom
            let peek = min(330, max(248, fullH * 0.32))
            ZStack(alignment: .top) {
                MapView(styleResource: "basemap-\(scheme == .dark ? "dark" : "light")\(baseMode == "osm" ? "-osm" : "")",
                        mountain: catalog.selected, courses: courses, selectedCourse: climb.course,
                        climbTrack: climb.track, tracking: climb.tracking,
                        saver: settings.batteryMode.throttlesMap,   // 절전 — 표시 갱신만 스로틀(§7-5)
                        recordTrack: climb.recordTrack,
                        showCourses: inRoute ? routeShowCourses : true,   // 루트 보기에선 토글, 그 외 항상 표시
                        routeMode: inRoute,                                // 코스 2배 두께·출발/도착 텍스트 숨김
                        recordOverlap: (inRoute && routeShowCourses) ? (routeOverlap ?? []) : [],  // 겹침 반전
                        routeCursor: inRoute ? routeCursor : nil,          // 고도 프로필 커서 마커
                        // 로컬 팩을 쓸지 결정 — base 타일과 오버레이(MapView.applyOverlay)가 함께 따른다.
                        //   탐험 중  : **항상 원격 우선**. 팩이 설치돼 있어도 원격을 본다.
                        //             팩은 받은 시점에 멈춰 있어(버전 추적 없음) 새로 추가된 코스가
                        //             안 보이는 등 목록과 지도가 어긋난다. 탐험은 최신성이 우선.
                        //             단 네트워크가 없으면 로컬로 폴백(안 그러면 빈 지도).
                        //   등반 중  : **로컬 팩만**. 산에서는 신호가 끊기고 재요청은 배터리를 쓴다.
                        //             기록이 걸린 구간이라 최신성보다 끊기지 않는 것이 중요하다.
                        //             (같은 취지로 위 .task 도 등반 중엔 코스·산정보·날씨를
                        //              다시 받지 않는다 — 날씨는 출발 시점 스냅샷.)
                        // ⚠️ 팩이 없는 산에서 등반을 시작하면 여기서 nil 이 되어 원격을 쓴다.
                        //    "등반 = 완전 오프라인"을 보장하려면 등반 시작 전 지도 다운로드를
                        //    요구해야 한다(미결정).
                        offlineBaseURL: catalog.selected.flatMap { m in
                            let useLocal = climb.tracking || !net.isOnline
                            return (useLocal && packs.downloaded.contains(m.id))
                                ? packs.localFile(m.id, "base.pmtiles") : nil },
                        locateTick: locateTick, fitCourseTick: courseFitTick,
                        spotTick: spotFitTick, spotTarget: spotTarget,
                        bottomInset: peek + 40,
                        onScaleChanged: { metersPerPoint = $0 },
                        onCourseTapped: { name in                       // 지도에서 등산로/배지 탭 → 코스 선택 + 목록 노출·스크롤
                            guard !inRoute else { return }              // 루트 보기 중엔 코스 탭 무시(모드 이탈 방지)
                            if let c = courses.first(where: { $0.name == name }) { selectCourse(c) }
                        },
                        onHeadingChanged: { headingOn = $0 },          // 나침반 추적 on/off → 위치 버튼 강조
                        // 대기질 — 지금 값을 준 측정소 한 곳만 찍고, 누르면 상세.
                        airStation: airPin,
                        onAirStationTapped: { showAirStation = true },
                        routePhotos: inRoute ? routePhotos : [],
                        onPhotoTapped: { gid in openPhotoGroup = routePhotos.first { $0.id == gid } })
                    .ignoresSafeArea()

                // 스케일바 (좌하단, 시트 위) — 웹 ScaleControl 식 단일 눈금 바. 검색 중엔 숨김.
                if !searching, let (label, width) = scaleInfo(metersPerPoint) {
                    scaleBar(label, width, t)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                        .padding(.leading, 16)
                        .padding(.bottom, climb.tracking ? 210 : inRoute ? routeCardH + 16 : peek + 28)
                        .allowsHitTesting(false)
                }

                // 우측 지도 컨트롤 — 지형/OSM 토글 + 테마 토글 + 현재위치. 웹 아이콘과 동일.
                VStack(spacing: 10) {
                    // 지형 전용 ⇄ OSM. 현재 상태를 아이콘으로: 지형=△, OSM=접힌 지도(웹 동일).
                    ctrlImageButton(baseMode == "osm" ? "ctrl-osm" : "ctrl-terrain", t) {
                        baseMode = baseMode == "terrain" ? "osm" : "terrain"
                    }
                    ctrlImageButton(scheme == .dark ? "ctrl-sun" : "ctrl-moon", t) {   // 웹 달/해 아이콘(크기 통일)
                        themePref = scheme == .dark ? "light" : "dark"
                    }
                    if !inRoute {   // 루트 보기 — 기록 재생이라 현재위치·나침반 불필요
                        ctrlImageButton("ctrl-locate", t, active: headingOn, beam: true) { locateTick += 1 }   // ◎ 현재위치 — 나침반 추적 중이면 강조+빔
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                .padding(.trailing, 14)
                .padding(.bottom, climb.tracking ? 240 : inRoute ? routeCardH + 60 : peek + 92)   // ⓘ 저작권 버튼 위로
                .opacity(searching ? 0 : 1)                           // 검색 중엔 숨김
                .allowsHitTesting(!searching)

                // 저작권 ⓘ — 탭하면 옆으로 펼쳐져 어트리뷰션 노출(웹 MapLibre 식, 팝업 대체)
                attributionControl(t)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                    .padding(.trailing, 14)
                    .padding(.bottom, climb.tracking ? 200 : inRoute ? routeCardH + 8 : peek + 40)
                    .opacity(searching ? 0 : 1)                       // 검색 중엔 숨김
                    .allowsHitTesting(!searching)

                // 상단: 산이름 | 코스명(좌상단) + 검색 버튼(우) + 국가지점번호(라벨 아래 좌측·라벨텍스트 없이 코드만) — 웹 title-block/npn-box
                VStack(alignment: .trailing, spacing: 6) {
                    HStack(alignment: .top) {
                        if inRoute {                                 // 루트 보기 — 산|코스 라벨 + 닫기(X)
                            overlayBox(t) {
                                Text(routeTitle.isEmpty ? "산행 기록" : routeTitle)
                                    .font(.kakao(size: 14, weight: .bold)).foregroundStyle(t.text).lineLimit(1)
                            }
                            .padding(.top, 6)
                            Spacer()
                            routeCloseButton(t)
                        } else {
                            if let m = catalog.selected, !searching {   // 검색 중엔 산이름 숨김(확장 공간 확보)
                                overlayBox(t) {
                                    HStack(alignment: .firstTextBaseline, spacing: 7) {
                                        Text(m.name).font(.kakao(size: 14, weight: .bold)).foregroundStyle(t.text)
                                        if let c = climb.course {
                                            Text("|").font(.kakao(size: 14)).foregroundStyle(t.muted)
                                            Text(c.name).font(.kakao(size: 14, weight: .bold)).foregroundStyle(t.text)
                                        }
                                    }
                                    .lineLimit(1)
                                }
                                .padding(.top, 6)
                            }
                            Spacer()
                            searchBar(t)
                        }
                    }
                    if searching && hasQuery {                      // 입력 후 관련 산만 (검색바 아래 우측 정렬)
                        HStack { Spacer(); searchResults(t) }
                    }
                    if let npn = npnCode {
                        // 산|코스 라벨 아래(좌측)에. "국가지점번호" 라벨 + 코드, 크기 7→8.4pt(현재보다 ~20% ↑).
                        HStack {
                            HStack(alignment: .firstTextBaseline, spacing: 5) {
                                Text("국가지점번호").font(.kakao(size: 6.5)).foregroundStyle(t.muted)
                                Text(npn).font(.kakao(size: 8.4, weight: .bold)).foregroundStyle(t.text).monospacedDigit()
                            }
                            .padding(.horizontal, 7).padding(.vertical, 4)
                            .background(scheme == .dark ? Color.black.opacity(0.6) : Color.white.opacity(0.6))
                            .overlay(scheme == .dark ? Rectangle().strokeBorder(Color.white.opacity(0.3), lineWidth: 1) : nil)
                            Spacer()
                        }
                    }
                    if let msg = climb.saveResult {
                        Text(msg)
                            .font(.kakao(size: 13, weight: .medium)).foregroundStyle(t.onAccent)
                            .padding(.horizontal, 14).padding(.vertical, 10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(t.accent, in: RoundedRectangle(cornerRadius: 12))
                            .onTapGesture { climb.saveResult = nil }
                            .task {   // 5초 후 자동 사라짐
                                try? await Task.sleep(nanoseconds: 5_000_000_000)
                                climb.saveResult = nil
                            }
                    }
                }
                .padding(.horizontal, 14).padding(.top, 8)

                // 바텀시트 — 등반 중엔 HUD 로 대체(웹: 등반 중 시트 숨김)
                VStack(spacing: 0) {
                    Spacer()
                    if climb.tracking {
                        climbHUD(t)
                    } else if inRoute {
                        routeCard(t)
                    } else {
                        infoSheet(t, maxH: geo.size.height, peek: peek)
                    }
                }
                .ignoresSafeArea(.keyboard)
                // 등반 중엔 하단 네비바가 숨겨진다 — 이 컨테이너가 하단 안전영역까지 내려가야 HUD 카드가
                // 화면 물리적 끝까지 채워진다(자식에만 걸면 부모가 이미 안전영역을 소비해 확장이 안 됨).
                // 내용은 climbHUD 안의 safeAreaPadding 이 기기별 인디케이터 높이만큼 자동으로 밀어 올린다.
                .ignoresSafeArea(.container, edges: (climb.tracking || inRoute) ? .bottom : [])
            }
            .ignoresSafeArea(.keyboard)   // 검색 키보드가 지도·컨트롤을 위로 밀지 않도록
        }
        .task(id: catalog.selected?.id) {
            guard let m = catalog.selected else {
                courses = []; info = nil; weather = []; setAir(nil)
                climb.course = nil; climb.mountainName = nil; climb.mountainCode = nil; return
            }
            // ⚠️ 등반 중에는 네트워크를 쓰지 않는다.
            //   이 task 는 뷰가 다시 나타날 때마다 재실행되므로(백그라운드 복귀·시트 전환 등),
            //   막지 않으면 산행 도중 코스·산정보·날씨를 계속 다시 받는다. 산에서는 신호가
            //   약해 실패하거나 재시도로 배터리를 먹고, 날씨는 출발 시점 스냅샷이 맞다.
            //   시작 시 이미 채워 둔 값을 그대로 쓴다(지도 소스도 로컬 팩 — offlineBaseURL).
            guard !climb.tracking else { return }
            // 팩(로컬 우선)·산정보(Supabase)·날씨(프록시) 병렬 시작.
            // 코스는 저장된 팩의 routes.geojson 을 먼저 본다 — 등반 탭 캐러셀과 같은 경로라
            // 방금 로컬로 읽은 목록을 네트워크로 다시 받지 않고, 오프라인에서도 프레이밍이 된다.
            async let cs = PackLoader.courses(m.id, localURL: packs.localFile(m.id, "routes.geojson"))
            async let inf = InfoLoader.load(m.id)
            async let wx = WeatherService.fetch(lat: m.center[1], lon: m.center[0])
            // ⚠️ 대기질도 **여기서 함께 출발**한다. 예전엔 `weather = await wx` 뒤에 놓여
            //    날씨가 도착해야 비로소 요청이 나갔다 — 날씨(vfcst)만 2.24s 라 미세먼지와
            //    측정소 핀이 그만큼 늦게 떴다(2026-08-10 지적: "10초쯤 걸린다").
            async let ar = AirService.fetch(lat: m.center[1], lon: m.center[0], region: m.region)
            // ⚠️ 코스가 도착하면 **즉시** 선택·프레이밍한다. 예전엔 날씨까지 await 한 뒤에야
            //    코스를 골라, 등반 카드 터치 → 코스가 화면에 차기까지 2~3초가 걸렸다
            //    (2026-07-29 실측: 코스 0.78s · 산정보 0.09s · 날씨 vfcst 2.24s).
            //    날씨·산정보는 하단 시트에서만 쓰여 지도 프레이밍과 무관하다.
            // 산 전환 — 이전 산의 값은 즉시 치우되, 대기질은 **이 산의 저장분을 바로 얹는다.**
            // 네트워크를 기다리는 동안 비어 있으면 "안 나온다"로 읽힌다. 새 값이 오면 갈아끼운다.
            if loadedInfoCode != m.id { info = nil; weather = []; setAir(AirStore.load(m.id)) }
            courses = await cs
            climb.mountainName = m.name
            climb.mountainCode = m.id
            // 코스 자동 선택. (등반 중이면 위 guard 에서 이미 반환 — 세션 코스는 건드리지 않는다.
            //  코스가 바뀌면 HUD 도, 저장되는 기록의 코스명·계획고도도 어긋난다.)
            // ⚠️ 이 task 는 산이 바뀔 때뿐 아니라 **뷰가 다시 나타날 때마다** 재실행된다
            //    (.task 는 disappear 에서 취소되고 appear 에서 다시 시작). 그래서 무조건
            //    `?? courses.first` 로 덮어쓰면 사용자가 고른 코스가 매번 1번으로 되돌아간다
            //    — 5번을 골라 [등반 시작]을 눌러도 onStart 가 탐험 탭으로 돌아오는 순간
            //    1번으로 바뀌어 있던 버그(2026-07-22).
            let wanted = climb.wantedCourseName
            climb.wantedCourseName = nil                  // 1회용 — 이후 산 전환에 새지 않게
            // 우선순위: 큐레이션 지정 > 이미 고른 코스 유지 > 복구된 세션 > 첫 코스.
            // (산이 바뀌었으면 이전 코스명이 새 목록에 없어 자연히 첫 코스로 떨어진다.)
            let keep = climb.course.flatMap { cur in courses.first(where: { $0.name == cur.name }) }
            climb.course = courses.first(where: { $0.name == wanted })
                ?? keep
                ?? courses.first(where: { $0.name == climb.restoredCourseName })
                ?? courses.first
            if climb.fitRequested {                   // 추천 등 외부 진입 → 코스 범위로 프레이밍
                climb.fitRequested = false
                if climb.course?.bbox != nil { courseFitTick += 1; detent = .peek }
            }
            applyWantedSpot()          // 스팟 카드 진입이면 그 좌표로(코스 프레이밍보다 우선 표시)
            // 프레이밍이 끝난 뒤 나머지를 채운다 — 시트가 열려 있으면 도착하는 대로 갱신된다.
            info = await inf
            weather = await wx
            // 새 값이 왔을 때만 갈아끼운다 — 실패하면 저장분이 그대로 남는다(빈 화면보다 낫다).
            if let fresh = await ar { setAir(fresh); AirStore.save(m.id, fresh) }
            loadedInfoCode = m.id
        }
        // 이미 그 산을 보고 있을 때의 큐레이션 진입 — 위 task 는 산 id 가 그대로라 실행되지
        // 않으므로 여기서 이미 로드된 목록에 적용한다. (없으면 코스가 안 바뀜)
        .onChange(of: climb.wantedCourseName) { _, _ in applyWantedCourse() }
        // 스팟 카드 — 산이 그대로면 위 task 가 안 돌므로 여기서 좌표를 적용한다.
        .onChange(of: climb.wantedSpot?.first) { _, _ in applyWantedSpot() }
        // 루트 보기 진입(새 기록)마다 토글·커서·겹침 캐시 초기화 — 이전 루트의 상태가 남지 않게.
        .onChange(of: climb.routeRecord?.id) { _, _ in
            routeShowCourses = false; routeCursor = nil; routeOverlap = nil
        }
        // 루트 보기 사진 — 기록·설정이 바뀌면 다시 찾는다(이전 조회는 취소). 기기 밖으로 보내지 않는다.
        .task(id: "\(climb.routeRecord?.id ?? "")|\(settings.routePhotos)") {
            routePhotos = []
            guard settings.routePhotos, inRoute, let r = climb.routeRecord else { return }
            let found = await RoutePhotos.groups(for: r)
            if !Task.isCancelled { routePhotos = found }   // 늦게 끝난 이전 기록 조회가 덮어쓰지 않게

        }
        .fullScreenCover(item: $openPhotoGroup) { g in
            RoutePhotoViewer(assetIDs: g.assetIDs, onClose: { openPhotoGroup = nil })
        }
        // 최대절전 — 등반이 시작되면 곧바로 내비로 들어간다(IOS.md §7-5). 새 화면을 만들지 않고
        // 기존 NavView 를 그대로 쓴다. 닫으면 지도로 돌아오므로 사용자가 언제든 확인할 수 있다.
        .onChange(of: climb.tracking) { _, on in
            if on, settings.batteryMode.entersNav { showNav = true }
        }
        // 내비 — 지도를 끄고 방향·거리·고도만. 닫으면 지도(등반 HUD)로 돌아온다.
        .fullScreenCover(isPresented: $showNav) {
            NavView(climb: climb,
                    mountainCode: catalog.selected?.id,
                    onMap: { showNav = false },
                    onClose: { showNav = false })
        }
        // 등반 종료 오터치 방지 — 확인번호가 일치할 때만 종료 + 기록 저장.
        .sheet(isPresented: $showEndConfirm) {
            ClimbEndConfirmView(code: endCode) { finishClimb() }
        }
        // GPX 내보내기 — iOS 공유 시트(파일 저장·에어드롭·메신저). item 기반이라 파일이 준비된 뒤에만 뜬다.
        .sheet(item: $gpxFile) { f in ShareSheet(items: [f.url]) }
        // 대기질 측정소 상세 — 지도 핀 또는 날씨 캡션의 측정소 이름을 누르면.
        .sheet(isPresented: $showAirStation) {
            if let a = air { AirStationSheet(air: a) }
        }
        // 100m 이하 짧은 등반 — 저장 여부 확인(저장=기존대로, 취소=저장 않고 종료).
        // 지도 다운 확인 — 등반 탭의 권유 창과 **같은 창**을 쓴다(무시 버튼만 없다).
        .overlay {
            if let m = dlConfirm {
                PackPromptView(
                    mountainName: m.name,
                    courseName: climb.course?.name,
                    sizeText: m.packSizeText,
                    downloading: packs.downloadingCode == m.id,
                    progress: packs.progress,
                    status: packs.status,
                    onSave: {
                        Task {
                            if await packs.download(m.id, version: m.pack_version) {
                                await auth.saveDownloadedPack(m.id)
                            }
                            dlConfirm = nil          // 성공이든 실패든 닫는다 — 실패는 버튼 상태로 남는다
                        }
                    },
                    onCancel: { dlConfirm = nil })
            }
        }
        .overlay {
            if showShortConfirm {
                ShortClimbConfirmView(
                    distanceM: climb.distance,
                    onSave: { showShortConfirm = false; saveAndEnd() },
                    onCancel: { showShortConfirm = false; climb.stop() })
            }
        }
    }

    // 등반 종료 — 확인번호 통과 후. 100m 이하면 저장 여부를 한 번 더 묻는다.
    private func finishClimb() {
        if climb.distance <= 100 { showShortConfirm = true; return }
        saveAndEnd()
    }

    // 실제 종료 + 기록 저장.
    private func saveAndEnd() {
        guard let draft = climb.finish() else { climb.stop(); return }
        Task { climb.saveResult = await auth.saveClimb(draft) }
    }

    // 상단 오버레이 박스 — 웹 title-block/npn-box: 반투명 흰(다크는 검정) 사각형 배경.
    private func overlayBox<V: View>(_ t: Theme, @ViewBuilder _ content: () -> V) -> some View {
        content()
            .font(.kakao(size: 14))
            .padding(.horizontal, 13).padding(.vertical, 7)
            .background(scheme == .dark ? Color.black.opacity(0.6) : Color.white.opacity(0.6))
            .overlay(scheme == .dark ? Rectangle().strokeBorder(Color.white.opacity(0.3), lineWidth: 1) : nil)
    }

    // 스케일바 — 라벨 위, ⊔ 브래킷 아래 (웹 ScaleControl 단일 눈금). 지도 위라 그림자로 가독성.
    private func scaleBar(_ label: String, _ width: CGFloat, _ t: Theme) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.kakao(size: 11, weight: .bold)).foregroundStyle(t.text)
            ZStack(alignment: .bottom) {
                HStack {
                    Rectangle().fill(t.text).frame(width: 1.5, height: 6)
                    Spacer(minLength: 0)
                    Rectangle().fill(t.text).frame(width: 1.5, height: 6)
                }
                Rectangle().fill(t.text).frame(height: 1.5)
            }
            .frame(width: width, height: 6)
        }
        .shadow(color: t.bg.opacity(0.9), radius: 2)
    }

    // 축척(m/point) → 가장 큰 "깔끔한" 거리(1/2/3/5×10ⁿ)와 픽셀 폭 (maxWidth 이하).
    private func scaleInfo(_ mpp: Double, maxWidth: CGFloat = 88) -> (String, CGFloat)? {
        guard mpp > 0 else { return nil }
        let maxMeters = Double(maxWidth) * mpp
        let p = pow(10.0, floor(log10(maxMeters)))
        var meters = p
        for s in [5.0, 3, 2, 1] where s * p <= maxMeters { meters = s * p; break }
        let width = CGFloat(meters / mpp)
        let label = meters >= 1000 ? "\(fmtNum(meters / 1000)) km" : "\(Int(meters)) m"
        return (label, width)
    }

    // 우측 지도 컨트롤 버튼 — 웹과 동일한 커스텀 아이콘(번들 PNG, template 틴트).
    // 프레임 36 / 아이콘 20 (웹 컨트롤 비율에 맞춰 아이콘이 프레임을 적당히 채우도록).
    // active=true 면 반전(강조) — 나침반 추적 중 위치 버튼 같은 토글 상태 표시.
    private func ctrlImageButton(_ image: String, _ t: Theme, active: Bool = false, beam: Bool = false, _ act: @escaping () -> Void) -> some View {
        Button(action: act) {
            Image(uiImage: (UIImage(named: image) ?? UIImage()).withRenderingMode(.alwaysTemplate))
                .resizable().scaledToFit()
                .frame(width: 20, height: 20)
                .foregroundStyle(active ? t.onAccent : t.text)
                .frame(width: 36, height: 36)
                .background(active ? t.accent : t.elevated.opacity(0.92), in: Circle())
                // 나침반 모드 표시 — 위치 점에서 위로 뻗는 빛 원뿔(지도 헤딩 빔 축소판)
                .overlay {
                    if beam && active {
                        HeadingCone()
                            .fill(LinearGradient(colors: [t.onAccent.opacity(0.85), t.onAccent.opacity(0)],
                                                 startPoint: .bottom, endPoint: .top))
                            .frame(width: 36, height: 36).clipShape(Circle())
                            .allowsHitTesting(false)
                    }
                }
                .overlay(Circle().strokeBorder(active ? Color.clear : t.line))
        }
    }

    // 위치 버튼 나침반 빔 — 중심(현위치 점)에서 위로 벌어지는 원뿔.
    private struct HeadingCone: Shape {
        func path(in r: CGRect) -> Path {
            var p = Path()
            p.move(to: CGPoint(x: r.midX, y: r.midY))
            p.addLine(to: CGPoint(x: r.midX - r.width * 0.30, y: r.minY + r.height * 0.12))
            p.addLine(to: CGPoint(x: r.midX + r.width * 0.30, y: r.minY + r.height * 0.12))
            p.closeSubpath()
            return p
        }
    }

    // 저작권 ⓘ — 접힘=작은 원형 ⓘ, 탭하면 좌측으로 펼쳐져 어트리뷰션 텍스트 노출(팝업 대체).
    private func attributionControl(_ t: Theme) -> some View {
        HStack(spacing: 0) {
            if attrExpanded {
                Text("Protomaps © OpenStreetMap · © Copernicus DEM")
                    .font(.kakao(size: 10))
                    .foregroundStyle(t.muted)
                    .lineLimit(1).fixedSize()
                    .padding(.leading, 12).padding(.trailing, 2)
                    .transition(.opacity)
            }
            Button {
                withAnimation(.easeOut(duration: 0.18)) { attrExpanded.toggle() }
            } label: {
                Image(systemName: "info.circle")
                    .font(.system(size: 15, weight: .regular))
                    .foregroundStyle(t.muted)
                    .frame(width: 30, height: 30)
            }
        }
        .background(t.elevated.opacity(0.92), in: Capsule())
        .overlay(Capsule().strokeBorder(t.line))
    }

    // MARK: 검색 — 버튼 클릭 시 입력창이 우측으로 확장(웹과 동일). 접힘=원형, 펼침=알약형 바.
    private func searchBar(_ t: Theme) -> some View {
        HStack(spacing: 0) {
            Button {
                withAnimation(.easeOut(duration: 0.18)) { searching.toggle() }
                if searching { searchFocused = true } else { query = "" }
            } label: {
                Image(systemName: searching ? "xmark" : "magnifyingglass")
                    .font(.kakao(size: 17, weight: .semibold))
                    .foregroundStyle(t.text)
                    .frame(width: 42, height: 42)
            }
            if searching {
                TextField("산 이름 검색", text: $query)
                    .textFieldStyle(.plain)
                    .font(.kakao(size: 15))
                    .foregroundStyle(t.text)
                    .focused($searchFocused)
                    .submitLabel(.search)
                    .frame(width: 182)
                    .padding(.trailing, 12)
                    .transition(.opacity)
            }
        }
        .background(t.elevated.opacity(0.92), in: Capsule())
        .overlay(Capsule().strokeBorder(t.line))
    }

    // 결과 목록 — 바 아래로. 입력 후 관련 산이 있을 때만 표시(호출부에서 게이트).
    private func searchResults(_ t: Theme) -> some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(results) { m in
                    Button {
                        catalog.selected = m
                        climb.routeRecord = nil       // 산 변경 → 기록 루트 지움
                        withAnimation(.easeOut(duration: 0.18)) { searching = false }
                        query = ""
                    } label: {
                        HStack {
                            Text(m.name).font(.kakao(size: 15, weight: .bold)).foregroundStyle(t.text)
                            Spacer()
                            if let e = m.elev { Text("\(e)m").foregroundStyle(t.muted).font(.kakao(size: 13)) }
                        }
                        .padding(.horizontal, 14).padding(.vertical, 11)
                    }
                    Divider().overlay(t.line)
                }
            }
        }
        .frame(width: 236, height: min(CGFloat(results.count) * 43, 260))  // 내용만큼(웹처럼) + 상한
        .background(t.elevated)
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(t.line))
        .shadow(color: .black.opacity(0.12), radius: 14, y: 6)
    }

    // MARK: 등반 중 HUD (웹 #climb-hud) — 경과·이동거리·GPS 지점 + 종료
    private func climbHUD(_ t: Theme) -> some View {
        VStack(spacing: 12) {
            HStack(spacing: 8) {
                Circle().fill(.red).frame(width: 9, height: 9)
                Text(climb.course?.title ?? "등반 중").font(.kakao(size: 14, weight: .semibold)).foregroundStyle(t.text)
                Spacer()
                Text(fmtClock(climb.elapsed))
                    .font(.kakao(size: 16, weight: .bold).monospacedDigit()).foregroundStyle(t.text)
            }
            HStack(spacing: 0) {
                hudStat(String(format: "%.2f", climb.distance / 1000), "이동(km)", t)
                hudStat(climb.course?.distance_km.map { String(format: "%.1f", $0) } ?? "–", "코스(km)", t)
                hudStat("\(climb.pointCount)", "GPS 지점", t)
            }
            // 내비 — 지도를 끄고 방향·거리·고도만 보는 화면. 지도 렌더를 멈춰 배터리를 아낀다.
            Button { showNav = true } label: {
                HStack(spacing: 6) {
                    Image(systemName: "location.north.line.fill").font(.system(size: 14, weight: .semibold))
                    Text("내비").font(.kakao(size: 15, weight: .semibold))
                }
                .foregroundStyle(t.text)
                .frame(maxWidth: .infinity).padding(.vertical, 12)
                .background(t.surface, in: RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(t.line))
            }
            .buttonStyle(.plain)

            Button {
                // 오터치 방지 — 랜덤 2자리 확인번호를 키패드로 입력해야 실제 종료된다.
                endCode = String(format: "%02d", Int.random(in: 10...99))
                showEndConfirm = true
            } label: {
                Text("등반 종료").font(.kakao(size: 16, weight: .semibold))
                    .foregroundStyle(t.onAccent).frame(maxWidth: .infinity).padding(.vertical, 13)
                    .background(t.accent, in: RoundedRectangle(cornerRadius: 12))
            }
            if let note = climb.note {
                Text(note).font(.kakao(size: 13)).foregroundStyle(t.muted).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(16)
        .safeAreaPadding(.bottom)          // 기기별 홈 인디케이터 높이만큼 자동 여백(SE=0, 노치=실측)
        .background(t.elevated)
        .clipShape(.rect(topLeadingRadius: 18, topTrailingRadius: 18))
        .overlay(alignment: .top) {
            RoundedRectangle(cornerRadius: 18).strokeBorder(t.line).mask(Rectangle().padding(.bottom, -20))
        }
        .shadow(color: .black.opacity(0.10), radius: 12, y: -3)
        .padding(.horizontal, 0)
    }

    private func hudStat(_ v: String, _ label: String, _ t: Theme) -> some View {
        VStack(spacing: 3) {
            Text(v).font(.kakao(size: 20, weight: .bold).monospacedDigit()).foregroundStyle(t.text)
            Text(label).font(.kakao(size: 11)).foregroundStyle(t.muted)
        }
        .frame(maxWidth: .infinity)
    }

    private func fmtClock(_ sec: Int) -> String {
        String(format: "%d:%02d:%02d", sec / 3600, (sec % 3600) / 60, sec % 60)
    }

    // MARK: 기록 루트 보기 카드 (등반 HUD 와 같은 형태) — 날짜·거리·시간·고도 + 고도 프로필 + GPX.
    // 불필요한 정보(검색·날씨·산 소개·다운로드)는 빼고 걸었던 루트에 집중한다.
    private func routeCard(_ t: Theme) -> some View {
        let r = climb.routeRecord
        let profile = r.map { RouteProfile.build($0) } ?? []
        return VStack(spacing: 12) {
            HStack(spacing: 7) {                              // 일자 | 출발~도착 + 정규 코스 토글
                if let d = r?.startedDate {
                    Text(recDateLabel(d)).font(.kakao(size: 13, weight: .bold)).foregroundStyle(t.muted)
                    if let r, let range = timeRangeLabel(r) {
                        Text("|").font(.kakao(size: 12)).foregroundStyle(t.line)
                        Text(range).font(.kakao(size: 13)).foregroundStyle(t.muted).monospacedDigit()
                    }
                }
                Spacer()
                if r?.mountain_id != nil { coursePill(t) }    // 산이 있어야 정규 코스가 있다
            }
            HStack(spacing: 0) {                              // 거리 · 시간 · 누적고도 (동일 3셀 밸런스)
                hudStat(r?.distance_km.map { String(format: "%.2f", $0) } ?? "–", "거리(km)", t)
                hudStat(fmtClock(r?.duration_s ?? 0), "시간", t)
                hudStat(r?.ascent_m.map { "\($0)" } ?? "–", "↑고도(m)", t)
            }
            if r?.hasElevation == true {                      // 인터랙티브 고도 프로필(고도값이 있을 때만)
                RouteElevationProfile(profile: profile, theme: t) { pt in
                    withAnimation(.easeOut(duration: 0.12)) { routeCursor = pt?.coord }
                }
            }
            Button {                                          // GPX 내보내기(공유 시트)
                guard let r else { return }
                // 파일명: 사용자아이디_산코드_걸은날짜.gpx (아이디=이메일 @ 앞부분)
                let uid = auth.email?.components(separatedBy: "@").first
                gpxFile = RouteGPX.writeTemp(r, mountainName: routeMountainName,
                                             courseName: r.course_name, userID: uid).map { GPXFile(url: $0) }
            } label: {
                HStack(spacing: 7) {
                    Image(systemName: "square.and.arrow.down").font(.system(size: 15, weight: .semibold))
                    Text("GPX 다운로드").font(.kakao(size: 15, weight: .semibold))
                }
                .foregroundStyle(t.onAccent).frame(maxWidth: .infinity).padding(.vertical, 13)
                .background(t.accent, in: RoundedRectangle(cornerRadius: 12))
            }
        }
        .padding(16)
        .safeAreaPadding(.bottom)          // 기기별 홈 인디케이터 높이만큼 자동 여백(HUD 와 동일)
        .background(t.elevated)
        .clipShape(.rect(topLeadingRadius: 18, topTrailingRadius: 18))
        .overlay(alignment: .top) {
            RoundedRectangle(cornerRadius: 18).strokeBorder(t.line).mask(Rectangle().padding(.bottom, -20))
        }
        .shadow(color: .black.opacity(0.10), radius: 12, y: -3)
        // 카드 실측 높이 → 스케일·저작권을 카드 위로 올리는 여백(routeCardH)에 반영
        .background(GeometryReader { g in Color.clear
            .onAppear { routeCardH = g.size.height }
            .onChange(of: g.size.height) { _, h in routeCardH = h } })
    }

    // 정규 코스 표시 토글 — 아이콘만(눈 모양) 알약, on=강조(텍스트 없이 간결).
    // 켤 때 겹침 구간(코스 위를 걸은 부분)을 1회 계산해 반전 점선으로 표시한다.
    private func coursePill(_ t: Theme) -> some View {
        Button {
            withAnimation(.easeOut(duration: 0.15)) { routeShowCourses.toggle() }
            if routeShowCourses { computeRouteOverlap() }
        } label: {
            Image(systemName: routeShowCourses ? "eye.fill" : "eye.slash")
                .font(.system(size: 13, weight: .bold))
                // eye.fill/eye.slash 는 글리프 고유 폭이 달라 알약·카드 높이가 상태마다 변한다
                // → 고정 프레임으로 두 상태 크기 동일(바텀시트 실측 높이 흔들림 방지).
                .frame(width: 20, height: 16)
                .foregroundStyle(routeShowCourses ? t.onAccent : t.muted)
                .padding(.horizontal, 9).padding(.vertical, 6)
                .background(routeShowCourses ? t.accent : t.surface, in: Capsule())
                .overlay(Capsule().strokeBorder(routeShowCourses ? .clear : t.line))
        }
        .buttonStyle(.plain)
    }

    // 루트 보기 닫기(X) — 검색 버튼과 같은 원형. 기록 탭으로 복귀.
    private func routeCloseButton(_ t: Theme) -> some View {
        Button {
            climb.routeRecord = nil; routeCursor = nil; onExitRoute()
        } label: {
            Image(systemName: "xmark").font(.kakao(size: 17, weight: .semibold)).foregroundStyle(t.text)
                .frame(width: 42, height: 42)
                .background(t.elevated.opacity(0.92), in: Circle())
                .overlay(Circle().strokeBorder(t.line))
        }
    }

    private func recDateLabel(_ d: Date) -> String {
        let f = DateFormatter(); f.locale = Locale(identifier: "ko_KR"); f.dateFormat = "yyyy.MM.dd (E)"
        return f.string(from: d)
    }

    // "09:12:00 ~ 22:12:45" — 걷기 시작~종료 시각(종료 = 시작 + 등반시간. ended_at 은 목록 쿼리에 없음).
    private func timeRangeLabel(_ r: ClimbRecord) -> String? {
        guard let s = r.startedDate, let d = r.duration_s else { return nil }
        let f = DateFormatter(); f.locale = Locale(identifier: "ko_KR"); f.dateFormat = "HH:mm:ss"
        return "\(f.string(from: s)) ~ \(f.string(from: s.addingTimeInterval(Double(d))))"
    }

    // 겹침 계산(1회 캐시) — 걸은 트랙 중 정규 코스 25m 이내 구간. CPU 작업이라 백그라운드에서.
    private func computeRouteOverlap() {
        guard routeOverlap == nil, let r = climb.routeRecord, let code = r.mountain_id else { return }
        let track = r.trackPoints
        Task.detached(priority: .userInitiated) {
            let lines = await PackLoader.routeLines(code)
            let parts = RouteOverlap.compute(track: track, lines: lines)
            await MainActor.run { routeOverlap = parts }
        }
    }

    // 바텀시트 2단계 (peek=지도 모드 / large=목록 모드)
    // 2단계 — 지도 모드(peek) ⇄ 목록 모드(large). 중간 단계는 스크롤이 막혀 "보이는데 못 넘기는"
    // 사각지대였고, 손잡이 탭 토글도 이미 건너뛰고 있어 제거했다.
    enum SheetDetent: CaseIterable { case peek, large }

    // MARK: 바텀시트 (산 소개) — peek 는 기기별 비율(상위에서 계산), large 는 maxH 비율.
    // 드래그를 실시간 추종(sheetDrag)하고, 놓을 때 속도(예상 종점) 반영해 가장 가까운 단계로 스냅.
    private func infoSheet(_ t: Theme, maxH: CGFloat, peek: CGFloat) -> some View {
        let largeH = maxH * 0.88
        func heightFor(_ d: SheetDetent) -> CGFloat {
            switch d { case .peek: return peek; case .large: return largeH }
        }
        let base = heightFor(detent)
        // 실시간 높이 — 위로 끌면(sheetDrag<0) 커지고, 경계 밖은 점진적 저항(러버밴딩).
        // 하드 클램프(툭 멈춤) 대신 로그성 감쇠로 끝까지 부드럽게 늘어난다.
        func resist(_ d: CGFloat) -> CGFloat { 26 * log10(1 + max(0, d) / 26) }
        let raw = base - sheetDrag
        let live: CGFloat = raw < peek   ? peek - resist(peek - raw)
                          : raw > largeH ? largeH + resist(raw - largeH)
                          : raw
        func nearest(_ h: CGFloat) -> SheetDetent {
            SheetDetent.allCases.min { abs(heightFor($0) - h) < abs(heightFor($1) - h) }!
        }
        return VStack(spacing: 0) {
            // 드래그 손잡이 — 전폭 밴드로 히트영역을 크게. 탭하면 올림/내림 토글(드래그와 병행).
            // 접힘(peek)=위 삼각(▴, 끌어올림) / 펼침(large)=아래 삼각(▾, 내림). 앱 폰트(MonaS12) 글리프.
            Text(detent == .peek ? "▴" : "▾")
                .font(.kakao(size: 22)).foregroundStyle(t.muted)
                .frame(maxWidth: .infinity).frame(height: 26)
                .contentShape(Rectangle())
                .onTapGesture {
                    withAnimation(.interactiveSpring(response: 0.42, dampingFraction: 0.88, blendDuration: 0.25)) {
                        detent = detent == .peek ? .large : .peek    // 접힘→완전 펼침 / 펼침→접힘
                    }
                }
                .padding(.top, 4).padding(.bottom, 6)
            if let m = catalog.selected {
              ScrollViewReader { proxy in
              ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    // 헤더 — 이름 + 고도 + (우측)일출/일몰. 관리 주체·산 설명은 미표시(데이터는 계속 로드)
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(m.name).font(.kakao(size: 18, weight: .bold)).foregroundStyle(t.text)
                        if let e = m.elev {
                            Text("\(e)m").font(.kakao(size: 13, weight: .bold)).foregroundStyle(t.muted)
                        }
                        Spacer()
                        if let sun = SunTimes.today(lat: m.center[1], lon: m.center[0]) {
                            Text("일출 \(sun.rise)   일몰 \(sun.set)")
                                .font(.kakao(size: 12.5, weight: .bold)).foregroundStyle(t.muted)
                                .fixedSize()
                        }
                    }
                    if !weather.isEmpty { weatherStrip(m.name, t) }
                    Divider().overlay(t.line).padding(.vertical, 2)
                    HStack(spacing: 8) {
                        Text("등산로").font(.kakao(size: 17, weight: .semibold)).foregroundStyle(t.text)
                        if !courses.isEmpty {
                            Text("\(courses.count)").font(.kakao(size: 14, weight: .semibold)).foregroundStyle(t.muted)
                        }
                        Spacer()
                        downloadButton(m, t)
                    }
                    if packs.downloadingCode == m.id {           // 이 산 다운로드 진행률
                        VStack(alignment: .leading, spacing: 4) {
                            ProgressView(value: packs.progress).tint(t.accent)
                            Text(packs.status).font(.kakao(size: 11)).foregroundStyle(t.muted)
                        }.padding(.top, 2)
                    }
                    if dlLoginHint && auth.email == nil {        // 지도 다운 — 로그인 안내
                        Text("지도를 저장하려면 기록 탭에서 로그인하세요.")
                            .font(.kakao(size: 11)).foregroundStyle(t.muted)
                    }
                    if courses.isEmpty {
                        Text("코스 정보를 불러오는 중…").font(.kakao(size: 13)).foregroundStyle(t.muted)
                    } else {
                        VStack(spacing: 9) {
                            ForEach(courses) { c in courseRow(c, t).id(c.id) }
                        }
                    }
                    // 출처 표기 + 샘플 데이터 고지 (웹 footer)
                    VStack(alignment: .leading, spacing: 6) {
                        Text("© metaphr · 기저 지도: Protomaps · © OpenStreetMap")
                        Text("등산로는 개략적인 샘플 데이터입니다. 실제 산행 시 공식 지도를 확인하세요.")
                    }
                    .font(.kakao(size: 11)).foregroundStyle(t.muted).lineSpacing(2)
                    .padding(.top, 8)
                }
                .padding(.horizontal, 18).padding(.bottom, 16)
                .id("sheetTop")
              }
              // peek·medium 에선 스크롤을 꺼서 시트 전체가 드래그 영역(단계 전환 확실) —
              // large 로 펼쳤을 때만 목록 스크롤. 스크롤이 꺼지면 드래그가 시트 제스처로 전달된다.
              .scrollDisabled(detent != .large)
              .onChange(of: climb.course?.id) { newID in       // 펼친(large) 상태에서만 선택 코스로 스크롤(peek 상단 잘림 방지)
                  if detent == .large, let newID {
                      withAnimation(.easeOut(duration: 0.25)) { proxy.scrollTo(newID, anchor: .center) }
                  }
              }
              .onChange(of: detent) { d in                     // 접으면 목록을 맨 위로 되돌려 헤더가 보이게
                  if d == .peek { withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo("sheetTop", anchor: .top) } }
              }
              }
            } else {
                Text("산을 불러오는 중…").foregroundStyle(t.muted).padding()
                Spacer(minLength: 0)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: live, alignment: .top)
        .background(t.elevated)
        .clipShape(.rect(topLeadingRadius: 18, topTrailingRadius: 18))
        .overlay(alignment: .top) {
            RoundedRectangle(cornerRadius: 18).strokeBorder(t.line).mask(Rectangle().padding(.bottom, -20))
        }
        .shadow(color: .black.opacity(0.10), radius: 12, y: -3)
        // simultaneousGesture — ScrollView 와 무관하게 시트 드래그가 항상 인식된다(본문 어디서든).
        // large(펼침)에선 상단 손잡이(~44pt)에서 시작한 드래그만 시트 이동, 그 외는 목록 스크롤에 양보.
        //
        // ⚠️ **가로 스와이프에는 양보한다**(isSideways). simultaneous 라 가로 캐러셀을 넘길 때도
        //    이 제스처가 함께 인식되어, 손가락의 세로 성분이 그대로 시트를 흔들었다 — 날씨
        //    캐러셀을 스와이프하면 화면이 떨렸다(2026-08-10 지적).
        .simultaneousGesture(
            DragGesture(minimumDistance: 6)
                .onChanged { v in
                    if detent == .large && v.startLocation.y > 44 { return }
                    if isSideways(v) { return }
                    sheetDrag = v.translation.height                              // 실시간 추종
                }
                .onEnded { v in
                    if detent == .large && v.startLocation.y > 44 { return }
                    if isSideways(v) { return }
                    // 예상 종점(속도 반영) 높이 → 가장 가까운 단계로 스냅.
                    let projected = base - v.predictedEndTranslation.height
                    let target = nearest(projected)
                    // 놓을 때 속도를 이어받아 부드럽게 정착 — 살짝 낮은 강성 + 높은 감쇠(오버슈트 최소).
                    withAnimation(.interactiveSpring(response: 0.42, dampingFraction: 0.88, blendDuration: 0.25)) {
                        detent = target
                        sheetDrag = 0
                    }
                }
        )
    }

    // 오늘 날씨 — "{산} 부근 오늘 날씨" + 프레임 카드(시간별) + 발표기준 캡션 (weather.js renderStrip).
    private func weatherStrip(_ name: String, _ t: Theme) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("\(name) 부근 오늘 날씨").font(.kakao(size: 12, weight: .semibold)).foregroundStyle(t.muted)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 5) {
                    ForEach(weather) { h in wxChip(h, t) }
                }
            }
            Text(stripCaption)
                .font(.kakao(size: 10)).foregroundStyle(t.muted)
                .fixedSize(horizontal: false, vertical: true)
                // 미세먼지 줄의 측정소 이름은 눌러서 상세로 — 지도 핀과 같은 곳으로 간다.
                // 줄 전체를 탭 영역으로 둔다(10pt 글자 안의 단어만 노리게 하면 못 누른다).
                .contentShape(Rectangle())
                .onTapGesture { if air?.hasPosition == true { showAirStation = true } }
        }
        .padding(.top, 2)
    }

    // 날씨 스트립 캡션 — 날씨 기준 + 미세먼지 수치·측정소를 한 줄에 모은다.
    // 미세먼지를 칩에 얹으면서 별도 줄을 없앴다(2026-08-10). 수치는 여기에 남긴다 —
    // 칩에 숫자까지 넣으면 폭이 늘고 기온과 뒤섞여 읽기 어렵다.
    private var stripCaption: String {
        var parts = ["\(WeatherService.baseLabel) · 가장 가까운 관측지 기준"]
        // 수치가 없으면(실황 API 만 죽은 경우) 이 줄은 통째로 뺀다 — "미세먼지 · ○○ 측정소"
        // 만 남으면 무엇을 말하는 줄인지 알 수 없다. 칩의 등급은 그대로 나온다.
        if let a = air, a.pm10 != nil || a.pm25 != nil {
            var air1 = "미세먼지"
            if let v = a.pm10 { air1 += " 미세 \(v)" }
            if let v = a.pm25 { air1 += " · 초미세 \(v)" }
            if let st = a.station {
                air1 += " · \(st) 측정소"
                if let d = a.distanceKm { air1 += " \(String(format: "%.1f", d))km" }
                if a.hasPosition { air1 += " ›" }   // 누를 수 있다는 표시 — 지도의 그 자리로 간다
            }
            // 저장분을 먼저 띄우므로 낡은 값이 남아 있을 수 있다. 그때만 언제 값인지 밝힌다
            // — 신선할 때까지 시각을 붙이면 캡션만 길어진다.
            if a.isStale, let at = a.observedAt { air1 += " · \(at) 관측" }
            air1 += " (등급은 하루 기준)"
            parts.append(air1)
        }
        return parts.joined(separator: "\n")
    }

    // 지도에 찍을 측정소. 등반 중엔 감춘다 — 지도가 트랙에 집중해야 하고, 값도 출발 시점
    // 스냅샷이다(등반 중엔 날씨·대기질을 다시 받지 않는다).
    // ⚠️ body 안에 두지 않는다 — MapView 호출부는 인자가 20개 넘어 삼항 하나가 더해지는 것만으로
    //    타입체크가 몇 분씩 걸린다(2026-08-10 실측).
    private var airPin: AirQuality? { climb.tracking ? nil : air }

    /// 가로가 뚜렷한 드래그인가 — 그렇다면 시트는 손대지 않고 스크롤에 맡긴다.
    ///
    /// 세로에 관대한 비율(1.5배)을 쓴다. 시트 드래그가 주 동작이라, 세로로 끌던 손가락이
    /// 잠깐 기울었다고 시트가 끊기면 그게 더 거슬린다. 상태를 두지 않고 매번 판정한다 —
    /// 축을 상태로 잠그면 제스처가 취소될 때 그 값이 다음 드래그로 새어 나간다.
    private func isSideways(_ v: DragGesture.Value) -> Bool {
        abs(v.translation.width) > abs(v.translation.height) * 1.5
    }

    // 칩에 붙일 미세먼지 등급 — 그 칸의 **날짜**에 해당하는 값.
    // 같은 날 칩은 모두 같은 값이다(에어코리아 예보가 일 단위라 시간별 값이 없다).
    /// key 는 "YYYYMMDDHHMM" — 앞 8자리가 날짜다. 표에서 꺼내기만 한다.
    private func airGrade(for h: WeatherHour) -> String? {
        airGradeByDay[String(h.key.prefix(8))]
    }

    /// 대기질을 갈아끼우면서 칩용 등급 표도 함께 만든다. 항상 짝으로 움직여야 한다.
    private func setAir(_ a: AirQuality?) {
        air = a
        airGradeByDay = Self.gradeMap(a)
    }

    /// 날짜("YYYYMMDD") → 등급 표.
    ///
    /// ⚠️ 이 계산을 칩 안에서 하지 않는다. 예전엔 칩마다 `DateFormatter` 를 새로 만들어
    ///    오늘/내일을 비교했는데, 스크롤 중 body 가 재평가될 때마다 그게 칩 수만큼 반복돼
    ///    캐러셀이 떨렸다(2026-08-10 지적). DateFormatter 생성은 iOS 에서 손꼽히게 비싸다.
    ///    값이 바뀔 때 한 번만 만들어 두면 칩은 사전 조회만 한다.
    private static func gradeMap(_ a: AirQuality?) -> [String: String] {
        guard let a else { return [:] }
        var m: [String: String] = [:]
        // 일별만 쓴다 — 주간은 초미세먼지 척도라(낮음·높음) 미세먼지 칩에 얹으면 뜻이 달라진다.
        for f in a.forecast ?? [] where !f.isWeekly {
            m[f.date.replacingOccurrences(of: "-", with: "")] = f.grade
        }
        guard m.isEmpty else { return m }
        // forecast 가 없던 시절의 저장분 호환 — today/tomorrow 로 채운다.
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.timeZone = TimeZone(identifier: "Asia/Seoul")
        fmt.dateFormat = "yyyyMMdd"
        let now = Date()
        if let t = a.today { m[fmt.string(from: now)] = t }
        if let t = a.tomorrow, let d1 = Calendar.current.date(byAdding: .day, value: 1, to: now) {
            m[fmt.string(from: d1)] = t
        }
        return m
    }

    private func wxChip(_ h: WeatherHour, _ t: Theme) -> some View {
        let s = WeatherService.state(h)
        return VStack(spacing: 2) {
            Text(h.isNow ? "지금" : "\(h.hh)시")
                .font(.kakao(size: 10, weight: .semibold)).foregroundStyle(h.isNow ? t.text : t.muted)
            Image(systemName: s.symbol).font(.kakao(size: 13)).foregroundStyle(t.text).frame(height: 16)
            Text(h.tmp.map { "\(Int($0.rounded()))°" } ?? "–")
                .font(.kakao(size: 12, weight: .bold)).foregroundStyle(t.text)
            Text(h.pty > 0 ? (h.pop.map { "\($0)%" } ?? " ") : " ")
                .font(.kakao(size: 9)).foregroundStyle(t.muted)
            // 미세먼지 등급 — 그 칸의 날짜 값(일 단위). 항상 한 줄을 확보해 칩 높이를 맞춘다.
            Text(airGrade(for: h) ?? " ")
                .font(.kakao(size: 9, weight: .semibold)).foregroundStyle(t.muted)
                .lineLimit(1)
        }
        .frame(minWidth: 46)
        .padding(.vertical, 5).padding(.horizontal, 6)
        .background(t.bg, in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(h.isNow ? t.text : t.line))
    }

    // 등산로 카드 — 웹 trail-item(프레임 + 좌측 강조선). 이름·난이도 배지·거리/시간·고도 프로파일.
    // 탭 → 선택(시종점 표시). 선택 시 accent 링 강조.
    // 코스 선택(목록 탭·지도 탭 공통): 선택 반영 + 지도 코스 범위로 fitBounds.
    // 어느 경로로 고르든 시트를 접어 지도를 보여준다 — 코스명은 상단 오버레이가, 시종점·배지는
    // 지도가 알려주므로 목록을 펼칠 필요가 없다(목록을 보려면 손잡이 탭 한 번).
    // 큐레이션이 지정한 코스를 이미 로드된 목록에 적용.
    // 목록에 없으면 **소비하지 않고 남겨 둔다** — 산 전환 직후라 아직 이전 산의 목록이거나
    // 로드 전일 수 있고, 그때 지워버리면 팩 로드 후 task 가 매칭할 값을 잃는다.
    // 스팟 큐레이션 좌표를 지도에 적용(1회용). 코스 선택과 달리 목록 매칭이 필요 없어
    // 도착 즉시 소비한다. 시트는 접어 지도를 보여준다 — 지점을 보러 온 진입이므로.
    private func applyWantedSpot() {
        guard let sp = climb.wantedSpot, sp.count >= 2 else { return }
        climb.wantedSpot = nil
        spotTarget = sp
        spotFitTick += 1
        withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) { detent = .peek }
    }

    private func applyWantedCourse() {
        guard let want = climb.wantedCourseName,
              let c = courses.first(where: { $0.name == want }) else { return }
        climb.wantedCourseName = nil
        climb.fitRequested = false          // selectCourse 가 직접 프레이밍하므로 중복 방지
        selectCourse(c)
    }

    private func selectCourse(_ c: Course) {
        withAnimation(.easeOut(duration: 0.15)) { climb.course = c }
        climb.routeRecord = nil                    // 기록 루트 표시 중이면 해제
        courseFitTick += 1                         // 지도를 코스 범위로 이동
        withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) { detent = .peek }
    }

    // 지도 다운 버튼 — 상태별: 미다운=다운로드 시작, 진행 중=퍼센트, 완료=다운됨 배지.
    // 다운로드는 로그인 필수(계정 saved_packs 기준 관리, 웹 동일) — 비로그인 시 로그인 안내.
    @ViewBuilder private func downloadButton(_ m: Mountain, _ t: Theme) -> some View {
        if packs.downloadingCode == m.id {
            Text("받는 중 \(Int(packs.progress * 100))%")
                .font(.kakao(size: 13, weight: .medium)).foregroundStyle(t.muted)
        } else if packs.downloaded.contains(m.id) {
            Button { deletePackTarget = m } label: {
                Text("다운됨 ✓").font(.kakao(size: 13, weight: .medium)).foregroundStyle(t.onAccent)
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .background(t.muted, in: Capsule())
            }
            .confirmationDialog("오프라인 지도 삭제", isPresented: Binding(
                get: { deletePackTarget?.id == m.id }, set: { if !$0 { deletePackTarget = nil } }),
                titleVisibility: .visible) {
                Button("삭제", role: .destructive) {
                    packs.delete(m.id); Task { await auth.removeSavedPack(m.id) }
                }
            } message: { Text("\(m.name)의 저장된 지도를 삭제합니다.") }
        } else {
            Button {
                if auth.email == nil { dlLoginHint = true; return }   // 로그인 필수
                dlLoginHint = false
                dlConfirm = m       // 바로 받지 않는다 — 셀룰러에서 예고 없이 수 MB 를 쓰게 하지 않는다
            } label: {
                Text("지도 다운").font(.kakao(size: 13, weight: .medium)).foregroundStyle(t.onAccent)
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .background(t.accent, in: Capsule())
            }
            .disabled(packs.downloadingCode != nil)
        }
    }

    private func courseRow(_ c: Course, _ t: Theme) -> some View {
        let sel = climb.course?.id == c.id
        return Button { selectCourse(c) } label: {
            HStack(spacing: 0) {
                Rectangle().fill(t.accent).frame(width: 3)     // 좌측 강조선 (border-left)
                HStack(alignment: .top, spacing: 12) {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(alignment: .top, spacing: 7) {
                            Text("\(c.no ?? 0)")
                                .font(.kakao(size: 11.5, weight: .bold)).foregroundStyle(t.onAccent)
                                .frame(minWidth: 19, minHeight: 19).padding(.horizontal, 4)
                                .background(t.accent, in: Capsule())
                            Text(c.name).font(.kakao(size: 15, weight: .bold)).foregroundStyle(t.text)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                        }
                        HStack(spacing: 10) {
                            if let pk = c.peak, !pk.isEmpty { Text(pk) }
                            if let km = c.distance_km { Text("\(fmtNum(km))km") }
                            if let tl = c.timeLabel { Text(tl) }
                            if let sf = c.surface, !sf.isEmpty { Text(sf) }
                        }
                        .font(.kakao(size: 12)).foregroundStyle(t.muted)
                        if let d = c.desc, !d.isEmpty {
                            Text(d).font(.kakao(size: 12.5)).foregroundStyle(t.muted).lineSpacing(2)
                        }
                    }
                    // 우측 열 — 난이도(상단) + 고도 스파이크(하단). 긴 코스명이 이름 영역을 온전히 쓰게.
                    VStack(alignment: .trailing, spacing: 6) {
                        difBadge(c, t)
                        if let p = c.profile, p.count > 1 {
                            ProfileView(points: p, color: t.text).frame(width: 90, height: 44)
                        }
                    }
                }
                .padding(.vertical, 12).padding(.horizontal, 14)
            }
            .background(t.elevated)
            .clipShape(RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(sel ? t.accent : t.line, lineWidth: sel ? 2.5 : 1))
        }
        .buttonStyle(.plain)
    }

    // 난이도 배지 — "보통 ▮▮▯" (라벨 + 3칸 바 미터). 웹 difLabel + dmeter.
    private func difBadge(_ c: Course, _ t: Theme) -> some View {
        HStack(spacing: 5) {
            Text(c.difLabel).font(.kakao(size: 11, weight: .bold)).foregroundStyle(t.muted)
            HStack(spacing: 2) {
                ForEach(0..<3, id: \.self) { i in
                    RoundedRectangle(cornerRadius: 1).fill(i < c.difLevel ? t.text : t.line)
                        .frame(width: 5, height: 11)
                }
            }
        }
        .fixedSize()
    }

    // 숫자 표기 — 정수면 정수로, 아니면 불필요한 0 제거 (웹 raw 값 표기).
    private func fmtNum(_ v: Double) -> String {
        v == v.rounded() ? String(Int(v)) : String(format: "%g", v)
    }
}
