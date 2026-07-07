import Foundation

/// Gray gradients -> normal map / flow field (stroke direction field).
///
/// Key invariant: stroke direction = edge tangent (isophote), a pi-periodic
/// orientation rather than a vector. Any smoothing or resampling must happen
/// on the structure tensor (equivalently in the 2-theta complex domain);
/// averaging raw angles breaks at the 0/pi wraparound.
public enum FlowMap {

    public static func gradients(_ gray: GrayImage) -> (gx: GrayImage, gy: GrayImage) {
        Ops.sobel3(gray)
    }

    /// Treats the blurred gray image as a height field and derives a
    /// tangent-space normal map (hence the overall blue-purple tint).
    public static func normalMap(gx: GrayImage, gy: GrayImage, strength: Float = 4) -> RGB8Image {
        let w = gx.width, h = gx.height
        var out = RGB8Image(width: w, height: h)
        gx.data.withUnsafeBufferPointer { gxp in
            gy.data.withUnsafeBufferPointer { gyp in
                out.data.withUnsafeMutableBufferPointer { o in
                    for i in 0..<(w * h) {
                        let nx = -gxp[i] * strength
                        let ny = gyp[i] * strength
                        let nz: Float = 1
                        let norm = sqrtf(nx * nx + ny * ny + nz * nz)
                        o[i * 3] = encode(nx / norm)
                        o[i * 3 + 1] = encode(ny / norm)
                        o[i * 3 + 2] = encode(nz / norm)
                    }
                }
            }
        }
        return out
    }

    /// Structure-tensor smoothed orientation field.
    ///
    /// Returns per-pixel `theta` — the stroke direction (edge tangent, radians,
    /// pi-periodic) — and `coherence` in 0...1, the confidence of that
    /// orientation (degree of anisotropy; near 0 in flat regions).
    public static func flowField(gx: GrayImage, gy: GrayImage, smoothSigma: Float) -> (theta: GrayImage, coherence: GrayImage) {
        let w = gx.width, h = gx.height
        let n = w * h
        var pxx = GrayImage(width: w, height: h)
        var pxy = GrayImage(width: w, height: h)
        var pyy = GrayImage(width: w, height: h)
        gx.data.withUnsafeBufferPointer { a in
            gy.data.withUnsafeBufferPointer { b in
                pxx.data.withUnsafeMutableBufferPointer { xx in
                    pxy.data.withUnsafeMutableBufferPointer { xy in
                        pyy.data.withUnsafeMutableBufferPointer { yy in
                            for i in 0..<n {
                                xx[i] = a[i] * a[i]
                                xy[i] = a[i] * b[i]
                                yy[i] = b[i] * b[i]
                            }
                        }
                    }
                }
            }
        }
        let jxx = Ops.gaussianBlur(pxx, sigma: smoothSigma)
        let jxy = Ops.gaussianBlur(pxy, sigma: smoothSigma)
        let jyy = Ops.gaussianBlur(pyy, sigma: smoothSigma)

        var theta = GrayImage(width: w, height: h)
        var coherence = GrayImage(width: w, height: h)
        jxx.data.withUnsafeBufferPointer { xx in
            jxy.data.withUnsafeBufferPointer { xy in
                jyy.data.withUnsafeBufferPointer { yy in
                    theta.data.withUnsafeMutableBufferPointer { th in
                        coherence.data.withUnsafeMutableBufferPointer { co in
                            for i in 0..<n {
                                // The principal eigenvector of the structure tensor is the
                                // smoothed gradient orientation; strokes run perpendicular to it.
                                let phi = 0.5 * atan2f(2 * xy[i], xx[i] - yy[i])
                                th[i] = phi + Float.pi / 2

                                let diff = xx[i] - yy[i]
                                let tmp = sqrtf(diff * diff + 4 * xy[i] * xy[i])
                                let lam1 = (xx[i] + yy[i] + tmp) / 2
                                let lam2 = (xx[i] + yy[i] - tmp) / 2
                                co[i] = lam1 + lam2 > 1e-8
                                    ? (lam1 - lam2) / (lam1 + lam2 + 1e-8)
                                    : 0
                            }
                        }
                    }
                }
            }
        }
        return (theta, coherence)
    }

    /// Flow-field visualization. The orientation is pi-periodic, so it is
    /// encoded as 2-theta into R/G; the swing is damped and the base lifted
    /// to get the olive-green flow-map texture look.
    public static func flowMapVis(theta: GrayImage, coherence: GrayImage) -> RGB8Image {
        let w = theta.width, h = theta.height
        var out = RGB8Image(width: w, height: h)
        theta.data.withUnsafeBufferPointer { t in
            coherence.data.withUnsafeBufferPointer { c in
                out.data.withUnsafeMutableBufferPointer { o in
                    for i in 0..<(w * h) {
                        let scale = 0.3 + 0.7 * c[i]
                        let r = cosf(2 * t[i]) * 0.22 * scale + 0.52
                        let g = sinf(2 * t[i]) * 0.22 * scale + 0.50
                        let b = c[i] * 0.18 + 0.06
                        o[i * 3] = clip01ToU8(r)
                        o[i * 3 + 1] = clip01ToU8(g)
                        o[i * 3 + 2] = clip01ToU8(b)
                    }
                }
            }
        }
        return out
    }

    /// (n*0.5+0.5)*255 truncated to uint8, matching numpy's astype.
    @inline(__always)
    private static func encode(_ v: Float) -> UInt8 {
        UInt8(min(max((v * 0.5 + 0.5) * 255, 0), 255))
    }

    /// np.clip(v, 0, 1) * 255 truncated to uint8, matching numpy's astype.
    @inline(__always)
    private static func clip01ToU8(_ v: Float) -> UInt8 {
        UInt8(min(max(v, 0), 1) * 255)
    }
}
