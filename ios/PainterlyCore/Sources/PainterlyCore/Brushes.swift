import Foundation
import os

/// Built-in brush tip styles. `BrushLibrary.stamp` takes a raw string so that
/// custom tips registered by name work through the same path.
public enum BrushStyle: String, CaseIterable, Sendable {
    case triangle, flat, soft, oil, pastel, charcoal
}

/// Procedurally generated grayscale alpha "stamps": one stroke = the tip
/// stamped repeatedly along the path at fixed spacing, rotated to the local
/// flow direction (same idea as dabbing a Photoshop brush tip; custom tips go
/// through `registerCustom`). Texture convention: stroke direction is +x,
/// brush width spans y.
///
/// Owns the noise cache, base textures and rotated-stamp cache that were
/// module globals in Python. A lock guards all cache state so parallel replay
/// bands can share one library (and its stamps) instead of rebuilding them
/// per thread.
public final class BrushLibrary: @unchecked Sendable {

    private static let angleBins = 24
    private static let baseSize = 96

    private struct NoiseKey: Hashable {
        var name: String
        var width: Int
        var height: Int
        var sigma: Float
    }

    private struct StampKey: Hashable {
        var style: String
        var rad: Int
        var abin: Int
    }

    private var rng = PainterlyRNG(seed: 7)
    private var noiseCache: [NoiseKey: GrayImage] = [:]
    private var baseTextures: [String: GrayImage] = [:]
    private var stampCache: [StampKey: GrayImage] = [:]
    private let lock = OSAllocatedUnfairLock()
    /// Snap big radii to coarse steps (≤ ~4% size error, invisible next to
    /// the ±15% size jitter strokes already carry). Without it a
    /// full-resolution replay caches hundreds of near-duplicate,
    /// megabyte-sized stamps.
    public var quantizeLargeRadii = false

    public init() {}

    /// Registers a grayscale tip (white = paint, values 0...1) under a custom
    /// style name. Non-square tips are zero-padded to a square so downstream
    /// resize/rotate can assume square textures; the tip anchors at top-left.
    public func registerCustom(_ texture: GrayImage, name: String) {
        let s = max(texture.width, texture.height)
        var pad = GrayImage(width: s, height: s)
        texture.data.withUnsafeBufferPointer { src in
            pad.data.withUnsafeMutableBufferPointer { dst in
                for y in 0..<texture.height {
                    for x in 0..<texture.width {
                        dst[y * s + x] = src[y * texture.width + x]
                    }
                }
            }
        }
        let padded = pad
        lock.withLock { baseTextures[name] = padded }
    }

    /// A rotated + scaled brush stamp. The angle is quantized to 24 bins and
    /// the result cached per (style, radius, bin), so repeated dabs along a
    /// stroke cost one dictionary lookup.
    public func stamp(style: String, radius: Float, angle: Float) -> GrayImage {
        let rad: Int = {
            var r = max(2, Int(radius.rounded()))
            if quantizeLargeRadii && r > 48 {
                let q = r / 24
                r = (r / q) * q
            }
            return r
        }()
        let bins = Self.angleBins
        // Python's % is non-negative; Swift's is not, so fold negatives back.
        let raw = Int((angle / .pi * Float(bins)).rounded()) % bins
        let abin = raw < 0 ? raw + bins : raw
        let key = StampKey(style: style, rad: rad, abin: abin)
        return lock.withLock {
            if let cached = stampCache[key] { return cached }

            let base: GrayImage
            if let existing = baseTextures[style] {
                base = existing
            } else {
                let built = baseTexture(style: style, size: Self.baseSize)
                baseTextures[style] = built
                base = built
            }
            let d = rad * 2 + 1
            let tex = Ops.resizeArea(base, width: d, height: d)
            let angDeg = Float(abin) * (180 / Float(bins))
            var result = Raster.rotate(tex, angleDegrees: angDeg)
            if rad < 5 {
                // Very small stamps: blur away aliasing / the blocky look.
                result = Ops.gaussianBlur(result, sigma: 0.6)
            }
            stampCache[key] = result
            return result
        }
    }

    // MARK: - Procedural textures

    /// Band-limited noise. Cached so a style's tip shape stays stable; the
    /// per-stroke variation is added by the caller.
    private func noise(name: String, width: Int, height: Int, sigma: Float) -> GrayImage {
        let key = NoiseKey(name: name, width: width, height: height, sigma: sigma)
        if let cached = noiseCache[key] { return cached }
        var img = GrayImage(width: width, height: height)
        // Sequential row-major fill = numpy's fill order (y outer, x inner).
        img.data.withUnsafeMutableBufferPointer { buf in
            for i in 0..<buf.count { buf[i] = rng.random() }
        }
        img = Ops.gaussianBlur(img, sigma: sigma)
        var lo = Float.greatestFiniteMagnitude
        var hi = -Float.greatestFiniteMagnitude
        for value in img.data {
            lo = min(lo, value)
            hi = max(hi, value)
        }
        let scale = 1 / (hi - lo + 1e-8)
        img.data.withUnsafeMutableBufferPointer { buf in
            for i in 0..<buf.count { buf[i] = (buf[i] - lo) * scale }
        }
        noiseCache[key] = img
        return img
    }

    /// The base brush alpha (float 0...1) at the reference size; stroke
    /// direction = +x. Always soft-edged — alpha decays smoothly instead of a
    /// binary mask: the canvas is low resolution, and upscaled hard edges read
    /// as "blocks" rather than brush strokes.
    private func baseTexture(style: String, size: Int) -> GrayImage {
        let s = size
        let c = Float(s - 1) / 2
        let halfSpan = Float(s) / 2
        var a = GrayImage(width: s, height: s)

        switch style {
        case "soft":
            // Soft round: a Gaussian slightly elongated along the stroke plus
            // a very faint bristle texture — flat fills then keep silky
            // flow-aligned marks where a pure Gaussian would look airbrushed.
            let bristle = noise(name: "soft_bristle", width: 1, height: s, sigma: 1.8)
            a.data.withUnsafeMutableBufferPointer { buf in
                bristle.data.withUnsafeBufferPointer { br in
                    for y in 0..<s {
                        let v = (Float(y) - c) / halfSpan
                        let rowGain = 0.86 + 0.14 * br[y]
                        for x in 0..<s {
                            let u = (Float(x) - c) / halfSpan
                            let core = 0.9 * expf(-(u * u / (2 * 0.42 * 0.42) + v * v / (2 * 0.30 * 0.30)))
                            buf[y * s + x] = core * rowGain
                        }
                    }
                }
            }

        case "flat":
            // Flat brush: narrowly feathered rectangular body + bristle
            // stripes + noisy ragged edges, tapered at both stroke ends.
            let ragged = noise(name: "flat_edge", width: s, height: s, sigma: 3.0)
            let bristle = noise(name: "flat_bristle", width: 1, height: s, sigma: 1.4)
            a.data.withUnsafeMutableBufferPointer { buf in
                ragged.data.withUnsafeBufferPointer { rg in
                    bristle.data.withUnsafeBufferPointer { br in
                        for y in 0..<s {
                            let av = abs((Float(y) - c) / halfSpan)
                            let rowGain = 0.70 + 0.30 * br[y]
                            for x in 0..<s {
                                let au = abs((Float(x) - c) / halfSpan)
                                let bodyV = 1 - Ops.smoothstep(0.58 - rg[y * s + x] * 0.22, 0.88, av)
                                let bodyU = 1 - Ops.smoothstep(0.42, 0.95, au)
                                buf[y * s + x] = bodyV * bodyU * rowGain
                            }
                        }
                    }
                }
            }
            a = Ops.gaussianBlur(a, sigma: Float(s) * 0.010)

        case "triangle":
            // Palette-knife-like triangular tip: solid core, slightly soft edges.
            var tri = GrayImage(width: s, height: s)
            // cv2 takes int32 points, so the float corners truncate toward zero.
            let x0 = Float(Int(c - Float(s) * 0.30))
            let yTop = Float(Int(c - Float(s) * 0.34))
            let yBot = Float(Int(c + Float(s) * 0.34))
            let xTip = Float(Int(c + Float(s) * 0.40))
            let yMid = Float(Int(c))
            Raster.fillPolygon(&tri, points: [
                SIMD2(x0, yTop), SIMD2(x0, yBot), SIMD2(xTip, yMid),
            ])
            let grain = noise(name: "tri_grain", width: s, height: s, sigma: 2.0)
            let blurred = Ops.gaussianBlur(tri, sigma: Float(s) * 0.018)
            a.data.withUnsafeMutableBufferPointer { buf in
                blurred.data.withUnsafeBufferPointer { bl in
                    grain.data.withUnsafeBufferPointer { gr in
                        for i in 0..<buf.count {
                            buf[i] = min(max(bl[i] * 1.25, 0), 1) * (0.85 + 0.15 * gr[i])
                        }
                    }
                }
            }

        case "charcoal":
            let grain = noise(name: "charcoal_grain", width: s, height: s, sigma: 0.9)
            a.data.withUnsafeMutableBufferPointer { buf in
                grain.data.withUnsafeBufferPointer { gr in
                    for y in 0..<s {
                        let v = (Float(y) - c) / halfSpan
                        for x in 0..<s {
                            let u = (Float(x) - c) / halfSpan
                            let r = sqrtf(u * u + v * v)
                            let core = min(max(1.2 - r * 1.35, 0), 1)
                            buf[y * s + x] = core * min(max(gr[y * s + x] * 1.6 - 0.25, 0), 1)
                        }
                    }
                }
            }
            a = Ops.gaussianBlur(a, sigma: Float(s) * 0.012)

        case "pastel":
            let paper = noise(name: "pastel_paper", width: s, height: s, sigma: 1.6)
            a.data.withUnsafeMutableBufferPointer { buf in
                paper.data.withUnsafeBufferPointer { pp in
                    for y in 0..<s {
                        let v = (Float(y) - c) / halfSpan
                        for x in 0..<s {
                            let u = (Float(x) - c) / halfSpan
                            let r = sqrtf(u * u + v * v)
                            let core = powf(min(max(1.35 - r * 1.4, 0), 1), 0.7)
                            buf[y * s + x] = core * (0.35 + 0.65 * Ops.smoothstep(0.30, 0.55, pp[y * s + x]))
                        }
                    }
                }
            }

        case "oil":
            // Oil brush: soft-edged body + bristle grooves for an impasto feel.
            let bristle = noise(name: "oil_bristle", width: 1, height: s, sigma: 1.6)
            a.data.withUnsafeMutableBufferPointer { buf in
                bristle.data.withUnsafeBufferPointer { br in
                    for y in 0..<s {
                        let av = abs((Float(y) - c) / halfSpan)
                        let bodyV = 1 - Ops.smoothstep(0.35, 1.0, av)
                        let rowGain = 0.55 + 0.45 * br[y]
                        for x in 0..<s {
                            let au = abs((Float(x) - c) / halfSpan)
                            let bodyU = 1 - Ops.smoothstep(0.25, 1.0, au)
                            buf[y * s + x] = bodyV * bodyU * rowGain
                        }
                    }
                }
            }

        default:
            preconditionFailure("unknown brush style: \(style)")
        }

        a.data.withUnsafeMutableBufferPointer { buf in
            for i in 0..<buf.count { buf[i] = min(max(buf[i], 0), 1) }
        }
        return a
    }
}
