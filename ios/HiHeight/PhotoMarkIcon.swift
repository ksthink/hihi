import UIKit

// 루트 사진 마커 — 가로 둥근 액자(22×17pt, 모서리 3, 테두리 1.8) 안에 산 삼각형 하나 + 해 점 하나.
// 앱 전용(웹엔 사진 기능이 없다). 흑백만: 액자 바탕=casing, 테두리·그림=ink.
// 바깥에 casing 헤일로 1.5pt 를 둘러 검은 루트선 위에서도 읽힌다.
enum PhotoMarkIcon {
    static let size = CGSize(width: 28, height: 23)     // 액자 + 헤일로 여백 3pt

    static func image(ink: UIColor, casing: UIColor) -> UIImage {
        let fmt = UIGraphicsImageRendererFormat.default()
        fmt.scale = 3                       // 1.8pt 선이 2x 로는 계단이 진다
        return UIGraphicsImageRenderer(size: size, format: fmt).image { _ in
            let frame = UIBezierPath(roundedRect: CGRect(x: 3, y: 3, width: 22, height: 17), cornerRadius: 3)
            casing.setStroke(); frame.lineWidth = 1.8 + 1.5 * 2; frame.stroke()   // 헤일로(안쪽 절반은 아래에서 덮인다)
            casing.setFill(); frame.fill()
            ink.setStroke(); frame.lineWidth = 1.8; frame.stroke()
            let hill = UIBezierPath()
            hill.move(to: CGPoint(x: 7, y: 16)); hill.addLine(to: CGPoint(x: 12.5, y: 9))
            hill.addLine(to: CGPoint(x: 18, y: 16)); hill.close()
            ink.setFill(); hill.fill()
            UIBezierPath(ovalIn: CGRect(x: 17.7, y: 6.2, width: 3.6, height: 3.6)).fill()
        }
    }
}
