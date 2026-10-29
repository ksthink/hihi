import SwiftUI
import Photos

// 경로 보기에서 사진 마커를 눌렀을 때 뜨는 전체화면 뷰어.
// 사진은 기기 사진 보관함(PhotoKit)에서 localIdentifier 로 읽는다 — 업로드 없음.
// 크롬(상단 바)만 흑백, 사진은 원색 그대로.
struct RoutePhotoViewer: View {
    let assetIDs: [String]          // PHAsset.localIdentifier, 촬영 시각 순 (1장 이상)
    let onClose: () -> Void

    @State private var assets: [PHAsset?]?   // nil = 아직 조회 전. 삭제된 사진은 nil 원소
    @State private var index = 0
    @State private var dragY: CGFloat = 0

    private static let timeFmt: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "ko_KR")
        f.dateFormat = "HH:mm"
        return f
    }()

    var body: some View {
        ZStack(alignment: .top) {
            Color.black.ignoresSafeArea()
            TabView(selection: $index) {
                ForEach(assetIDs.indices, id: \.self) { i in
                    PhotoPage(asset: assets.flatMap { $0[i] }, loaded: assets != nil).tag(i)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .offset(y: dragY)
            topBar
        }
        .simultaneousGesture(DragGesture().onChanged { v in      // 아래로 쓸어 닫기
            if v.translation.height > abs(v.translation.width) { dragY = v.translation.height }
        }.onEnded { v in
            let t = v.translation
            if t.height > abs(t.width) && t.height > 120 { onClose() } else { withAnimation { dragY = 0 } }
        })
        .onAppear { fetch() }
    }

    private var topBar: some View {
        HStack {
            Text(caption)
                .font(.kakao(size: 14, weight: .bold))
                .foregroundColor(.white)
                .padding(.horizontal, 12).padding(.vertical, 6)
                .background(Capsule().fill(Color.black.opacity(0.55)))
            Spacer()
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundColor(.white)
                    .frame(width: 36, height: 36)
                    .background(Circle().fill(Color.black.opacity(0.55)))
            }
            .accessibilityLabel("닫기")
        }
        .padding(.horizontal, 16).padding(.top, 8)
    }

    // "10:42" + (2장 이상이면) "  2 / 5"
    private var caption: String {
        var s = ""
        if let d = assets?[index]?.creationDate { s = Self.timeFmt.string(from: d) }
        if assetIDs.count > 1 { s += (s.isEmpty ? "" : "  ") + "\(index + 1) / \(assetIDs.count)" }
        return s.isEmpty ? " " : s
    }

    // ⚠️ fetchAssets 결과는 순서가 보장되지 않는다 → ID 로 매핑해 호출자 순서 복원
    private func fetch() {
        guard assets == nil else { return }
        var byID: [String: PHAsset] = [:]
        PHAsset.fetchAssets(withLocalIdentifiers: assetIDs, options: nil)
            .enumerateObjects { a, _, _ in byID[a.localIdentifier] = a }
        assets = assetIDs.map { byID[$0] }
    }
}

private struct PhotoPage: View {
    let asset: PHAsset?
    let loaded: Bool
    @Environment(\.displayScale) private var scale
    @State private var image: UIImage?
    @State private var failed = false
    @State private var reqID: PHImageRequestID?

    var body: some View {
        GeometryReader { geo in
            ZStack {
                if let image {
                    Image(uiImage: image).resizable().scaledToFit()
                        .frame(width: geo.size.width, height: geo.size.height)
                } else if loaded && (asset == nil || failed) {
                    Text("사진을 찾을 수 없습니다")
                        .font(.kakao(size: 14)).foregroundColor(.white.opacity(0.5))
                } else {
                    ProgressView().tint(.white)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .onAppear { load(size: geo.size) }
            .onDisappear {                          // 지나친 페이지는 메모리 해제 → 다시 오면 처음부터 로드
                if let reqID { PHImageManager.default().cancelImageRequest(reqID) }
                reqID = nil; image = nil; failed = false
            }
            .onChange(of: loaded) { load(size: geo.size) }
        }
    }

    private func load(size: CGSize) {
        guard let asset, image == nil, reqID == nil else { return }
        let opts = PHImageRequestOptions()
        opts.deliveryMode = .opportunistic          // 저화질 먼저 → 선명한 것으로 교체
        opts.isNetworkAccessAllowed = true          // iCloud 최적화 사진
        reqID = PHImageManager.default().requestImage(
            for: asset,
            targetSize: CGSize(width: size.width * scale, height: size.height * scale),
            contentMode: .aspectFit, options: opts
        ) { img, info in
            if (info?[PHImageCancelledKey] as? Bool) == true { return }   // 취소된 요청은 무시
            let degraded = info?[PHImageResultIsDegradedKey] as? Bool == true
            DispatchQueue.main.async {
                if let img { image = img } else if !degraded { failed = true }
                if !degraded { reqID = nil }
            }
        }
    }
}
