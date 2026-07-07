import Foundation

/// Color-space conversions mirroring cv2.cvtColor's 8-bit conventions
/// (HSV hue in 0...180, Lab with L scaled to 0...255 and a/b offset by 128).
public enum ColorSpaces {

    // MARK: - HSV (cv2 8-bit convention)

    /// cv2.COLOR_RGB2HSV on uint8: H in 0...180, S and V in 0...255.
    public static func rgbToHSV(_ p: SIMD3<UInt8>) -> SIMD3<Float> {
        let r = Float(p.x), g = Float(p.y), b = Float(p.z)
        let v = max(r, g, b)
        let mn = min(r, g, b)
        let diff = v - mn
        let s: Float = v == 0 ? 0 : diff / v * 255
        var h: Float = 0
        if diff > 0 {
            if v == r { h = 60 * (g - b) / diff }
            else if v == g { h = 120 + 60 * (b - r) / diff }
            else { h = 240 + 60 * (r - g) / diff }
            if h < 0 { h += 360 }
        }
        return SIMD3(h / 2, s, v)
    }

    /// cv2.COLOR_HSV2RGB back to uint8.
    public static func hsvToRGB(_ hsv: SIMD3<Float>) -> SIMD3<UInt8> {
        let h = hsv.x * 2 / 60           // sector 0..6
        let s = hsv.y / 255
        let v = hsv.z
        let i = Int(floorf(h)) % 6
        let f = h - floorf(h)
        let p = v * (1 - s)
        let q = v * (1 - s * f)
        let t = v * (1 - s * (1 - f))
        let rgb: (Float, Float, Float)
        switch i {
        case 0: rgb = (v, t, p)
        case 1: rgb = (q, v, p)
        case 2: rgb = (p, v, t)
        case 3: rgb = (p, q, v)
        case 4: rgb = (t, p, v)
        default: rgb = (v, p, q)
        }
        return SIMD3(
            UInt8(min(max(rgb.0.rounded(), 0), 255)),
            UInt8(min(max(rgb.1.rounded(), 0), 255)),
            UInt8(min(max(rgb.2.rounded(), 0), 255)))
    }

    /// hsv[...,1] *= s clipped — the pipeline's saturation boost.
    public static func scaleSaturation(_ img: RGB8Image, by s: Float) -> RGB8Image {
        var out = img
        for i in 0..<(img.width * img.height) {
            var hsv = rgbToHSV(img.pixel(i % img.width, i / img.width))
            hsv.y = min(max(hsv.y * s, 0), 255)
            out.setPixel(i % img.width, i / img.width, hsvToRGB(hsv))
        }
        return out
    }

    // MARK: - Lab (cv2 8-bit convention, sRGB gamma, D65)

    public static func rgbToLab(_ p: SIMD3<UInt8>) -> SIMD3<Float> {
        func lin(_ c: Float) -> Float {
            c <= 0.04045 ? c / 12.92 : powf((c + 0.055) / 1.055, 2.4)
        }
        let r = lin(Float(p.x) / 255), g = lin(Float(p.y) / 255), b = lin(Float(p.z) / 255)
        let x = (0.412453 * r + 0.357580 * g + 0.180423 * b) / 0.950456
        let y = 0.212671 * r + 0.715160 * g + 0.072169 * b
        let z = (0.019334 * r + 0.119193 * g + 0.950227 * b) / 1.088754
        func f(_ t: Float) -> Float {
            t > 0.008856 ? powf(t, 1.0 / 3.0) : 7.787 * t + 16.0 / 116.0
        }
        let fx = f(x), fy = f(y), fz = f(z)
        let L: Float = y > 0.008856 ? 116 * fy - 16 : 903.3 * y
        let a = 500 * (fx - fy)
        let bb = 200 * (fy - fz)
        return SIMD3(L * 255 / 100, a + 128, bb + 128)
    }

    public static func labToRGB(_ lab: SIMD3<Float>) -> SIMD3<UInt8> {
        let L = lab.x * 100 / 255
        let a = lab.y - 128
        let b = lab.z - 128
        let fy = (L + 16) / 116
        let fx = fy + a / 500
        let fz = fy - b / 200
        func finv(_ t: Float) -> Float {
            let t3 = t * t * t
            return t3 > 0.008856 ? t3 : (t - 16.0 / 116.0) / 7.787
        }
        let x = finv(fx) * 0.950456
        let y = L > 903.3 * 0.008856 ? fy * fy * fy : L / 903.3
        let z = finv(fz) * 1.088754
        var r = 3.240479 * x - 1.537150 * y - 0.498535 * z
        var g = -0.969256 * x + 1.875992 * y + 0.041556 * z
        var bl = 0.055648 * x - 0.204043 * y + 1.057311 * z
        func gam(_ c: Float) -> Float {
            c <= 0.0031308 ? c * 12.92 : 1.055 * powf(c, 1 / 2.4) - 0.055
        }
        r = gam(min(max(r, 0), 1)); g = gam(min(max(g, 0), 1)); bl = gam(min(max(bl, 0), 1))
        return SIMD3(
            UInt8(min(max((r * 255).rounded(), 0), 255)),
            UInt8(min(max((g * 255).rounded(), 0), 255)),
            UInt8(min(max((bl * 255).rounded(), 0), 255)))
    }
}
