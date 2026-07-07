import Foundation
import ImageIO
import UniformTypeIdentifiers
import PainterlyCore

// Parity harness: runs the Swift pipeline the way run.py runs the Python one
// and drops the same stage PNGs, so the two implementations can be diffed
// side by side.

func fail(_ msg: String) -> Never {
    FileHandle.standardError.write(Data((msg + "\n").utf8))
    exit(1)
}

func loadImage(_ path: String) -> RGB8Image {
    guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
          let cg = CGImageSourceCreateImageAtIndex(src, 0, nil),
          let img = RGB8Image(cgImage: cg)
    else { fail("cannot read image: \(path)") }
    return img
}

func savePNG(_ img: RGB8Image, _ path: String) {
    guard let cg = img.makeCGImage(),
          let dst = CGImageDestinationCreateWithURL(
            URL(fileURLWithPath: path) as CFURL, UTType.png.identifier as CFString, 1, nil)
    else { fail("cannot write: \(path)") }
    CGImageDestinationAddImage(dst, cg, nil)
    CGImageDestinationFinalize(dst)
}

var args = Array(CommandLine.arguments.dropFirst())
var params = PipelineParams()
var fullRes = false
var fullResFast = false
var rerun = false
var outDir = "output-swift"
var inputPath: String? = nil

while !args.isEmpty {
    let a = args.removeFirst()
    func value() -> String {
        guard !args.isEmpty else { fail("missing value for \(a)") }
        return args.removeFirst()
    }
    switch a {
    case "--pixels": params.pixels = Int(value())!
    case "--resolution": params.resolution = Int(value())!
    case "--palette": params.palette = Int(value())!
    case "--color-wheel": params.colorSpace = ColorSpace(rawValue: value())!
    case "--posterize-blur": params.posterizeBlur = Float(value())!
    case "--normal-blur": params.normalBlur = Float(value())!
    case "--brush-size": params.brushSize = Float(value())!
    case "--brush-length": params.brushLength = Float(value())!
    case "--hard-brush": params.hardBrush = value()
    case "--standard-brush": params.standardBrush = value()
    case "--soft-brush": params.softBrush = value()
    case "--strokes": params.strokesScale = Float(value())!
    case "--wet": params.wet = Float(value())!
    case "--saturation": params.saturation = Float(value())!
    case "--out-long": params.outLong = Int(value())!
    case "--seed": params.seed = UInt64(value())!
    case "--full-res": fullRes = true
    case "--full-res-fast": fullResFast = true
    case "--rerun": rerun = true
    case "--out": outDir = value()
    default:
        if a.hasPrefix("--") { fail("unknown option \(a)") }
        inputPath = a
    }
}

guard let inputPath else { fail("usage: painterly-cli <image> [--out dir] [--pixels N] ...") }

let input = loadImage(inputPath)
let name = URL(fileURLWithPath: inputPath).deletingPathExtension().lastPathComponent
let out = URL(fileURLWithPath: outDir).appendingPathComponent(name)
try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

let t0 = Date()
let session = PipelineSession(input: input)
guard var result = session.run(
    params: params,
    onStage: { s, img in savePNG(img, out.appendingPathComponent("\(s.rawValue).png").path) })
else { fail("pipeline aborted") }

// Session-cache probe: rerun with only a brush change; quantize/flow should
// be served from cache (visible with PAINTERLY_BENCH=1).
if rerun {
    var p2 = params
    p2.brushSize += 1
    let tr = Date()
    _ = session.run(params: p2)
    print(String(format: "[rerun] %.2fs", Date().timeIntervalSince(tr)))
}

if (fullRes || fullResFast) && max(input.width, input.height) > max(result.canvasWidth, result.canvasHeight) {
    let t1 = Date()
    let big: RGB8Image
    if fullResFast {
        // The app's path: pre-resolved wet colors, banded across cores.
        guard let fast = Pipeline.renderFullResolution(
            result: result, outWidth: input.width, outHeight: input.height)
        else { fail("full-res render aborted") }
        big = fast
    } else {
        // Reference path matching run.py --full-res: wet recomputed against
        // the developing full-res canvas, single-threaded.
        let scale = Float(max(input.width, input.height)) / Float(max(result.canvasWidth, result.canvasHeight))
        let canvas = renderAtScale(
            layers: result.layers.map { ($0.strokes, $0.wet) },
            canvasHeight: result.canvasHeight, canvasWidth: result.canvasWidth,
            baseColor: result.baseColor, scale: scale,
            outHeight: input.height, outWidth: input.width,
            brushes: BrushLibrary())
        big = canvas.toU8Clipped01()
    }
    print(String(format: "[full-res] %.1fs (%@)", Date().timeIntervalSince(t1), fullResFast ? "fast" : "classic"))
    result.finalImage = big
    savePNG(big, out.appendingPathComponent("8_painting.png").path)
}

let dt = Date().timeIntervalSince(t0)
print("[done] \(name): \(result.strokeCount) strokes, \(String(format: "%.1f", dt))s -> \(out.path)")
