import Photos
import CoreLocation

// 루트 보기 사진 마커 1개 = 가까운 곳에서 연달아 찍은 사진 묶음.
struct RoutePhotoGroup: Identifiable, Equatable {
    let id: Int              // 0..<n, 첫 사진 촬영 시각 순
    let coord: [Double]      // [lng, lat] — 묶음 첫 사진의 촬영 위치
    let assetIDs: [String]   // PHAsset.localIdentifier, 촬영 시각 순
}

// 산행 중(첫~끝 트랙 시각)에 트랙 근처에서 카메라로 찍은 사진을 찾아 묶는다. 사진은 기기 안에서만 읽는다.
enum RoutePhotos {
    // 사진·트랙 GPS 오차가 각 10~30m 이고, 전망대는 길에서 수십 m 벗어나 있어 100m 까지 인정
    private static let maxDistanceM = 100.0
    // 30m 안이면 "같은 자리"로 보고 마커 하나로 묶는다
    private static let groupRadiusM = 30.0

    // 설정에서 "루트 사진"을 켤 때만 묻는다 — 루트 보기가 갑자기 권한 창을 띄우지 않게.
    // limited(선택한 사진만 허용)도 허용 — fetch 가 허용된 사진만 돌려준다.
    static func requestAccess() async -> Bool {
        if PHPhotoLibrary.authorizationStatus(for: .readWrite) == .notDetermined {
            _ = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        }
        return hasAccess
    }

    // 현재 허용 상태(authorized 또는 limited) — 묻지 않고 읽기만 한다.
    static var hasAccess: Bool {
        let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        return status == .authorized || status == .limited
    }

    // 권한이 없으면 묻지 않고 [] (요청은 requestAccess 만 한다).
    static func groups(for record: ClimbRecord) async -> [RoutePhotoGroup] {
        let pts = record.trackFull
        let times = pts.compactMap(\.time)    // 산행 시간대 = 시각 있는 첫 점 ~ 마지막 점
        guard let t0 = times.first, let t1 = times.last, t1 > t0 else { return [] }
        guard hasAccess else { return [] }

        // nonisolated async 라 메인 액터 밖에서 돈다.
        return collect(track: pts, from: Date(timeIntervalSince1970: t0), to: Date(timeIntervalSince1970: t1))
    }

    private static func collect(track: [ClimbRecord.TrackPt], from: Date, to: Date) -> [RoutePhotoGroup] {
        let opts = PHFetchOptions()
        opts.predicate = NSPredicate(format: "creationDate >= %@ AND creationDate <= %@", from as NSDate, to as NSDate)
        opts.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: true)]
        opts.includeAssetSourceTypes = .typeUserLibrary    // 공유 앨범·iTunes 동기화 제외
        let assets = PHAsset.fetchAssets(with: .image, options: opts)

        // 국소 등장방형 투영(m) — 트랙 평균 위도 기준. 이 규모에선 오차가 무시할 만하다.
        let lat0 = track.map(\.lat).reduce(0, +) / Double(track.count)
        let kx = 111_320.0 * cos(lat0 * .pi / 180), ky = 111_320.0
        let line = track.map { (x: $0.lng * kx, y: $0.lat * ky) }

        var groups: [RoutePhotoGroup] = []
        var anchor: CLLocation?    // 현재 묶음 첫 사진의 위치
        var cur: [String] = []
        func flush() {
            guard let a = anchor, !cur.isEmpty else { return }
            groups.append(RoutePhotoGroup(id: groups.count, coord: [a.coordinate.longitude, a.coordinate.latitude], assetIDs: cur))
        }

        assets.enumerateObjects { asset, _, stop in
            if Task.isCancelled { stop.pointee = true; return }
            // 스크린샷·저장/수신 이미지(대개 GPS 없음)는 카메라 사진이 아니다
            guard !asset.mediaSubtypes.contains(.photoScreenshot), let loc = asset.location else { return }
            let p = (x: loc.coordinate.longitude * kx, y: loc.coordinate.latitude * ky)
            guard distanceToLine(p, line) <= maxDistanceM else { return }
            if let a = anchor, loc.distance(from: a) <= groupRadiusM {
                cur.append(asset.localIdentifier)
            } else {
                flush()
                anchor = loc
                cur = [asset.localIdentifier]
            }
        }
        if Task.isCancelled { return [] }
        flush()
        return groups
    }

    // 점 → 폴리라인의 가장 가까운 "구간"까지 거리(m). 꼭짓점이 아니라 선분 위로 투영한다.
    private static func distanceToLine(_ p: (x: Double, y: Double), _ line: [(x: Double, y: Double)]) -> Double {
        guard var prev = line.first else { return .infinity }
        var best = hypot(p.x - prev.x, p.y - prev.y)
        for q in line.dropFirst() {
            let dx = q.x - prev.x, dy = q.y - prev.y
            let len2 = dx * dx + dy * dy
            let t = len2 > 0 ? max(0, min(1, ((p.x - prev.x) * dx + (p.y - prev.y) * dy) / len2)) : 0
            best = min(best, hypot(p.x - (prev.x + t * dx), p.y - (prev.y + t * dy)))
            prev = q
        }
        return best
    }
}
