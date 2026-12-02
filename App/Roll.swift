import CoreML
import ImageIO
import Observation
import Photos
import SwiftUI
import UniformTypeIdentifiers
import Vision

/// One photo in the app's roll. Its folder keeps the untouched original, the measured depth
/// and a developed preview, so it reopens without running the model again.
struct Shot: Identifiable, Codable, Equatable, Sendable {
    enum Stage: String, Codable { case exposed, developed, failed }
    var id = UUID()
    var date = Date()
    var presetID: String
    var settings: LensSettings
    var stage = Stage.exposed
    var failure: String?
    var focusX: Double?, focusY: Double?  // where the photographer tapped, 0…1
    var focus = 2.0                       // metres
    var focal35 = 26.0
    var depthWidth = 0, depthHeight = 0
    /// Camera shots go to Photos by themselves; imports are already there.
    var savesItself = true

    var folder: URL { URL.documentsDirectory.appending(path: "Roll/\(id.uuidString)") }
    var original: URL { folder.appending(path: "original") }
    var preview: URL { folder.appending(path: "preview.jpg") }
    var depthFile: URL { folder.appending(path: "depth.f16") }
    var metaFile: URL { folder.appending(path: "shot.json") }
    var focusPoint: CGPoint? { focusX.flatMap { x in focusY.map { CGPoint(x: x, y: $0) } } }

    func loadDepth() throws -> DepthField {
        let data = try Data(contentsOf: depthFile)
        guard depthWidth > 0, data.count == depthWidth * depthHeight * 2 else { throw DepthError.badOutput }
        let v = data.withUnsafeBytes { $0.bindMemory(to: Float16.self).map(Float.init) }
        return DepthField(width: depthWidth, height: depthHeight, inverseMetres: v, source: .model)
    }
}

/// Finds depth. Holds the model only while there is work for it.
actor Darkroom {
    private var estimator: DepthEstimator?

    func release() { estimator = nil }

    /// - Returns: depth, and the photo's 35 mm-equivalent focal length.
    func measure(_ photo: PhotoFile) async throws -> (DepthField, Double) {
        let diag = hypot(Double(photo.image.width), Double(photo.image.height))
        let known = photo.focal35.map { $0 / ThinLens.diagonal * diag }
        if let url = Bundle.main.url(forResource: "depthpro2-b_w4", withExtension: "mlmodelc") {
            #if targetEnvironment(simulator)
            let units = MLComputeUnits.cpuOnly, tiles = false // no GPU for Core ML here
            #else
            let units = MLComputeUnits.cpuAndGPU, tiles = true
            #endif
            do {
                if estimator == nil {
                    estimator = try DepthEstimator(depthModel: url, fovModel: Bundle.main.url(forResource: "depthpro2-fov_512x896", withExtension: "mlmodelc"), units: units)
                }
                let (d, f) = try await estimator!.estimate(photo.image, focalPixels: known, tiles: tiles)
                return (d, f / diag * ThinLens.diagonal)
            } catch {
                guard photo.embedded != nil else { throw error }
            }
        }
        guard let d = photo.embedded else { throw DepthError.modelMissing }
        return (d, photo.focal35 ?? 26)
    }

    /// Faces first, then whatever draws the eye, then something near in the middle.
    func subject(in image: CGImage, _ depth: DepthField) async -> CGPoint {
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
}

extension DepthField {
    /// Distance at a point, steadied over a few samples.
    func metres(at p: CGPoint) -> Double {
        var v = [Float]()
        for j in -2...2 { for i in -2...2 { v.append(sample(Double(p.x) + Double(i) * 0.004, Double(p.y) + Double(j) * 0.004)) } }
        v.sort()
        let r = Param.focus.range
        return min(max(1 / Double(max(v[v.count / 2], 1e-3)), r.lowerBound), r.upperBound)
    }
}

/// Files, off the main actor.
enum Lab {
    static func save(_ s: Shot) throws {
        try FileManager.default.createDirectory(at: s.folder, withIntermediateDirectories: true)
        try JSONEncoder().encode(s).write(to: s.metaFile, options: .atomic)
    }
    static func loadAll() -> [Shot] {
        let root = URL.documentsDirectory.appending(path: "Roll")
        let dirs = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        return dirs.compactMap { try? JSONDecoder().decode(Shot.self, from: Data(contentsOf: $0.appending(path: "shot.json"))) }
            .sorted { $0.date > $1.date }
    }
    static func writePreview(_ cg: CGImage, _ url: URL) {
        guard let d = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(d, cg, [kCGImageDestinationLossyCompressionQuality: 0.88] as CFDictionary)
        CGImageDestinationFinalize(d)
    }
    static func thumbnail(_ url: URL, _ side: Int) -> CGImage? {
        guard let s = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(s, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                                          kCGImageSourceThumbnailMaxPixelSize: side] as CFDictionary)
    }
    /// Full-size render to a 10-bit HEIC.
    static func export(_ shot: Shot, renderer: LensRenderer) throws -> URL {
        let photo = try PhotoFile.load(shot.original), depth = try shot.loadDepth()
        renderer.drainPool() // the preview's buffers; full size needs the room
        let scene = try renderer.makeScene(photo: photo.image, depth: depth, photoFocal: shot.focal35, longSide: 4032)
        let r = try renderer.render(scene, settings: shot.settings, focus: shot.focus, layerLimit: 32)
        renderer.drainPool()
        let cg = try renderer.makeCGImage(r.image)
        let url = URL.temporaryDirectory.appending(path: "Wide Open \(shot.id.uuidString.prefix(6)).heic")
        try? FileManager.default.removeItem(at: url)
        try CIContext().writeHEIF10Representation(of: CIImage(cgImage: cg), to: url, colorSpace: CGColorSpace(name: CGColorSpace.displayP3)!,
                                                  options: [CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String): 0.97])
        return url
    }
    /// Photos runs the change block on its own queue, so it must not inherit an actor.
    static func addToPhotos(_ url: URL) async throws {
        try await PHPhotoLibrary.shared().performChanges { @Sendable in
            PHAssetCreationRequest.forAsset().addResource(with: .photo, fileURL: url, options: nil)
        }
    }
}

@MainActor @Observable
final class Roll {
    private(set) var shots: [Shot] = Lab.loadAll()
    private(set) var thumbnails: [UUID: CGImage] = [:]
    private(set) var developing: UUID?
    /// Set when Photos refuses; the shots are still safe in the roll.
    var photosDenied = false

    @ObservationIgnored let renderer: LensRenderer?
    @ObservationIgnored private let darkroom = Darkroom()
    @ObservationIgnored private var queue: [UUID] = []
    @ObservationIgnored private var toPhotos: [UUID] = []
    @ObservationIgnored private var working = false

    init(renderer: LensRenderer?) {
        self.renderer = renderer
        // Finish anything the last run left undeveloped.
        queue = shots.filter { $0.stage == .exposed }.map(\.id).reversed()
        for s in shots { loadThumbnail(s) }
        Task { await work() }
    }

    func shot(_ id: UUID) -> Shot? { shots.first { $0.id == id } }

    @discardableResult
    func add(_ data: Data, preset: LensPreset, settings: LensSettings, focusPoint: CGPoint?, savesItself: Bool) -> UUID? {
        var s = Shot(presetID: preset.id, settings: settings)
        s.focusX = focusPoint.map { Double($0.x) }; s.focusY = focusPoint.map { Double($0.y) }
        s.savesItself = savesItself
        do {
            try Lab.save(s)
            try data.write(to: s.original, options: .atomic)
        } catch { return nil }
        shots.insert(s, at: 0)
        loadThumbnail(s)
        queue.append(s.id)
        Task { await work() }
        return s.id
    }

    func update(_ shot: Shot, preview: CGImage?) {
        guard let i = shots.firstIndex(where: { $0.id == shot.id }) else { return }
        shots[i] = shot
        try? Lab.save(shot)
        if let preview {
            let url = shot.preview
            Task { await Task.detached { Lab.writePreview(preview, url) }.value; loadThumbnail(shot) }
        }
    }

    func delete(_ id: UUID) {
        guard let s = shot(id) else { return }
        shots.removeAll { $0.id == id }
        queue.removeAll { $0 == id }; toPhotos.removeAll { $0 == id }
        thumbnails[id] = nil
        try? FileManager.default.removeItem(at: s.folder)
    }

    private func loadThumbnail(_ s: Shot) {
        Task {
            let url = FileManager.default.fileExists(atPath: s.preview.path) ? s.preview : s.original
            thumbnails[s.id] = await Task.detached { Lab.thumbnail(url, 480) }.value
        }
    }

    /// Depth for everything waiting first, then the model goes, then full-size saves: the two
    /// heavy stages never share memory.
    private func work() async {
        guard !working, renderer != nil else { return }
        working = true
        defer { working = false; developing = nil }
        while !queue.isEmpty || !toPhotos.isEmpty {
            if let id = queue.first {
                queue.removeFirst()
                await develop(id)
                if queue.isEmpty { await darkroom.release() }
            } else {
                let id = toPhotos.removeFirst()
                await saveToPhotos(id)
            }
        }
    }

    private func develop(_ id: UUID) async {
        guard let renderer, var s = shot(id) else { return }
        developing = id
        do {
            let original = s.original
            let photo = try await Task.detached { try PhotoFile.load(original) }.value
            let (depth, f35) = try await darkroom.measure(photo)
            let point: CGPoint
            if let tapped = s.focusPoint { point = tapped } else { point = await darkroom.subject(in: photo.image, depth) }
            s.focal35 = f35; s.focusX = point.x; s.focusY = point.y; s.focus = depth.metres(at: point)
            s.depthWidth = depth.width; s.depthHeight = depth.height; s.stage = .developed
            let done = s, image = photo.image
            try await Task.detached {
                let f16 = depth.inverseMetres.map { Float16($0) }
                try f16.withUnsafeBytes { try Data($0).write(to: done.depthFile, options: .atomic) }
                let scene = try renderer.makeScene(photo: image, depth: depth, photoFocal: f35, longSide: 1600)
                let r = try renderer.render(scene, settings: done.settings, focus: done.focus)
                Lab.writePreview(try renderer.makeCGImage(r.image), done.preview)
                try Lab.save(done)
            }.value
            if s.savesItself { toPhotos.append(id) }
        } catch {
            s.stage = .failed; s.failure = error.localizedDescription
            try? Lab.save(s)
        }
        if let i = shots.firstIndex(where: { $0.id == id }) { shots[i] = s }
        loadThumbnail(s)
        developing = nil
    }

    private func saveToPhotos(_ id: UUID) async {
        guard let renderer, let s = shot(id) else { return }
        do {
            let url = try await Task.detached(priority: .utility) { try Lab.export(s, renderer: renderer) }.value
            do { try await Lab.addToPhotos(url) } catch { photosDenied = true }
            try? FileManager.default.removeItem(at: url)
        } catch {
            // The original and the edit stay in the roll; saving can be repeated from the editor.
        }
    }
}
