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
    var focal: Double = 50          // mm, 35 mm-equivalent
    var aperture: Double = 1.4      // f-number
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
}

/// A lens described by its optical design. No brands: these are generic formulas.
struct LensPreset: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let design: String
    let settings: LensSettings
    static func == (a: Self, b: Self) -> Bool { a.id == b.id }
    func hash(into h: inout Hasher) { h.combine(id) }

    static let all: [LensPreset] = [
        .init(id: "asph35", name: "Reportage 35", design: "Aspherical retrofocus",
              settings: .init(focal: 35, aperture: 1.4, edge: 0.15, swirl: 0.15, dispersion: 0.15, highlights: 0.5, glow: 0.06, falloff: 0.35)),
        .init(id: "gauss50", name: "Gauss 50", design: "Six-element double Gauss",
              settings: .init(focal: 50, aperture: 1.2, edge: 0.25, swirl: 0.3, dispersion: 0.3, highlights: 0.55, glow: 0.12, falloff: 0.3)),
        .init(id: "apo56", name: "Velvet 56", design: "Apodised double Gauss",
              settings: .init(focal: 56, aperture: 1.2, edge: -0.85, swirl: 0.1, dispersion: 0.05, highlights: 0.45, glow: 0.08, falloff: 0.2)),
        .init(id: "por85", name: "Portrait 85", design: "Fast telephoto",
              settings: .init(focal: 85, aperture: 1.2, edge: -0.15, swirl: 0.15, dispersion: 0.12, highlights: 0.5, glow: 0.06, falloff: 0.2)),
        .init(id: "med63", name: "Medium 63", design: "Medium-format plan-apochromat",
              settings: .init(focal: 63, aperture: 1.3, edge: -0.3, swirl: 0.05, dispersion: 0, highlights: 0.5, glow: 0.03, falloff: 0.12)),
        .init(id: "swirl58", name: "Swirl 58", design: "Petzval-field Biotar type",
              settings: .init(focal: 58, aperture: 2.0, edge: 0.45, swirl: 1.0, dispersion: 0.25, highlights: 0.6, glow: 0.18, falloff: 0.5)),
        .init(id: "bubble100", name: "Bubble 100", design: "Over-corrected triplet",
              settings: .init(focal: 100, aperture: 2.8, edge: 1.0, swirl: 0.1, dispersion: 0.25, highlights: 0.8, glow: 0.2, falloff: 0.2)),
        .init(id: "ana40", name: "Scope 40", design: "2× front anamorphic",
              settings: .init(focal: 60, aperture: 1.8, edge: 0.1, squeeze: 1.0, swirl: 0.1, dispersion: 0.2, highlights: 0.7, glow: 0.25, falloff: 0.35)),
        .init(id: "mirror250", name: "Mirror 250", design: "Catadioptric, hollow pupil",
              settings: .init(focal: 135, aperture: 2.8, edge: 0.2, hollow: 1.0, dispersion: 0, highlights: 0.8, glow: 0.05, falloff: 0.3)),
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
        let f = settings.focal, p = photoFocal, n = settings.aperture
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
