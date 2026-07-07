import Foundation
import PainterlyCore

/// Curated parameter bundles surfaced as one-tap styles. Values come from the
/// tuning notes in the reference implementation's README.
struct StylePreset: Identifiable, Hashable {
    let id: String
    let name: String.LocalizationValue
    let symbol: String
    let params: PipelineParams

    static let classic = StylePreset(
        id: "classic", name: "Classic", symbol: "paintbrush.pointed",
        params: PipelineParams())

    static let sketch: StylePreset = {
        var p = PipelineParams()
        p.resolution = 200
        p.pixels = 80
        return StylePreset(id: "sketch", name: "Sketch", symbol: "scribble.variable", params: p)
    }()

    static let detailed: StylePreset = {
        var p = PipelineParams()
        p.resolution = 480
        p.pixels = 160
        p.palette = 64
        p.strokesScale = 1.3
        return StylePreset(id: "detailed", name: "Detailed", symbol: "sparkles", params: p)
    }()

    static let impasto: StylePreset = {
        var p = PipelineParams()
        p.standardBrush = "oil"
        p.softBrush = "oil"
        p.wet = 0.28
        p.brushLength = 4.5
        return StylePreset(id: "impasto", name: "Impasto", symbol: "paintbrush", params: p)
    }()

    static let charcoal: StylePreset = {
        var p = PipelineParams()
        p.hardBrush = "charcoal"
        p.standardBrush = "charcoal"
        p.softBrush = "pastel"
        p.wet = 0.05
        p.saturation = 0.85
        return StylePreset(id: "charcoal", name: "Charcoal", symbol: "pencil.tip", params: p)
    }()

    static let pastel: StylePreset = {
        var p = PipelineParams()
        p.hardBrush = "pastel"
        p.standardBrush = "pastel"
        p.softBrush = "pastel"
        p.wet = 0.30
        p.saturation = 1.25
        p.brushSize = 18
        return StylePreset(id: "pastel", name: "Pastel", symbol: "cloud", params: p)
    }()

    static let all: [StylePreset] = [.classic, .sketch, .detailed, .impasto, .charcoal, .pastel]
}

extension PipelineParams {
    /// Brush names shown in pickers, in the desktop GUI's order.
    static let brushChoices = ["triangle", "flat", "soft", "oil", "pastel", "charcoal"]
}
