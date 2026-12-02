// Numbers fitted by Bench/fit3.py. Do not edit them by hand.
import Foundation

/// Five complex Gaussians exp((-b + ia)·x²) shared by every lens character.
///
/// A 2-D complex Gaussian is separable, so each one costs a horizontal and a vertical pass.
/// A lens "character" is just ten real weights on the same five passes, which is why edge
/// and centre can be dialled continuously: the least-squares fit is linear in its target.
enum LensKernel {
    static let components = 5
    /// Kernel half-width in units of the blur radius.
    static let support: Float = 1.20
    static let a: [Float] = [1.47087061, 5.18718144, 9.51079563, 13.9334709, 18.4136038]
    static let b: [Float] = [3.27989015, 3.40942812, 3.28010517, 3.00107097, 2.39537948]

    /// (A, B) per component: profile(r) = Σ exp(-b r²)·(A cos(a r²) + B sin(a r²)).
    typealias Weights = [SIMD2<Float>]
    static let disc: Weights = [SIMD2(4.0872736, 6.64880513), SIMD2(-2.06405882, -5.69831219), SIMD2(-1.80854038, 1.95303573), SIMD2(0.743542462, 0.41723824), SIMD2(0.0480139943, -0.141799709)]
    static let bubble: Weights = [SIMD2(4.40454804, 9.2548592), SIMD2(-1.34576911, -9.2686066), SIMD2(-3.62898173, 2.55790351), SIMD2(1.07634532, 1.00685057), SIMD2(0.160803579, -0.219364391)]
    static let creamy: Weights = [SIMD2(3.02714773, 3.11152479), SIMD2(-0.468084617, -0.629811456), SIMD2(-0.000616301343, 0.0483249809), SIMD2(-0.0391256099, 0.0190947762), SIMD2(0.00434705013, 0.00468686598)]
    static let donut: Weights = [SIMD2(4.50074226, 8.32283687), SIMD2(-3.10768092, -7.1862856), SIMD2(-2.45307297, 2.24370541), SIMD2(0.97387282, 0.334979701), SIMD2(0.135270324, -0.285378407)]

    /// - Parameters:
    ///   - edge: -1 apodised (soft edge) … 0 even disc … +1 bright rim (soap bubble).
    ///   - hollow: 0 … 1 central obstruction (mirror lens).
    static func weights(edge: Float, hollow: Float) -> Weights {
        let e = min(max(edge, -1), 1), h = min(max(hollow, 0), 1)
        let rim = e >= 0 ? bubble : creamy
        return (0..<components).map { i in
            let d = disc[i] + (rim[i] - disc[i]) * abs(e)
            return d + (donut[i] - d) * h
        }
    }

    /// Discrete 1-D sums K_j(r) = Σ_i exp((-b + ia)(i/r)²) for |i/r| ≤ support, used to
    /// normalise the passes so a flat field stays exactly flat at any fractional radius.
    static let sumStep: Float = 1.0 / 128
    static let sumCount = 6400 // up to r = 50 px
    static func sums() -> [SIMD2<Float>] {
        var out = [SIMD2<Float>](repeating: .init(1, 0), count: sumCount * components)
        for k in 1..<sumCount {
            let r = Double(k) * Double(sumStep)
            let n = Int(Double(support) * r)
            for j in 0..<components {
                var re = 1.0, im = 0.0
                for i in stride(from: 1, through: n, by: 1) {
                    let x2 = (Double(i) / r) * (Double(i) / r)
                    let t = min(max((x2 - 1.25) / (1.44 - 1.25), 0), 1) // same fade as `window` in Lens.metal
                    let e = 2 * exp(-Double(b[j]) * x2) * (1 - t * t * (3 - 2 * t))
                    re += e * cos(Double(a[j]) * x2); im += e * sin(Double(a[j]) * x2)
                }
                out[j * sumCount + k] = .init(Float(re), Float(im))
            }
        }
        return out
    }
}
