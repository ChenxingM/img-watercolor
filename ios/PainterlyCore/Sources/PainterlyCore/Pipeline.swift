import Foundation
import Accelerate
import os

/// All tunables of the render pipeline, mirroring the Python PARAMS_DEFAULT
/// (the reference implementation this port must stay in lockstep with).
/// The three resolutions mean: `pixels` = color/shape summarization (small on
/// purpose — the painter squinting), `resolution` = the low-res canvas painted
/// on and later upscaled (soft anti-aliased stroke edges are the core of the
/// look), `outLong` = final interpolated output size.
public struct PipelineParams: Hashable, Codable, Sendable {
    public var pixels = 96
    public var resolution = 360
    public var palette = 36
    public var colorSpace: ColorSpace = .rgb
    public var posterizeBlur: Float = 2
    public var normalBlur: Float = 8
    public var brushSize: Float = 15
    public var brushLength: Float = 3
    public var hardBrush = "triangle"
    public var standardBrush = "flat"
    public var softBrush = "soft"
    public var strokesScale: Float = 1
    /// Density quantiles, not fixed thresholds: hair-like high-frequency
    /// images would otherwise classify almost every pixel as hard-brush.
    public var hardQuantile: Float = 0.85
    public var standardQuantile: Float = 0.55
    public var sideSampleProb: Float = 0.3
    public var wet: Float = 0.18
    public var saturation: Float = 1.15
    public var outLong = 1080
    public var seed: UInt64 = 42

    public init() {}
}

/// Pipeline stage identifiers, in emission order. Raw values match the Python
/// stage file names so outputs stay comparable across implementations.
public enum PipelineStage: String, CaseIterable, Sendable {
    case original = "1_original"
    case quantized = "2_quantized"
    case posterizeEdges = "3_posterize_edges"
    case grayBlur = "4_gray_blur"
    case normalMap = "5_normal_map"
    case flowMap = "6_flow_map"
    case density = "density"
    case paletteSwatch = "palette_swatch"
    case colorWheel = "color_wheel"
    case strokesDebug = "7_strokes_debug"
    case painting = "8_painting"
}

/// Strokes in draw order (dark-to-light within the layer) with wet-mixed
/// colors resolved, ready for feed-forward replay at any resolution.
public struct StrokeLayer: Sendable {
    public var strokes: [Stroke]
    public var wet: Float
}

public struct PipelineResult: Sendable {
    public var strokeCount: Int
    public var stages: [PipelineStage: RGB8Image]
    public var finalImage: RGB8Image
    public var layers: [StrokeLayer]
    public var canvasWidth: Int
    public var canvasHeight: Int
    public var baseColor: SIMD3<Float>
    public var paletteColors: [SIMD3<UInt8>]
}

/// Re-renders of the same photo cache their parameter-independent
/// intermediates here: scrubbing a brush slider must not re-run K-Means or
/// the flow analysis, whose inputs didn't change. Each cache slot is keyed by
/// exactly the parameters that feed that stage.
///
/// Thread-safety: the app cancels an in-flight render cooperatively, so a new
/// run can briefly overlap the dying one. The lock only guards cache slots;
/// overlapping runs may duplicate a computation but never corrupt one.
public final class PipelineSession: @unchecked Sendable {

    public let input: RGB8Image

    private struct QuantKey: Equatable {
        var pixels: Int
        var palette: Int
        var colorSpace: ColorSpace
        var posterizeBlur: Float
        var seed: UInt64
    }
    private struct QuantData {
        var quant: RGB8Image
        var pal: [SIMD3<UInt8>]
        var counts: [Int]
        var poster: RGB8Image
        var pedge: GrayImage
        var swatch: RGB8Image
        var wheel: RGB8Image
    }

    private struct FlowKey: Equatable {
        var resolution: Int
        var normalBlur: Float
    }
    private struct FlowData {
        var cw: Int
        var ch: Int
        var gx: GrayImage
        var gy: GrayImage
        var theta: GrayImage
        var coh: GrayImage
        var grayVis: RGB8Image
        var nmap: RGB8Image
        var fmap: RGB8Image
    }

    private struct DensityKey: Equatable {
        var quant: QuantKey
        var flow: FlowKey
    }
    private struct DensityData {
        var dens: GrayImage
        var densSorted: [Float]
    }

    private let lock = OSAllocatedUnfairLock()
    private var quantCache: (QuantKey, QuantData)?
    private var flowCache: (FlowKey, FlowData)?
    private var densityCache: (DensityKey, DensityData)?

    public init(input: RGB8Image) {
        self.input = input
    }

    /// Runs the photo → painting pipeline, reusing cached stages when their
    /// input parameters are unchanged.
    /// - onStage: fires as soon as each intermediate image exists (live UI).
    /// - onPaintProgress: throttled painting progress with a canvas snapshot
    ///   (~120 over the whole paint; also the replay frame source).
    /// - shouldContinue: polled between stages and every few hundred strokes;
    ///   returning false abandons the render (parameter scrubbing cancels
    ///   in-flight work without waiting for a full pass).
    public func run(
        params p: PipelineParams = PipelineParams(),
        brushes: BrushLibrary = BrushLibrary(),
        onStage: ((PipelineStage, RGB8Image) -> Void)? = nil,
        onPaintProgress: ((Float, RGB8Image) -> Void)? = nil,
        shouldContinue: (() -> Bool)? = nil
    ) -> PipelineResult? {
        let benchClock = ContinuousClock()
        var benchLast = benchClock.now
        func bench(_ label: String) {
            let now = benchClock.now
            let secs = Double((now - benchLast) / .seconds(1))
            if ProcessInfo.processInfo.environment["PAINTERLY_BENCH"] != nil {
                print("[bench] \(label.padding(toLength: 14, withPad: " ", startingAt: 0)) \(String(format: "%.3f", secs))s")
            }
            benchLast = now
        }
        var stages: [PipelineStage: RGB8Image] = [:]
        func stage(_ s: PipelineStage, _ img: RGB8Image) {
            stages[s] = img
            onStage?(s, img)
        }
        func cancelled() -> Bool { shouldContinue.map { !$0() } ?? false }

        stage(.original, input)
        bench("start")

        // Summarize: tiny + blurred + quantized. Shapes and colors are
        // deliberately destroyed here; every later stage samples this.
        let quantKey = QuantKey(
            pixels: p.pixels, palette: p.palette, colorSpace: p.colorSpace,
            posterizeBlur: p.posterizeBlur, seed: p.seed)
        var quantData = lock.withLock { quantCache?.0 == quantKey ? quantCache?.1 : nil }
        if quantData == nil {
            // The quantizer draws from its own stream: sharing one RNG with
            // the stroke stages would shift every stroke whenever a cache hit
            // skips K-Means, making output depend on cache state.
            var qrng = PainterlyRNG(seed: p.seed)
            var small = Ops.resizeToLongSide(input, p.pixels)
            if p.posterizeBlur > 0 {
                small = Ops.gaussianBlur(small, sigma: p.posterizeBlur)
            }
            let (quant, labels, pal, counts) = Palette.quantize(
                small, k: p.palette, space: p.colorSpace, rng: &qrng)
            let data = QuantData(
                quant: quant,
                pal: pal,
                counts: counts,
                poster: Palette.posterizeEdges(labels: labels, quantized: quant),
                pedge: Palette.edgeMask(labels: labels),
                swatch: Palette.paletteSwatch(pal),
                wheel: Palette.colorWheel(pal, counts: counts))
            lock.withLock { quantCache = (quantKey, data) }
            quantData = data
        }
        guard let q = quantData else { return nil }
        stage(.quantized, q.quant)
        stage(.posterizeEdges, q.poster)
        bench("quantize")
        if cancelled() { return nil }

        // Orientation field at canvas resolution.
        let flowKey = FlowKey(resolution: p.resolution, normalBlur: p.normalBlur)
        var flowData = lock.withLock { flowCache?.0 == flowKey ? flowCache?.1 : nil }
        if flowData == nil {
            let ana = Ops.resizeToLongSide(input, p.resolution)
            var gray = Ops.grayFromRGB(ana)
            gray = Ops.gaussianBlur(gray, sigma: max(0.5, p.normalBlur))
            let (gx, gy) = FlowMap.gradients(gray)
            let (theta, coh) = FlowMap.flowField(
                gx: gx, gy: gy, smoothSigma: max(2, Float(p.resolution) * 0.02))
            var grayVis = RGB8Image(width: gray.width, height: gray.height)
            for i in 0..<gray.data.count {
                let v = UInt8(min(max(gray.data[i] * 255, 0), 255))
                grayVis.data[i * 3] = v
                grayVis.data[i * 3 + 1] = v
                grayVis.data[i * 3 + 2] = v
            }
            let data = FlowData(
                cw: ana.width, ch: ana.height, gx: gx, gy: gy,
                theta: theta, coh: coh, grayVis: grayVis,
                nmap: FlowMap.normalMap(gx: gx, gy: gy),
                fmap: FlowMap.flowMapVis(theta: theta, coherence: coh))
            lock.withLock { flowCache = (flowKey, data) }
            flowData = data
        }
        guard let f = flowData else { return nil }
        let cw = f.cw, ch = f.ch
        stage(.grayBlur, f.grayVis)
        stage(.normalMap, f.nmap)
        stage(.flowMap, f.fmap)
        bench("flow")
        if cancelled() { return nil }

        let densityKey = DensityKey(quant: quantKey, flow: flowKey)
        var densityData = lock.withLock { densityCache?.0 == densityKey ? densityCache?.1 : nil }
        if densityData == nil {
            let peAna = Ops.resizeBilinear(q.pedge, width: cw, height: ch)
            let dens = Density.densityMap(
                gx: f.gx, gy: f.gy, posterEdge: peAna,
                sigma: max(2, Float(p.resolution) * 0.03))
            // One sort feeds all the quantile thresholds.
            var densSorted = dens.data
            vDSP_vsort(&densSorted, vDSP_Length(densSorted.count), 1)
            let data = DensityData(dens: dens, densSorted: densSorted)
            lock.withLock { densityCache = (densityKey, data) }
            densityData = data
        }
        guard let d = densityData else { return nil }
        let dens = d.dens
        let hardT = Ops.percentileOfSorted(d.densSorted, p.hardQuantile * 100)
        let stdT = Ops.percentileOfSorted(d.densSorted, p.standardQuantile * 100)
        let detailT = Ops.percentileOfSorted(d.densSorted, 75)
        stage(.density, Density.densityVis(dens, hardThreshold: hardT))
        stage(.paletteSwatch, q.swatch)
        stage(.colorWheel, q.wheel)
        bench("density+vis")
        if cancelled() { return nil }

        // Paint target: the quantized image upscaled to canvas size. Bilinear
        // upscaling invents in-between colors along cell borders, so re-snap
        // every pixel to the palette to restore clean posterize cells.
        var targetU8 = Ops.resizeBilinear(q.quant, width: cw, height: ch)
        targetU8 = Palette.applyPalette(targetU8, q.pal)
        if p.saturation != 1 {
            targetU8 = ColorSpaces.scaleSaturation(targetU8, by: p.saturation)
        }
        let target = targetU8.toFloat01()
        bench("target")

        let bs = p.brushSize
        // Offset stream so stroke randomness is independent of whether the
        // quantizer ran or was served from cache.
        let rng = PainterlyRNG(seed: p.seed ^ 0x9E3779B97F4A7C15)
        let engine = PaintEngine(
            target: target, theta: f.theta, coherence: f.coh, density: dens,
            rng: rng, brushes: brushes)

        func styleOf(_ d: Float) -> String {
            if d > hardT { return p.hardBrush }
            return d > stdT ? p.standardBrush : p.softBrush
        }
        func tagOf(_ d: Float) -> BrushTier {
            if d > hardT { return .hard }
            return d > stdT ? .standard : .soft
        }

        // Underpainting: canvas starts as the mean color, big soft brushes.
        var baseColor = SIMD3<Float>.zero
        for y in 0..<ch {
            for x in 0..<cw { baseColor += target.pixel(x, y) }
        }
        baseColor /= Float(cw * ch)
        var canvas = RGBImage(width: cw, height: ch, fill: baseColor)

        let under = engine.makeStrokes(
            spacing: bs * 2.0 / p.strokesScale,
            sizeOf: { _ in bs * engine.rng.uniform(1.3, 1.7) },
            styleOf: { _ in p.softBrush },
            sideSampleProb: 0.15,
            tagOf: { _ in .soft },
            maxLenFactor: p.brushLength)

        // Main layer: density picks size and hard/standard/soft tier.
        let main = engine.makeStrokes(
            spacing: bs * 0.6 / p.strokesScale,
            sizeOf: { d in Density.brushSize(at: d, sizeMin: bs * 0.35, sizeMax: bs * 0.9) },
            styleOf: styleOf,
            sideSampleProb: p.sideSampleProb,
            tagOf: tagOf,
            maxLenFactor: p.brushLength)

        // Detail layer: small hard brushes only where density is high.
        var detailMask = GrayImage(width: cw, height: ch)
        for i in 0..<dens.data.count {
            detailMask.data[i] = dens.data[i] > detailT ? 1 : 0
        }
        let detail = engine.makeStrokes(
            spacing: max(2, bs * 0.5) / p.strokesScale,
            sizeOf: { _ in max(2.5, bs * engine.rng.uniform(0.25, 0.4)) },
            styleOf: { _ in p.hardBrush },
            mask: detailMask,
            sideSampleProb: 0.15,
            tagOf: { _ in .hard },
            maxLenFactor: p.brushLength)
        if cancelled() { return nil }
        bench("makeStrokes")

        stage(.strokesDebug, renderDebug(height: ch, width: cw, strokes: main + detail))
        bench("debugvis")

        // The detail layer paints dry (wet 0) so contours bite instead of
        // smearing into the underpainting.
        let layerSpecs: [(strokes: [Stroke], wet: Float)] = [
            (under, p.wet), (main, p.wet), (detail, 0),
        ]
        let total = under.count + main.count + detail.count
        let frameEvery = max(1, total / 120)
        var done = 0
        var layers: [StrokeLayer] = []

        for spec in layerSpecs {
            // Pre-sort so the recorded layer is already in draw order — the
            // replay invariant renderResolvedBand depends on.
            var sorted = spec.strokes.indices
                .sorted {
                    spec.strokes[$0].lum != spec.strokes[$1].lum
                        ? spec.strokes[$0].lum < spec.strokes[$1].lum
                        : $0 < $1
                }
                .map { spec.strokes[$0] }
            let finished = PaintEngine.render(
                canvas: &canvas, strokes: &sorted, wet: spec.wet, brushes: brushes,
                onStroke: onPaintProgress == nil ? nil : { _, cv in
                    done += 1
                    if done % frameEvery != 0 && done != total { return }
                    onPaintProgress?(Float(done) / Float(total), cv.toU8Clipped01())
                },
                assumeSorted: true,
                shouldContinue: shouldContinue)
            if !finished { return nil }
            layers.append(StrokeLayer(strokes: sorted, wet: spec.wet))
        }
        bench("paint")

        let low = canvas.toU8Clipped01()
        let final: RGB8Image
        if p.outLong > max(cw, ch) {
            let s = Float(p.outLong) / Float(max(cw, ch))
            final = Ops.resizeCubic(low, width: Int((Float(cw) * s).rounded()), height: Int((Float(ch) * s).rounded()))
        } else {
            final = low
        }
        stage(.painting, final)
        bench("upscale")

        return PipelineResult(
            strokeCount: total,
            stages: stages,
            finalImage: final,
            layers: layers,
            canvasWidth: cw,
            canvasHeight: ch,
            baseColor: baseColor,
            paletteColors: q.pal)
    }
}

public enum Pipeline {

    /// One-shot convenience over PipelineSession for callers that render a
    /// photo once (the CLI); interactive callers should hold a session.
    public static func run(
        _ input: RGB8Image,
        params p: PipelineParams = PipelineParams(),
        brushes: BrushLibrary = BrushLibrary(),
        onStage: ((PipelineStage, RGB8Image) -> Void)? = nil,
        onPaintProgress: ((Float, RGB8Image) -> Void)? = nil,
        shouldContinue: (() -> Bool)? = nil
    ) -> PipelineResult? {
        PipelineSession(input: input).run(
            params: p, brushes: brushes, onStage: onStage,
            onPaintProgress: onPaintProgress, shouldContinue: shouldContinue)
    }

    /// Replays the stroke layers on a canvas of the source photo's size.
    /// Unlike interpolated upscaling, stamps are resampled at the target
    /// resolution, so stroke edges stay clean at full size.
    ///
    /// Wet mixing is already baked into each stroke's resolvedColor, so the
    /// replay is feed-forward and runs banded across all cores: workers own
    /// disjoint row ranges of one canvas and each walks every stroke, so every
    /// pixel still composites its stamps in the original order.
    public static func renderFullResolution(
        result: PipelineResult,
        outWidth: Int,
        outHeight: Int,
        brushes: BrushLibrary = BrushLibrary(),
        onProgress: ((Float) -> Void)? = nil,
        shouldContinue: (() -> Bool)? = nil
    ) -> RGB8Image? {
        let scale = Float(max(outWidth, outHeight)) / Float(max(result.canvasWidth, result.canvasHeight))
        brushes.quantizeLargeRadii = true
        var canvas = RGBImage(width: outWidth, height: outHeight, fill: result.baseColor)
        let strokes = result.layers.flatMap(\.strokes)

        let bands = min(max(1, ProcessInfo.processInfo.activeProcessorCount), outHeight)
        let rowsPer = (outHeight + bands - 1) / bands
        let progress = LockedCounter()
        let total = strokes.count * bands

        canvas.data.withUnsafeMutableBufferPointer { buf in
            // Workers write only their own rows; sharing one buffer pointer is
            // safe because the bands are disjoint.
            struct SharedBuffer: @unchecked Sendable {
                let buf: UnsafeMutableBufferPointer<Float>
            }
            let shared = SharedBuffer(buf: buf)
            DispatchQueue.concurrentPerform(iterations: bands) { bi in
                let rows = (bi * rowsPer)..<min((bi + 1) * rowsPer, outHeight)
                guard !rows.isEmpty else { return }
                var local = 0
                PaintEngine.renderResolvedBand(
                    into: shared.buf, width: outWidth, height: outHeight,
                    strokes: strokes, scale: scale, brushes: brushes, rows: rows,
                    shouldContinue: shouldContinue,
                    onStroke: {
                        local += 1
                        if local % 64 == 0 {
                            onProgress?(Float(progress.add(64)) / Float(total))
                        }
                    })
            }
        }
        if let sc = shouldContinue, !sc() { return nil }
        return canvas.toU8Clipped01()
    }
}

/// Shared progress counter for the replay bands.
private final class LockedCounter: @unchecked Sendable {
    private var value = 0
    private let lock = NSLock()
    func add(_ n: Int) -> Int {
        lock.lock()
        defer { lock.unlock() }
        value += n
        return value
    }
}
