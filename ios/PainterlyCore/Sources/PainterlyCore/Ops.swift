import Foundation

/// OpenCV-equivalent primitives. Every function documents which cv2 call it
/// mirrors; deviations from OpenCV semantics are bugs, since the Python
/// reference output is the ground truth the port is validated against.
public enum Ops {

    // MARK: - Border handling

    /// BORDER_REFLECT_101 (cv2 default): gfedcb|abcdefgh|gfedcba.
    @inlinable
    public static func reflect101(_ i: Int, _ n: Int) -> Int {
        if n == 1 { return 0 }
        var i = i
        while i < 0 || i >= n {
            if i < 0 { i = -i }
            if i >= n { i = 2 * (n - 1) - i }
        }
        return i
    }

    @inlinable
    public static func clampIndex(_ i: Int, _ n: Int) -> Int {
        min(max(i, 0), n - 1)
    }

    // MARK: - Gaussian blur

    /// cv2.getGaussianKernel for sigma > 0.
    public static func gaussianKernel(sigma: Float, ksize: Int) -> [Float] {
        let c = Float(ksize - 1) / 2
        var k = [Float](repeating: 0, count: ksize)
        var sum: Float = 0
        for i in 0..<ksize {
            let d = Float(i) - c
            k[i] = expf(-d * d / (2 * sigma * sigma))
            sum += k[i]
        }
        for i in 0..<ksize { k[i] /= sum }
        return k
    }

    /// Automatic kernel size for cv2.GaussianBlur(src, (0,0), sigma):
    /// factor is 3 for 8-bit sources, 4 for float sources.
    public static func autoKsize(sigma: Float, depthFactor: Int) -> Int {
        var k = Int((sigma * Float(depthFactor) * 2 + 1).rounded())
        if k % 2 == 0 { k += 1 }
        return max(k, 1)
    }

    /// cv2.GaussianBlur on a float image (ksize=(0,0), BORDER_REFLECT_101).
    public static func gaussianBlur(_ src: GrayImage, sigma: Float, depthFactor: Int = 4) -> GrayImage {
        guard sigma > 0 else { return src }
        let ksize = autoKsize(sigma: sigma, depthFactor: depthFactor)
        let kernel = gaussianKernel(sigma: sigma, ksize: ksize)
        return separableConvolve(src, kernel: kernel)
    }

    static func separableConvolve(_ src: GrayImage, kernel: [Float]) -> GrayImage {
        let w = src.width, h = src.height
        let r = kernel.count / 2
        var tmp = [Float](repeating: 0, count: w * h)
        var out = [Float](repeating: 0, count: w * h)

        src.data.withUnsafeBufferPointer { s in
            tmp.withUnsafeMutableBufferPointer { t in
                for y in 0..<h {
                    let row = y * w
                    for x in 0..<w {
                        var acc: Float = 0
                        for k in 0..<kernel.count {
                            let xi = reflect101(x + k - r, w)
                            acc += s[row + xi] * kernel[k]
                        }
                        t[row + x] = acc
                    }
                }
            }
        }
        tmp.withUnsafeBufferPointer { t in
            out.withUnsafeMutableBufferPointer { o in
                for y in 0..<h {
                    for x in 0..<w {
                        var acc: Float = 0
                        for k in 0..<kernel.count {
                            let yi = reflect101(y + k - r, h)
                            acc += t[yi * w + x] * kernel[k]
                        }
                        o[y * w + x] = acc
                    }
                }
            }
        }
        return GrayImage(width: w, height: h, data: out)
    }

    /// cv2.GaussianBlur on a uint8 RGB image (3-channel, 8-bit kernel factor).
    public static func gaussianBlur(_ src: RGB8Image, sigma: Float) -> RGB8Image {
        guard sigma > 0 else { return src }
        let ksize = autoKsize(sigma: sigma, depthFactor: 3)
        let kernel = gaussianKernel(sigma: sigma, ksize: ksize)
        var out = RGB8Image(width: src.width, height: src.height)
        for c in 0..<3 {
            var ch = GrayImage(width: src.width, height: src.height)
            for i in 0..<(src.width * src.height) {
                ch.data[i] = Float(src.data[i * 3 + c])
            }
            let blurred = separableConvolve(ch, kernel: kernel)
            for i in 0..<(src.width * src.height) {
                out.data[i * 3 + c] = UInt8(min(max(blurred.data[i].rounded(), 0), 255))
            }
        }
        return out
    }

    // MARK: - Sobel

    /// cv2.Sobel ksize=3 (BORDER_REFLECT_101). Returns (gx, gy).
    public static func sobel3(_ src: GrayImage) -> (gx: GrayImage, gy: GrayImage) {
        let w = src.width, h = src.height
        var gx = GrayImage(width: w, height: h)
        var gy = GrayImage(width: w, height: h)
        src.data.withUnsafeBufferPointer { s in
            for y in 0..<h {
                let ym = reflect101(y - 1, h) * w
                let y0 = y * w
                let yp = reflect101(y + 1, h) * w
                for x in 0..<w {
                    let xm = reflect101(x - 1, w)
                    let xp = reflect101(x + 1, w)
                    let a = s[ym + xm], b = s[ym + x], c = s[ym + xp]
                    let d = s[y0 + xm], f = s[y0 + xp]
                    let g = s[yp + xm], hh = s[yp + x], i = s[yp + xp]
                    gx.data[y0 + x] = (c + 2 * f + i) - (a + 2 * d + g)
                    gy.data[y0 + x] = (g + 2 * hh + i) - (a + 2 * b + c)
                }
            }
        }
        return (gx, gy)
    }

    // MARK: - Resize

    /// cv2.resize INTER_AREA for downscale (box integration over source cells).
    /// Falls back to bilinear when scaling up, like OpenCV effectively does.
    public static func resizeArea(_ src: GrayImage, width: Int, height: Int) -> GrayImage {
        if width >= src.width || height >= src.height {
            return resizeBilinear(src, width: width, height: height)
        }
        var out = GrayImage(width: width, height: height)
        let sx = Double(src.width) / Double(width)
        let sy = Double(src.height) / Double(height)
        for y in 0..<height {
            let sy0 = Double(y) * sy, sy1 = Double(y + 1) * sy
            for x in 0..<width {
                let sx0 = Double(x) * sx, sx1 = Double(x + 1) * sx
                var acc = 0.0
                var iy = Int(sy0)
                while Double(iy) < sy1 {
                    let wy = min(sy1, Double(iy + 1)) - max(sy0, Double(iy))
                    guard wy > 0, iy < src.height else { break }
                    var ix = Int(sx0)
                    while Double(ix) < sx1 {
                        let wx = min(sx1, Double(ix + 1)) - max(sx0, Double(ix))
                        guard wx > 0, ix < src.width else { break }
                        acc += Double(src[ix, iy]) * wx * wy
                        ix += 1
                    }
                    iy += 1
                }
                out[x, y] = Float(acc / (sx * sy))
            }
        }
        return out
    }

    public static func resizeArea(_ src: RGB8Image, width: Int, height: Int) -> RGB8Image {
        var out = RGB8Image(width: width, height: height)
        for c in 0..<3 {
            var ch = GrayImage(width: src.width, height: src.height)
            for i in 0..<(src.width * src.height) { ch.data[i] = Float(src.data[i * 3 + c]) }
            let r = resizeArea(ch, width: width, height: height)
            for i in 0..<(width * height) {
                out.data[i * 3 + c] = UInt8(min(max(r.data[i].rounded(), 0), 255))
            }
        }
        return out
    }

    /// cv2.resize INTER_LINEAR: src coord = (dst + 0.5) * scale - 0.5, edge clamped.
    public static func resizeBilinear(_ src: GrayImage, width: Int, height: Int) -> GrayImage {
        var out = GrayImage(width: width, height: height)
        let sx = Float(src.width) / Float(width)
        let sy = Float(src.height) / Float(height)
        for y in 0..<height {
            let fy = (Float(y) + 0.5) * sy - 0.5
            let y0 = Int(floorf(fy)), ty = fy - Float(y0)
            let ya = clampIndex(y0, src.height), yb = clampIndex(y0 + 1, src.height)
            for x in 0..<width {
                let fx = (Float(x) + 0.5) * sx - 0.5
                let x0 = Int(floorf(fx)), tx = fx - Float(x0)
                let xa = clampIndex(x0, src.width), xb = clampIndex(x0 + 1, src.width)
                let top = src[xa, ya] * (1 - tx) + src[xb, ya] * tx
                let bot = src[xa, yb] * (1 - tx) + src[xb, yb] * tx
                out[x, y] = top * (1 - ty) + bot * ty
            }
        }
        return out
    }

    public static func resizeBilinear(_ src: RGB8Image, width: Int, height: Int) -> RGB8Image {
        var out = RGB8Image(width: width, height: height)
        for c in 0..<3 {
            var ch = GrayImage(width: src.width, height: src.height)
            for i in 0..<(src.width * src.height) { ch.data[i] = Float(src.data[i * 3 + c]) }
            let r = resizeBilinear(ch, width: width, height: height)
            for i in 0..<(width * height) {
                out.data[i * 3 + c] = UInt8(min(max(r.data[i].rounded(), 0), 255))
            }
        }
        return out
    }

    /// cv2.resize INTER_CUBIC (Catmull-Rom-style kernel with a = -0.75).
    public static func resizeCubic(_ src: RGB8Image, width: Int, height: Int) -> RGB8Image {
        func cubicWeight(_ t: Float) -> Float {
            let a: Float = -0.75
            let at = abs(t)
            if at <= 1 { return (a + 2) * at * at * at - (a + 3) * at * at + 1 }
            if at < 2 { return a * at * at * at - 5 * a * at * at + 8 * a * at - 4 * a }
            return 0
        }
        var out = RGB8Image(width: width, height: height)
        let sx = Float(src.width) / Float(width)
        let sy = Float(src.height) / Float(height)
        for y in 0..<height {
            let fy = (Float(y) + 0.5) * sy - 0.5
            let y0 = Int(floorf(fy))
            var wy = [Float](repeating: 0, count: 4)
            for k in 0..<4 { wy[k] = cubicWeight(fy - Float(y0 - 1 + k)) }
            for x in 0..<width {
                let fx = (Float(x) + 0.5) * sx - 0.5
                let x0 = Int(floorf(fx))
                var wx = [Float](repeating: 0, count: 4)
                for k in 0..<4 { wx[k] = cubicWeight(fx - Float(x0 - 1 + k)) }
                var acc = SIMD3<Float>.zero
                for ky in 0..<4 {
                    let yi = clampIndex(y0 - 1 + ky, src.height)
                    for kx in 0..<4 {
                        let xi = clampIndex(x0 - 1 + kx, src.width)
                        let p = src.pixel(xi, yi)
                        acc += SIMD3<Float>(Float(p.x), Float(p.y), Float(p.z)) * (wx[kx] * wy[ky])
                    }
                }
                out.setPixel(x, y, SIMD3<UInt8>(
                    UInt8(min(max(acc.x.rounded(), 0), 255)),
                    UInt8(min(max(acc.y.rounded(), 0), 255)),
                    UInt8(min(max(acc.z.rounded(), 0), 255))))
            }
        }
        return out
    }

    /// utils.resize_to_long_side: INTER_AREA downscale, no-op if already smaller.
    public static func resizeToLongSide(_ src: RGB8Image, _ longSide: Int) -> RGB8Image {
        let scale = Double(longSide) / Double(max(src.width, src.height))
        if scale >= 1 { return src }
        let w = Int((Double(src.width) * scale).rounded())
        let h = Int((Double(src.height) * scale).rounded())
        return resizeArea(src, width: w, height: h)
    }

    // MARK: - Bilateral filter

    /// cv2.bilateralFilter(src, d, sigmaColor, sigmaSpace) on uint8 RGB.
    /// Color weight is indexed by the L1 color distance |dr|+|dg|+|db|,
    /// and the neighborhood is the disc of radius d/2 — both OpenCV quirks
    /// that visibly affect posterize boundaries if changed.
    public static func bilateralFilter(_ src: RGB8Image, d: Int, sigmaColor: Float, sigmaSpace: Float) -> RGB8Image {
        let radius = d / 2
        let w = src.width, h = src.height
        let colorCoeff = -0.5 / (sigmaColor * sigmaColor)
        let spaceCoeff = -0.5 / (sigmaSpace * sigmaSpace)

        var colorWeight = [Float](repeating: 0, count: 256 * 3)
        for i in 0..<colorWeight.count {
            colorWeight[i] = expf(Float(i * i) * colorCoeff)
        }

        var offsets: [(dx: Int, dy: Int, w: Float)] = []
        for dy in -radius...radius {
            for dx in -radius...radius {
                let r2 = Float(dx * dx + dy * dy)
                if r2 > Float(radius * radius) { continue }
                offsets.append((dx, dy, expf(r2 * spaceCoeff)))
            }
        }

        var out = RGB8Image(width: w, height: h)
        src.data.withUnsafeBufferPointer { s in
            out.data.withUnsafeMutableBufferPointer { o in
                for y in 0..<h {
                    for x in 0..<w {
                        let ci = (y * w + x) * 3
                        let cr = Int(s[ci]), cg = Int(s[ci + 1]), cb = Int(s[ci + 2])
                        var sumW: Float = 0
                        var acc = SIMD3<Float>.zero
                        for off in offsets {
                            let xi = reflect101(x + off.dx, w)
                            let yi = reflect101(y + off.dy, h)
                            let ni = (yi * w + xi) * 3
                            let nr = Int(s[ni]), ng = Int(s[ni + 1]), nb = Int(s[ni + 2])
                            let cw = colorWeight[abs(nr - cr) + abs(ng - cg) + abs(nb - cb)]
                            let wgt = off.w * cw
                            sumW += wgt
                            acc += SIMD3<Float>(Float(nr), Float(ng), Float(nb)) * wgt
                        }
                        acc /= sumW
                        o[ci] = UInt8(min(max(acc.x.rounded(), 0), 255))
                        o[ci + 1] = UInt8(min(max(acc.y.rounded(), 0), 255))
                        o[ci + 2] = UInt8(min(max(acc.z.rounded(), 0), 255))
                    }
                }
            }
        }
        return out
    }

    // MARK: - Median

    /// cv2.medianBlur ksize=3 on a single-channel 8-bit image (BORDER_REPLICATE).
    public static func medianBlur3x3(_ src: [UInt8], width: Int, height: Int) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: src.count)
        var window = [UInt8](repeating: 0, count: 9)
        for y in 0..<height {
            for x in 0..<width {
                var n = 0
                for dy in -1...1 {
                    let yi = clampIndex(y + dy, height)
                    for dx in -1...1 {
                        let xi = clampIndex(x + dx, width)
                        window[n] = src[yi * width + xi]
                        n += 1
                    }
                }
                window.sort()
                out[y * width + x] = window[4]
            }
        }
        return out
    }

    // MARK: - Statistics

    /// np.percentile with linear interpolation (p in 0...100).
    public static func percentile(_ values: [Float], _ p: Float) -> Float {
        precondition(!values.isEmpty)
        let sorted = values.sorted()
        let idx = Float(sorted.count - 1) * p / 100
        let lo = Int(idx), hi = min(lo + 1, sorted.count - 1)
        let t = idx - Float(lo)
        return sorted[lo] * (1 - t) + sorted[hi] * t
    }

    /// np.quantile (q in 0...1).
    public static func quantile(_ values: [Float], _ q: Float) -> Float {
        percentile(values, q * 100)
    }

    // MARK: - Misc

    @inlinable
    public static func smoothstep(_ e0: Float, _ e1: Float, _ x: Float) -> Float {
        let t = min(max((x - e0) / (e1 - e0 + 1e-8), 0), 1)
        return t * t * (3 - 2 * t)
    }

    /// cv2.COLOR_RGB2GRAY on float input.
    public static func grayFromRGB(_ src: RGB8Image) -> GrayImage {
        var out = GrayImage(width: src.width, height: src.height)
        for i in 0..<(src.width * src.height) {
            let r = Float(src.data[i * 3])
            let g = Float(src.data[i * 3 + 1])
            let b = Float(src.data[i * 3 + 2])
            out.data[i] = (r * 0.299 + g * 0.587 + b * 0.114) / 255
        }
        return out
    }
}
