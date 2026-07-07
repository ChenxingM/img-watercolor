#if canImport(CoreGraphics)
import CoreGraphics
import Foundation

extension RGB8Image {

    /// Renders into an sRGB CGImage (alpha added because CGBitmapContext has
    /// no packed 24-bit RGB format).
    public func makeCGImage() -> CGImage? {
        var rgba = [UInt8](repeating: 255, count: width * height * 4)
        for i in 0..<(width * height) {
            rgba[i * 4] = data[i * 3]
            rgba[i * 4 + 1] = data[i * 3 + 1]
            rgba[i * 4 + 2] = data[i * 3 + 2]
        }
        guard let ctx = CGContext(
            data: &rgba, width: width, height: height,
            bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return nil }
        return ctx.makeImage()
    }

    /// Reads any CGImage into interleaved RGB by drawing through a bitmap
    /// context, so exotic source formats (16-bit, CMYK, indexed) normalize.
    public init?(cgImage: CGImage) {
        let w = cgImage.width, h = cgImage.height
        var rgba = [UInt8](repeating: 0, count: w * h * 4)
        guard let ctx = CGContext(
            data: &rgba, width: w, height: h,
            bitsPerComponent: 8, bytesPerRow: w * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return nil }
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))
        var rgb = [UInt8](repeating: 0, count: w * h * 3)
        for i in 0..<(w * h) {
            rgb[i * 3] = rgba[i * 4]
            rgb[i * 3 + 1] = rgba[i * 4 + 1]
            rgb[i * 3 + 2] = rgba[i * 4 + 2]
        }
        self.init(width: w, height: h, data: rgb)
    }
}
#endif
