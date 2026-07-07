import Foundation
import Accelerate

/// cv2.kmeans equivalent: k-means++ seeding, Lloyd iterations with
/// TermCriteria(EPS + MAX_ITER), best-of-N attempts by compactness.
public enum KMeans {

    public struct Result: Sendable {
        public var labels: [Int32]
        public var centers: [SIMD3<Float>]
        public var compactness: Float
    }

    public static func run(
        _ points: [SIMD3<Float>], k: Int, attempts: Int,
        maxIter: Int, epsilon: Float, rng: inout PainterlyRNG
    ) -> Result {
        precondition(!points.isEmpty && k > 0)
        let k = min(k, points.count)
        let scratch = AssignScratch(points: points, k: k)
        var best: Result? = nil
        for _ in 0..<attempts {
            let r = runOnce(points, k: k, maxIter: maxIter, epsilon: epsilon, rng: &rng, scratch: scratch)
            if best == nil || r.compactness < best!.compactness {
                best = r
            }
        }
        return best!
    }

    private static func runOnce(
        _ points: [SIMD3<Float>], k: Int, maxIter: Int, epsilon: Float,
        rng: inout PainterlyRNG, scratch: AssignScratch
    ) -> Result {
        var centers = seedPlusPlus(points, k: k, rng: &rng)
        var labels = [Int32](repeating: 0, count: points.count)
        var counts = [Int](repeating: 0, count: k)
        var sums = [SIMD3<Float>](repeating: .zero, count: k)
        let eps2 = epsilon * epsilon

        for _ in 0..<maxIter {
            scratch.assign(centers: centers, labels: &labels)

            for i in 0..<k { counts[i] = 0; sums[i] = .zero }
            for (i, p) in points.enumerated() {
                let l = Int(labels[i])
                counts[l] += 1
                sums[l] += p
            }
            // OpenCV refills an emptied cluster from the farthest point of the
            // biggest cluster; a random point is enough for palette work.
            var maxShift2: Float = 0
            for c in 0..<k {
                let newCenter: SIMD3<Float>
                if counts[c] == 0 {
                    newCenter = points[rng.integer(below: points.count)]
                } else {
                    newCenter = sums[c] / Float(counts[c])
                }
                let d = newCenter - centers[c]
                maxShift2 = max(maxShift2, simd_lengthSquared(d))
                centers[c] = newCenter
            }
            if maxShift2 <= eps2 { break }
        }

        let compactness = scratch.assign(centers: centers, labels: &labels, accumulateDistance: true)
        return Result(labels: labels, centers: centers, compactness: compactness)
    }

    /// Nearest-center assignment as one GEMM: argmin_k |p-c|² == argmin_k
    /// (|c|² - 2 p·c), and the p·c matrix is points(n×3) × centersᵀ(3×k).
    /// The scalar per-point loop was the whole pipeline's bottleneck at large
    /// sampling sizes (n·k·iterations·attempts grows to ~10⁹ at max settings).
    private final class AssignScratch: @unchecked Sendable {
        private let flat: [Float]          // n×3 row-major
        private let pointNorms: [Float]    // |p|² per point, for compactness
        private let n: Int
        private var scores: [Float]        // n×k GEMM output, reused
        private let k: Int

        init(points: [SIMD3<Float>], k: Int) {
            n = points.count
            self.k = k
            var f = [Float](repeating: 0, count: n * 3)
            var norms = [Float](repeating: 0, count: n)
            for (i, p) in points.enumerated() {
                f[i * 3] = p.x
                f[i * 3 + 1] = p.y
                f[i * 3 + 2] = p.z
                norms[i] = simd_lengthSquared(p)
            }
            flat = f
            pointNorms = norms
            scores = [Float](repeating: 0, count: n * k)
        }

        @discardableResult
        func assign(
            centers: [SIMD3<Float>], labels: inout [Int32],
            accumulateDistance: Bool = false
        ) -> Float {
            let kc = centers.count
            var cFlat = [Float](repeating: 0, count: kc * 3)
            var cNorm = [Float](repeating: 0, count: kc)
            for (i, c) in centers.enumerated() {
                cFlat[i * 3] = c.x
                cFlat[i * 3 + 1] = c.y
                cFlat[i * 3 + 2] = c.z
                cNorm[i] = simd_lengthSquared(c)
            }
            // scores = -2 · P · Cᵀ
            flat.withUnsafeBufferPointer { p in
                cFlat.withUnsafeBufferPointer { c in
                    scores.withUnsafeMutableBufferPointer { s in
                        cblas_sgemm(
                            CblasRowMajor, CblasNoTrans, CblasTrans,
                            Int32(n), Int32(kc), 3,
                            -2, p.baseAddress, 3, c.baseAddress, 3,
                            0, s.baseAddress, Int32(kc))
                    }
                }
            }
            var total: Float = 0
            scores.withUnsafeBufferPointer { s in
                labels.withUnsafeMutableBufferPointer { l in
                    if accumulateDistance {
                        for i in 0..<n {
                            let row = i * kc
                            var bestD = cNorm[0] + s[row]
                            var bestC: Int32 = 0
                            for c in 1..<kc {
                                let d = cNorm[c] + s[row + c]
                                if d < bestD { bestD = d; bestC = Int32(c) }
                            }
                            l[i] = bestC
                            total += max(0, bestD + pointNorms[i])
                        }
                    } else {
                        let lBase = l.baseAddress!
                        let sBase = s.baseAddress!
                        let workers = max(1, min(ProcessInfo.processInfo.activeProcessorCount, n / 4096))
                        let per = (n + workers - 1) / workers
                        cNorm.withUnsafeBufferPointer { cn in
                            let cnBase = cn.baseAddress!
                            DispatchQueue.concurrentPerform(iterations: workers) { wi in
                                for i in (wi * per)..<min((wi + 1) * per, n) {
                                    let row = sBase + i * kc
                                    var bestD = cnBase[0] + row[0]
                                    var bestC: Int32 = 0
                                    for c in 1..<kc {
                                        let d = cnBase[c] + row[c]
                                        if d < bestD { bestD = d; bestC = Int32(c) }
                                    }
                                    lBase[i] = bestC
                                }
                            }
                        }
                    }
                }
            }
            return total
        }
    }

    private static func seedPlusPlus(_ points: [SIMD3<Float>], k: Int, rng: inout PainterlyRNG) -> [SIMD3<Float>] {
        var centers = [points[rng.integer(below: points.count)]]
        var minD2 = [Float](repeating: 0, count: points.count)
        for (i, p) in points.enumerated() {
            minD2[i] = simd_lengthSquared(p - centers[0])
        }
        while centers.count < k {
            var total: Float = 0
            for d in minD2 { total += d }
            var next = 0
            if total > 0 {
                let target = rng.random() * total
                var acc: Float = 0
                for (i, d) in minD2.enumerated() {
                    acc += d
                    if acc >= target { next = i; break }
                }
            } else {
                next = rng.integer(below: points.count)
            }
            let c = points[next]
            centers.append(c)
            for (i, p) in points.enumerated() {
                minD2[i] = min(minD2[i], simd_lengthSquared(p - c))
            }
        }
        return centers
    }
}

@inlinable
func simd_lengthSquared(_ v: SIMD3<Float>) -> Float {
    v.x * v.x + v.y * v.y + v.z * v.z
}
