import UIKit
import PainterlyCore

extension RGB8Image {
    /// Engine output is untagged 8-bit sRGB; UIImage wraps the CGImage without
    /// copying, so this is cheap enough for per-frame progress updates.
    func makeUIImage() -> UIImage? {
        makeCGImage().map { UIImage(cgImage: $0) }
    }
}

extension UIImage {
    /// Normalizes orientation and format into the engine's interleaved RGB.
    /// Camera photos arrive rotated-by-EXIF; drawing through UIGraphics bakes
    /// the orientation in so the engine never sees sideways pixels.
    func makeRGB8Image() -> RGB8Image? {
        let size = self.size
        guard size.width >= 1, size.height >= 1 else { return nil }
        if imageOrientation == .up, let cg = cgImage {
            return RGB8Image(cgImage: cg)
        }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let upright = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            draw(in: CGRect(origin: .zero, size: size))
        }
        guard let cg = upright.cgImage else { return nil }
        return RGB8Image(cgImage: cg)
    }
}
