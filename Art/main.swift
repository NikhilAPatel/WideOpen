// lensart <out.xcassets folder> [id …]: renders each lens picture.
import CoreGraphics
import Foundation
import ImageIO
import Metal
import UniformTypeIdentifiers

struct Ring { var r0, r1, y0, y1, round, mat, knurl, depth, ticks: Float; var p0: Float = 0, p1: Float = 0, p2: Float = 0 }
struct Scene {
    var coatA, coatB, coatC: SIMD4<Float>
    var glassR, glassY, glassAp, hollow, height, width, scale: Float; var count: UInt32
    var size: SIMD2<UInt32>; var frame: UInt32; var spp: UInt32
}

/// Millimetres. `bands` run from the mount up; widths are fractions of the body radius.
struct Band { var h: Double, r: Double, mat: Int, knurl = 0.0, depth = 0.0, ticks = 0.0 }
struct Lens {
    var id: String, diameter: Double, length: Double
    var bands: [Band]
    var glass: Double            // glass diameter / body diameter
    var dome = 0.9               // sphere radius / half-aperture multiple
    var coat: (SIMD3<Float>, SIMD3<Float>, SIMD3<Float>)
    var rim = 0                  // rim material
    var line: Int? = nil         // coloured line under the rim
    var hollow = 0.0
}
let purple = SIMD3<Float>(0.62, 0.30, 1.0), green = SIMD3<Float>(0.20, 0.95, 0.55), amber = SIMD3<Float>(1.0, 0.62, 0.18)
let blue = SIMD3<Float>(0.25, 0.50, 1.0), red = SIMD3<Float>(1.0, 0.25, 0.20), magenta = SIMD3<Float>(0.95, 0.25, 0.65), cyan = SIMD3<Float>(0.25, 0.85, 1.0)

let lenses: [Lens] = [
    .init(id: "canon22", diameter: 61, length: 25, bands: [.init(h: 3, r: 0.86, mat: 2), .init(h: 9, r: 1, mat: 9), .init(h: 8, r: 0.97, mat: 0, knurl: 110, depth: 0.012), .init(h: 5, r: 0.90, mat: 0)], glass: 0.40, coat: (purple, green, blue)),
    .init(id: "fuji35", diameter: 65, length: 55, bands: [.init(h: 4, r: 0.88, mat: 2), .init(h: 8, r: 0.96, mat: 0), .init(h: 11, r: 1, mat: 0, knurl: 90, depth: 0.012, ticks: 0), .init(h: 7, r: 0.97, mat: 0, ticks: 60), .init(h: 17, r: 0.99, mat: 0, knurl: 120, depth: 0.016), .init(h: 8, r: 0.95, mat: 0)], glass: 0.62, coat: (green, purple, amber)),
    .init(id: "fuji56", diameter: 79, length: 76, bands: [.init(h: 4, r: 0.78, mat: 2), .init(h: 9, r: 0.92, mat: 0), .init(h: 11, r: 0.97, mat: 0, knurl: 100, depth: 0.012), .init(h: 8, r: 0.95, mat: 0, ticks: 70), .init(h: 30, r: 1, mat: 0, knurl: 130, depth: 0.014), .init(h: 14, r: 0.98, mat: 0)], glass: 0.70, coat: (green, purple, cyan)),
    .init(id: "fuji56apd", diameter: 73, length: 70, bands: [.init(h: 4, r: 0.84, mat: 2), .init(h: 9, r: 0.94, mat: 0), .init(h: 11, r: 0.98, mat: 0, knurl: 100, depth: 0.012), .init(h: 8, r: 0.96, mat: 0, ticks: 70), .init(h: 26, r: 1, mat: 0, knurl: 120, depth: 0.015), .init(h: 12, r: 0.97, mat: 0)], glass: 0.72, coat: (blue, purple, green), line: 13),
    .init(id: "hassel80", diameter: 84, length: 112, bands: [.init(h: 5, r: 0.80, mat: 2), .init(h: 26, r: 0.92, mat: 9), .init(h: 4, r: 0.94, mat: 12), .init(h: 40, r: 1, mat: 9, knurl: 44, depth: 0.022), .init(h: 12, r: 0.97, mat: 9, ticks: 60), .init(h: 25, r: 0.98, mat: 9)], glass: 0.72, coat: (blue, green, purple)),
    .init(id: "helios", diameter: 62, length: 58, bands: [.init(h: 5, r: 0.70, mat: 8), .init(h: 9, r: 0.92, mat: 0, ticks: 60), .init(h: 14, r: 1, mat: 0, knurl: 34, depth: 0.045), .init(h: 7, r: 0.94, mat: 8, ticks: 50), .init(h: 7, r: 0.92, mat: 0, ticks: 40), .init(h: 10, r: 0.88, mat: 0, knurl: 64, depth: 0.022), .init(h: 6, r: 0.86, mat: 0)], glass: 0.58, coat: (amber, blue, purple)),
    .init(id: "leica35", diameter: 56, length: 46, bands: [.init(h: 4, r: 0.86, mat: 6), .init(h: 9, r: 0.98, mat: 0, ticks: 60), .init(h: 9, r: 1, mat: 0, knurl: 26, depth: 0.040), .init(h: 6, r: 0.94, mat: 0, ticks: 60), .init(h: 8, r: 0.90, mat: 0, knurl: 110, depth: 0.014), .init(h: 10, r: 0.88, mat: 0)], glass: 0.60, coat: (purple, amber, blue)),
    .init(id: "planar50", diameter: 66, length: 48, bands: [.init(h: 4, r: 0.86, mat: 6), .init(h: 9, r: 0.97, mat: 0, knurl: 70, depth: 0.018), .init(h: 7, r: 0.96, mat: 0, ticks: 60), .init(h: 18, r: 1, mat: 0, knurl: 84, depth: 0.018), .init(h: 10, r: 0.94, mat: 8)], glass: 0.66, coat: (blue, red, purple)),
    .init(id: "planar85", diameter: 78, length: 66, bands: [.init(h: 4, r: 0.76, mat: 6), .init(h: 9, r: 0.88, mat: 0, knurl: 70, depth: 0.018), .init(h: 8, r: 0.88, mat: 0, ticks: 60), .init(h: 30, r: 1, mat: 0, knurl: 84, depth: 0.018), .init(h: 13, r: 0.98, mat: 8)], glass: 0.74, coat: (blue, purple, red)),
    .init(id: "canon85", diameter: 91, length: 84, bands: [.init(h: 5, r: 0.74, mat: 2), .init(h: 16, r: 0.86, mat: 0), .init(h: 9, r: 0.94, mat: 0, ticks: 50), .init(h: 34, r: 1, mat: 1, knurl: 70, depth: 0.018), .init(h: 16, r: 0.98, mat: 0)], glass: 0.76, coat: (amber, green, purple), line: 4),
    .init(id: "noct58", diameter: 102, length: 150, bands: [.init(h: 6, r: 0.72, mat: 2), .init(h: 26, r: 0.86, mat: 0), .init(h: 12, r: 0.88, mat: 0, knurl: 90, depth: 0.010), .init(h: 62, r: 0.98, mat: 0, knurl: 120, depth: 0.014), .init(h: 14, r: 0.96, mat: 0, ticks: 70), .init(h: 30, r: 1, mat: 0)], glass: 0.80, coat: (green, amber, purple), line: 11),
    .init(id: "sony135", diameter: 89, length: 127, bands: [.init(h: 5, r: 0.74, mat: 2), .init(h: 30, r: 0.88, mat: 9), .init(h: 13, r: 0.94, mat: 1, knurl: 70, depth: 0.010), .init(h: 10, r: 0.93, mat: 9, ticks: 50), .init(h: 40, r: 1, mat: 1, knurl: 100, depth: 0.014), .init(h: 24, r: 0.99, mat: 9)], glass: 0.78, coat: (green, purple, blue)),
    .init(id: "stf135", diameter: 80, length: 99, bands: [.init(h: 5, r: 0.80, mat: 2), .init(h: 20, r: 0.92, mat: 0), .init(h: 10, r: 0.96, mat: 0, ticks: 60), .init(h: 36, r: 1, mat: 1, knurl: 70, depth: 0.016), .init(h: 24, r: 0.98, mat: 0)], glass: 0.78, coat: (purple, blue, green), line: 11),
    .init(id: "trioplan", diameter: 59, length: 88, bands: [.init(h: 5, r: 0.84, mat: 8), .init(h: 14, r: 0.92, mat: 8), .init(h: 16, r: 1, mat: 8, knurl: 56, depth: 0.030), .init(h: 8, r: 0.96, mat: 8, ticks: 50), .init(h: 9, r: 0.90, mat: 8, ticks: 40), .init(h: 14, r: 0.92, mat: 8, knurl: 80, depth: 0.020), .init(h: 18, r: 0.88, mat: 8)], glass: 0.60, coat: (blue, purple, amber), rim: 8),
    .init(id: "petzval", diameter: 78, length: 104, bands: [.init(h: 6, r: 0.80, mat: 3), .init(h: 22, r: 0.84, mat: 3), .init(h: 3, r: 0.94, mat: 3), .init(h: 14, r: 0.86, mat: 3, knurl: 90, depth: 0.020), .init(h: 22, r: 0.90, mat: 3), .init(h: 4, r: 1, mat: 3), .init(h: 24, r: 0.95, mat: 3), .init(h: 6, r: 1, mat: 3)], glass: 0.74, coat: (amber, purple, blue), rim: 3),
    .init(id: "cooke", diameter: 98, length: 150, bands: [.init(h: 8, r: 0.66, mat: 2), .init(h: 26, r: 0.86, mat: 0), .init(h: 12, r: 1, mat: 0, knurl: 120, depth: 0.024), .init(h: 16, r: 0.93, mat: 0, ticks: 70), .init(h: 12, r: 1, mat: 0, knurl: 120, depth: 0.024), .init(h: 18, r: 0.94, mat: 0, ticks: 60), .init(h: 40, r: 0.98, mat: 0)], glass: 0.80, coat: (cyan, blue, amber), line: 13),
    .init(id: "reflex500", diameter: 89, length: 112, bands: [.init(h: 6, r: 0.72, mat: 2), .init(h: 18, r: 0.84, mat: 0), .init(h: 8, r: 0.94, mat: 0, ticks: 60), .init(h: 50, r: 1, mat: 1, knurl: 60, depth: 0.018), .init(h: 24, r: 0.99, mat: 0)], glass: 0.84, coat: (green, purple, blue), line: 11, hollow: 0.40),
]

let args = CommandLine.arguments
let out = URL(fileURLWithPath: args[1])
let only = Set(args.dropFirst(2))
let device = MTLCreateSystemDefaultDevice()!, queue = device.makeCommandQueue()!
let pipe = try device.makeComputePipelineState(function: device.makeDefaultLibrary()!.makeFunction(name: "artTrace")!)

func render(_ l: Lens) throws {
    let W = 420, H = 460
    // World units: body radius = diameter / 100.
    let R = l.diameter / 100, total = l.bands.map(\.h).reduce(0, +), k = l.length / total / 50
    var y = 0.0, rings = [Ring]()
    for (i, b) in l.bands.enumerated() {
        let h = b.h * k, r = R * b.r
        let hollowFrom = i >= l.bands.count - 2 ? R * l.glass * 0.98 : 0 // leave a well for the glass
        rings.append(Ring(r0: Float(hollowFrom), r1: Float(r), y0: Float(y), y1: Float(y + h - 0.012), round: 0.010, mat: Float(b.mat),
                          knurl: Float(b.knurl), depth: Float(b.depth * R), ticks: Float(b.ticks)))
        y += h
    }
    // Core under the gaps, a coloured line, front rim and stepped baffle.
    let top = y, lastR = R * l.bands.last!.r, ap = R * l.glass
    rings.append(Ring(r0: 0, r1: Float(R * l.bands.map(\.r).min()! * 0.95), y0: 0.01, y1: Float(top - l.bands.suffix(2).map(\.h).reduce(0, +) * k - 0.02), round: 0.005, mat: 10, knurl: 0, depth: 0, ticks: 0))
    if let line = l.line {
        let b = l.bands.last!.h * k
        rings.append(Ring(r0: Float(lastR * 0.97), r1: Float(lastR + 0.007), y0: Float(top - b * 0.62), y1: Float(top - b * 0.62 + 0.045), round: 0.006, mat: Float(line), knurl: 0, depth: 0, ticks: 0))
    }
    rings.append(Ring(r0: Float(lastR - 0.075), r1: Float(lastR), y0: Float(top - 0.03), y1: Float(top + 0.045), round: 0.018, mat: Float(l.rim), knurl: 0, depth: 0, ticks: 0))
    let steps = 4
    for s in 0..<steps {
        let f = Double(s) / Double(steps), r1 = lastR - 0.07 - f * max(lastR - 0.07 - ap, 0.02)
        rings.append(Ring(r0: Float(ap * 0.985), r1: Float(r1), y0: Float(top - 0.36), y1: Float(top - 0.02 - f * 0.12), round: 0.004, mat: s == steps - 1 ? 0 : 10, knurl: 0, depth: 0, ticks: 0))
    }
    let height = top + 0.05
    let glassR = ap * (1.55 * l.dome + 0.35)
    let el = 0.60
    let fitH = (height * cos(el) + 2 * R * sin(el)) * 0.745, fitW = 2 * R * 1.04 * Double(H) / Double(W)
    let scale = max(fitH, fitW, 1.25)
    var sc = Scene(coatA: .init(l.coat.0, 0), coatB: .init(l.coat.1, 0), coatC: .init(l.coat.2, 0),
                   glassR: Float(glassR), glassY: Float(top - 0.17), glassAp: Float(ap), hollow: Float(l.hollow * ap),
                   height: Float(height), width: Float(R), scale: Float(scale), count: UInt32(rings.count),
                   size: .init(UInt32(W), UInt32(H)), frame: 0, spp: 12)
    let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba32Float, width: W, height: H, mipmapped: false)
    d.usage = [.shaderRead, .shaderWrite]; d.storageMode = .shared
    let t = device.makeTexture(descriptor: d)!
    var zero = [SIMD4<Float>](repeating: .zero, count: W * H)
    t.replace(region: MTLRegionMake2D(0, 0, W, H), mipmapLevel: 0, withBytes: &zero, bytesPerRow: W * 16)
    let frames = 160
    for f in 0..<frames {
        sc.frame = UInt32(f)
        let cb = queue.makeCommandBuffer()!, e = cb.makeComputeCommandEncoder()!
        e.setComputePipelineState(pipe); e.setTexture(t, index: 0)
        e.setBytes(&sc, length: MemoryLayout<Scene>.stride, index: 0)
        e.setBytes(rings, length: MemoryLayout<Ring>.stride * rings.count, index: 1)
        e.dispatchThreadgroups(MTLSize(width: (W + 7) / 8, height: (H + 7) / 8, depth: 1), threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1))
        e.endEncoding(); cb.commit(); cb.waitUntilCompleted()
        if let err = cb.error { throw err }
    }
    t.getBytes(&zero, bytesPerRow: W * 16, from: MTLRegionMake2D(0, 0, W, H), mipmapLevel: 0)
    var px = [UInt8](repeating: 0, count: W * H * 4)
    let n = Float(frames * 12)
    for i in 0..<(W * H) {
        let v = zero[i] / n, a = min(max(v.w, 0), 1)
        for c in 0..<3 {
            let x = max(v[c], 0) * 1.25
            let m = (x * (2.51 * x + 0.03)) / (x * (2.43 * x + 0.59) + 0.14) // filmic
            let s = m <= 0.0031308 ? 12.92 * m : 1.055 * pow(m, 1 / 2.4) - 0.055
            px[i * 4 + c] = UInt8(min(max(min(s, a), 0), 1) * 255 + 0.5) // premultiplied
        }
        px[i * 4 + 3] = UInt8(a * 255 + 0.5)
    }
    let dir = out.appending(path: "\(l.id).imageset")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let ctx = CGContext(data: &px, width: W, height: H, bitsPerComponent: 8, bytesPerRow: W * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let dst = CGImageDestinationCreateWithURL(dir.appending(path: "lens.png") as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dst, ctx.makeImage()!, nil); CGImageDestinationFinalize(dst)
    try Data(#"{"images":[{"filename":"lens.png","idiom":"universal","scale":"3x"}],"info":{"author":"xcode","version":1}}"#.utf8).write(to: dir.appending(path: "Contents.json"))
    print(l.id)
}
for l in lenses where only.isEmpty || only.contains(l.id) { try render(l) }
