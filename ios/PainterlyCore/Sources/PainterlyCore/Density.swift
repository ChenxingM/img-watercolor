import Foundation

/// Density map: schedules brushes by how "busy" the image is — small hard
/// brushes on contours and narrow features, large soft brushes in open
/// low-contrast regions. Density = normalize(blur(gradient magnitude) +
/// blur(posterize boundaries)).
public enum Density {

    /// normalize(blur(|grad|) + edgeWeight * blur(posterEdge)) with the two
    /// percentile normalizations (98th of magnitude, 95th of the sum) and clip to 0...1.
    public static func densityMap(
        gx: GrayImage, gy: GrayImage, posterEdge: GrayImage,
        sigma: Float, edgeWeight: Float = 1
    ) -> GrayImage {
        let w = gx.width, h = gx.height
        let n = w * h
        var mag = [Float](repeating: 0, count: n)
        gx.data.withUnsafeBufferPointer { xs in
            gy.data.withUnsafeBufferPointer { ys in
                mag.withUnsafeMutableBufferPointer { m in
                    for i in 0..<n { m[i] = hypotf(xs[i], ys[i]) }
                }
            }
        }

        // Percentile normalization keeps a few extreme gradients from
        // flattening the rest of the map.
        let magScale = Ops.percentile(mag, 98) + 1e-8
        mag.withUnsafeMutableBufferPointer { m in
            for i in 0..<n { m[i] /= magScale }
        }

        let blurredMag = Ops.gaussianBlur(GrayImage(width: w, height: h, data: mag), sigma: sigma)
        let blurredEdge = Ops.gaussianBlur(posterEdge, sigma: sigma)

        var d = [Float](repeating: 0, count: n)
        blurredMag.data.withUnsafeBufferPointer { a in
            blurredEdge.data.withUnsafeBufferPointer { b in
                d.withUnsafeMutableBufferPointer { o in
                    for i in 0..<n { o[i] = a[i] + edgeWeight * b[i] }
                }
            }
        }

        let dScale = Ops.percentile(d, 95) + 1e-8
        d.withUnsafeMutableBufferPointer { o in
            for i in 0..<n { o[i] = min(max(o[i] / dScale, 0), 1) }
        }
        return GrayImage(width: w, height: h, data: d)
    }

    /// Debug view: red = high-density / small-hard-brush regions,
    /// blue = low-density / large-soft-brush regions.
    public static func densityVis(_ density: GrayImage, hardThreshold: Float) -> RGB8Image {
        var out = RGB8Image(width: density.width, height: density.height)
        density.data.withUnsafeBufferPointer { d in
            out.data.withUnsafeMutableBufferPointer { o in
                for i in 0..<d.count {
                    let v = d[i]
                    let j = i * 3
                    if v >= hardThreshold {
                        o[j] = toU8Truncated(v * 255)
                    } else {
                        o[j + 2] = toU8Truncated((1 - v) * 255)
                    }
                }
            }
        }
        return out
    }

    /// sizeMax + (sizeMin - sizeMax) * density^gamma — density maps to brush
    /// radius (high density -> small). gamma < 1 biases mid densities toward
    /// small brushes too, so contours stay tight.
    public static func brushSize(
        at density: Float, sizeMin: Float, sizeMax: Float, gamma: Float = 0.7
    ) -> Float {
        sizeMax + (sizeMin - sizeMax) * powf(density, gamma)
    }

    /// The numpy astype(np.uint8) idiom: truncate toward zero, not round.
    @inline(__always)
    private static func toU8Truncated(_ v: Float) -> UInt8 {
        UInt8(min(max(v, 0), 255))
    }
}
