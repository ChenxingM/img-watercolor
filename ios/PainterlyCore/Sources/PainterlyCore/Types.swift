import Foundation

/// Single-channel float image, row-major.
public struct GrayImage: Sendable {
    public var width: Int
    public var height: Int
    public var data: [Float]

    public init(width: Int, height: Int, fill: Float = 0) {
        self.width = width
        self.height = height
        self.data = [Float](repeating: fill, count: width * height)
    }

    public init(width: Int, height: Int, data: [Float]) {
        precondition(data.count == width * height)
        self.width = width
        self.height = height
        self.data = data
    }

    @inlinable public subscript(x: Int, y: Int) -> Float {
        get { data[y * width + x] }
        set { data[y * width + x] = newValue }
    }
}

/// Interleaved 3-channel float image, row-major. Value range depends on the
/// stage: 0...255 while mirroring the Python uint8 path, 0...1 on the canvas.
public struct RGBImage: Sendable {
    public var width: Int
    public var height: Int
    public var data: [Float]

    public init(width: Int, height: Int, fill: SIMD3<Float> = .zero) {
        self.width = width
        self.height = height
        var d = [Float](repeating: 0, count: width * height * 3)
        if fill != .zero {
            for i in 0..<(width * height) {
                d[i * 3] = fill.x
                d[i * 3 + 1] = fill.y
                d[i * 3 + 2] = fill.z
            }
        }
        self.data = d
    }

    public init(width: Int, height: Int, data: [Float]) {
        precondition(data.count == width * height * 3)
        self.width = width
        self.height = height
        self.data = data
    }

    @inlinable public func pixel(_ x: Int, _ y: Int) -> SIMD3<Float> {
        let i = (y * width + x) * 3
        return SIMD3(data[i], data[i + 1], data[i + 2])
    }

    @inlinable public mutating func setPixel(_ x: Int, _ y: Int, _ v: SIMD3<Float>) {
        let i = (y * width + x) * 3
        data[i] = v.x
        data[i + 1] = v.y
        data[i + 2] = v.z
    }
}

/// Interleaved 3-channel 8-bit image (the Python code's uint8 RGB arrays).
public struct RGB8Image: Sendable {
    public var width: Int
    public var height: Int
    public var data: [UInt8]

    public init(width: Int, height: Int, fill: UInt8 = 0) {
        self.width = width
        self.height = height
        self.data = [UInt8](repeating: fill, count: width * height * 3)
    }

    public init(width: Int, height: Int, data: [UInt8]) {
        precondition(data.count == width * height * 3)
        self.width = width
        self.height = height
        self.data = data
    }

    @inlinable public func pixel(_ x: Int, _ y: Int) -> SIMD3<UInt8> {
        let i = (y * width + x) * 3
        return SIMD3(data[i], data[i + 1], data[i + 2])
    }

    @inlinable public mutating func setPixel(_ x: Int, _ y: Int, _ v: SIMD3<UInt8>) {
        let i = (y * width + x) * 3
        data[i] = v.x
        data[i + 1] = v.y
        data[i + 2] = v.z
    }
}

/// Row-major integer label map (K-Means cluster indices).
public struct LabelMap: Sendable {
    public var width: Int
    public var height: Int
    public var data: [Int32]

    public init(width: Int, height: Int, data: [Int32]) {
        precondition(data.count == width * height)
        self.width = width
        self.height = height
        self.data = data
    }

    @inlinable public subscript(x: Int, y: Int) -> Int32 {
        get { data[y * width + x] }
        set { data[y * width + x] = newValue }
    }
}

extension RGBImage {
    /// 0...1 float -> 0...255 u8 with clipping (the `np.clip(c,0,1)*255` idiom).
    public func toU8Clipped01() -> RGB8Image {
        var out = RGB8Image(width: width, height: height)
        for i in 0..<data.count {
            out.data[i] = UInt8(min(max(data[i], 0), 1) * 255)
        }
        return out
    }
}

extension RGB8Image {
    public func toFloat01() -> RGBImage {
        var out = RGBImage(width: width, height: height)
        for i in 0..<data.count {
            out.data[i] = Float(data[i]) / 255
        }
        return out
    }

    public func toFloat255() -> RGBImage {
        var out = RGBImage(width: width, height: height)
        for i in 0..<data.count {
            out.data[i] = Float(data[i])
        }
        return out
    }
}

@inlinable
public func luminance(_ rgb: SIMD3<Float>) -> Float {
    rgb.x * 0.299 + rgb.y * 0.587 + rgb.z * 0.114
}
