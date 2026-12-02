import SwiftUI

@main
struct WideOpenApp: App {
    @State private var model = EditorModel()

    var body: some Scene {
        WindowGroup {
            RootView(model: model)
                .preferredColorScheme(.dark)
                .tint(.engraving)
        }
    }
}

extension ShapeStyle where Self == Color {
    /// The orange used for the feet scale on a lens barrel.
    static var engraving: Color { Color(red: 0.96, green: 0.62, blue: 0.24) }
    /// Neutral surround: colour judgement needs a ground with no tint.
    static var ground: Color { Color(white: 0.055) }
    static var barrel: Color { Color(white: 0.105) }
    static var rule: Color { Color(white: 0.22) }
}

extension Font {
    static let engraved = Font.system(.caption, weight: .semibold).width(.condensed).monospacedDigit()
    static let readout = Font.system(.title2, weight: .medium).width(.condensed).monospacedDigit()
}
