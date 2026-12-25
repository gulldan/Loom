import Foundation
import LoomCore

extension LoomGlassTouchPlan {
    static func stretch(size: CGSize, tracking: Bool, delta: CGPoint, lift: Double = 4) -> LoomGlassStretch {
        let width = max(1, Double(size.width)), height = max(1, Double(size.height))
        let aspect = width / height
        guard tracking else { return .identity }
        let base = 1 + lift / (width < height ? height : width)
        let x = Double(delta.x) / aspect
        let y = Double(delta.y)
        let length = (x * x + y * y).squareRoot()
        guard length != 0 else { return LoomGlassStretch(scaleX: base, scaleY: base, tx: 0, ty: 0) }
        let nx = x / length, ny = y / length
        let k = -1 / ((length / height) / (5 * aspect) + 1) + 1
        let extra = (height + 16 / aspect) / height - 1
        let t = extra * k * aspect
        let scaleX: Double
        let scaleY: Double
        if abs(nx) > abs(ny) {
            let d = abs(nx) - abs(ny)
            scaleX = base * (1 + t * d)
            scaleY = base * (1 / (1 + t * d))
        } else {
            let d = abs(ny) - abs(nx)
            scaleX = base * (1 / (1 + t * d))
            scaleY = base * (1 + t * d)
        }
        return LoomGlassStretch(scaleX: scaleX, scaleY: scaleY, tx: nx * 24 * k, ty: ny * 24 * k)
    }
}
