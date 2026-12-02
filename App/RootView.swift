import PhotosUI
import SwiftUI

struct RootView: View {
    let model: EditorModel

    var body: some View {
        ZStack {
            Color.ground.ignoresSafeArea()
            switch model.phase {
            case .empty: StartView(model: model)
            case .working(let what): WorkingView(what: what, cancel: model.close)
            case .ready: EditorView(model: model)
            case .failed(let why): FailedView(why: why, retry: model.close)
            }
        }
        .task {
            #if DEBUG
            // Simulator automation: -photo /path/to/file
            let a = ProcessInfo.processInfo.arguments
            if let i = a.firstIndex(of: "-photo"), i + 1 < a.count {
                let url = URL(fileURLWithPath: a[i + 1])
                model.open { try PhotoFile.load(url) }
            }
            #endif
        }
    }
}

// MARK: Start

private struct StartView: View {
    let model: EditorModel
    @State private var item: PhotosPickerItem?
    @State private var camera = false
    @State private var openness = 1.0

    var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Wide Open")
                        .font(.system(.largeTitle, weight: .semibold).width(.condensed))
                    Text("Put any photo behind a different lens.")
                        .font(.body).foregroundStyle(.white.opacity(0.72))
                }
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) { buttons }
                    VStack(spacing: 10) { buttons }
                }
            }
            .padding(24)
            .frame(maxWidth: 520, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                LinearGradient(colors: [.clear, .black.opacity(0.75), .black.opacity(0.9)], startPoint: .top, endPoint: .bottom)
                    .padding(.top, -60).ignoresSafeArea()
            }
        }
        .background { BokehField(openness: openness).ignoresSafeArea().accessibilityHidden(true) }
        .onHingeChange { _, c in
            // The lights open up as the phone does.
            guard let h = c.hinge else { return }
            openness = min(max(h.angle.degrees / 180, 0.4), 1)
        }
        .onChange(of: item) { _, new in
            guard let new else { return }
            model.open {
                guard let data = try await new.loadTransferable(type: Data.self) else { throw PhotoFile.Failure.unreadable }
                return try PhotoFile.load(data)
            }
            item = nil
        }
        .fullScreenCover(isPresented: $camera) {
            CameraPicker { photo in model.open { photo } }.ignoresSafeArea()
        }
    }

    @ViewBuilder private var buttons: some View {
        PhotosPicker(selection: $item, matching: .images, preferredItemEncoding: .current) {
            Text("Choose a Photo").font(.headline).foregroundStyle(.black)
                .frame(maxWidth: .infinity, minHeight: 32)
        }
        .buttonStyle(.glassProminent)
        if UIImagePickerController.isSourceTypeAvailable(.camera) {
            Button { camera = true } label: {
                Text("Take a Photo").font(.headline).frame(maxWidth: .infinity, minHeight: 32)
            }
            .buttonStyle(.glass)
        }
    }
}

/// Points of light drawn by hand, not by the engine: cheap enough to follow the hinge.
@Animatable
private struct BokehField: View {
    var openness: Double
    var body: some View {
        Canvas { ctx, size in
            let s = min(size.width, size.height)
            for i in 0..<30 {
                let a = Double(i) * 2.399963, r = sqrt((Double(i) + 0.6) / 30)
                let x = size.width * (0.5 + 0.56 * r * cos(a)), y = size.height * (0.5 + 0.54 * r * sin(a))
                let depth = 0.45 + 0.55 * Double((i * 37) % 100) / 100
                let R = max(2, s * 0.14 * openness * depth)
                let warm = (i * 53) % 10
                let c = warm < 6 ? Color(red: 1, green: 0.62, blue: 0.26) : warm < 9 ? Color(red: 1, green: 0.84, blue: 0.64) : Color(red: 0.52, green: 0.70, blue: 1)
                // Same light, bigger disc: it dims as it opens.
                let gain = min(0.85, 0.19 + 70 / (R * R))
                let box = Path(ellipseIn: CGRect(x: x - R, y: y - R, width: 2 * R, height: 2 * R))
                ctx.fill(box, with: .radialGradient(Gradient(stops: [.init(color: c.opacity(gain * 0.78), location: 0), .init(color: c.opacity(gain), location: 0.86),
                                                                     .init(color: c.opacity(gain * 1.15), location: 0.96), .init(color: c.opacity(gain * 0.5), location: 1)]),
                                                    center: CGPoint(x: x, y: y), startRadius: 0, endRadius: R))
            }
        }
        .animation(.smooth, value: openness)
    }
}

// MARK: Working and failure

private struct WorkingView: View {
    let what: String
    let cancel: () -> Void
    var body: some View {
        VStack(spacing: 20) {
            ProgressView().controlSize(.large)
            Text(what).font(.headline)
            Button("Cancel", action: cancel).buttonStyle(.glass)
        }
    }
}

private struct FailedView: View {
    let why: String
    let retry: () -> Void
    var body: some View {
        VStack(spacing: 16) {
            Text("That didn’t work").font(.title2.weight(.semibold))
            Text(why).foregroundStyle(.white.opacity(0.75)).multilineTextAlignment(.center)
            Button("Choose Another Photo", action: retry).buttonStyle(.glassProminent)
        }
        .padding(32)
    }
}

// MARK: Editor

private struct EditorView: View {
    let model: EditorModel

    var body: some View {
        GeometryReader { geo in
            let fold = geo.reservedRegions(kind: .division).first(where: \.isActive)?.frame
            let split = Split(size: geo.size, fold: fold)
            let layout = split.sideBySide ? AnyLayout(HStackLayout(spacing: split.gap)) : AnyLayout(VStackLayout(spacing: split.gap))
            layout {
                VStack(spacing: 0) {
                    EditorBar(model: model)
                    PhotoCanvas(model: model)
                }
                .frame(width: split.sideBySide ? split.first : nil, height: split.sideBySide ? nil : split.first)
                ControlPanel(model: model, roomy: split.roomy)
                    .frame(maxWidth: .infinity, maxHeight: split.roomy ? .infinity : nil)
            }
        }
    }

    /// Splits on the fold when there is one; otherwise by the window's own shape.
    private struct Split {
        var sideBySide: Bool, first: CGFloat?, gap: CGFloat, roomy: Bool
        init(size: CGSize, fold: CGRect?) {
            if let f = fold, f.minX > 80, f.maxX < size.width - 80, f.height > f.width {
                sideBySide = true; first = f.minX; gap = f.width; roomy = true
            } else if let f = fold, f.minY > 80, f.maxY < size.height - 80, f.width > f.height {
                sideBySide = false; first = f.minY; gap = f.height; roomy = true
            } else if size.width > size.height * 1.05 {
                sideBySide = true; first = size.width - min(max(size.width * 0.36, 300), 380); gap = 0; roomy = true
            } else {
                sideBySide = false; first = nil; gap = 0; roomy = false
            }
        }
    }
}

private struct EditorBar: View {
    @Bindable var model: EditorModel
    @State private var shareURL: URL?

    var body: some View {
        HStack(spacing: 10) {
            Button(action: model.close) { BarIcon("Close", "chevron.backward") }
            Spacer()
            Toggle(isOn: $model.showDepth) { BarIcon("Distance map", "square.3.layers.3d", on: model.showDepth) }.toggleStyle(.button)
            Toggle(isOn: $model.showOriginal) { BarIcon("Show original", "circle.lefthalf.filled", on: model.showOriginal) }.toggleStyle(.button)
            Menu {
                Button("Save to Photos", systemImage: "square.and.arrow.down") { Task { await model.saveToPhotos() } }
                Button("Share…", systemImage: "square.and.arrow.up") { Task { shareURL = await model.export() } }
            } label: {
                switch model.save {
                case .rendering: ProgressView().frame(width: 44, height: 44).glassEffect(.regular, in: .circle)
                case .saved: BarIcon("Saved", "checkmark")
                default: BarIcon("Save", "square.and.arrow.up")
                }
            }
            .disabled(model.save == .rendering)
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 14).padding(.vertical, 8)
        .sheet(item: $shareURL) { ShareSheet(url: $0) }
        .alert("Couldn’t save", isPresented: failed) { Button("OK") { model.clearSaveError() } } message: {
            if case .failed(let why) = model.save { Text(why) }
        }
    }
    private var failed: Binding<Bool> {
        Binding { if case .failed = model.save { true } else { false } } set: { if !$0 { model.clearSaveError() } }
    }
}

private struct BarIcon: View {
    let title: LocalizedStringKey, symbol: String, on: Bool
    init(_ title: LocalizedStringKey, _ symbol: String, on: Bool = false) { self.title = title; self.symbol = symbol; self.on = on }
    var body: some View {
        Label(title, systemImage: symbol)
            .labelStyle(.iconOnly)
            .font(.body.weight(.medium))
            .foregroundStyle(on ? AnyShapeStyle(.black) : AnyShapeStyle(.white))
            .frame(width: 44, height: 44)
            .glassEffect(on ? .regular.tint(.engraving).interactive() : .regular.interactive(), in: .circle)
            .contentShape(.circle)
    }
}

extension URL: @retroactive Identifiable { public var id: String { absoluteString } }

private struct ShareSheet: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> UIActivityViewController { .init(activityItems: [url], applicationActivities: nil) }
    func updateUIViewController(_ c: UIActivityViewController, context: Context) {}
}

/// System camera. The focal length comes from the shot's own metadata.
private struct CameraPicker: UIViewControllerRepresentable {
    let done: (PhotoFile) -> Void
    @Environment(\.dismiss) private var dismiss

    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIViewController(context: Context) -> UIImagePickerController {
        let c = UIImagePickerController()
        c.sourceType = .camera
        c.delegate = context.coordinator
        return c
    }
    func updateUIViewController(_ c: UIImagePickerController, context: Context) {}

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let parent: CameraPicker
        init(_ p: CameraPicker) { parent = p }
        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            if let image = info[.originalImage] as? UIImage, let cg = image.uprightCGImage() {
                let meta = info[.mediaMetadata] as? [String: Any]
                let exif = meta?["{Exif}"] as? [String: Any]
                let f = (exif?["FocalLenIn35mmFilm"] as? NSNumber)?.doubleValue
                parent.done(PhotoFile(image: cg, focal35: f, embedded: nil))
            }
            parent.dismiss()
        }
        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { parent.dismiss() }
    }
}

private extension UIImage {
    func uprightCGImage() -> CGImage? {
        if imageOrientation == .up { return cgImage }
        let f = UIGraphicsImageRendererFormat()
        f.scale = scale
        return UIGraphicsImageRenderer(size: size, format: f).image { _ in draw(at: .zero) }.cgImage
    }
}
