import Foundation

// 오프라인 팩 로컬 저장소 + 다운로드 매니저 (웹 downloadPack/IndexedDB → 네이티브 파일시스템).
// 산별 packs/<코드>/{base.pmtiles, routes/spots/contours.geojson} 를 앱 Application Support 에 설치.
// base.pmtiles 는 URLSessionDownloadTask 델리게이트로 바이트 진행률(전체의 90%), geojson 은 나머지.
// 오프라인 렌더(로컬 pmtiles:// + 로컬 geojson)는 MapView 가 이 저장소의 로컬 파일 URL 을 소스로 쓴다.
@MainActor
final class PackStore: NSObject, ObservableObject, URLSessionDownloadDelegate {
    static let shared = PackStore()

    @Published private(set) var downloaded: Set<String> = []   // 설치 완료된 산코드
    @Published private(set) var downloadingCode: String? = nil // 진행 중 산코드(nil=없음)
    @Published private(set) var progress: Double = 0           // 0…1
    @Published private(set) var status: String = ""

    private var progressHandler: ((Double) -> Void)?
    private var continuation: CheckedContinuation<URL, Error>?
    private var task: URLSessionDownloadTask?
    private var cancelled = false   // 받는 중에 delete — 바꿔치기 직전에 보고 버린다
    private lazy var session = URLSession(configuration: .default, delegate: self, delegateQueue: nil)

    // 저장 루트: Application Support/packs/<코드>/  (파일 경로만 다뤄 상태 비의존 → nonisolated)
    nonisolated private var root: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("packs", isDirectory: true)
    }
    nonisolated func packDir(_ code: String) -> URL { root.appendingPathComponent(code, isDirectory: true) }
    // 로컬 팩 파일 URL(설치돼 있으면 반환, 없으면 nil) — MapView 오프라인 소스용.
    nonisolated func localFile(_ code: String, _ name: String) -> URL? {
        let u = packDir(code).appendingPathComponent(name)
        return FileManager.default.fileExists(atPath: u.path) ? u : nil
    }

    override init() { super.init(); refresh() }

    // 설치 판정: 필수 파일(base.pmtiles + routes.geojson)이 있으면 설치된 것으로 본다.
    nonisolated func isDownloaded(_ code: String) -> Bool {
        let d = packDir(code)
        return ["base.pmtiles", "routes.geojson"].allSatisfy {
            FileManager.default.fileExists(atPath: d.appendingPathComponent($0).path)
        }
    }
    func refresh() {
        var set = Set<String>()
        if let items = try? FileManager.default.contentsOfDirectory(atPath: root.path) {
            for c in items where isDownloaded(c) { set.insert(c) }
        }
        downloaded = set
    }

    func delete(_ code: String) {
        // 받는 중인 팩을 지우면 다운로드도 멈춘다. 안 그러면 받기가 끝난 뒤 바꿔치기가
        // 지운 팩을 되살린다(계정 saved_packs 는 이미 지워져 서버와 기기가 어긋난다).
        if downloadingCode == code { cancelled = true; task?.cancel() }
        try? FileManager.default.removeItem(at: packDir(code))
        refresh()
    }

    // 설치된 팩 버전 — 다운로드 성공 시 pack_version.txt 에 기록(카탈로그 pack_version 과 비교해
    // "업데이트" 노출 판단). 이 기능 이전에 받은 팩은 파일이 없어 nil → 구버전으로 취급.
    func installedVersion(_ code: String) -> Int? {
        guard let s = try? String(contentsOf: packDir(code).appendingPathComponent("pack_version.txt"),
                                  encoding: .utf8) else { return nil }
        return Int(s.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    // 다운로드: base.pmtiles(진행률 0→0.9) + geojson 3종(routes 필수 → 1.0). 성공 시 true.
    // version = 카탈로그의 현재 pack_version — 성공 시 기록해 이후 업데이트 비교에 쓴다.
    //
    // ⚠️ 설치된 팩에 직접 덮어쓰지 않는다. 같은 볼륨의 임시 폴더에 네 파일을 다 모은 뒤
    //    폴더째 한 번에 바꿔치기한다. 중간에 실패하면 임시 폴더만 버리고 기존 팩은 그대로다.
    //    (예전엔 업데이트가 기존 팩을 먼저 지우고, 실패하면 폴더를 통째로 지워서 신호가 약한
    //    들머리에서 업데이트를 누르면 갖고 있던 오프라인 지도를 잃었다 — 2026-10-29.)
    @discardableResult
    func download(_ code: String, version: Int? = nil) async -> Bool {
        guard downloadingCode == nil, let baseURL = Config.baseTilesURL(code) else { return false }
        downloadingCode = code; progress = 0; cancelled = false; status = "기저 지도 내려받는 중…"
        let fm = FileManager.default
        var scratch: URL?
        defer {
            if let scratch { try? fm.removeItem(at: scratch) }
            downloadingCode = nil; task = nil
        }
        do {
            try fm.createDirectory(at: root, withIntermediateDirectories: true)
            // 바꿔치기가 원자적이려면 같은 볼륨이어야 한다 — 시스템이 그런 자리를 골라 준다.
            let tmp = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                 appropriateFor: root, create: true)
            scratch = tmp
            let stage = tmp.appendingPathComponent(code, isDirectory: true)
            try fm.createDirectory(at: stage, withIntermediateDirectories: true)

            // 1) base.pmtiles — 진행률 90% 까지
            let base = try await downloadWithProgress(baseURL) { [weak self] p in
                self?.progress = p * 0.9
            }
            guard Self.isPMTiles(base) else { try? fm.removeItem(at: base); throw PackError.badBase }
            try fm.moveItem(at: base, to: stage.appendingPathComponent("base.pmtiles"))

            // 2) geojson — routes 필수. spots/contours 는 발행 안 된 산이 있어 없어도 되지만,
            //    네트워크 오류는 삼키지 않는다(반쪽 팩을 설치하지 않도록).
            status = "등산로·시설·등고선 내려받는 중…"
            try await fetchJSON(Config.packURL(code, "routes.geojson"), to: stage.appendingPathComponent("routes.geojson"), required: true)
            progress = 0.94
            try await fetchJSON(Config.packURL(code, "spots.geojson"), to: stage.appendingPathComponent("spots.geojson"), required: false)
            progress = 0.97
            try await fetchJSON(Config.packURL(code, "contours.geojson"), to: stage.appendingPathComponent("contours.geojson"), required: false)

            // 설치 버전 기록 — 카탈로그 pack_version 과 비교해 "업데이트" 노출 판단에 쓴다.
            if let version {
                try "\(version)".write(to: stage.appendingPathComponent("pack_version.txt"),
                                       atomically: true, encoding: .utf8)
            }

            // 3) 바꿔치기 — 기존 팩이 있으면 틈 없이 교체(localFile 이 nil 이 되는 순간이 없다).
            if cancelled { throw CancellationError() }
            let dst = packDir(code)
            if fm.fileExists(atPath: dst.path) {
                _ = try fm.replaceItemAt(dst, withItemAt: stage)
            } else {
                try fm.moveItem(at: stage, to: dst)
            }
            progress = 1.0
            status = "다운로드 완료"
            refresh()
            return true
        } catch {
            status = cancelled ? "다운로드 취소" : "다운로드 실패: \(error.localizedDescription)"
            refresh()
            return false
        }
    }

    // PMTiles v3 머리말 확인 — CDN 오류 페이지가 200 으로 와도 지도 파일로 설치하지 않게.
    private static func isPMTiles(_ url: URL) -> Bool {
        guard let h = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? h.close() }
        return (try? h.read(upToCount: 7)) == Data("PMTiles".utf8)
    }

    private func fetchJSON(_ url: URL?, to dst: URL, required: Bool) async throws {
        if cancelled { throw CancellationError() }   // 받는 중 delete — 남은 파일을 받지 않고 바로 끝낸다
        guard let url else { if required { throw PackError.missingRoutes }; return }
        let (data, resp) = try await URLSession.shared.data(from: url)
        guard (resp as? HTTPURLResponse)?.statusCode == 200 else {
            if required { throw PackError.missingRoutes }; return
        }
        try data.write(to: dst)
    }

    enum PackError: LocalizedError {
        case missingRoutes, badBase
        var errorDescription: String? {
            switch self {
            case .missingRoutes: "등산로 데이터 없음"
            case .badBase: "기저 지도 파일이 올바르지 않음"
            }
        }
    }

    // 진행률 있는 다운로드(base.pmtiles) — 델리게이트를 async 로 감쌈.
    private func downloadWithProgress(_ url: URL, onProgress: @escaping (Double) -> Void) async throws -> URL {
        progressHandler = onProgress
        // 캐시 무시 — base.pmtiles 는 Cache-Control 없이 올라가(r2_lib.cache_control_for)
        // 휴리스틱 캐시가 옛 파일을 돌려줄 수 있다. 업데이트가 옛 파일을 다시 설치하면 안 된다.
        let req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        return try await withCheckedThrowingContinuation { cont in
            continuation = cont
            let t = session.downloadTask(with: req)
            task = t
            t.resume()
        }
    }

    // MARK: URLSessionDownloadDelegate (백그라운드 큐 → MainActor 로 hop)
    nonisolated func urlSession(_ s: URLSession, downloadTask t: URLSessionDownloadTask,
                                didWriteData _: Int64, totalBytesWritten written: Int64,
                                totalBytesExpectedToWrite total: Int64) {
        guard total > 0 else { return }
        let p = Double(written) / Double(total)
        Task { @MainActor in self.progressHandler?(p) }
    }
    nonisolated func urlSession(_ s: URLSession, downloadTask t: URLSessionDownloadTask,
                                didFinishDownloadingTo location: URL) {
        // 404 등 HTTP 오류도 본문이 파일로 떨어진다 — 상태부터 본다(didCompleteWithError 는 전송 오류만).
        guard (t.response as? HTTPURLResponse)?.statusCode == 200 else {
            let code = (t.response as? HTTPURLResponse)?.statusCode ?? -1
            Task { @MainActor in
                self.continuation?.resume(throwing: URLError(.badServerResponse,
                    userInfo: [NSLocalizedDescriptionKey: "HTTP \(code)"]))
                self.continuation = nil
            }
            return
        }
        // 델리게이트 종료 후 임시파일이 삭제되므로 즉시 별도 임시경로로 옮겨 보존.
        let keep = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let moved = Result { try FileManager.default.moveItem(at: location, to: keep); return keep }
        Task { @MainActor in self.continuation?.resume(with: moved); self.continuation = nil }
    }
    nonisolated func urlSession(_ s: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error else { return }
        Task { @MainActor in
            if let c = self.continuation { c.resume(throwing: error); self.continuation = nil }
        }
    }
}
