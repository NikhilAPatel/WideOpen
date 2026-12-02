import Accelerate
import CoreGraphics
import CoreML
import Foundation

/// Inverse depth (1/metres) on a regular grid covering the whole photo.
/// Row 0 is the top of the upright image.
struct DepthField: Sendable {
    enum Source: String, Sendable { case model, embedded, synthetic }
    var width: Int
    var height: Int
    var inverseMetres: [Float]
    var source: Source

    func sample(_ u: Double, _ v: Double) -> Float {
        let x = min(max(Int(u * Double(width)), 0), width - 1)
        let y = min(max(Int(v * Double(height)), 0), height - 1)
        return inverseMetres[y * width + x]
    }
}

enum DepthError: LocalizedError {
    case modelMissing, badOutput
    var errorDescription: String? {
        switch self {
        case .modelMissing: "The depth model isn’t in this build."
        case .badOutput: "The depth model returned nothing usable."
        }
    }
}

/// Runs Depth Pro 2 (Core ML) on a still photo.
///
/// The published packages take landscape 16:9 frames, so a 4:3 or portrait photo is
/// padded for one global pass, then re-read in 16:9 tiles. Each tile is matched to the
/// global pass by a scale and a smooth drift in inverse depth, which keeps the layout and
/// metric scale of the global pass and the edges of the tiles.
actor DepthEstimator {
    struct Size: Sendable { let w: Int, h: Int; var function: String { "res_\(w)x\(h)" } }
    static let standard = Size(w: 854, h: 480)

    private let model: MLModel
    private let size: Size
    private let fovURL: URL?
    private let units: MLComputeUnits
    private var loadedFOV: MLModel?
    private(set) var lastTiming: [(String, Double)] = []

    init(depthModel url: URL, fovModel fovURL: URL?, size: Size = DepthEstimator.standard,
         units: MLComputeUnits = .cpuAndGPU) throws {
        let config = MLModelConfiguration()
        config.computeUnits = units
        config.functionName = size.function
        model = try MLModel(contentsOf: try Self.compiled(url), configuration: config)
        self.size = size
        self.units = units
        self.fovURL = fovURL
    }

    /// Only photos without a focal length need this, so it loads on first use.
    private func fovModel() throws -> MLModel? {
        if let loadedFOV { return loadedFOV }
        guard let fovURL else { return nil }
        let c = MLModelConfiguration()
        c.computeUnits = units
        loadedFOV = try MLModel(contentsOf: Self.compiled(fovURL), configuration: c)
        return loadedFOV
    }

    /// Compiles once and keeps the result in Caches. `compileModel` leaves a fresh copy in the
    /// temporary folder on every call, and these are hundreds of megabytes each.
    private static func compiled(_ url: URL) throws -> URL {
        if url.pathExtension == "mlmodelc" { return url }
        let fm = FileManager.default
        let dir = URL.cachesDirectory.appending(path: "WideOpenModels")
        let kept = dir.appending(path: url.deletingPathExtension().lastPathComponent + ".mlmodelc")
        if fm.fileExists(atPath: kept.path) { return kept }
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let fresh = try MLModel.compileModel(at: url)
        try fm.moveItem(at: fresh, to: kept)
        return kept
    }

    /// - Parameter focalPixels: focal length in pixels of `image`, or nil to estimate it.
    func estimate(_ image: CGImage, focalPixels: Double?, tiles: Bool = true) throws -> (DepthField, focal: Double) {
        lastTiming = []
        let W = Double(image.width), H = Double(image.height)
        let t0 = Date()
        let focal = try focalPixels ?? estimateFocal(image)
        if focalPixels == nil { lastTiming.append(("field of view", -t0.timeIntervalSinceNow)) }

        // Global pass: whole photo, padded to 16:9.
        let t1 = Date()
        let aspect = Double(size.w) / Double(size.h)
        var full = CGRect(x: 0, y: 0, width: W, height: H)
        if W / H < aspect {
            let w = H * aspect
            full = CGRect(x: (W - w) / 2, y: 0, width: w, height: H)
        } else {
            let h = W / aspect
            full = CGRect(x: 0, y: (H - h) / 2, width: W, height: h)
        }
        let global = try run(image, crop: full, focal: focal)
        lastTiming.append(("global pass", -t1.timeIntervalSinceNow))

        // Output grid: tile resolution, capped so later passes stay cheap.
        let outLong = 1536.0
        let s = min(1, outLong / max(W, H))
        let ow = Int((W * s).rounded()), oh = Int((H * s).rounded())
        var out = [Float](repeating: 0, count: ow * oh)
        for y in 0..<oh {
            for x in 0..<ow {
                let px = (Double(x) + 0.5) / s, py = (Double(y) + 0.5) / s
                out[y * ow + x] = global.sample(px, py)
            }
        }
        if tiles {
            let t2 = Date()
            try refine(&out, ow, oh, s, image, focal, global)
            lastTiming.append(("tiles", -t2.timeIntervalSinceNow))
        }
        return (DepthField(width: ow, height: oh, inverseMetres: out, source: .model), focal)
    }

    // MARK: Tiles

    private func refine(_ out: inout [Float], _ ow: Int, _ oh: Int, _ s: Double, _ image: CGImage,
                        _ focal: Double, _ global: Tile) throws {
        let W = Double(image.width), H = Double(image.height)
        let aspect = Double(size.w) / Double(size.h)
        // 16:9 windows with ~30 % overlap. Portrait photos use full-width windows so each
        // tile still sees enough of the scene; landscape ones zoom in.
        let portrait = W / H < 1
        let tileW = portrait ? W : min(W, max(W * 0.62, Double(size.w)))
        let tileH = min(H, tileW / aspect)
        let nx = max(1, Int(ceil((W - tileW) / (tileW * 0.7))) + 1)
        let ny = max(1, Int(ceil((H - tileH) / (tileH * 0.7))) + 1)
        if nx * ny == 1 && tileW >= W * 0.99 && tileH >= H * 0.99 { return }

        var acc = [Float](repeating: 0, count: ow * oh)
        var wgt = [Float](repeating: 0, count: ow * oh)
        for j in 0..<ny {
            for i in 0..<nx {
                let x0 = nx == 1 ? 0 : Double(i) * (W - tileW) / Double(nx - 1)
                let y0 = ny == 1 ? 0 : Double(j) * (H - tileH) / Double(ny - 1)
                let rect = CGRect(x: x0, y: y0, width: tileW, height: tileH)
                let tile = try run(image, crop: rect, focal: focal)

                // Metric tiles differ from the global pass by a scale (robust median ratio)…
                let gw = 61, gh = 35
                var g = [Float](repeating: 0, count: gw * gh), t = g
                for gy in 0..<gh {
                    for gx in 0..<gw {
                        let px = x0 + Double(gx) / Double(gw - 1) * tileW
                        let py = y0 + Double(gy) / Double(gh - 1) * tileH
                        g[gy * gw + gx] = global.sample(px, py); t[gy * gw + gx] = tile.sample(px, py)
                    }
                }
                let a = Self.medianRatio(g, t)
                // …plus a smooth drift, which would otherwise show as bands between tiles.
                // Only the low frequencies of the global pass are used, so tile edges survive.
                let drift = Self.smoothResidual(g, t, a, gw, gh)

                let ox0 = max(0, Int((x0 * s).rounded(.down))), ox1 = min(ow, Int(((x0 + tileW) * s).rounded(.up)))
                let oy0 = max(0, Int((y0 * s).rounded(.down))), oy1 = min(oh, Int(((y0 + tileH) * s).rounded(.up)))
                for y in oy0..<oy1 {
                    let py = (Double(y) + 0.5) / s
                    let fy = (py - y0) / tileH
                    for x in ox0..<ox1 {
                        let px = (Double(x) + 0.5) / s
                        let fx = (px - x0) / tileW
                        // Feather only on tile sides that are interior to the photo.
                        var w: Float = 1
                        if x0 > 1 { w *= Self.ramp(fx) }
                        if x0 + tileW < W - 1 { w *= Self.ramp(1 - fx) }
                        if y0 > 1 { w *= Self.ramp(fy) }
                        if y0 + tileH < H - 1 { w *= Self.ramp(1 - fy) }
                        w = max(w, 1e-4)
                        let v = max(0, tile.sample(px, py) * a * exp(Self.bilinear(drift, gw, gh, fx, fy)))
                        acc[y * ow + x] += v * w; wgt[y * ow + x] += w
                    }
                }
            }
        }
        for i in out.indices where wgt[i] > 1e-3 { out[i] = acc[i] / wgt[i] }
    }

    private static func ramp(_ f: Double) -> Float {
        let t = min(max(f / 0.2, 0), 1)
        return Float(t * t * (3 - 2 * t))
    }

    private static func medianRatio(_ g: [Float], _ t: [Float]) -> Float {
        let top = t.sorted()[t.count * 9 / 10]
        var r = [Float]()
        for i in g.indices where t[i] > top * 0.08 { r.append(g[i] / t[i]) }
        guard !r.isEmpty else { return 1 }
        r.sort()
        return min(max(r[r.count / 2], 0.4), 2.5)
    }

    /// Smooth log-ratio between global and tile, so that zero (sky) stays zero.
    private static func smoothResidual(_ g: [Float], _ t: [Float], _ a: Float, _ w: Int, _ h: Int) -> [Float] {
        let eps = max(g.sorted()[g.count * 9 / 10] * 0.03, 1e-5)
        var d = [Float](repeating: 0, count: w * h)
        // 3×3 median first: global and tile edges never line up exactly.
        for y in 0..<h {
            for x in 0..<w {
                var n = [Float]()
                for j in -1...1 { for i in -1...1 {
                    let k = min(max(y + j, 0), h - 1) * w + min(max(x + i, 0), w - 1)
                    n.append(log((g[k] + eps) / (a * t[k] + eps)))
                } }
                n.sort()
                d[y * w + x] = min(max(n[4], -0.7), 0.7)
            }
        }
        for _ in 0..<3 { d = box(box(d, w, h, 3, true), w, h, 3, false) }
        return d
    }

    private static func box(_ s: [Float], _ w: Int, _ h: Int, _ r: Int, _ horizontal: Bool) -> [Float] {
        var o = s
        for y in 0..<h {
            for x in 0..<w {
                var sum: Float = 0
                for k in -r...r {
                    let xx = horizontal ? min(max(x + k, 0), w - 1) : x
                    let yy = horizontal ? y : min(max(y + k, 0), h - 1)
                    sum += s[yy * w + xx]
                }
                o[y * w + x] = sum / Float(2 * r + 1)
            }
        }
        return o
    }

    private static func bilinear(_ v: [Float], _ w: Int, _ h: Int, _ fx: Double, _ fy: Double) -> Float {
        let x = min(max(fx, 0), 1) * Double(w - 1) * 0.9999, y = min(max(fy, 0), 1) * Double(h - 1) * 0.9999
        let xi = Int(x), yi = Int(y), ax = Float(x - Double(xi)), ay = Float(y - Double(yi))
        let k = yi * w + xi
        return (v[k] * (1 - ax) + v[k + 1] * ax) * (1 - ay) + (v[k + w] * (1 - ax) + v[k + w + 1] * ax) * ay
    }

    private static func mirror(_ i: Int, _ lo: Int, _ hi: Int) -> Int {
        let n = max(hi - lo, 1)
        var k = (i - lo) % (2 * n)
        if k < 0 { k += 2 * n }
        return lo + (k < n ? k : 2 * n - 1 - k)
    }

    // MARK: One model call

    struct Tile {
        let crop: CGRect, w: Int, h: Int
        let values: [Float]
        /// Bilinear sample at photo pixel coordinates.
        func sample(_ px: Double, _ py: Double) -> Float {
            let x = min(max((px - crop.minX) / crop.width * Double(w) - 0.5, 0), Double(w) - 1.001)
            let y = min(max((py - crop.minY) / crop.height * Double(h) - 0.5, 0), Double(h) - 1.001)
            let xi = Int(x), yi = Int(y)
            let fx = Float(x - Double(xi)), fy = Float(y - Double(yi))
            let a = values[yi * w + xi], b = values[yi * w + xi + 1]
            let c = values[(yi + 1) * w + xi], d = values[(yi + 1) * w + xi + 1]
            return (a * (1 - fx) + b * fx) * (1 - fy) + (c * (1 - fx) + d * fx) * fy
        }
    }

    private func run(_ image: CGImage, crop: CGRect, focal: Double) throws -> Tile {
        let frame = try Self.frame(image, crop: crop, width: size.w, height: size.h)
        // A fresh state per call: a still photo is the first frame of its own "video".
        let state = model.makeState()
        let input = try MLDictionaryFeatureProvider(dictionary: ["frame": MLFeatureValue(multiArray: frame)])
        let result = try model.prediction(from: input, using: state)
        guard let inv = result.featureValue(for: "inverse_depth")?.multiArrayValue else { throw DepthError.badOutput }
        // inverse_depth = f_px / (W · metres), with f_px measured on the (padded) frame.
        let focalOnFrame = focal * Double(size.w) / crop.width
        let k = Float(Double(size.w) / focalOnFrame)
        var v = [Float](repeating: 0, count: size.w * size.h)
        let strideY = inv.strides[1].intValue, strideX = inv.strides[2].intValue
        inv.withUnsafeBytes { raw in
            let p = raw.bindMemory(to: Float16.self)
            for y in 0..<size.h {
                for x in 0..<size.w {
                    let f = Float(p[y * strideY + x * strideX]) * k
                    v[y * size.w + x] = f.isFinite ? max(0, f) : 0
                }
            }
        }
        return Tile(crop: crop, w: size.w, h: size.h, values: v)
    }

    private func estimateFocal(_ image: CGImage) throws -> Double {
        let W = Double(image.width), H = Double(image.height)
        guard let fovModel = try fovModel() else { return 26 / 43.267 * hypot(W, H) } // main-camera guess
        // The estimator wants a real 16:9 picture: padding fools it, a centre crop does not.
        let a = 896.0 / 512.0
        let w = min(W, H * a), h = w / a
        let frame = try Self.frame(image, crop: CGRect(x: (W - w) / 2, y: (H - h) / 2, width: w, height: h),
                                   width: 896, height: 512)
        let r = try fovModel.prediction(from: MLDictionaryFeatureProvider(dictionary: ["frame": MLFeatureValue(multiArray: frame)]))
        guard let f = r.featureValue(for: "fov")?.multiArrayValue else { throw DepthError.badOutput }
        // Output is (horizontal, vertical) in degrees; checked against EXIF in Bench.
        let fovX = min(max(f[0].doubleValue, 4), 130) * .pi / 180
        return w / 2 / tan(fovX / 2)
    }

    /// RGB planes in [0, 1], sRGB-encoded, mirrored outside the photo.
    static func frame(_ image: CGImage, crop: CGRect, width: Int, height: Int) throws -> MLMultiArray {
        var px = [UInt8](repeating: 0, count: width * height * 4)
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        px.withUnsafeMutableBytes { buf in
            let ctx = CGContext(data: buf.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                bytesPerRow: width * 4, space: cs,
                                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
            ctx.interpolationQuality = .high
            let sx = Double(width) / crop.width, sy = Double(height) / crop.height
            let iw = Double(image.width) * sx, ih = Double(image.height) * sy
            let x = -crop.minX * sx
            let yTop = -crop.minY * sy
            ctx.draw(image, in: CGRect(x: x, y: Double(height) - yTop - ih, width: iw, height: ih))
        }
        // Mirror the photo into the padding: flat replicated bars read as walls to the model.
        let sx = Double(width) / crop.width, sy = Double(height) / crop.height
        let l = max(0, Int((-crop.minX * sx).rounded(.up))), r = min(width, Int(((Double(image.width) - crop.minX) * sx).rounded(.down)))
        let t = max(0, Int((-crop.minY * sy).rounded(.up))), b = min(height, Int(((Double(image.height) - crop.minY) * sy).rounded(.down)))

        let arr = try MLMultiArray(shape: [1, 3, NSNumber(value: height), NSNumber(value: width)], dataType: .float16)
        let s1 = arr.strides[1].intValue, s2 = arr.strides[2].intValue, s3 = arr.strides[3].intValue
        arr.withUnsafeMutableBytes { raw, _ in
            let p = raw.bindMemory(to: Float16.self)
            for y in 0..<height {
                let yy = Self.mirror(y, t, b)
                for x in 0..<width {
                    let xx = Self.mirror(x, l, r)
                    let i = (yy * width + xx) * 4
                    for c in 0..<3 { p[c * s1 + y * s2 + x * s3] = Float16(px[i + c]) / 255 }
                }
            }
        }
        return arr
    }
}
