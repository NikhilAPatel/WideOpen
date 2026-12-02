import CoreImage
import CoreML
import ImageIO
import Metal
import Observation
import Photos
import SwiftUI
import UIKit
import Vision

@MainActor @Observable
final class EditorModel {
    enum Phase: Equatable {
        case empty, working(String), ready, failed(String)
    }
    enum SaveState: Equatable { case idle, rendering, saved, failed(String) }

    private(set) var phase: Phase = .empty {
        didSet {
            #if DEBUG
            FileHandle.standardError.write(Data("phase \(phase) \(Date().timeIntervalSinceReferenceDate)\n".utf8))
            #endif
        }
    }
    private(set) var frame: RenderResult?
    private(set) var original: MTLTexture?
    private(set) var thumbnails: [String: CGImage] = [:]
    private(set) var depthSource: DepthField.Source?
    private(set) var save: SaveState = .idle
    private(set) var exported: URL?

    var presetID: String? = "gauss50"
    var settings = LensPreset.all[1].settings { didSet { if settings != oldValue { changed() } } }
    var focus: Double = 2 { didSet { if focus != oldValue { changed() } } }
    private(set) var focusPoint: CGPoint? // 0…1, top-left
    var showDepth = false
    var showOriginal = false

    @ObservationIgnored let renderer: LensRenderer?
    @ObservationIgnored private var photo: PhotoFile?
    @ObservationIgnored private var depth: DepthField?
    @ObservationIgnored private var photoFocal = 26.0
    @ObservationIgnored private var scene: LensScene?
    @ObservationIgnored private var rendering = false
    @ObservationIgnored private var dirty = false
    @ObservationIgnored private var opening: Task<Void, Never>?

    init() {
        renderer = try? LensRenderer()
        if renderer == nil { phase = .failed(RenderError.noMetal.localizedDescription) }
        Task { await makeThumbnails() }
    }

    var aspect: CGFloat { original.map { CGFloat($0.width) / CGFloat($0.height) } ?? 1 }

    // MARK: Opening

    func open(_ load: @escaping @Sendable () async throws -> PhotoFile) {
        opening?.cancel()
        opening = Task { await prepare(load) }
    }

    func close() {
        opening?.cancel()
        reset()
    }

    private func reset() {
        photo = nil; depth = nil; scene = nil; frame = nil; original = nil; focusPoint = nil
        save = .idle; exported = nil; showDepth = false; showOriginal = false
        renderer?.drainPool()
        phase = .empty
    }

    private func prepare(_ load: @Sendable () async throws -> PhotoFile) async {
        guard let renderer else { return }
        reset()
        phase = .working("Reading the photo")
        do {
            let photo = try await load()
            try Task.checkCancellation()
            phase = .working("Measuring distance")
            let image = photo.image
            let diag = hypot(Double(image.width), Double(image.height))
            let (depth, focal) = try await Self.depth(for: photo, diagonal: diag)
            try Task.checkCancellation()
            phase = .working("Mounting the lens")
            let f35 = focal / diag * ThinLens.diagonal
            let scene = try await Task.detached { try renderer.makeScene(photo: image, depth: depth, photoFocal: f35, longSide: 1600) }.value
            let point = await Self.subject(in: image, depth)
            try Task.checkCancellation()
            self.photo = photo; self.depth = depth; self.photoFocal = f35; self.scene = scene
            original = scene.photo
            depthSource = depth.source
            setFocus(at: point)
            phase = .ready
        } catch is CancellationError {
        } catch {
            phase = .failed(error.localizedDescription)
        }
    }

    private static func depth(for photo: PhotoFile, diagonal: Double) async throws -> (DepthField, Double) {
        let known = photo.focal35.map { $0 / ThinLens.diagonal * diagonal }
        let bundle = Bundle.main
        if let url = bundle.url(forResource: "depthpro2-b_w4", withExtension: "mlmodelc") {
            let fov = bundle.url(forResource: "depthpro2-fov_512x896", withExtension: "mlmodelc")
            #if targetEnvironment(simulator)
            let units = MLComputeUnits.cpuOnly, tiles = false // no GPU for Core ML here
            #else
            let units = MLComputeUnits.cpuAndGPU, tiles = true
            #endif
            // Scoped so the model's ~2 GB is gone before the full-size render.
            do {
                let est = try await Task.detached { try DepthEstimator(depthModel: url, fovModel: known == nil ? fov : nil, units: units) }.value
                let image = photo.image
                return try await est.estimate(image, focalPixels: known, tiles: tiles)
            } catch {
                guard photo.embedded != nil else { throw error }
            }
        }
        guard let d = photo.embedded else { throw DepthError.modelMissing }
        return (d, known ?? 26 / ThinLens.diagonal * diagonal)
    }

    /// Faces first, then whatever draws the eye, then something near in the middle.
    private static func subject(in image: CGImage, _ depth: DepthField) async -> CGPoint {
        if let face = try? await DetectFaceRectanglesRequest().perform(on: image)
            .max(by: { $0.boundingBox.width < $1.boundingBox.width }) {
            let b = face.boundingBox.cgRect
            return CGPoint(x: b.midX, y: 1 - b.midY)
        }
        if let s = try? await GenerateAttentionBasedSaliencyImageRequest().perform(on: image).salientObjects.first {
            let b = s.boundingBox.cgRect
            return CGPoint(x: b.midX, y: 1 - b.midY)
        }
        var near = [(Float, CGPoint)]()
        for j in 0..<24 { for i in 0..<24 {
            let p = CGPoint(x: 0.2 + 0.6 * Double(i) / 23, y: 0.25 + 0.6 * Double(j) / 23)
            near.append((depth.sample(Double(p.x), Double(p.y)), p))
        } }
        let target = near.map(\.0).sorted()[near.count * 7 / 10]
        return near.filter { abs($0.0 - target) < 0.1 * target }
            .min { hypot($0.1.x - 0.5, $0.1.y - 0.55) < hypot($1.1.x - 0.5, $1.1.y - 0.55) }?.1 ?? CGPoint(x: 0.5, y: 0.55)
    }

    // MARK: Editing

    func apply(_ preset: LensPreset) {
        presetID = preset.id
        var s = preset.settings
        s.mapping = settings.mapping
        settings = s
    }

    func setFocus(at p: CGPoint) {
        guard let depth else { return }
        var v = [Float]()
        for j in -2...2 { for i in -2...2 {
            v.append(depth.sample(Double(p.x) + Double(i) * 0.004, Double(p.y) + Double(j) * 0.004))
        } }
        v.sort()
        focusPoint = p
        focus = min(max(1 / Double(max(v[v.count / 2], 1e-3)), Param.focus.range.lowerBound), Param.focus.range.upperBound)
    }

    private func changed() {
        save = .idle; exported = nil
        dirty = true
        guard !rendering, scene != nil else { return }
        rendering = true
        Task {
            while dirty, let scene, let renderer {
                dirty = false
                let s = settings, f = focus
                do {
                    let r = try await Task.detached(priority: .userInitiated) { try renderer.render(scene, settings: s, focus: f) }.value
                    if scene === self.scene { frame = r }
                } catch {
                    phase = .failed(error.localizedDescription)
                }
            }
            rendering = false
        }
    }

    // MARK: Saving

    /// Renders at full size and writes a 10-bit HEIC.
    func export() async -> URL? {
        if let exported { return exported }
        guard let renderer, let photo, let depth else { return nil }
        save = .rendering
        let s = settings, f = focus, focal = photoFocal
        do {
            let url = try await Task.detached(priority: .userInitiated) { () -> URL in
                renderer.drainPool() // the preview's buffers; full size needs the room
                let scene = try renderer.makeScene(photo: photo.image, depth: depth, photoFocal: focal, longSide: 4032)
                let r = try renderer.render(scene, settings: s, focus: f, layerLimit: 32)
                renderer.drainPool()
                let cg = try renderer.makeCGImage(r.image)
                let url = URL.temporaryDirectory.appending(path: "Wide Open.heic")
                try? FileManager.default.removeItem(at: url)
                try CIContext().writeHEIF10Representation(of: CIImage(cgImage: cg), to: url,
                                                          colorSpace: CGColorSpace(name: CGColorSpace.displayP3)!,
                                                          options: [CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String): 0.97])
                return url
            }.value
            exported = url
            save = .idle
            return url
        } catch {
            save = .failed(error.localizedDescription)
            return nil
        }
    }

    func saveToPhotos() async {
        guard let url = await export() else { return }
        do {
            try await Self.addToLibrary(url)
            save = .saved
        } catch {
            save = .failed("Allow Wide Open to add photos in Settings, then save again.")
        }
    }

    /// Photos runs the change block on its own queue, so it must not inherit the main actor.
    private nonisolated static func addToLibrary(_ url: URL) async throws {
        try await PHPhotoLibrary.shared().performChanges { @Sendable in
            PHAssetCreationRequest.forAsset().addResource(with: .photo, fileURL: url, options: nil)
        }
    }

    func clearSaveError() { if case .failed = save { save = .idle } }

    // MARK: Lens thumbnails: each lens's own bokeh, centre to corner

    private func makeThumbnails() async {
        guard let renderer else { return }
        let made = await Task.detached { () -> [String: CGImage] in
            let w = 264, h = 168
            guard let p = try? renderer.texture(w, h, .rgba16Float), let z = try? renderer.texture(w, h, .r32Float) else { return [:] }
            var px = [SIMD4<Float16>](repeating: .init(0.004, 0.004, 0.004, 1), count: w * h)
            for (cx, cy) in [(132, 84), (50, 42), (214, 42), (214, 126), (50, 126)] {
                for y in -2...2 { for x in -2...2 where x * x + y * y <= 5 { px[(cy + y) * w + cx + x] = .init(19, 16, 12.5, 1) } }
            }
            var iz = [Float](repeating: 0, count: w * h)
            p.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: &px, bytesPerRow: w * 8)
            z.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: &iz, bytesPerRow: w * 4)
            let scene = renderer.makeScene(photo: p, inverseDepth: z, photoFocal: 50)
            var out = [String: CGImage]()
            for preset in LensPreset.all {
                // Same blur size for all, so only the character differs.
                var s = preset.settings
                s.focal = 85; s.aperture = 0.78; s.mapping = .samePosition; s.glow = 0; s.falloff = 0
                if let r = try? renderer.render(scene, settings: s, focus: 1.0, layerLimit: 64, recoverHighlights: false) {
                    out[preset.id] = try? renderer.makeCGImage(r.image)
                }
            }
            return out
        }.value
        thumbnails = made
    }
}
