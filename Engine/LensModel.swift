import Foundation

/// How the simulated lens relates to the photo's distances.
enum DistanceMapping: String, CaseIterable, Sendable, Codable {
    /// Step back (or in) with the new lens so the subject keeps its size. This is what you
    /// would do with a real 85 mm, and gives its full background blur.
    case sameFraming
    /// Stay where the phone was.
    case samePosition
}

struct LensSettings: Equatable, Sendable, Codable {
    var focal: Double = 50          // mm, as engraved on the lens
    var aperture: Double = 1.4      // f-number, as engraved
    var crop: Double = 1            // sensor it was made for: 1.5 APS-C, 1 full frame, 0.79 medium format
    var mapping: DistanceMapping = .sameFraming

    var edge: Double = 0            // -1 … 1
    var hollow: Double = 0          // 0 … 1
    var squeeze: Double = 0         // 0 … 1 (1 = 2× anamorphic oval)
    var swirl: Double = 0           // -1 … 1
    var dispersion: Double = 0      // -1 … 1 longitudinal colour
    var lateral: Double = 0         // -1 … 1 lateral colour
    var highlights: Double = 0.5    // 0 … 1 recovered highlight energy
    var glow: Double = 0.1          // 0 … 1 veiling glare
    var falloff: Double = 0.2       // 0 … 1 corner darkening

    /// Full-frame equivalents: same view and same depth of field.
    var focal35: Double { focal * crop }
    var aperture35: Double { aperture * crop }
}

/// A lens from the real world. Focal length, maximum aperture and format are its actual
/// specifications. The character (swirl, edge, fringing…) is set by eye from what each lens is
/// known for; none of it is measured.
struct LensPreset: Identifiable, Hashable, Sendable {
    let id: String      // also the picture's name
    let name: String
    let settings: LensSettings
    static func == (a: Self, b: Self) -> Bool { a.id == b.id }
    func hash(into h: inout Hasher) { h.combine(id) }

    static let standard = all.first { $0.id == "fuji56" }!
    static let all: [LensPreset] = [
        .init(id: "canon22", name: "Canon STM", settings: .init(focal: 22, aperture: 2, crop: 1.6, edge: 0.2, swirl: 0.35, dispersion: 0.15, highlights: 0.5, glow: 0.06, falloff: 0.45)),
        .init(id: "fuji35", name: "Fuji XF35", settings: .init(focal: 35, aperture: 1.4, crop: 1.53, edge: 0.15, swirl: 0.25, dispersion: 0.35, highlights: 0.5, glow: 0.14, falloff: 0.3)),
        .init(id: "fuji56", name: "Fuji XF56 WR", settings: .init(focal: 56, aperture: 1.2, crop: 1.53, edge: -0.1, swirl: 0.2, dispersion: 0.12, highlights: 0.5, glow: 0.06, falloff: 0.2)),
        .init(id: "fuji56apd", name: "Fuji XF56 APD", settings: .init(focal: 56, aperture: 1.2, crop: 1.53, edge: -0.85, swirl: 0.1, dispersion: 0.12, highlights: 0.45, glow: 0.08, falloff: 0.2)),
        .init(id: "hassel80", name: "Hasselblad XCD", settings: .init(focal: 80, aperture: 1.9, crop: 0.79, edge: -0.25, swirl: 0.1, dispersion: 0.03, highlights: 0.5, glow: 0.03, falloff: 0.15)),
        .init(id: "helios", name: "Helios 44-2", settings: .init(focal: 58, aperture: 2, edge: 0.4, swirl: 1, dispersion: 0.25, highlights: 0.6, glow: 0.2, falloff: 0.45)),
        .init(id: "leica35", name: "Summilux 35", settings: .init(focal: 35, aperture: 1.4, edge: 0.15, swirl: 0.2, dispersion: 0.15, highlights: 0.5, glow: 0.08, falloff: 0.5)),
        .init(id: "planar50", name: "Planar 50", settings: .init(focal: 50, aperture: 1.4, edge: 0.35, swirl: 0.3, dispersion: 0.4, highlights: 0.55, glow: 0.14, falloff: 0.35)),
        .init(id: "planar85", name: "Planar 85", settings: .init(focal: 85, aperture: 1.4, edge: 0.15, swirl: 0.2, dispersion: 0.4, highlights: 0.5, glow: 0.12, falloff: 0.25)),
        .init(id: "canon85", name: "Canon 85L", settings: .init(focal: 85, aperture: 1.2, edge: -0.15, swirl: 0.25, dispersion: 0.35, highlights: 0.5, glow: 0.12, falloff: 0.3)),
        .init(id: "noct58", name: "Nikon Noct", settings: .init(focal: 58, aperture: 0.95, edge: -0.05, swirl: 0.25, dispersion: 0.05, highlights: 0.55, glow: 0.04, falloff: 0.35)),
        .init(id: "sony135", name: "Sony 135 GM", settings: .init(focal: 135, aperture: 1.8, edge: -0.1, swirl: 0.12, dispersion: 0.03, highlights: 0.5, glow: 0.03, falloff: 0.15)),
        .init(id: "stf135", name: "Minolta STF", settings: .init(focal: 135, aperture: 2.8, edge: -1, dispersion: 0.05, highlights: 0.45, glow: 0.05, falloff: 0.15)),
        .init(id: "trioplan", name: "Trioplan 100", settings: .init(focal: 100, aperture: 2.8, edge: 1, swirl: 0.1, dispersion: 0.25, highlights: 0.85, glow: 0.22, falloff: 0.2)),
        .init(id: "petzval", name: "Petzval 85", settings: .init(focal: 85, aperture: 2.2, edge: 0.2, swirl: 1, dispersion: 0.3, lateral: 0.2, highlights: 0.6, glow: 0.25, falloff: 0.6)),
        .init(id: "cooke", name: "Cooke Ana 2×", settings: .init(focal: 50, aperture: 2.3, edge: 0.1, squeeze: 1, swirl: 0.15, dispersion: 0.25, lateral: 0.2, highlights: 0.7, glow: 0.25, falloff: 0.35)),
        .init(id: "reflex500", name: "Reflex 500", settings: .init(focal: 500, aperture: 8, edge: 0.2, hollow: 1, highlights: 0.8, glow: 0.05, falloff: 0.3)),
    ]
}

/// Thin-lens circle of confusion. Mirrors `cocRadius` in Lens.metal; tests keep them equal.
struct ThinLens: Sendable {
    /// 35 mm diagonal, mm.
    static let diagonal = 43.267
    var photoFocal: Double   // 35 mm-equivalent of the photo
    var settings: LensSettings
    var focus: Double        // metres
    var diagonalPixels: Double

    /// Signed blur radius in pixels; positive is behind the focal plane.
    func radius(inverseMetres iz: Double) -> Double {
        let f = settings.focal35, p = photoFocal, n = settings.aperture35
        let mm: Double
        switch settings.mapping {
        case .samePosition:
            mm = f * p / (n * max(focus * 1000 - f, f)) * (1 - focus * iz)
        case .sameFraming:
            let s = focus * f / p
            let izp = iz / max(1 + iz * (s - focus), 0.05)
            mm = f * f / (n * max(s * 1000 - f, f)) * (1 - s * izp)
        }
        return 0.5 * mm / Self.diagonal * diagonalPixels
    }
}
