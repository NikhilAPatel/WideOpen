import Metal
import Observation
import SwiftUI

@MainActor @Observable
final class EditorModel {
    enum SaveState: Equatable { case idle, rendering, saved, failed(String) }

    let shotID: UUID
    private(set) var ready = false
    private(set) var failure: String?
    private(set) var frame: RenderResult?
    private(set) var original: MTLTexture?
    private(set) var save: SaveState = .idle
    private(set) var presetID: String
    var settings: LensSettings { didSet { if settings != oldValue { changed() } } }
    var focus: Double { didSet { if focus != oldValue { changed() } } }
    private(set) var focusPoint: CGPoint? // 0…1, top-left
    var showDepth = false
    var showOriginal = false

    @ObservationIgnored let roll: Roll
    var renderer: LensRenderer? { roll.renderer }
    @ObservationIgnored private var depth: DepthField?
    @ObservationIgnored private var scene: LensScene?
    @ObservationIgnored private var rendering = false
    @ObservationIgnored private var dirty = false
    @ObservationIgnored private var edited = false

    init(shot: Shot, roll: Roll) {
        shotID = shot.id
        self.roll = roll
        presetID = shot.presetID
        settings = shot.settings
        focus = shot.focus
        focusPoint = shot.focusPoint
    }

    var aspect: CGFloat { original.map { CGFloat($0.width) / CGFloat($0.height) } ?? 1 }
    var shot: Shot? { roll.shot(shotID) }

    /// Call when the shot has been developed.
    func load() async {
        guard !ready, let renderer, let s = shot else { return }
        switch s.stage {
        case .exposed: return
        case .failed: failure = s.failure ?? DepthError.badOutput.localizedDescription; return
        case .developed: break
        }
        do {
            let (scene, depth) = try await Task.detached {
                let photo = try PhotoFile.load(s.original), depth = try s.loadDepth()
                return (try renderer.makeScene(photo: photo.image, depth: depth, photoFocal: s.focal35, longSide: 1600), depth)
            }.value
            self.scene = scene; self.depth = depth
            original = scene.photo
            focusPoint = s.focusPoint
            focus = s.focus
            changed()
            edited = false
            ready = true
        } catch {
            failure = error.localizedDescription
        }
    }

    /// Writes the edit back to the roll.
    func close() {
        guard ready, edited, var s = shot else { return }
        s = current(s)
        let preview = frame.flatMap { r in renderer.flatMap { try? $0.makeCGImage(r.image) } }
        roll.update(s, preview: preview)
    }

    private func current(_ s: Shot) -> Shot {
        var s = s
        s.presetID = presetID; s.settings = settings; s.focus = focus
        s.focusX = focusPoint.map { Double($0.x) }; s.focusY = focusPoint.map { Double($0.y) }
        return s
    }

    func apply(_ preset: LensPreset) {
        presetID = preset.id
        var s = preset.settings
        s.mapping = settings.mapping
        settings = s
    }

    func setFocus(at p: CGPoint) {
        guard let depth else { return }
        focusPoint = p
        focus = depth.metres(at: p)
    }

    private func changed() {
        edited = true
        if save == .saved { save = .idle }
        dirty = true
        guard !rendering, scene != nil else { return }
        rendering = true
        Task {
            while dirty, let scene, let renderer {
                dirty = false
                let s = settings, f = focus
                if let r = try? await Task.detached(priority: .userInitiated, operation: { try renderer.render(scene, settings: s, focus: f) }).value {
                    frame = r
                } else { failure = RenderError.outOfMemory.localizedDescription }
            }
            rendering = false
        }
    }

    func export() async -> URL? {
        guard let renderer, let s = shot.map(current) else { return nil }
        save = .rendering
        do {
            let url = try await Task.detached(priority: .userInitiated) { try Lab.export(s, renderer: renderer) }.value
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
            try await Lab.addToPhotos(url)
            save = .saved
        } catch {
            save = .failed("Allow Wide Open to add photos in Settings, then save again.")
        }
    }

    func clearSaveError() { if case .failed = save { save = .idle } }
}
