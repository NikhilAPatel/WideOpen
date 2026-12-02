import AVKit
import PhotosUI
import SwiftUI

/// What the app opens to.
struct CameraView: View {
    let app: AppModel
    @State private var apertureOpen = false

    var body: some View {
        GeometryReader { geo in
            let split = geo.split
            split.layout {
                VStack(spacing: 0) {
                    CameraBar(app: app, apertureOpen: $apertureOpen)
                    FinderArea(app: app)
                }
                .frame(width: split.sideBySide ? split.first : nil, height: split.sideBySide ? nil : split.first)
                VStack(spacing: split.roomy ? 12 : 4) {
                    Group {
                        if apertureOpen {
                            RingDial(param: .aperture, value: aperture)
                                .frame(maxHeight: split.roomy ? .infinity : nil)
                        } else {
                            LensShelf(selected: app.lens.id, grid: split.roomy) { app.mount($0) }
                        }
                    }
                    .frame(height: split.roomy ? nil : 142)
                    .frame(maxHeight: split.roomy ? .infinity : nil)
                    ShutterRow(app: app)
                }
                .padding(.bottom, 8)
                .frame(maxWidth: .infinity, maxHeight: split.roomy ? .infinity : nil)
            }
        }
        .background(Color.black.ignoresSafeArea())
        .onCameraCaptureEvent { event in
            if event.phase == .ended { Task { await app.shoot() } }
        }
    }

    private var aperture: Binding<Double> {
        Binding { app.settings.aperture } set: { app.settings.aperture = $0 }
    }
}

private struct CameraBar: View {
    let app: AppModel
    @Binding var apertureOpen: Bool
    @State private var item: PhotosPickerItem?
    @State private var picking = false

    var body: some View {
        HStack(spacing: 10) {
            Button { picking = true } label: { BarIcon(title: "Import a photo", symbol: "photo.on.rectangle") }
            if app.camera.hasFlash {
                Button { cycleFlash() } label: { BarIcon(title: flashName, symbol: flashSymbol, on: app.camera.flash == .on) }
            }
            Spacer(minLength: 0)
            Button { withAnimation(.snappy) { apertureOpen.toggle() } } label: {
                HStack(spacing: 6) {
                    Text("\(app.settings.focal.formatted(.number.precision(.fractionLength(0))))mm")
                    Text(Param.aperture.readout(app.settings.aperture)).foregroundStyle(.engraving)
                }
                .font(.system(.callout, weight: .semibold).width(.condensed).monospacedDigit())
                .foregroundStyle(.white)
                .padding(.horizontal, 14).frame(height: 44)
                .glassEffect(apertureOpen ? .regular.tint(.white.opacity(0.18)).interactive() : .regular.interactive(), in: .capsule)
            }
            .accessibilityLabel("Aperture")
            .accessibilityValue(Param.aperture.readout(app.settings.aperture))
            Spacer(minLength: 0)
            Button { Task { await app.camera.flip() } } label: { BarIcon(title: "Switch camera", symbol: "arrow.triangle.2.circlepath") }
                .disabled(app.camera.state != .running)
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 14).padding(.vertical, 8)
        .photosPicker(isPresented: $picking, selection: $item, matching: .images, preferredItemEncoding: .current)
        .onChange(of: item) { _, new in
            guard let new else { return }
            item = nil
            Task { if let data = try? await new.loadTransferable(type: Data.self) { app.importPhoto(data) } }
        }
    }

    private func cycleFlash() {
        app.camera.flash = switch app.camera.flash { case .off: .auto; case .auto: .on; default: .off }
    }
    private var flashSymbol: String {
        switch app.camera.flash { case .on: "bolt.fill"; case .auto: "bolt.badge.automatic"; default: "bolt.slash" }
    }
    private var flashName: LocalizedStringKey {
        switch app.camera.flash { case .on: "Flash on"; case .auto: "Flash automatic"; default: "Flash off" }
    }
}

private struct FinderArea: View {
    let app: AppModel
    @State private var blink = false

    var body: some View {
        let camera = app.camera
        ZStack {
            switch camera.state {
            case .running:
                ZStack {
                    if let cg = camera.standIn {
                        GeometryReader { g in
                            Image(decorative: cg, scale: 1).resizable().scaledToFill()
                                .frame(width: g.size.width, height: g.size.height)
                                .contentShape(Rectangle())
                                .onTapGesture { p in camera.tap(picture: CGPoint(x: p.x / g.size.width, y: p.y / g.size.height), device: nil) }
                        }
                    } else {
                        Viewfinder(camera: camera) { camera.tap(picture: $0, device: $1) }
                    }
                    FocusBox(point: camera.focusPoint)
                    Color.black.opacity(blink ? 0.85 : 0).allowsHitTesting(false)
                }
                .aspectRatio(camera.aspect, contentMode: .fit)
                .clipShape(.rect(cornerRadius: 16))
                .overlay(alignment: .bottom) { ZoomPill(camera: camera).padding(.bottom, 10) }
                .simultaneousGesture(MagnifyGesture()
                    .onChanged { v in
                        let base = app.pinchBase ?? camera.zoom
                        app.pinchBase = base
                        camera.setZoom(base * v.magnification, ramp: false)
                    }
                    .onEnded { _ in app.pinchBase = nil })
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Viewfinder")
            case .starting:
                Color.black
            case .denied:
                FinderMessage(title: "Wide Open can’t see the camera", detail: "Turn on Camera for Wide Open in Settings, or import a photo.") {
                    Link("Open Settings", destination: URL(string: UIApplication.openSettingsURLString)!)
                }
            case .none:
                FinderMessage(title: "No camera here", detail: "Import a photo to put it behind a lens.") { EmptyView() }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onChange(of: camera.shutterCount) {
            blink = true
            withAnimation(.easeOut(duration: 0.22)) { blink = false }
        }
        .sensoryFeedback(.impact(weight: .medium), trigger: camera.shutterCount)
    }
}

private struct FinderMessage<Action: View>: View {
    let title: LocalizedStringKey, detail: LocalizedStringKey
    @ViewBuilder let action: Action
    var body: some View {
        VStack(spacing: 10) {
            Text(title).font(.headline)
            Text(detail).font(.subheadline).foregroundStyle(.white.opacity(0.7)).multilineTextAlignment(.center)
            action.buttonStyle(.glass)
        }
        .padding(28)
    }
}

private struct FocusBox: View {
    let point: CGPoint?
    var body: some View {
        GeometryReader { g in
            if let p = point {
                RoundedRectangle(cornerRadius: 4).strokeBorder(.engraving, lineWidth: 1.5)
                    .frame(width: 64, height: 64)
                    .position(x: p.x * g.size.width, y: p.y * g.size.height)
                    .transition(.scale(scale: 1.4).combined(with: .opacity))
                    .id("\(p.x) \(p.y)")
            }
        }
        .animation(.snappy(duration: 0.2), value: point)
        .allowsHitTesting(false)
    }
}

private struct ZoomPill: View {
    let camera: CameraModel
    var body: some View {
        if camera.stops.count > 1 {
            HStack(spacing: 2) {
                ForEach(camera.stops, id: \.factor) { s in
                    let on = s.factor == current
                    Button { camera.setZoom(s.factor) } label: {
                        Text(on ? camera.zoomLabel.formatted(.number.precision(.fractionLength(0...1))) + "×" : s.label.formatted(.number.precision(.fractionLength(0...1))))
                            .font(.system(.footnote, weight: .semibold).monospacedDigit())
                            .foregroundStyle(on ? AnyShapeStyle(.engraving) : AnyShapeStyle(.white))
                            .frame(width: on ? 44 : 36, height: 36)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(s.label.formatted()) times zoom")
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
            .padding(.horizontal, 4)
            .glassEffect(.regular, in: .capsule)
        }
    }
    private var current: Double? { camera.stops.last { $0.factor <= camera.zoom + 0.01 }?.factor ?? camera.stops.first?.factor }
}

private struct ShutterRow: View {
    let app: AppModel
    var body: some View {
        HStack {
            LastShot(roll: app.roll) { app.openLatest() }
                .frame(maxWidth: .infinity)
            Button { Task { await app.shoot() } } label: {
                ZStack {
                    Circle().strokeBorder(.white, lineWidth: 4).frame(width: 76, height: 76)
                    Circle().fill(.white).frame(width: 62, height: 62)
                }
                .contentShape(Circle())
            }
            .buttonStyle(ShutterStyle())
            .disabled(app.camera.state != .running)
            .opacity(app.camera.state == .running ? 1 : 0.35)
            .accessibilityLabel("Take photo")
            Button { app.showRoll = true } label: { BarIcon(title: "Roll", symbol: "square.grid.2x2") }
                .buttonStyle(.plain)
                .disabled(app.roll.shots.isEmpty)
                .opacity(app.roll.shots.isEmpty ? 0.35 : 1)
                .frame(maxWidth: .infinity)
        }
        .padding(.horizontal, 12)
        .frame(height: 84)
    }
}

private struct ShutterStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.scaleEffect(configuration.isPressed ? 0.92 : 1).animation(.snappy(duration: 0.12), value: configuration.isPressed)
    }
}

private struct LastShot: View {
    let roll: Roll
    let open: () -> Void
    var body: some View {
        Button(action: open) {
            ZStack {
                RoundedRectangle(cornerRadius: 10).fill(Color(white: 0.12))
                if let s = roll.shots.first, let cg = roll.thumbnails[s.id] {
                    Image(decorative: cg, scale: 2).resizable().scaledToFill()
                    if s.stage == .exposed {
                        Color.black.opacity(0.45)
                        ProgressView().tint(.white)
                    }
                }
            }
            .frame(width: 54, height: 54)
            .clipShape(.rect(cornerRadius: 10))
            .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(.white.opacity(0.25)) }
        }
        .buttonStyle(.plain)
        .disabled(roll.shots.isEmpty)
        .accessibilityLabel(roll.shots.first?.stage == .exposed ? "Latest photo, developing" : "Latest photo")
    }
}
