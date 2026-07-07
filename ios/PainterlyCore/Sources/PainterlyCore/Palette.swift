import Foundation

/// Feature space for palette clustering.
public enum ColorSpace: String, CaseIterable, Codable, Sendable {
    case rgb
    case lab
}

/// Palette quantization, posterize block boundaries, and the two palette
/// visualizations (swatch grid, color-wheel scatter).
public enum Palette {

    /// Clusters the image into `k` colors with K-Means.
    ///
    /// With `space == .lab` the clustering runs in Lab (perceptually more
    /// uniform); the returned palette is RGB either way.
    public static func quantize(
        _ img: RGB8Image, k: Int, space: ColorSpace, rng: inout PainterlyRNG
    ) -> (quantized: RGB8Image, labels: LabelMap, palette: [SIMD3<UInt8>], counts: [Int]) {
        let w = img.width, h = img.height
        let n = w * h
        // Bilateral prefilter squashes hair/texture-level noise first;
        // otherwise the color-region boundaries are all salt-and-pepper specks
        // and never join into clean contour lines.
        let smooth = Ops.bilateralFilter(img, d: 9, sigmaColor: 40, sigmaSpace: 7)

        var points = [SIMD3<Float>](repeating: .zero, count: n)
        smooth.data.withUnsafeBufferPointer { s in
            points.withUnsafeMutableBufferPointer { p in
                if space == .lab {
                    for i in 0..<n {
                        let lab = ColorSpaces.rgbToLab(SIMD3(s[i * 3], s[i * 3 + 1], s[i * 3 + 2]))
                        // cv2 round-trips Lab through a uint8 image, so the
                        // clustering features are whole numbers.
                        p[i] = SIMD3(
                            min(max(lab.x.rounded(), 0), 255),
                            min(max(lab.y.rounded(), 0), 255),
                            min(max(lab.z.rounded(), 0), 255))
                    }
                } else {
                    for i in 0..<n {
                        p[i] = SIMD3(Float(s[i * 3]), Float(s[i * 3 + 1]), Float(s[i * 3 + 2]))
                    }
                }
            }
        }

        let result = KMeans.run(points, k: k, attempts: 3, maxIter: 25, epsilon: 0.5, rng: &rng)
        var labelData = result.labels
        if k <= 255 {
            // 3x3 median over labels acts as a local majority vote: it clears
            // the residual speckles clustering leaves inside flat regions.
            // Only valid while labels fit in a byte, hence the k guard.
            var u8 = [UInt8](repeating: 0, count: n)
            for i in 0..<n { u8[i] = UInt8(labelData[i]) }
            let cleaned = Ops.medianBlur3x3(u8, width: w, height: h)
            for i in 0..<n { labelData[i] = Int32(cleaned[i]) }
        }

        var palette = [SIMD3<UInt8>]()
        palette.reserveCapacity(result.centers.count)
        for c in result.centers {
            // Truncation (not rounding) mirrors NumPy's astype(uint8).
            let t = SIMD3<UInt8>(
                UInt8(min(max(c.x, 0), 255)),
                UInt8(min(max(c.y, 0), 255)),
                UInt8(min(max(c.z, 0), 255)))
            if space == .lab {
                palette.append(ColorSpaces.labToRGB(SIMD3(Float(t.x), Float(t.y), Float(t.z))))
            } else {
                palette.append(t)
            }
        }

        var counts = [Int](repeating: 0, count: k)
        var quantized = RGB8Image(width: w, height: h)
        labelData.withUnsafeBufferPointer { l in
            quantized.data.withUnsafeMutableBufferPointer { q in
                for i in 0..<n {
                    let li = Int(l[i])
                    counts[li] += 1
                    let col = palette[li]
                    q[i * 3] = col.x
                    q[i * 3 + 1] = col.y
                    q[i * 3 + 2] = col.z
                }
            }
        }
        return (quantized, LabelMap(width: w, height: h, data: labelData), palette, counts)
    }

    /// Snaps every pixel to its nearest palette color (squared RGB distance,
    /// first minimum wins). Used to re-pin a smoothly upscaled quantized image
    /// back onto the palette, removing nearest-neighbor mosaic edges.
    public static func applyPalette(_ img: RGB8Image, _ palette: [SIMD3<UInt8>]) -> RGB8Image {
        precondition(!palette.isEmpty)
        let n = img.width * img.height
        let k = palette.count
        var pal = [SIMD3<Int32>](repeating: .zero, count: k)
        for i in 0..<k {
            pal[i] = SIMD3(Int32(palette[i].x), Int32(palette[i].y), Int32(palette[i].z))
        }
        var out = RGB8Image(width: img.width, height: img.height)
        img.data.withUnsafeBufferPointer { s in
            out.data.withUnsafeMutableBufferPointer { o in
                pal.withUnsafeBufferPointer { p in
                    for i in 0..<n {
                        let px = SIMD3(Int32(s[i * 3]), Int32(s[i * 3 + 1]), Int32(s[i * 3 + 2]))
                        var bestD = Int32.max
                        var best = 0
                        for c in 0..<k {
                            let d = p[c] &- px
                            let dist = d.x * d.x &+ d.y * d.y &+ d.z * d.z
                            if dist < bestD {
                                bestD = dist
                                best = c
                            }
                        }
                        let col = palette[best]
                        o[i * 3] = col.x
                        o[i * 3 + 1] = col.y
                        o[i * 3 + 2] = col.z
                    }
                }
            }
        }
        return out
    }

    /// Wherever adjacent pixels have different cluster labels lies a color
    /// block boundary; traces it in the local quantized color on black.
    public static func posterizeEdges(labels: LabelMap, quantized: RGB8Image) -> RGB8Image {
        let w = labels.width, h = labels.height
        var vis = RGB8Image(width: w, height: h)
        labels.data.withUnsafeBufferPointer { l in
            quantized.data.withUnsafeBufferPointer { q in
                vis.data.withUnsafeMutableBufferPointer { v in
                    for y in 0..<h {
                        for x in 0..<w {
                            let i = y * w + x
                            let edge = (x > 0 && l[i] != l[i - 1]) || (y > 0 && l[i] != l[i - w])
                            if edge {
                                v[i * 3] = q[i * 3]
                                v[i * 3 + 1] = q[i * 3 + 1]
                                v[i * 3 + 2] = q[i * 3 + 2]
                            }
                        }
                    }
                }
            }
        }
        return vis
    }

    /// 0/1 mask of label boundaries (pixel differs from left or top neighbor).
    public static func edgeMask(labels: LabelMap) -> GrayImage {
        let w = labels.width, h = labels.height
        var edge = GrayImage(width: w, height: h)
        labels.data.withUnsafeBufferPointer { l in
            edge.data.withUnsafeMutableBufferPointer { e in
                for y in 0..<h {
                    for x in 0..<w {
                        let i = y * w + x
                        if (x > 0 && l[i] != l[i - 1]) || (y > 0 && l[i] != l[i - w]) {
                            e[i] = 1
                        }
                    }
                }
            }
        }
        return edge
    }

    /// Swatch grid: small squares sorted by hue band, then by brightness.
    public static func paletteSwatch(
        _ palette: [SIMD3<UInt8>], cell: Int = 22, cols: Int = 12
    ) -> RGB8Image {
        let k = palette.count
        var hueBand = [Int](repeating: 0, count: k)
        var lum = [Float](repeating: 0, count: k)
        for i in 0..<k {
            let hsv = ColorSpaces.rgbToHSV(palette[i])
            // cv2's 8-bit hue is an integer in 0...180; band by 30-degree
            // (H unit) steps like the reference's `hue // 30`.
            hueBand[i] = Int(min(max(hsv.x.rounded(), 0), 255)) / 30
            lum[i] = Float(palette[i].x) * 0.299
                + Float(palette[i].y) * 0.587
                + Float(palette[i].z) * 0.114
        }
        // np.lexsort((-luminance, hue // 30)): hue band ascending is primary,
        // brightness descending secondary; full ties keep palette order.
        var order = Array(0..<k)
        order.sort { a, b in
            if hueBand[a] != hueBand[b] { return hueBand[a] < hueBand[b] }
            if lum[a] != lum[b] { return lum[a] > lum[b] }
            return a < b
        }
        let rows = (k + cols - 1) / cols
        var out = RGB8Image(width: cols * cell, height: rows * cell, fill: 45)
        for (i, idx) in order.enumerated() {
            let r = i / cols, c = i % cols
            let col = palette[idx]
            let yLo = r * cell + 1, yHi = (r + 1) * cell - 1
            let xLo = c * cell + 1, xHi = (c + 1) * cell - 1
            guard yLo < yHi, xLo < xHi else { continue }
            for y in yLo..<yHi {
                for x in xLo..<xHi {
                    out.setPixel(x, y, col)
                }
            }
        }
        return out
    }

    /// Color-wheel scatter: an outer hue ring, with each palette color placed
    /// at (hue -> angle, saturation -> radius) and dot area proportional to
    /// its share of pixels.
    public static func colorWheel(
        _ palette: [SIMD3<UInt8>], counts: [Int], size: Int = 360
    ) -> RGB8Image {
        var out = RGB8Image(width: size, height: size, fill: 45)
        let cx = Double(size) / 2, cy = Double(size) / 2
        let rOuter = Double(size) * 0.46
        let rRing = Double(size) * 0.035

        // The ring only ever shows the 180 quantized cv2 hues, so build a LUT
        // instead of converting HSV per pixel.
        var lut = [SIMD3<UInt8>](repeating: .zero, count: 180)
        for hue in 0..<180 { lut[hue] = ColorSpaces.hsvToRGB(SIMD3(Float(hue), 255, 255)) }

        let rMin = rOuter - rRing
        out.data.withUnsafeMutableBufferPointer { o in
            for y in 0..<size {
                let dy = Double(y) - cy
                for x in 0..<size {
                    let dx = Double(x) - cx
                    let rr = (dx * dx + dy * dy).squareRoot()
                    guard rr > rMin && rr < rOuter else { continue }
                    // Math-convention angle (counterclockwise, y up) so the
                    // ring reads like a textbook color wheel; cv2 hue is the
                    // angle halved to fit 0...180.
                    let ang = (atan2(-dy, dx) * 180 / .pi + 360)
                        .truncatingRemainder(dividingBy: 360)
                    let col = lut[Int(ang / 2)]
                    let i = (y * size + x) * 3
                    o[i] = col.x
                    o[i + 1] = col.y
                    o[i + 2] = col.z
                }
            }
        }

        let total = counts.reduce(0, +)
        let rInner = rOuter - rRing * 2
        for i in 0..<min(palette.count, counts.count) {
            let hsv = ColorSpaces.rgbToHSV(palette[i])
            let hue = Double(min(max(hsv.x.rounded(), 0), 255))
            let sat = Double(min(max(hsv.y.rounded(), 0), 255))
            let theta = hue * 2 * .pi / 180
            let radius = sat / 255 * rInner
            let px = Int(cx + radius * cos(theta))
            let py = Int(cy - radius * sin(theta))
            let share = total > 0 ? Double(counts[i]) / Double(total) : 0
            let pr = max(2, Int(share.squareRoot() * Double(size) * 0.12))
            fillCircleAA(&out, cx: px, cy: py, radius: pr, color: palette[i])
        }
        return out
    }

    /// cv2.circle(..., LINE_AA, thickness=-1) stand-in: coverage falls off
    /// linearly across the last pixel of the radius. Exact cv2 AA coverage is
    /// not needed; this only feeds palette visualizations.
    private static func fillCircleAA(
        _ img: inout RGB8Image, cx: Int, cy: Int, radius: Int, color: SIMD3<UInt8>
    ) {
        let w = img.width, h = img.height
        let r = Float(radius)
        let x0 = max(cx - radius - 1, 0), x1 = min(cx + radius + 1, w - 1)
        let y0 = max(cy - radius - 1, 0), y1 = min(cy + radius + 1, h - 1)
        guard x0 <= x1, y0 <= y1 else { return }
        let cf = SIMD3<Float>(Float(color.x), Float(color.y), Float(color.z))
        img.data.withUnsafeMutableBufferPointer { o in
            for y in y0...y1 {
                let fy = Float(y - cy)
                for x in x0...x1 {
                    let fx = Float(x - cx)
                    let d = (fx * fx + fy * fy).squareRoot()
                    let a = min(max(r + 0.5 - d, 0), 1)
                    if a <= 0 { continue }
                    let i = (y * w + x) * 3
                    let old = SIMD3<Float>(Float(o[i]), Float(o[i + 1]), Float(o[i + 2]))
                    let mixed = old * (1 - a) + cf * a
                    o[i] = UInt8(min(max(mixed.x.rounded(), 0), 255))
                    o[i + 1] = UInt8(min(max(mixed.y.rounded(), 0), 255))
                    o[i + 2] = UInt8(min(max(mixed.z.rounded(), 0), 255))
                }
            }
        }
    }
}
