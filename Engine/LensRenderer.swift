import CoreGraphics
import Foundation
import Metal
import simd

struct LensUniforms {
    var size: SIMD2<Float>
    var diag: Float, maxRadius: Float
    var photoFocal: Float, lensFocal: Float, fNumber: Float, focus: Float
    var mapping: Float, swirl: Float, squeeze: Float, dispersion: Float
    var lateral: Float, glow: Float, falloff: Float, beta: Float
}

struct LayerUniforms {
    var index: Float, scale: Float, first: Float, rHi: Float
    var nearEdge: Float, farEdge: Float, farSoft: Float, pad: Float = 0
    var count: Float, sumStep: Float
    var support: Float, component: Float
    var size: SIMD2<Float>
    var comp: (SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>)
}

enum RenderError: LocalizedError {
    case noMetal, outOfMemory, gpu(String)
    var errorDescription: String? {
        switch self {
        case .noMetal: "This device can’t run the lens engine."
        case .outOfMemory: "Not enough memory for a photo this large."
        case .gpu(let m): "The lens engine stopped: \(m)"
        }
    }
}

/// A photo and its depth at one working resolution.
final class LensScene: @unchecked Sendable {
    let width: Int, height: Int
    let photo: MTLTexture        // linear Display P3
    let inverseDepth: MTLTexture // 1/m, at working resolution
    let photoFocal: Double       // 35 mm-equivalent
    fileprivate var qm: MTLTexture?
    init(width: Int, height: Int, photo: MTLTexture, inverseDepth: MTLTexture, photoFocal: Double) {
        self.width = width; self.height = height; self.photo = photo
        self.inverseDepth = inverseDepth; self.photoFocal = photoFocal
    }
    var diagonal: Double { hypot(Double(width), Double(height)) }
}

struct RenderResult: @unchecked Sendable {
    let image: MTLTexture   // linear Display P3
    let focusMap: MTLTexture // signed log blur radius
    let gpuSeconds: Double
    let layers: Int
}

/// Layered lens simulation. One render at a time per instance.
final class LensRenderer: @unchecked Sendable {
    let device: MTLDevice
    let queue: MTLCommandQueue
    let library: MTLLibrary
    private let lock = NSLock()
    private var pipelines: [String: MTLComputePipelineState] = [:]
    private var pool: [String: [MTLTexture]] = [:]
    private var lent: [(String, MTLTexture)] = []
    private let sums: MTLBuffer
    private let bins: MTLBuffer

    init(device: MTLDevice? = MTLCreateSystemDefaultDevice(), library: MTLLibrary? = nil) throws {
        guard let device, let queue = device.makeCommandQueue(),
              let lib = library ?? device.makeDefaultLibrary() else { throw RenderError.noMetal }
        self.device = device; self.queue = queue; self.library = lib
        let s = LensKernel.sums()
        sums = device.makeBuffer(bytes: s, length: s.count * MemoryLayout<SIMD2<Float>>.stride, options: .storageModeShared)!
        bins = device.makeBuffer(length: 21 * 4, options: .storageModeShared)!
    }

    // MARK: Scene

    func makeScene(photo cg: CGImage, depth: DepthField, photoFocal: Double, longSide: Int) throws -> LensScene {
        lock.lock(); defer { lock.unlock() }
        let s = min(1, Double(longSide) / Double(max(cg.width, cg.height)))
        let w = max(16, Int((Double(cg.width) * s).rounded())), h = max(16, Int((Double(cg.height) * s).rounded()))
        let photo = try upload(cg, w, h)
        let low = try texture(depth.width, depth.height, .r32Float)
        depth.inverseMetres.withUnsafeBytes {
            low.replace(region: MTLRegionMake2D(0, 0, depth.width, depth.height), mipmapLevel: 0,
                        withBytes: $0.baseAddress!, bytesPerRow: depth.width * 4)
        }
        let guide = try texture(depth.width, depth.height, .rgba16Float)
        let iz = try texture(w, h, .r32Float)
        let cb = queue.makeCommandBuffer()!, e = cb.makeComputeCommandEncoder()!
        run(e, "guideLow", [photo, guide], depth.width, depth.height)
        let rough = try texture(w, h, .r32Float)
        let crisp = try texture(depth.width, depth.height, .r32Float)
        run(e, "sharpenDepth", [low, crisp], depth.width, depth.height)
        run(e, "refineDepth", [crisp, guide, photo, rough], w, h)
        run(e, "medianDepth", [rough, iz], w, h)
        e.endEncoding(); cb.commit(); cb.waitUntilCompleted()
        if let err = cb.error { throw RenderError.gpu(err.localizedDescription) }
        return LensScene(width: w, height: h, photo: photo, inverseDepth: iz, photoFocal: photoFocal)
    }

    /// Ground-truth path for the benchmark: textures are used as given.
    func makeScene(photo: MTLTexture, inverseDepth: MTLTexture, photoFocal: Double) -> LensScene {
        LensScene(width: photo.width, height: photo.height, photo: photo, inverseDepth: inverseDepth, photoFocal: photoFocal)
    }

    func upload(_ cg: CGImage, _ w: Int, _ h: Int) throws -> MTLTexture {
        let cs = CGColorSpace(name: CGColorSpace.linearDisplayP3)!
        let info = CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.floatComponents.rawValue | CGBitmapInfo.byteOrder16Little.rawValue
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 16, bytesPerRow: w * 8, space: cs, bitmapInfo: info),
              let data = ctx.data else { throw RenderError.outOfMemory }
        ctx.interpolationQuality = .high
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        let t = try texture(w, h, .rgba16Float)
        t.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: data, bytesPerRow: w * 8)
        return t
    }

    func makeCGImage(_ t: MTLTexture) throws -> CGImage {
        let cs = CGColorSpace(name: CGColorSpace.linearDisplayP3)!
        let info = CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.floatComponents.rawValue | CGBitmapInfo.byteOrder16Little.rawValue
        guard let ctx = CGContext(data: nil, width: t.width, height: t.height, bitsPerComponent: 16, bytesPerRow: t.width * 8,
                                  space: cs, bitmapInfo: info), let data = ctx.data else { throw RenderError.outOfMemory }
        t.getBytes(data, bytesPerRow: t.width * 8, from: MTLRegionMake2D(0, 0, t.width, t.height), mipmapLevel: 0)
        guard let out = ctx.makeImage() else { throw RenderError.outOfMemory }
        return out
    }

    // MARK: Render

    /// - Parameter layerLimit: largest blur radius (px) processed before a layer is halved in
    ///   size. 16 for interactive work, 32 for the saved file.
    func render(_ scene: LensScene, settings s: LensSettings, focus: Double, layerLimit: Float = 16,
                recoverHighlights: Bool = true) throws -> RenderResult {
        lock.lock(); defer { lock.unlock() }
        let w = scene.width, h = scene.height
        let gain = Float(1 + 14 * s.highlights * s.highlights)
        var u = LensUniforms(size: .init(Float(w), Float(h)), diag: Float(scene.diagonal),
                             maxRadius: Float(scene.diagonal) * 0.07,
                             photoFocal: Float(scene.photoFocal), lensFocal: Float(s.focal35), fNumber: Float(s.aperture35),
                             focus: Float(max(focus, 0.05)), mapping: s.mapping == .sameFraming ? 0 : 1,
                             swirl: Float(s.swirl), squeeze: Float(s.squeeze), dispersion: Float(s.dispersion),
                             lateral: Float(s.lateral), glow: Float(s.glow), falloff: Float(s.falloff),
                             beta: recoverHighlights ? 1 - 1 / gain : 0)

        // Circle of confusion, and which layers are occupied.
        let qm = try scene.qm ?? texture(w, h, .rg16Float)
        scene.qm = qm
        let cb0 = queue.makeCommandBuffer()!, e0 = cb0.makeComputeCommandEncoder()!
        let q = try lend(w, h, .r16Float)
        run(e0, "cocMap", [scene.inverseDepth, q], w, h, u: &u)
        run(e0, "edgeMask", [q, qm], w, h, u: &u)
        memset(bins.contents(), 0, bins.length)
        e0.setBuffer(bins, offset: 0, index: 0)
        runRaw(e0, "qHistogram", [q], w / 2, h / 2)
        e0.endEncoding(); cb0.commit(); cb0.waitUntilCompleted()
        giveBack()
        let hist = bins.contents().bindMemory(to: UInt32.self, capacity: 21)
        let minCount = UInt32(max(4, w * h / 4 / 20000))
        var used = (0..<21).filter { hist[$0] > minCount }.map { $0 - 10 }
        if used.isEmpty { used = [0] }

        let cb = queue.makeCommandBuffer()!, e = cb.makeComputeCommandEncoder()!
        let hdr = try lend(w, h, .rgba16Float)
        run(e, "boostPhoto", [scene.photo, hdr], w, h, u: &u)
        var back = try lend(w, h, .rgba16Float), next = try lend(w, h, .rgba16Float)

        var first = true
        // Far to near. Each layer owns the q range up to halfway to its neighbours.
        for i in used.indices.reversed() {
            let layer = used[i]
            let near = i > 0 ? Float(used[i - 1] + layer) / 2 : -100
            let far = i + 1 < used.count ? Float(used[i + 1] + layer) / 2 : 100
            let touching = i + 1 < used.count && used[i + 1] == layer + 1
            try encodeLayer(e, layer, first: first, near: near, far: far, soft: touching ? 0.25 : 0.02, scene: scene, hdr: hdr, qm: qm,
                            back: back, into: next, s: s, u: &u, limit: layerLimit)
            swap(&back, &next)
            first = false
        }

        // Veiling glare pyramid, then lateral colour, falloff and tone.
        var chain = [MTLTexture]()
        var gw = w, gh = h, src = back
        for _ in 0..<6 where min(gw, gh) > 16 {
            gw = max(1, gw / 2); gh = max(1, gh / 2)
            let t = try lend(gw, gh, .rgba16Float)
            run(e, "glowDown", [src, t], gw, gh)
            chain.append(t); src = t
        }
        var glow = chain.last ?? back
        for t in chain.dropLast().reversed() {
            let o = try lend(t.width, t.height, .rgba16Float)
            run(e, "glowUp", [glow, t, o], t.width, t.height)
            glow = o
        }
        let out = try texture(w, h, .rgba16Float)
        run(e, "finishImage", [back, glow, out], w, h, u: &u)
        e.endEncoding(); cb.commit(); cb.waitUntilCompleted()
        giveBack()
        if let err = cb.error ?? cb0.error { throw RenderError.gpu(err.localizedDescription) }
        return RenderResult(image: out, focusMap: qm,
                            gpuSeconds: cb.gpuEndTime - cb.gpuStartTime + cb0.gpuEndTime - cb0.gpuStartTime,
                            layers: used.count)
    }

    private func encodeLayer(_ e: MTLComputeCommandEncoder, _ layer: Int, first: Bool, near: Float, far: Float, soft: Float, scene: LensScene,
                             hdr: MTLTexture, qm: MTLTexture, back: MTLTexture, into: MTLTexture,
                             s: LensSettings, u: inout LensUniforms, limit: Float) throws {
        let mark = lent.count
        let full = min(exp2(Float(abs(layer)) + 1) - 1, u.maxRadius)
        var k = 1
        while full / Float(k) > limit { k *= 2 }
        let w = (scene.width + k - 1) / k, h = (scene.height + k - 1) / k

        // Spherical aberration flips across focus: a bright rim behind is a soft one in front.
        // Tiny radii can't show a profile, so they use the plain disc.
        let show = min(max((Float(abs(layer)) - 1.5) / 2, 0), 1)
        let weights = LensKernel.weights(edge: Float(s.edge) * (layer < 0 ? -1 : 1) * show, hollow: Float(s.hollow) * show)
        let c = (0..<5).map { SIMD4(LensKernel.a[$0], LensKernel.b[$0], weights[$0].x, weights[$0].y) }
        var l = LayerUniforms(index: Float(layer), scale: Float(k), first: first ? 1 : 0, rHi: full / Float(k),
                              nearEdge: near, farEdge: far, farSoft: soft, count: Float(LensKernel.sumCount), sumStep: LensKernel.sumStep,
                              support: LensKernel.support, component: 0, size: .init(Float(w), Float(h)),
                              comp: (c[0], c[1], c[2], c[3], c[4]))

        // Push–pull fill of colour, radius and coverage.
        var A = [try lend(w, h, .rgba16Float)], B = [try lend(w, h, .rgba16Float)]
        run(e, "layerPrep", [hdr, qm, A[0], B[0]], w, h, u: &u, l: &l)
        var lw = w, lh = h
        while max(lw, lh) > 2 {
            lw = max(1, (lw + 1) / 2); lh = max(1, (lh + 1) / 2)
            let a = try lend(lw, lh, .rgba16Float), b = try lend(lw, lh, .rgba16Float)
            run(e, "pushDown", [A.last!, B.last!, a, b], lw, lh)
            A.append(a); B.append(b)
        }
        var fa = A.last!, fb = B.last!
        for i in stride(from: A.count - 1, through: 0, by: -1) {
            let a = try lend(A[i].width, A[i].height, .rgba16Float), b = try lend(A[i].width, A[i].height, .rgba16Float)
            var top: Float = i == A.count - 1 ? 1 : 0
            e.setBytes(&top, length: 4, index: 0)
            runRaw(e, "pullUp", [A[i], B[i], fa, fb, a, b], a.width, a.height)
            fa = a; fb = b
        }
        let src = try lend(w, h, .rgba16Float), rad = try lend(w, h, .r16Float)
        run(e, "layerFinish", [fa, fb, src, rad], w, h, u: &u, l: &l)

        var blurred = src
        if layer != 0 && full > 1 {
            let aniso = abs(s.swirl) > 0.01 || s.squeeze > 0.01
            let chroma = abs(s.dispersion) > 0.01
            let re = try lend(w, h, .rgba16Float), im = try lend(w, h, .rgba16Float)
            var acc = try lend(w, h, .rgba16Float), nxt = try lend(w, h, .rgba16Float)
            run(e, "clearTexture", [acc], w, h)
            for j in 0..<LensKernel.components {
                run(e, "cscH", [src, rad, re, im], w, h, u: &u, l: &l, j: j, aniso: aniso, chroma: chroma)
                run(e, "cscV", [re, im, rad, acc, nxt], w, h, u: &u, l: &l, j: j, aniso: aniso, chroma: chroma)
                swap(&acc, &nxt)
            }
            run(e, "cscResolve", [acc, rad, nxt], w, h, u: &u, l: &l, j: 0, aniso: aniso, chroma: chroma)
            blurred = nxt
        }
        run(e, "composite", [back, blurred, into], scene.width, scene.height, u: &u, l: &l)
        giveBack(downTo: mark)
    }

    // MARK: Plumbing

    private func pipeline(_ name: String, aniso: Bool, chroma: Bool) -> MTLComputePipelineState {
        let special = name.hasPrefix("csc")
        let key = special ? "\(name)\(aniso)\(chroma)" : name
        if let p = pipelines[key] { return p }
        let fn: MTLFunction
        if special {
            let v = MTLFunctionConstantValues()
            var a = aniso, c = chroma
            v.setConstantValue(&a, type: .bool, index: 0)
            v.setConstantValue(&c, type: .bool, index: 1)
            fn = try! library.makeFunction(name: name, constantValues: v)
        } else {
            fn = library.makeFunction(name: name)!
        }
        let p = try! device.makeComputePipelineState(function: fn)
        pipelines[key] = p
        return p
    }

    private func run(_ e: MTLComputeCommandEncoder, _ name: String, _ t: [MTLTexture], _ w: Int, _ h: Int,
                     u: UnsafePointer<LensUniforms>? = nil, l: UnsafePointer<LayerUniforms>? = nil,
                     j: Int? = nil, aniso: Bool = false, chroma: Bool = false) {
        if let u { e.setBytes(u, length: MemoryLayout<LensUniforms>.stride, index: 0) }
        if let l { e.setBytes(l, length: MemoryLayout<LayerUniforms>.stride, index: 1) }
        if var j = j.map(Int32.init) {
            e.setBuffer(sums, offset: 0, index: 2)
            e.setBytes(&j, length: 4, index: 3)
        }
        runRaw(e, name, t, w, h, aniso: aniso, chroma: chroma)
    }

    private func runRaw(_ e: MTLComputeCommandEncoder, _ name: String, _ t: [MTLTexture], _ w: Int, _ h: Int,
                        aniso: Bool = false, chroma: Bool = false) {
        let p = pipeline(name, aniso: aniso, chroma: chroma)
        e.setComputePipelineState(p)
        e.setTextures(t, range: 0..<t.count)
        let tw = p.threadExecutionWidth, th = max(1, p.maxTotalThreadsPerThreadgroup / tw)
        e.dispatchThreadgroups(MTLSize(width: (w + tw - 1) / tw, height: (h + th - 1) / th, depth: 1),
                               threadsPerThreadgroup: MTLSize(width: tw, height: th, depth: 1))
    }

    func texture(_ w: Int, _ h: Int, _ f: MTLPixelFormat) throws -> MTLTexture {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: f, width: w, height: h, mipmapped: false)
        d.usage = [.shaderRead, .shaderWrite]
        d.storageMode = .shared
        guard let t = device.makeTexture(descriptor: d) else { throw RenderError.outOfMemory }
        return t
    }

    private func lend(_ w: Int, _ h: Int, _ f: MTLPixelFormat) throws -> MTLTexture {
        let key = "\(w)x\(h)x\(f.rawValue)"
        let t = try pool[key]?.popLast() ?? texture(w, h, f)
        lent.append((key, t))
        return t
    }
    private func giveBack(downTo n: Int = 0) {
        while lent.count > n { let (k, t) = lent.removeLast(); pool[k, default: []].append(t) }
    }
    func drainPool() { lock.lock(); pool.removeAll(); lock.unlock() }
}
