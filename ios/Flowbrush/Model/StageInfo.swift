import Foundation
import PainterlyCore

/// Display metadata for the pipeline inspector. Order matches emission order
/// so the grid fills top-to-bottom as stages stream in.
struct StageInfo {
    let stage: PipelineStage
    let name: String.LocalizationValue
    let detail: String.LocalizationValue

    static let all: [StageInfo] = [
        .init(stage: .original, name: "Original",
              detail: "The photo as picked, before any processing."),
        .init(stage: .quantized, name: "Quantized",
              detail: "Shrunk and reduced to a small palette — every stroke picks its color here."),
        .init(stage: .posterizeEdges, name: "Color Edges",
              detail: "Boundaries between color regions; strokes stop when they hit one."),
        .init(stage: .grayBlur, name: "Gray Blur",
              detail: "Blurred grayscale used as a height field for the direction analysis."),
        .init(stage: .normalMap, name: "Normal Map",
              detail: "The height field's surface normals — the classic blue-violet look."),
        .init(stage: .flowMap, name: "Flow Field",
              detail: "Smoothed edge-tangent directions; brushes travel along this flow."),
        .init(stage: .density, name: "Density",
              detail: "Red = busy areas get small hard brushes, blue = calm areas get big soft ones."),
        .init(stage: .paletteSwatch, name: "Palette",
              detail: "All quantized colors, sorted by hue and brightness."),
        .init(stage: .colorWheel, name: "Color Wheel",
              detail: "Palette on the hue wheel — dot size shows how much of the image uses it."),
        .init(stage: .strokesDebug, name: "Strokes",
              detail: "Every stroke path, colored by brush tier: red hard, green standard, blue soft."),
        .init(stage: .painting, name: "Painting",
              detail: "All strokes stamped dark-to-light on the low-res canvas, then upscaled."),
    ]
}
