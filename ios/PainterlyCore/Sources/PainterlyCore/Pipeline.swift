import Foundation

/// All tunables of the render pipeline. Mirrors the Python PARAMS_DEFAULT;
/// the three resolutions mean: `pixels` = color/shape summarization (small on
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

public struct StrokeLayer: Sendable {
    public var strokes: [Stroke]
    public var wet: Float
}

public struct PipelineResult: Sendable {
    public var strokeCount: Int
    public var stages: [PipelineStage: RGB8Image]
    public var frames: [RGB8Image]
    public var finalImage: RGB8Image
    /// Stroke layers in draw order, for replaying at a different resolution.
    public var layers: [StrokeLayer]
    public var canvasWidth: Int
    public var canvasHeight: Int
    public var baseColor: SIMD3<Float>
    public var paletteColors: [SIMD3<UInt8>]
}

public enum Pipeline {

    /// Runs the full photo → painting pipeline.
    /// - onStage: fires as soon as each intermediate image exists (live UI).
    /// - onPaintProgress: throttled painting progress with a canvas snapshot.
    /// - shouldContinue: polled between stages and every few hundred strokes;
    ///   returning false abandons the render (parameter scrubbing cancels
    ///   in-flight work without waiting for a full pass).
    public static func run(
        _ input: RGB8Image,
        params p: PipelineParams = PipelineParams(),
        brushes: BrushLibrary = BrushLibrary(),
        collectFrames: Bool = false,
        onStage: ((PipelineStage, RGB8Image) -> Void)? = nil,
        onPaintProgress: ((Float, RGB8Image) -> Void)? = nil,
        shouldContinue: (() -> Bool)? = nil
    ) -> PipelineResult? {
        var rng = PainterlyRNG(seed: p.seed)
        var stages: [PipelineStage: RGB8Image] = [:]
        func stage(_ s: PipelineStage, _ img: RGB8Image) {
            stages[s] = img
            onStage?(s, img)
        }
        func cancelled() -> Bool { shouldContinue.map { !$0() } ?? false }

        stage(.original, input)

        // Summarize: tiny + blurred + quantized. Shapes and colors are
        // deliberately destroyed here; every later stage samples this.
        var small = Ops.resizeToLongSide(input, p.pixels)
        if p.posterizeBlur > 0 {
            small = Ops.gaussianBlur(small, sigma: p.posterizeBlur)
        }
        let (quant, labels, pal, counts) = Palette.quantize(small, k: p.palette, space: p.colorSpace, rng: &rng)
        let poster = Palette.posterizeEdges(labels: labels, quantized: quant)
        let pedge = Palette.edgeMask(labels: labels)
        stage(.quantized, quant)
        stage(.posterizeEdges, poster)
        if cancelled() { return nil }

        // Orientation field at canvas resolution.
        let ana = Ops.resizeToLongSide(input, p.resolution)
        let cw = ana.width, ch = ana.height
        var gray = Ops.grayFromRGB(ana)
        gray = Ops.gaussianBlur(gray, sigma: max(0.5, p.normalBlur))
        let (gx, gy) = FlowMap.gradients(gray)
        let nmap = FlowMap.normalMap(gx: gx, gy: gy)
        let (theta, coh) = FlowMap.flowField(gx: gx, gy: gy, smoothSigma: max(2, Float(p.resolution) * 0.02))
        let fmap = FlowMap.flowMapVis(theta: theta, coherence: coh)

        var grayVis = RGB8Image(width: gray.width, height: gray.height)
        for i in 0..<gray.data.count {
            let v = UInt8(min(max(gray.data[i] * 255, 0), 255))
            grayVis.data[i * 3] = v
            grayVis.data[i * 3 + 1] = v
            grayVis.data[i * 3 + 2] = v
        }
        stage(.grayBlur, grayVis)
        stage(.normalMap, nmap)
        stage(.flowMap, fmap)
        if cancelled() { return nil }

        let peAna = Ops.resizeBilinear(pedge, width: cw, height: ch)
        let dens = Density.densityMap(gx: gx, gy: gy, posterEdge: peAna, sigma: max(2, Float(p.resolution) * 0.03))
        let hardT = Ops.quantile(dens.data, p.hardQuantile)
        let stdT = Ops.quantile(dens.data, p.standardQuantile)
        stage(.density, Density.densityVis(dens, hardThreshold: hardT))
        stage(.paletteSwatch, Palette.paletteSwatch(pal))
        stage(.colorWheel, Palette.colorWheel(pal, counts: counts))
        if cancelled() { return nil }

        // Paint target: quantized image upscaled to canvas size, re-snapped to
        // the palette (kills the mosaic edges bilinear upscaling introduces).
        var targetU8 = Ops.resizeBilinear(quant, width: cw, height: ch)
        targetU8 = Palette.applyPalette(targetU8, pal)
        if p.saturation != 1 {
            targetU8 = ColorSpaces.scaleSaturation(targetU8, by: p.saturation)
        }
        let target = targetU8.toFloat01()

        let bs = p.brushSize
        let engine = PaintEngine(target: target, theta: theta, coherence: coh, density: dens, rng: rng, brushes: brushes)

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
        let detailT = Ops.quantile(dens.data, 0.75)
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

        stage(.strokesDebug, renderDebug(height: ch, width: cw, strokes: main + detail))

        // The detail layer paints dry (wet 0) so contours bite instead of
        // smearing into the underpainting.
        let layers = [
            StrokeLayer(strokes: under, wet: p.wet),
            StrokeLayer(strokes: main, wet: p.wet),
            StrokeLayer(strokes: detail, wet: 0),
        ]
        let total = under.count + main.count + detail.count
        let frameEvery = max(1, total / 120)
        var frames: [RGB8Image] = []
        var done = 0
        let wantFrames = collectFrames
        let wantProgress = onPaintProgress != nil

        var aborted = false
        for layer in layers {
            if aborted { break }
            // Pre-sorted so rendering in chunks preserves the global
            // dark-to-light order within the layer while letting us poll for
            // cancellation between chunks.
            let sorted = layer.strokes.enumerated()
                .sorted { ($0.element.lum, $0.offset) < ($1.element.lum, $1.offset) }
                .map(\.element)
            var i = 0
            let chunk = 256
            while i < sorted.count {
                if cancelled() { aborted = true; break }
                let slice = Array(sorted[i..<min(i + chunk, sorted.count)])
                let useCB = wantFrames || wantProgress
                PaintEngine.render(
                    canvas: &canvas, strokes: slice, wet: layer.wet, brushes: brushes,
                    onStroke: useCB ? { _, cv in
                        done += 1
                        if done % frameEvery != 0 && done != total { return }
                        let frame = cv.toU8Clipped01()
                        if wantFrames { frames.append(frame) }
                        onPaintProgress?(Float(done) / Float(total), frame)
                    } : { _, _ in done += 1 })
                i += chunk
            }
        }
        if aborted { return nil }

        let low = canvas.toU8Clipped01()
        let final: RGB8Image
        if p.outLong > max(cw, ch) {
            let s = Float(p.outLong) / Float(max(cw, ch))
            final = Ops.resizeCubic(low, width: Int((Float(cw) * s).rounded()), height: Int((Float(ch) * s).rounded()))
        } else {
            final = low
        }
        stage(.painting, final)

        return PipelineResult(
            strokeCount: total,
            stages: stages,
            frames: frames,
            finalImage: final,
            layers: layers,
            canvasWidth: cw,
            canvasHeight: ch,
            baseColor: baseColor,
            paletteColors: pal)
    }

    /// Replays the stroke layers on a canvas of the original photo's size.
    /// Unlike interpolated upscaling, stamps are resampled at the target
    /// resolution, so stroke edges stay clean at full size.
    public static func renderFullResolution(
        result: PipelineResult,
        outWidth: Int,
        outHeight: Int,
        brushes: BrushLibrary = BrushLibrary(),
        onProgress: ((Float) -> Void)? = nil,
        shouldContinue: (() -> Bool)? = nil
    ) -> RGB8Image? {
        let scale = Float(max(outWidth, outHeight)) / Float(max(result.canvasWidth, result.canvasHeight))
        var canvas = RGBImage(width: outWidth, height: outHeight, fill: result.baseColor)
        let total = result.layers.reduce(0) { $0 + $1.strokes.count }
        var done = 0
        for layer in result.layers {
            let sorted = layer.strokes.enumerated()
                .sorted { ($0.element.lum, $0.offset) < ($1.element.lum, $1.offset) }
                .map(\.element)
            var i = 0
            let chunk = 128
            while i < sorted.count {
                if let sc = shouldContinue, !sc() { return nil }
                let slice = Array(sorted[i..<min(i + chunk, sorted.count)])
                PaintEngine.render(
                    canvas: &canvas, strokes: slice, wet: layer.wet, brushes: brushes,
                    onStroke: { _, _ in
                        done += 1
                        if done % 64 == 0 || done == total {
                            onProgress?(Float(done) / Float(total))
                        }
                    },
                    scale: scale)
                i += chunk
            }
        }
        return canvas.toU8Clipped01()
    }
}
