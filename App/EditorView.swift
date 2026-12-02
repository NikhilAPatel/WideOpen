import SwiftUI

struct EditorView: View {
    @State private var model: EditorModel
    let app: AppModel

    init(shot: Shot, app: AppModel) {
        _model = State(initialValue: EditorModel(shot: shot, roll: app.roll))
        self.app = app
    }

    var body: some View {
        GeometryReader { geo in
            let split = geo.split
            split.layout {
                VStack(spacing: 0) {
                    EditorBar(model: model, close: close, delete: delete)
                    if let why = model.failure {
                        VStack(spacing: 10) {
                            Text("This one didn’t develop").font(.headline)
                            Text(why).font(.subheadline).foregroundStyle(.white.opacity(0.7)).multilineTextAlignment(.center)
                        }
                        .padding(28).frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else if model.ready {
                        PhotoCanvas(model: model)
                    } else {
                        DevelopingView(image: app.roll.thumbnails[model.shotID])
                    }
                }
                .frame(width: split.sideBySide ? split.first : nil, height: split.sideBySide ? nil : split.first)
                ControlPanel(model: model, roomy: split.roomy)
                    .frame(maxWidth: .infinity, maxHeight: split.roomy ? .infinity : nil)
                    .disabled(!model.ready)
                    .opacity(model.ready ? 1 : 0.4)
            }
        }
        .background(Color.ground.ignoresSafeArea())
        .task(id: app.roll.shot(model.shotID)?.stage) { await model.load() }
    }

    private func close() { model.close(); app.closeEditor() }
    private func delete() { app.closeEditor(); app.roll.delete(model.shotID) }
}

private struct DevelopingView: View {
    let image: CGImage?
    var body: some View {
        ZStack {
            if let image { Image(decorative: image, scale: 1).resizable().scaledToFit().opacity(0.45) }
            VStack(spacing: 12) {
                ProgressView().controlSize(.large).tint(.white)
                Text("Measuring distance").font(.subheadline.weight(.medium))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .combine)
    }
}

private struct EditorBar: View {
    @Bindable var model: EditorModel
    let close: () -> Void
    let delete: () -> Void
    @State private var confirmingDelete = false
    @State private var shareURL: URL?

    var body: some View {
        HStack(spacing: 10) {
            Button(action: close) { BarIcon(title: "Back to camera", symbol: "chevron.backward") }
            Spacer()
            Toggle(isOn: $model.showDepth) { BarIcon(title: "Distance map", symbol: "square.3.layers.3d", on: model.showDepth) }.toggleStyle(.button)
            Toggle(isOn: $model.showOriginal) { BarIcon(title: "Show original", symbol: "circle.lefthalf.filled", on: model.showOriginal) }.toggleStyle(.button)
            Menu {
                Button("Save to Photos", systemImage: "square.and.arrow.down") { Task { await model.saveToPhotos() } }
                Button("Share…", systemImage: "square.and.arrow.up") { Task { shareURL = await model.export() } }
                Divider()
                Button("Delete from Roll…", systemImage: "trash", role: .destructive) { confirmingDelete = true }
            } label: {
                switch model.save {
                case .rendering: ProgressView().frame(width: 44, height: 44).glassEffect(.regular, in: .circle)
                case .saved: BarIcon(title: "Saved", symbol: "checkmark")
                default: BarIcon(title: "Save", symbol: "square.and.arrow.up")
                }
            }
            .disabled(model.save == .rendering || !model.ready)
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 14).padding(.vertical, 8)
        .confirmationDialog("Delete this photo from the roll?", isPresented: $confirmingDelete, titleVisibility: .visible) {
            Button("Delete Photo", role: .destructive, action: delete)
        } message: { Text("The original and its edit are removed from Wide Open. Copies in Photos stay.") }
        .sheet(item: $shareURL) { ShareSheet(url: $0) }
        .alert("Couldn’t save", isPresented: failed) { Button("OK") { model.clearSaveError() } } message: {
            if case .failed(let why) = model.save { Text(why) }
        }
    }
    private var failed: Binding<Bool> {
        Binding { if case .failed = model.save { true } else { false } } set: { if !$0 { model.clearSaveError() } }
    }
}

struct BarIcon: View {
    let title: LocalizedStringKey, symbol: String
    var on = false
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

