import Foundation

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
        var best: Result? = nil
        for _ in 0..<attempts {
            let r = runOnce(points, k: k, maxIter: maxIter, epsilon: epsilon, rng: &rng)
            if best == nil || r.compactness < best!.compactness {
                best = r
            }
        }
        return best!
    }

    private static func runOnce(
        _ points: [SIMD3<Float>], k: Int, maxIter: Int, epsilon: Float,
        rng: inout PainterlyRNG
    ) -> Result {
        var centers = seedPlusPlus(points, k: k, rng: &rng)
        var labels = [Int32](repeating: 0, count: points.count)
        var counts = [Int](repeating: 0, count: k)
        var sums = [SIMD3<Float>](repeating: .zero, count: k)
        let eps2 = epsilon * epsilon

        for _ in 0..<maxIter {
            assign(points, centers: centers, labels: &labels)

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

        assign(points, centers: centers, labels: &labels)
        var compactness: Float = 0
        for (i, p) in points.enumerated() {
            let d = p - centers[Int(labels[i])]
            compactness += simd_lengthSquared(d)
        }
        return Result(labels: labels, centers: centers, compactness: compactness)
    }

    private static func assign(_ points: [SIMD3<Float>], centers: [SIMD3<Float>], labels: inout [Int32]) {
        for (i, p) in points.enumerated() {
            var bestD: Float = .greatestFiniteMagnitude
            var bestC: Int32 = 0
            for (c, ctr) in centers.enumerated() {
                let d = simd_lengthSquared(p - ctr)
                if d < bestD {
                    bestD = d
                    bestC = Int32(c)
                }
            }
            labels[i] = bestC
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
