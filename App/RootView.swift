import SwiftUI

@MainActor @Observable
final class AppModel {
    let roll: Roll
    let camera = CameraModel()
    /// The lens on the camera, and its ring settings.
    private(set) var lens = LensPreset.standard
    var settings = LensPreset.standard.settings
    var openShot: UUID?
    var showRoll = false
    @ObservationIgnored var pinchBase: Double?

    init() {
        roll = Roll(renderer: try? LensRenderer())
        if let id = UserDefaults.standard.string(forKey: "lens"), let p = LensPreset.all.first(where: { $0.id == id }) { mount(p) }
    }

    func mount(_ p: LensPreset) {
        lens = p
        settings = p.settings
        UserDefaults.standard.set(p.id, forKey: "lens")
    }

    func shoot() async {
        guard openShot == nil, let (data, point) = await camera.shoot() else { return }
        roll.add(data, preset: lens, settings: settings, focusPoint: point, savesItself: true)
        camera.clearFocus()
    }

    func importPhoto(_ data: Data) {
        if let id = roll.add(data, preset: lens, settings: settings, focusPoint: nil, savesItself: false) { open(id) }
    }

    func openLatest() { if let s = roll.shots.first { open(s.id) } }
    func open(_ id: UUID) { openShot = id; camera.stop() }
    func closeEditor() {
        openShot = nil
        Task { await camera.start() }
    }
}

struct RootView: View {
    @Bindable var app: AppModel
    @Environment(\.scenePhase) private var phase

    var body: some View {
        ZStack {
            CameraView(app: app)
            if let id = app.openShot, let shot = app.roll.shot(id) {
                EditorView(shot: shot, app: app)
                    .id(id)
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.18), value: app.openShot)
        .sheet(isPresented: $app.showRoll) { RollView(app: app) }
        .alert("Photos is off for Wide Open", isPresented: Bindable(app.roll).photosDenied) { Button("OK") {} } message: {
            Text("Your shots are safe in the roll. To save them to Photos too, allow adding photos in Settings.")
        }
        .onChange(of: phase, initial: true) { _, now in
            switch now {
            case .active: if app.openShot == nil { Task { await app.camera.start() } }
            case .background: app.camera.stop()
            default: break
            }
        }
    }
}
