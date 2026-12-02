// lensbench truth <out>                         score the engine against a ray-traced lens
// lensbench flat                                flat fields must stay flat
// lensbench coc                                 CPU and GPU optics must agree
// lensbench presets <out>                       point lights through every lens
// lensbench render <models> <photo> <out> ...   run the whole pipeline on a photo
import CoreGraphics
import Foundation
import ImageIO
import Metal
import UniformTypeIdentifiers

struct RefUniforms {
    var size: SIMD2<Float>; var focalPx: Float; var apertureR: Float
    var focus: Float; var edge: Float = 0; var hollow: Float = 0; var pad: Float = 0
    var samples: UInt32; var grid: UInt32 = 0
}

nonisolated func finish(_ cb: MTLCommandBuffer) { cb.commit(); cb.waitUntilCompleted() }
func pixels(_ t: MTLTexture) -> [SIMD4<Float>] {
    var raw = [SIMD4<Float16>](repeating: .zero, count: t.width * t.height)
    raw.withUnsafeMutableBytes { t.getBytes($0.baseAddress!, bytesPerRow: t.width * 8, from: MTLRegionMake2D(0, 0, t.width, t.height), mipmapLevel: 0) }
    return raw.map { SIMD4<Float>($0) }
}
func savePNG(_ cg: CGImage, _ path: String) {
    let w = cg.width, h = cg.height
    let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.displayP3)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
    let d = CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(d, ctx.makeImage()!, nil); CGImageDestinationFinalize(d)
}
func display(_ p: SIMD4<Float>) -> SIMD3<Float> {
    var o = SIMD3<Float>()
    for i in 0..<3 { let c = min(max(p[i], 0), 1); o[i] = c <= 0.0031308 ? 12.92 * c : 1.055 * pow(c, 1 / 2.4) - 0.055 }
    return o
}
func psnr(_ a: [SIMD4<Float>], _ b: [SIMD4<Float>], where f: (Int) -> Bool = { _ in true }) -> Double {
    var s = 0.0, n = 0
    for i in a.indices where f(i) { let d = display(a[i]) - display(b[i]); s += Double((d * d).sum()); n += 3 }
    return 10 * log10(1 / (s / Double(max(n, 1))))
}
func ssim(_ a: [SIMD4<Float>], _ b: [SIMD4<Float>], _ w: Int, _ h: Int) -> Double {
    let la = a.map { (display($0) * SIMD3(0.2126, 0.7152, 0.0722)).sum() }, lb = b.map { (display($0) * SIMD3(0.2126, 0.7152, 0.0722)).sum() }
    var t = 0.0, n = 0.0
    for y in stride(from: 0, to: h - 8, by: 4) { for x in stride(from: 0, to: w - 8, by: 4) {
        var ma = 0.0, mb = 0.0, aa = 0.0, bb = 0.0, ab = 0.0
        for j in 0..<8 { for i in 0..<8 {
            let p = Double(la[(y + j) * w + x + i]), q = Double(lb[(y + j) * w + x + i])
            ma += p; mb += q; aa += p * p; bb += q * q; ab += p * q
        } }
        ma /= 64; mb /= 64; aa = aa / 64 - ma * ma; bb = bb / 64 - mb * mb; ab = ab / 64 - ma * mb
        t += ((2 * ma * mb + 1e-4) * (2 * ab + 9e-4)) / ((ma * ma + mb * mb + 1e-4) * (aa + bb + 9e-4)); n += 1
    } }
    return t / n
}

let args = CommandLine.arguments
let renderer = try LensRenderer()
var plain = LensSettings()
plain.highlights = 0; plain.glow = 0; plain.falloff = 0; plain.dispersion = 0; plain.mapping = .samePosition

func refPipe(_ n: String) throws -> MTLComputePipelineState {
    try renderer.device.makeComputePipelineState(function: renderer.library.makeFunction(name: n)!)
}

switch args.count > 1 ? args[1] : "" {
case "truth":
    let out = args[2]
    let w = 1200, h = 900, diag = hypot(Double(w), Double(h))
    let focalPx = Float(35 / 43.267 * diag)
    let pipe = try refPipe("refTrace")
    func shoot(_ apR: Float, _ focus: Float, _ samples: UInt32) throws -> (MTLTexture, MTLTexture) {
        let c = try renderer.texture(w, h, .rgba16Float), z = try renderer.texture(w, h, .r32Float)
        var u = RefUniforms(size: .init(Float(w), Float(h)), focalPx: focalPx, apertureR: apR, focus: focus, samples: samples)
        let cb = renderer.queue.makeCommandBuffer()!, e = cb.makeComputeCommandEncoder()!
        e.setComputePipelineState(pipe); e.setTextures([c, z], range: 0..<2)
        e.setBytes(&u, length: MemoryLayout<RefUniforms>.stride, index: 0)
        e.dispatchThreadgroups(MTLSize(width: w / 8, height: (h + 3) / 4, depth: 1), threadsPerThreadgroup: MTLSize(width: 8, height: 4, depth: 1))
        e.endEncoding(); finish(cb)
        return (c, z)
    }
    let (pin, iz) = try shoot(0, 2, 64)
    let scene = renderer.makeScene(photo: pin, inverseDepth: iz, photoFocal: 35)
    savePNG(try renderer.makeCGImage(pin), "\(out)/truth_pinhole.png")
    print("case                     engine PSNR  SSIM    one-pass blur PSNR  SSIM    GPU ms  layers")
    for (name, f, n, focus) in [("85mm f/1.2 subject", 85.0, 1.2, 2.0), ("50mm f/2 subject", 50.0, 2.0, 2.0),
                                ("85mm f/1.2 near twig", 85.0, 1.2, 0.9), ("85mm f/1.2 back wall", 85.0, 1.2, 9.0)] {
        let apR = Float(0.5 * f / n / 1000 * (focus / (focus - f / 1000)))
        let (ref, _) = try shoot(apR, Float(focus), 4096)
        var s = plain; s.focal = f; s.aperture = n
        _ = try renderer.render(scene, settings: s, focus: focus, layerLimit: 32, recoverHighlights: false)
        let r = try renderer.render(scene, settings: s, focus: focus, layerLimit: 32, recoverHighlights: false)
        // Baseline on the same inputs.
        let nv = try renderer.texture(w, h, .rgba16Float)
        let cb = renderer.queue.makeCommandBuffer()!, e = cb.makeComputeCommandEncoder()!
        e.setComputePipelineState(try refPipe("naiveBlur")); e.setTextures([pin, r.focusMap, nv], range: 0..<3)
        e.dispatchThreadgroups(MTLSize(width: w / 8, height: (h + 3) / 4, depth: 1), threadsPerThreadgroup: MTLSize(width: 8, height: 4, depth: 1))
        e.endEncoding(); finish(cb)
        let R = pixels(ref), E = pixels(r.image), N = pixels(nv)
        if psnr(R, E) < 35 || psnr(R, E) < psnr(R, N) { print("FAIL"); exit(1) }
        print(String(format: "%@  %8.2f  %6.4f   %12.2f  %6.4f   %7.1f  %d", name.padding(toLength: 22, withPad: " ", startingAt: 0),
                     psnr(R, E), ssim(R, E, w, h), psnr(R, N), ssim(R, N, w, h), r.gpuSeconds * 1000, r.layers))
        let tag = name.replacingOccurrences(of: " ", with: "_").replacingOccurrences(of: "/", with: "")
        savePNG(try renderer.makeCGImage(ref), "\(out)/truth_\(tag)_ref.png")
        savePNG(try renderer.makeCGImage(r.image), "\(out)/truth_\(tag)_engine.png")
        savePNG(try renderer.makeCGImage(nv), "\(out)/truth_\(tag)_naive.png")
    }
case "flat":
    let w = 512, h = 384
    for (nm, sw, sq, di) in [("disc", 0.0, 0.0, 0.0), ("swirl", 1.0, 0.0, 0.0), ("oval+chroma", 0.4, 1.0, 1.0)] {
        for edge in [-1.0, 0, 1.0] {
            let p = try renderer.texture(w, h, .rgba16Float), z = try renderer.texture(w, h, .r32Float)
            var px = [SIMD4<Float16>](repeating: .init(0.5, 0.25, 0.125, 1), count: w * h), iz = [Float](repeating: 0, count: w * h)
            for y in 0..<h { for x in 0..<w { iz[y * w + x] = 0.02 + 0.9 * Float(x) / Float(w) } }
            p.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: &px, bytesPerRow: w * 8)
            z.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: &iz, bytesPerRow: w * 4)
            var s = plain; s.focal = 85; s.aperture = 1.2; s.edge = edge; s.swirl = sw; s.squeeze = sq; s.dispersion = di
            let r = try renderer.render(renderer.makeScene(photo: p, inverseDepth: z, photoFocal: 35), settings: s, focus: 2, recoverHighlights: false)
            let o = pixels(r.image)
            let err = o.map { max(abs($0.x - 0.5) / 0.5, abs($0.y - 0.25) / 0.25, abs($0.z - 0.125) / 0.125) }.max()!
            if err > 0.01 { print("FAIL"); exit(1) }
            print(nm, "edge", edge, String(format: "max deviation %.4f%%", err * 100), "layers", r.layers)
        }
    }
case "coc":
    // The shader's thin lens must match ThinLens on the CPU.
    let w = 256, h = 16
    var worst = 0.0
    for mapping in DistanceMapping.allCases {
        for (f, n, focus, pf) in [(85.0, 1.2, 2.0, 26.0), (50, 2, 0.5, 26), (24, 2.8, 3, 52), (135, 2, 8, 13)] {
            let p = try renderer.texture(w, h, .rgba16Float), z = try renderer.texture(w, h, .r32Float)
            var iz = [Float](repeating: 0, count: w * h)
            for i in iz.indices { iz[i] = Float(i % w) / Float(w) * 4 }
            z.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: &iz, bytesPerRow: w * 4)
            var s = plain; s.focal = f; s.aperture = n; s.mapping = mapping; s.crop = f < 60 ? 1.53 : 0.79
            let scene = renderer.makeScene(photo: p, inverseDepth: z, photoFocal: pf)
            let r = try renderer.render(scene, settings: s, focus: focus)
            var raw = [SIMD2<Float16>](repeating: .zero, count: w * h)
            raw.withUnsafeMutableBytes { r.focusMap.getBytes($0.baseAddress!, bytesPerRow: w * 4, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0) }
            let lens = ThinLens(photoFocal: pf, settings: s, focus: focus, diagonalPixels: scene.diagonal)
            let cap = scene.diagonal * 0.07
            for x in 0..<w {
                let q = Double(raw[8 * w + x].x), gpu = (q < 0 ? -1 : 1) * (exp2(abs(q)) - 1)
                let cpu = min(max(lens.radius(inverseMetres: Double(iz[x])), -cap), cap)
                worst = max(worst, abs(gpu - cpu) / max(1, abs(cpu)))
            }
        }
    }
    print(String(format: "thin lens CPU vs GPU: worst %.3f%%", worst * 100))
    if worst > 0.01 { print("FAIL"); exit(1) }
case "presets":
    // Point lights on a dark wall, far behind a near focus: shows each lens's bokeh.
    let w = 1200, h = 900
    let p = try renderer.texture(w, h, .rgba16Float), z = try renderer.texture(w, h, .r32Float)
    var px = [SIMD4<Float16>](repeating: .init(0.012, 0.014, 0.018, 1), count: w * h)
    for j in 0..<6 { for i in 0..<8 {
        let cx = 75 + i * 150 + (j % 2) * 40, cy = 75 + j * 150
        for y in -3...3 { for x in -3...3 where x * x + y * y <= 9 {
            let k = (min(max(cy + y, 0), h - 1)) * w + min(max(cx + x, 0), w - 1)
            px[k] = (i + j) % 3 == 0 ? .init(40, 26, 14, 1) : .init(34, 34, 34, 1)
        } }
    } }
    p.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: &px, bytesPerRow: w * 8)
    var iz = [Float](repeating: 0.05, count: w * h)
    z.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: &iz, bytesPerRow: w * 4)
    let scene = renderer.makeScene(photo: p, inverseDepth: z, photoFocal: 50)
    for preset in LensPreset.all {
        var s = preset.settings
        s.glow = 0; s.highlights = 0; s.focal = 85; s.aperture = 1.4; s.crop = 1 // same blur, so only character differs
        let r = try renderer.render(scene, settings: s, focus: 1.3, recoverHighlights: false)
        savePNG(try renderer.makeCGImage(r.image), "\(args[2])/preset_\(preset.id).png")
    }
case "render":
    // lensbench render <modelsDir> <photo> <out.png> <preset> <focusU> <focusV> [long] [depth-cache]
    let cg = try PhotoFile.load(URL(fileURLWithPath: args[3]))
    let models = URL(fileURLWithPath: args[2])
    let est = try DepthEstimator(depthModel: models.appending(path: "depthpro2-b_w4.mlpackage"),
                                 fovModel: models.appending(path: "depthpro2-fov_512x896.mlpackage"))
    let diag = hypot(Double(cg.image.width), Double(cg.image.height))
    let t = Date()
    let (depth, focal) = try await est.estimate(cg.image, focalPixels: cg.focal35.map { $0 / 43.267 * diag })
    print(String(format: "depth %.2fs  focal %.1f mm-eq (EXIF %@)", -t.timeIntervalSinceNow, focal / diag * 43.267, cg.focal35.map { "\($0)" } ?? "none"))
    let u = Double(args[6])!, v = Double(args[7])!
    let long = args.count > 8 ? Int(args[8])! : 1600
    let focus = 1 / Double(max(depth.sample(u, v), 1e-3))
    let t2 = Date()
    let scene = try renderer.makeScene(photo: cg.image, depth: depth, photoFocal: focal / diag * 43.267, longSide: long)
    print(String(format: "scene %.3fs", -t2.timeIntervalSinceNow))
    for id in args[5].split(separator: ",") {
        let preset = LensPreset.all.first { $0.id == id }!
        _ = try renderer.render(scene, settings: preset.settings, focus: focus, layerLimit: long > 2000 ? 32 : 16)
        let r = try renderer.render(scene, settings: preset.settings, focus: focus, layerLimit: long > 2000 ? 32 : 16)
        print(String(format: "%@ focus %.2f m, %dx%d, %d layers, GPU %.1f ms, Metal memory %.2f GB", preset.id, focus, scene.width, scene.height, r.layers, r.gpuSeconds * 1000, Double(renderer.device.currentAllocatedSize) / 1e9))
        savePNG(try renderer.makeCGImage(r.image), args[4].replacingOccurrences(of: "%", with: preset.id))
    }
    savePNG(try renderer.makeCGImage(scene.photo), args[4].replacingOccurrences(of: "%", with: "original"))
    if ProcessInfo.processInfo.environment["DUMP"] != nil {
        // Raw and refined inverse depth as float32, for inspection.
        depth.inverseMetres.withUnsafeBytes { try! Data($0).write(to: URL(fileURLWithPath: args[4].replacingOccurrences(of: "%", with: "raw\(depth.width)x\(depth.height)") + ".f32")) }
        var iz = [Float](repeating: 0, count: scene.width * scene.height)
        iz.withUnsafeMutableBytes { scene.inverseDepth.getBytes($0.baseAddress!, bytesPerRow: scene.width * 4, from: MTLRegionMake2D(0, 0, scene.width, scene.height), mipmapLevel: 0) }
        iz.withUnsafeBytes { try! Data($0).write(to: URL(fileURLWithPath: args[4].replacingOccurrences(of: "%", with: "ref\(scene.width)x\(scene.height)") + ".f32")) }
    }
default:
    print("usage: lensbench truth|flat|coc|presets|render …")
}
