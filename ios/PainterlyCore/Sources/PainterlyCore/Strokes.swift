import Foundation

/// Stroke planning and stamp-based painting, organized like a hand-painted oil:
///
///  1. strokes "flow" along the direction field — a polyline is traced both
///     ways from each seed;
///  2. the whole batch is painted dark-to-light, so light always stacks on
///     dark (block in the shadows first, then lift the lights);
///  3. colors come from the quantized target and stroke shapes are implicitly
///     bounded by its posterize edges (tracing stops at a color jump);
///  4. density picks brush size and hardness, and some strokes borrow color
///     from the side.

public enum BrushTier: String, Sendable { case hard, standard, soft }

public struct Stroke: Sendable {
    /// Polyline vertices as (x, y).
    public var points: [SIMD2<Float>]
    /// Float RGB 0...1.
    public var color: SIMD3<Float>
    public var radius: Float
    public var style: String
    public var opacity: Float
    /// Flow-field angle at the seed: a single-stamp stroke has no run
    /// direction to measure, so this is the fallback stamp angle.
    public var angle0: Float
    public var tag: BrushTier
    /// Luminance of the initial color, cached as the draw-order sort key.
    public var lum: Float
    /// Wet-mixed color as painted on the preview canvas. Replays that use it
    /// skip re-sampling the developing canvas, which unlocks parallel
    /// rendering; `color` stays pristine so wet can also be recomputed.
    public var resolvedColor: SIMD3<Float>? = nil

    public init(
        points: [SIMD2<Float>], color: SIMD3<Float>, radius: Float, style: String,
        opacity: Float, angle0: Float = 0, tag: BrushTier = .soft
    ) {
        self.points = points
        self.color = color
        self.radius = radius
        self.style = style
        self.opacity = opacity
        self.angle0 = angle0
        self.tag = tag
        self.lum = luminance(color)
    }
}

public final class PaintEngine {
    /// Mutable so pipeline closures (e.g. size jitter) can draw from the same
    /// stream that seeds the stroke grid.
    public var rng: PainterlyRNG

    private let target: RGBImage
    private let theta: GrayImage
    private let coherence: GrayImage
    private let density: GrayImage
    private let brushes: BrushLibrary
    private let w: Int
    private let h: Int

    /// target: quantized float 0...1 image at painting resolution;
    /// theta/coherence/density: direction field, coherence, and density maps
    /// at the same resolution.
    public init(
        target: RGBImage, theta: GrayImage, coherence: GrayImage,
        density: GrayImage, rng: PainterlyRNG, brushes: BrushLibrary
    ) {
        self.target = target
        self.theta = theta
        self.coherence = coherence
        self.density = density
        self.rng = rng
        self.brushes = brushes
        self.w = target.width
        self.h = target.height
    }

    private func dirAt(_ x: Float, _ y: Float) -> (ux: Float, uy: Float) {
        let th = theta[Int(x), Int(y)]
        return (cosf(th), sinf(th))
    }

    /// Walks a polyline both ways from the seed along the flow field. The
    /// field is π-periodic, so every step flips its direction onto the side
    /// of the previous one — otherwise the trace would double back on itself.
    /// Stops on a target-color jump (≈ crossing a posterize boundary, tested
    /// against the seed color) or on leaving the image.
    public func trace(
        x0: Float, y0: Float, radius: Float, color: SIMD3<Float>,
        maxLenFactor: Float = 3, colorTol: Float = 0.10
    ) -> [SIMD2<Float>] {
        let step = max(1.5, radius * 0.4)
        let maxSteps = max(2, Int(radius * maxLenFactor / step))
        var pts: [SIMD2<Float>] = [SIMD2(x0, y0)]
        for direction: Float in [1, -1] {
            var cx = x0, cy = y0
            var (dx, dy) = dirAt(x0, y0)
            dx *= direction
            dy *= direction
            for _ in 0..<(maxSteps / 2) {
                var (ux, uy) = dirAt(cx, cy)
                if ux * dx + uy * dy < 0 {
                    ux = -ux
                    uy = -uy
                }
                cx += ux * step
                cy += uy * step
                guard cx >= 0, cx < Float(w), cy >= 0, cy < Float(h) else { break }
                let diff = target.pixel(Int(cx), Int(cy)) - color
                if simd_lengthSquared(diff).squareRoot() > colorTol { break }
                if direction > 0 {
                    pts.append(SIMD2(cx, cy))
                } else {
                    pts.insert(SIMD2(cx, cy), at: 0)
                }
                dx = ux
                dy = uy
            }
        }
        return pts
    }

    /// Scatters seeds on a jittered grid and traces a stroke from each (no
    /// painting yet). sizeOf(density) -> radius, styleOf(density) -> brush
    /// name, mask limits the seeded area (> 0.5 = allowed), tagOf(density) ->
    /// tier for the debug view and opacity range.
    public func makeStrokes(
        spacing: Float, sizeOf: (Float) -> Float, styleOf: (Float) -> String,
        mask: GrayImage? = nil, sideSampleProb: Float = 0.3, jitter: Float = 0.5,
        tagOf: ((Float) -> BrushTier)? = nil, maxLenFactor: Float = 3
    ) -> [Stroke] {
        var strokes: [Stroke] = []
        for gy in stride(from: spacing / 2, to: Float(h), by: spacing) {
            for gx in stride(from: spacing / 2, to: Float(w), by: spacing) {
                let x = gx + rng.uniform(-1, 1) * spacing * jitter
                let y = gy + rng.uniform(-1, 1) * spacing * jitter
                let xi = Int(min(max(x, 0), Float(w - 1)))
                let yi = Int(min(max(y, 0), Float(h - 1)))
                let d = density[xi, yi]
                if let mask, !(mask[xi, yi] > 0.5) { continue }
                let radius = sizeOf(d)
                var color = target.pixel(xi, yi)

                // Mimic a painter borrowing color from the neighboring patch:
                // some strokes blend in a sample taken perpendicular to the
                // flow direction.
                if rng.random() < sideSampleProb {
                    let (ux, uy) = dirAt(Float(xi), Float(yi))
                    let off = radius * 1.2 * (rng.random() < 0.5 ? 1 : -1)
                    let sx = Int(min(max(Float(xi) - uy * off, 0), Float(w - 1)))
                    let sy = Int(min(max(Float(yi) + ux * off, 0), Float(h - 1)))
                    color = color * 0.6 + target.pixel(sx, sy) * 0.4
                }

                // Trace against the unmixed seed color: the stop test must see
                // the posterize cell the seed sits in, not the blended paint.
                let pts = trace(
                    x0: Float(xi), y0: Float(yi), radius: radius,
                    color: target.pixel(xi, yi), maxLenFactor: maxLenFactor)
                let tag = tagOf?(d) ?? .soft
                // Hard brushes must bite into contours, so opacity runs high;
                // soft ones stay lower so layered color can mix.
                let range: (lo: Float, hi: Float)
                switch tag {
                case .hard: range = (0.90, 1.0)
                case .standard: range = (0.82, 0.96)
                case .soft: range = (0.75, 0.92)
                }
                strokes.append(Stroke(
                    points: pts, color: color, radius: radius, style: styleOf(d),
                    opacity: rng.uniform(range.lo, range.hi),
                    angle0: theta[xi, yi], tag: tag))
            }
        }
        return strokes
    }

    /// Stamps the strokes dark-to-light (oil-painting order: darks underneath,
    /// lights on top). `wet` is the fraction of existing canvas color a stroke
    /// picks up as it lands, which lets neighboring strokes bleed into each
    /// other. The wet-mixed color is recorded into `resolvedColor` (the
    /// original `color` stays pristine) so replays can run feed-forward;
    /// `scale` maps stroke coordinates and radii to canvas pixels.
    /// Returns false if shouldContinue aborted the pass.
    @discardableResult
    public static func render(
        canvas: inout RGBImage, strokes: inout [Stroke], wet: Float, brushes: BrushLibrary,
        onStroke: ((Int, RGBImage) -> Void)? = nil, scale: Float = 1,
        assumeSorted: Bool = false, shouldContinue: (() -> Bool)? = nil
    ) -> Bool {
        let h = canvas.height, w = canvas.width
        // Index tiebreak keeps equal-luminance strokes in insertion order
        // (Swift's sort is not stable).
        let order = assumeSorted ? Array(strokes.indices) : strokes.indices.sorted {
            strokes[$0].lum != strokes[$1].lum
                ? strokes[$0].lum < strokes[$1].lum
                : $0 < $1
        }
        for (i, si) in order.enumerated() {
            if i % 256 == 0, let sc = shouldContinue, !sc() { return false }
            let st = strokes[si]
            var color = st.color
            if wet > 0 {
                let mid = st.points[st.points.count / 2]
                let mx = Int(min(max(mid.x * scale, 0), Float(w - 1)))
                let my = Int(min(max(mid.y * scale, 0), Float(h - 1)))
                let under = canvas.pixel(mx, my)
                color = color * (1 - wet) + under * wet
            }
            strokes[si].resolvedColor = color
            canvas.data.withUnsafeMutableBufferPointer { buf in
                drawStroke(
                    into: buf, width: w, height: h, st, color: color,
                    scale: scale, brushes: brushes, rows: 0..<h)
            }
            onStroke?(i, canvas)
        }
        return true
    }

    /// Feed-forward replay of pre-resolved strokes, restricted to a row band.
    /// Bands over disjoint rows can run in parallel: with wet mixing already
    /// baked into resolvedColor there are no reads of the developing canvas,
    /// and every pixel still receives its stamps in the original order.
    static func renderResolvedBand(
        into buf: UnsafeMutableBufferPointer<Float>, width: Int, height: Int,
        strokes: [Stroke], scale: Float, brushes: BrushLibrary, rows: Range<Int>,
        shouldContinue: (() -> Bool)? = nil, onStroke: (() -> Void)? = nil
    ) {
        for (i, st) in strokes.enumerated() {
            if i % 64 == 0, let sc = shouldContinue, !sc() { return }
            // Cheap band cull: most strokes touch one or two bands, so the
            // stamp-placement walk shouldn't run in the bands they miss.
            var minY = Float.greatestFiniteMagnitude
            var maxY = -Float.greatestFiniteMagnitude
            for pt in st.points {
                minY = min(minY, pt.y)
                maxY = max(maxY, pt.y)
            }
            let pad = st.radius * scale + 2
            if (maxY * scale + pad) < Float(rows.lowerBound)
                || (minY * scale - pad) >= Float(rows.upperBound) {
                onStroke?()
                continue
            }
            drawStroke(
                into: buf, width: width, height: height, st,
                color: st.resolvedColor ?? st.color,
                scale: scale, brushes: brushes, rows: rows)
            onStroke?()
        }
    }

    private static func drawStroke(
        into c: UnsafeMutableBufferPointer<Float>, width w: Int, height h: Int,
        _ st: Stroke, color: SIMD3<Float>,
        scale: Float, brushes: BrushLibrary, rows: Range<Int>
    ) {
        let pts = scale == 1 ? st.points : st.points.map { $0 * scale }
        let radius = st.radius * scale
        let spacing = max(1, radius * 0.25)

        // Resample stamp centers at fixed arc spacing along the polyline.
        var stampPts: [SIMD2<Float>] = [pts[0]]
        var acc: Float = 0
        for i in 0..<(pts.count - 1) {
            var p0 = pts[i]
            let p1 = pts[i + 1]
            var seg = simd_length(p1 - p0)
            while acc + seg >= spacing {
                let t = (spacing - acc) / seg
                p0 += (p1 - p0) * t
                seg = simd_length(p1 - p0)
                stampPts.append(p0)
                acc = 0
            }
            acc += seg
        }

        let n = stampPts.count
        // Taper toward both ends (touch-down / lift-off), fullest in the
        // middle; hard brushes taper least.
        let floorAlpha: Float
        switch st.tag {
        case .hard: floorAlpha = 0.85
        case .standard: floorAlpha = 0.65
        case .soft: floorAlpha = 0.50
        }
        for (j, p) in stampPts.enumerated() {
            let ang: Float
            if n > 1 {
                let k = min(j, n - 2)
                let dv = stampPts[k + 1] - stampPts[k]
                ang = atan2f(dv.y, dv.x)
            } else {
                ang = st.angle0
            }
            let t = n > 1 ? Float(j) / Float(n - 1) : 0.5
            let envelope = floorAlpha + (1 - floorAlpha) * powf(sinf(Float.pi * t), 0.7)
            let stamp = brushes.stamp(style: st.style, radius: radius, angle: -ang)
            let op = st.opacity * envelope
            let d = stamp.width
            // Half-even rounding: stamp placement follows Python round().
            let x0 = Int(p.x.rounded(.toNearestOrEven)) - d / 2
            let y0 = Int(p.y.rounded(.toNearestOrEven)) - d / 2
            let x1 = x0 + d, y1 = y0 + d
            let sx0 = max(0, -x0)
            // The band clip composes with the canvas-edge clip: rows outside
            // [rows.lowerBound, rows.upperBound) belong to another worker.
            let sy0 = max(max(0, -y0), rows.lowerBound - y0)
            let sx1 = d - max(0, x1 - w)
            let sy1 = min(d - max(0, y1 - h), rows.upperBound - y0)
            if sx1 <= sx0 || sy1 <= sy0 { continue }
            let cx0 = max(0, x0)
            stamp.data.withUnsafeBufferPointer { a in
                for sy in sy0..<sy1 {
                    let aRow = sy * d
                    let cRow = ((y0 + sy) * w + cx0 - sx0) * 3
                    for sx in sx0..<sx1 {
                        let alpha = a[aRow + sx] * op
                        let ci = cRow + sx * 3
                        c[ci] = c[ci] * (1 - alpha) + color.x * alpha
                        c[ci + 1] = c[ci + 1] * (1 - alpha) + color.y * alpha
                        c[ci + 2] = c[ci + 2] * (1 - alpha) + color.z * alpha
                    }
                }
            }
        }
    }
}

/// Stroke-plan debug view: each stroke drawn as a polyline, colored by brush
/// tier (red = hard/contour, green = standard, blue = soft/fill).
public func renderDebug(height: Int, width: Int, strokes: [Stroke], scale: Int = 2) -> RGB8Image {
    var img = RGB8Image(width: width * scale, height: height * scale, fill: 30)
    let order = strokes.indices.sorted {
        strokes[$0].lum != strokes[$1].lum
            ? strokes[$0].lum < strokes[$1].lum
            : $0 < $1
    }
    for si in order {
        let st = strokes[si]
        // Vertices truncate to whole pixels, matching the reference's
        // integer-point polylines.
        let pts = st.points.map {
            SIMD2(Float(Int($0.x * Float(scale))), Float(Int($0.y * Float(scale))))
        }
        let thick = max(1, Int(st.radius * 0.5 * Float(scale)))
        let color: SIMD3<UInt8>
        switch st.tag {
        case .hard: color = SIMD3(235, 60, 50)
        case .standard: color = SIMD3(70, 215, 90)
        case .soft: color = SIMD3(65, 90, 240)
        }
        Raster.drawPolyline(&img, points: pts, color: color, thickness: Float(thick))
    }
    return img
}

/// Replays already-generated stroke layers onto a larger canvas (for
/// full-resolution output). Unlike interpolated upscaling, every stamp is
/// resampled at the target resolution, so stroke edges keep a clean soft
/// falloff. layers are painted in order. outHeight/outWidth pin an exact
/// output size (e.g. the source photo's); omitted, the size rounds from scale.
public func renderAtScale(
    layers: [(strokes: [Stroke], wet: Float)], canvasHeight: Int, canvasWidth: Int,
    baseColor: SIMD3<Float>, scale: Float, outHeight: Int? = nil, outWidth: Int? = nil,
    brushes: BrushLibrary, onStroke: ((Int, RGBImage) -> Void)? = nil
) -> RGBImage {
    let oh = outHeight ?? Int((Float(canvasHeight) * scale).rounded(.toNearestOrEven))
    let ow = outWidth ?? Int((Float(canvasWidth) * scale).rounded(.toNearestOrEven))
    var canvas = RGBImage(width: ow, height: oh, fill: baseColor)
    for layer in layers {
        var strokes = layer.strokes
        PaintEngine.render(
            canvas: &canvas, strokes: &strokes, wet: layer.wet,
            brushes: brushes, onStroke: onStroke, scale: scale)
    }
    return canvas
}
