import Foundation
import Testing
@testable import PainterlyCore

/// Numerical parity against ops_fixtures.json (cv2 4.10 / numpy reference).
/// Tolerances allow for OpenCV's fixed-point fast paths on 8-bit data and its
/// 1/32-quantized warp coordinates; anything beyond them is a port bug.

// Loaded per test: a cached global of [String: Any] would violate Swift 6
// Sendable checking, and the file is small enough that re-parsing is cheap.
private func caseData(_ name: String) throws -> (input: [String: Any], expected: Any) {
    let url = try #require(Bundle.module.url(
        forResource: "ops_fixtures", withExtension: "json", subdirectory: "Fixtures"))
    let root = try #require(
        try JSONSerialization.jsonObject(with: Data(contentsOf: url))
            as? [String: [String: Any]])
    let c = try #require(root[name], "no fixture case \(name)")
    return (try #require(c["input"] as? [String: Any]), try #require(c["expected"]))
}

// MARK: - JSON array decoding (row-major nested lists)

private func floats1D(_ any: Any) -> [Float] {
    (any as! [Any]).map { Float(truncating: $0 as! NSNumber) }
}

private func doubles1D(_ any: Any) -> [Double] {
    (any as! [Any]).map { Double(truncating: $0 as! NSNumber) }
}

private func gray(_ any: Any) -> GrayImage {
    let rows = (any as! [Any]).map(floats1D)
    return GrayImage(width: rows[0].count, height: rows.count, data: rows.flatMap { $0 })
}

private func bytes2D(_ any: Any) -> (width: Int, height: Int, data: [UInt8]) {
    let rows = (any as! [Any]).map { row in
        (row as! [Any]).map { UInt8(truncating: $0 as! NSNumber) }
    }
    return (rows[0].count, rows.count, rows.flatMap { $0 })
}

private func rgb8(_ any: Any) -> RGB8Image {
    let rows = any as! [Any]
    var data: [UInt8] = []
    var width = 0
    for row in rows {
        let pixels = row as! [Any]
        width = pixels.count
        for px in pixels {
            for c in px as! [Any] { data.append(UInt8(truncating: c as! NSNumber)) }
        }
    }
    return RGB8Image(width: width, height: rows.count, data: data)
}

private func triples(_ any: Any) -> [[Float]] {
    (any as! [Any]).map(floats1D)
}

// MARK: - Comparison

private func maxAbsDiff(_ a: GrayImage, _ b: GrayImage) -> Float {
    precondition(a.width == b.width && a.height == b.height)
    return zip(a.data, b.data).map { abs($0 - $1) }.max() ?? 0
}

private func maxAbsDiff(_ a: [UInt8], _ b: [UInt8]) -> Int {
    precondition(a.count == b.count)
    return zip(a, b).map { abs(Int($0) - Int($1)) }.max() ?? 0
}

// MARK: - Ops

@Test func gaussianBlurF32() throws {
    let (input, expected) = try caseData("gaussian_blur_f32")
    let src = gray(input["image"]!)
    let sigmas = floats1D(input["sigmas"]!)
    let refs = (expected as! [Any]).map(gray)
    for (sigma, ref) in zip(sigmas, refs) {
        let out = Ops.gaussianBlur(src, sigma: sigma)
        #expect(maxAbsDiff(out, ref) <= 1e-3, "sigma \(sigma)")
    }
}

@Test func gaussianBlurU8() throws {
    let (input, expected) = try caseData("gaussian_blur_u8")
    let src = rgb8(input["image"]!)
    let sigma = Float(truncating: input["sigma"] as! NSNumber)
    let out = Ops.gaussianBlur(src, sigma: sigma)
    #expect(maxAbsDiff(out.data, rgb8(expected).data) <= 1)
}

@Test func sobel3() throws {
    let (input, expected) = try caseData("sobel3")
    let src = gray(input["image"]!)
    let refs = (expected as! [Any]).map(gray)
    let (gx, gy) = Ops.sobel3(src)
    #expect(maxAbsDiff(gx, refs[0]) <= 1e-3, "gx")
    #expect(maxAbsDiff(gy, refs[1]) <= 1e-3, "gy")
}

@Test func resizeAreaF32() throws {
    let (input, expected) = try caseData("resize_area_f32")
    let src = gray(input["image"]!)
    let out = Ops.resizeArea(
        src,
        width: (input["dst_width"] as! NSNumber).intValue,
        height: (input["dst_height"] as! NSNumber).intValue)
    #expect(maxAbsDiff(out, gray(expected)) <= 1e-3)
}

@Test func resizeAreaU8() throws {
    let (input, expected) = try caseData("resize_area_u8")
    let src = rgb8(input["image"]!)
    let out = Ops.resizeArea(
        src,
        width: (input["dst_width"] as! NSNumber).intValue,
        height: (input["dst_height"] as! NSNumber).intValue)
    #expect(maxAbsDiff(out.data, rgb8(expected).data) <= 1)
}

@Test func resizeBilinearF32() throws {
    let (input, expected) = try caseData("resize_bilinear_f32")
    let src = gray(input["image"]!)
    let out = Ops.resizeBilinear(
        src,
        width: (input["dst_width"] as! NSNumber).intValue,
        height: (input["dst_height"] as! NSNumber).intValue)
    #expect(maxAbsDiff(out, gray(expected)) <= 1e-3)
}

@Test func resizeCubicU8() throws {
    let (input, expected) = try caseData("resize_cubic_u8")
    let src = rgb8(input["image"]!)
    let out = Ops.resizeCubic(
        src,
        width: (input["dst_width"] as! NSNumber).intValue,
        height: (input["dst_height"] as! NSNumber).intValue)
    #expect(maxAbsDiff(out.data, rgb8(expected).data) <= 1)
}

@Test func bilateralU8() throws {
    let (input, expected) = try caseData("bilateral_u8")
    let src = rgb8(input["image"]!)
    let out = Ops.bilateralFilter(
        src,
        d: (input["d"] as! NSNumber).intValue,
        sigmaColor: Float(truncating: input["sigma_color"] as! NSNumber),
        sigmaSpace: Float(truncating: input["sigma_space"] as! NSNumber))
    #expect(maxAbsDiff(out.data, rgb8(expected).data) <= 2)
}

@Test func median3U8() throws {
    let (input, expected) = try caseData("median3_u8")
    let src = bytes2D(input["image"]!)
    let out = Ops.medianBlur3x3(src.data, width: src.width, height: src.height)
    #expect(maxAbsDiff(out, bytes2D(expected).data) == 0)
}

@Test func percentile() throws {
    let (input, expected) = try caseData("percentile")
    let values = floats1D(input["values"]!)
    let ps = floats1D(input["ps"]!)
    let refs = doubles1D(expected)
    for (p, ref) in zip(ps, refs) {
        #expect(abs(Double(Ops.percentile(values, p)) - ref) <= 1e-3, "p \(p)")
    }
}

// MARK: - Color spaces

@Test func rgb2hsvU8() throws {
    let (input, expected) = try caseData("rgb2hsv_u8")
    for (rgb, ref) in zip(triples(input["rgb"]!), triples(expected)) {
        let hsv = ColorSpaces.rgbToHSV(SIMD3(UInt8(rgb[0]), UInt8(rgb[1]), UInt8(rgb[2])))
        for c in 0..<3 {
            #expect(abs(hsv[c] - ref[c]) <= 2, "rgb \(rgb) channel \(c)")
        }
    }
}

@Test func hsv2rgbU8() throws {
    let (input, expected) = try caseData("hsv2rgb_u8")
    for (hsv, ref) in zip(triples(input["hsv"]!), triples(expected)) {
        let rgb = ColorSpaces.hsvToRGB(SIMD3(hsv[0], hsv[1], hsv[2]))
        for c in 0..<3 {
            #expect(abs(Float(rgb[c]) - ref[c]) <= 2, "hsv \(hsv) channel \(c)")
        }
    }
}

@Test func rgb2labU8() throws {
    let (input, expected) = try caseData("rgb2lab_u8")
    for (rgb, ref) in zip(triples(input["rgb"]!), triples(expected)) {
        let lab = ColorSpaces.rgbToLab(SIMD3(UInt8(rgb[0]), UInt8(rgb[1]), UInt8(rgb[2])))
        for c in 0..<3 {
            #expect(abs(lab[c] - ref[c]) <= 2, "rgb \(rgb) channel \(c)")
        }
    }
}

@Test func lab2rgbU8() throws {
    let (input, expected) = try caseData("lab2rgb_u8")
    for (lab, ref) in zip(triples(input["lab"]!), triples(expected)) {
        let rgb = ColorSpaces.labToRGB(SIMD3(lab[0], lab[1], lab[2]))
        for c in 0..<3 {
            #expect(abs(Float(rgb[c]) - ref[c]) <= 2, "lab \(lab) channel \(c)")
        }
    }
}

// MARK: - Raster

@Test func rotateStamp() throws {
    let (input, expected) = try caseData("rotate_stamp")
    let src = gray(input["image"]!)
    let angle = Float(truncating: input["angle_deg"] as! NSNumber)
    let out = Raster.rotate(src, angleDegrees: angle)
    #expect(maxAbsDiff(out, gray(expected)) <= 0.02)
}
