import SwiftUI

struct RollView: View {
    let app: AppModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 108), spacing: 3)], spacing: 3) {
                    ForEach(app.roll.shots) { s in
                        Button { dismiss(); app.open(s.id) } label: { RollCell(shot: s, image: app.roll.thumbnails[s.id]) }
                            .buttonStyle(.plain)
                    }
                }
            }
            .navigationTitle("Roll")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close", systemImage: "xmark") { dismiss() } } }
        }
    }
}

private struct RollCell: View {
    let shot: Shot
    let image: CGImage?
    var body: some View {
        Color(white: 0.1)
            .aspectRatio(1, contentMode: .fit)
            .overlay { if let image { Image(decorative: image, scale: 2).resizable().scaledToFill() } }
            .overlay {
                switch shot.stage {
                case .exposed: ProgressView().tint(.white)
                case .failed: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.engraving)
                case .developed: EmptyView()
                }
            }
            .clipped()
            .contentShape(Rectangle())
            .accessibilityElement()
            .accessibilityLabel("Photo, \(shot.date.formatted(date: .abbreviated, time: .shortened))")
            .accessibilityAddTraits(.isButton)
    }
}
