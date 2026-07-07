import Foundation

/// Rasterization helpers standing in for the cv2 drawing/warping calls.
public enum Raster {

    /// cv2.getRotationMatrix2D(center, angleDeg, 1) + warpAffine(INTER_LINEAR,
    /// zero border): rotate a square alpha texture about its center.
    public static func rotate(_ src: GrayImage, angleDegrees: Float) -> GrayImage {
        let d = src.width
        let cx = Float(d) / 2, cy = Float(d) / 2
        let rad = angleDegrees * .pi / 180
        // Inverse mapping. cv2's positive angle turns counterclockwise in
        // y-down image coordinates, so the inverse map uses +angle here (the
        // y-flip already supplies the sign change a y-up derivation expects).
        let ca = cosf(rad), sa = sinf(rad)
        var out = GrayImage(width: d, height: d)
        for y in 0..<d {
            for x in 0..<d {
                let dx = Float(x) - cx, dy = Float(y) - cy
                let sx = ca * dx - sa * dy + cx
                let sy = sa * dx + ca * dy + cy
                let x0 = Int(floorf(sx)), y0 = Int(floorf(sy))
                let tx = sx - Float(x0), ty = sy - Float(y0)
                var acc: Float = 0
                for ky in 0...1 {
                    let yi = y0 + ky
                    if yi < 0 || yi >= d { continue }
                    let wy = ky == 0 ? 1 - ty : ty
                    for kx in 0...1 {
                        let xi = x0 + kx
                        if xi < 0 || xi >= d { continue }
                        let wx = kx == 0 ? 1 - tx : tx
                        acc += src[xi, yi] * wx * wy
                    }
                }
                out[x, y] = acc
            }
        }
        return out
    }

    /// cv2.fillPoly for a single convex polygon, value 1.0 (scanline fill).
    public static func fillPolygon(_ img: inout GrayImage, points: [SIMD2<Float>]) {
        let n = points.count
        guard n >= 3 else { return }
        var minY = Int(floorf(points.map(\.y).min()!))
        var maxY = Int(ceilf(points.map(\.y).max()!))
        minY = max(minY, 0)
        maxY = min(maxY, img.height - 1)
        for y in minY...maxY {
            let yc = Float(y) + 0.0
            var xs: [Float] = []
            for i in 0..<n {
                let a = points[i], b = points[(i + 1) % n]
                if (a.y <= yc && b.y > yc) || (b.y <= yc && a.y > yc) {
                    xs.append(a.x + (yc - a.y) / (b.y - a.y) * (b.x - a.x))
                }
            }
            xs.sort()
            var i = 0
            while i + 1 < xs.count {
                let x0 = max(Int(ceilf(xs[i])), 0)
                let x1 = min(Int(floorf(xs[i + 1])), img.width - 1)
                if x0 <= x1 {
                    for x in x0...x1 { img[x, y] = 1 }
                }
                i += 2
            }
        }
    }

    /// cv2.polylines(LINE_AA, thickness) approximation: stamps soft discs at a
    /// dense spacing along each segment. Only feeds the strokes debug view, so
    /// visual similarity is what matters, not exact AA coverage.
    public static func drawPolyline(
        _ img: inout RGB8Image, points: [SIMD2<Float>], color: SIMD3<UInt8>, thickness: Float
    ) {
        let radius = max(thickness / 2, 0.5)
        let step = max(radius * 0.5, 0.75)
        func stamp(_ p: SIMD2<Float>) {
            let x0 = max(Int(floorf(p.x - radius - 1)), 0)
            let x1 = min(Int(ceilf(p.x + radius + 1)), img.width - 1)
            let y0 = max(Int(floorf(p.y - radius - 1)), 0)
            let y1 = min(Int(ceilf(p.y + radius + 1)), img.height - 1)
            if x0 > x1 || y0 > y1 { return }
            for y in y0...y1 {
                for x in x0...x1 {
                    let d = simd_length(SIMD2(Float(x) - p.x, Float(y) - p.y))
                    let a = min(max(radius + 0.5 - d, 0), 1)
                    if a <= 0 { continue }
                    let old = img.pixel(x, y)
                    let mixed = SIMD3<Float>(Float(old.x), Float(old.y), Float(old.z)) * (1 - a)
                        + SIMD3<Float>(Float(color.x), Float(color.y), Float(color.z)) * a
                    img.setPixel(x, y, SIMD3<UInt8>(UInt8(mixed.x.rounded()), UInt8(mixed.y.rounded()), UInt8(mixed.z.rounded())))
                }
            }
        }
        guard points.count > 1 else {
            if let p = points.first { stamp(p) }
            return
        }
        for i in 0..<(points.count - 1) {
            let a = points[i], b = points[i + 1]
            let len = simd_length(b - a)
            let steps = max(Int(len / step), 1)
            for s in 0...steps {
                stamp(a + (b - a) * (Float(s) / Float(steps)))
            }
        }
    }
}

@inlinable
func simd_length(_ v: SIMD2<Float>) -> Float {
    (v.x * v.x + v.y * v.y).squareRoot()
}
