import Foundation

/// Everything the ring can turn.
enum Param: String, CaseIterable, Identifiable {
    case aperture, focal, focus
    case dispersion, lateral
    case edge, swirl, oval, hollow
    case highlights, glow, falloff

    enum Group: String, CaseIterable, Identifiable {
        case lens = "Lens", blur = "Blur", colour = "Colour", shape = "Shape", light = "Light"
        var id: Self { self }
        var params: [Param] {
            switch self {
            case .lens: []
            case .blur: [.aperture, .focal, .focus]
            case .colour: [.dispersion, .lateral]
            case .shape: [.edge, .swirl, .oval, .hollow]
            case .light: [.highlights, .glow, .falloff]
            }
        }
    }
    enum Scale { case linear, log, inverse }

    var id: Self { self }
    var name: String {
        switch self {
        case .aperture: "Aperture"
        case .focal: "Focal length"
        case .focus: "Focus"
        case .dispersion: "Fringing"
        case .lateral: "Lateral"
        case .edge: "Edge"
        case .swirl: "Swirl"
        case .oval: "Oval"
        case .hollow: "Hollow"
        case .highlights: "Highlights"
        case .glow: "Glow"
        case .falloff: "Falloff"
        }
    }
    var range: ClosedRange<Double> {
        switch self {
        case .aperture: 0.95...16
        case .focal: 14...500
        case .focus: 0.15...50
        case .dispersion, .lateral, .edge, .swirl: -1...1
        case .oval, .hollow, .highlights, .glow, .falloff: 0...1
        }
    }
    var scale: Scale {
        switch self {
        case .aperture, .focal: .log
        case .focus: .inverse
        default: .linear
        }
    }
    var marks: [Double] {
        switch self {
        case .aperture: [0.95, 1.2, 1.4, 2, 2.8, 4, 5.6, 8, 11, 16]
        case .focal: [14, 22, 28, 35, 50, 58, 85, 100, 135, 200, 300, 500]
        case .focus: [0.15, 0.2, 0.25, 0.3, 0.4, 0.5, 0.7, 1, 1.5, 2, 3, 5, 10, 50]
        case .dispersion, .lateral, .edge, .swirl: [-1, -0.5, 0, 0.5, 1]
        case .oval, .hollow, .highlights, .glow, .falloff: [0, 0.25, 0.5, 0.75, 1]
        }
    }
    func label(_ v: Double) -> String {
        switch self {
        case .aperture: v < 10 ? v.formatted(.number.precision(.significantDigits(1...2))) : v.formatted(.number.precision(.fractionLength(0)))
        case .focal: v.formatted(.number.precision(.fractionLength(0)))
        case .focus: v >= 49 ? "∞" : v.formatted(.number.precision(.significantDigits(1...2)))
        default: (v * 100).formatted(.number.precision(.fractionLength(0)))
        }
    }
    func readout(_ v: Double) -> String {
        switch self {
        case .aperture: "f/" + v.formatted(.number.precision(v < 10 ? .fractionLength(1) : .fractionLength(0)))
        case .focal: label(v) + " mm"
        case .focus: v >= 49 ? "∞" : v < 1 ? (v * 100).formatted(.number.precision(.fractionLength(0))) + " cm" : v.formatted(.number.precision(.fractionLength(2))) + " m"
        case .dispersion, .lateral, .edge, .swirl: (v * 100).formatted(.number.precision(.fractionLength(0)).sign(strategy: .always(includingZero: false)))
        default: label(v)
        }
    }

    /// Position along the ring, 0…1.
    func position(_ v: Double) -> Double {
        let lo = range.lowerBound, hi = range.upperBound, v = min(max(v, lo), hi)
        switch scale {
        case .linear: return (v - lo) / (hi - lo)
        case .log: return Foundation.log(v / lo) / Foundation.log(hi / lo)
        case .inverse: return (1 / lo - 1 / v) / (1 / lo - 1 / hi)
        }
    }
    func value(_ t: Double) -> Double {
        let lo = range.lowerBound, hi = range.upperBound, t = min(max(t, 0), 1)
        switch scale {
        case .linear: return lo + t * (hi - lo)
        case .log: return lo * pow(hi / lo, t)
        case .inverse: return 1 / (1 / lo - t * (1 / lo - 1 / hi))
        }
    }
    var ringLength: Double {
        switch self {
        case .aperture: 620
        case .focal: 760
        case .focus: 900
        default: 420
        }
    }

    func get(_ s: LensSettings) -> Double {
        switch self {
        case .aperture: s.aperture
        case .focal: s.focal
        case .focus: 0
        case .dispersion: s.dispersion
        case .lateral: s.lateral
        case .edge: s.edge
        case .swirl: s.swirl
        case .oval: s.squeeze
        case .hollow: s.hollow
        case .highlights: s.highlights
        case .glow: s.glow
        case .falloff: s.falloff
        }
    }
    func set(_ s: inout LensSettings, _ v: Double) {
        switch self {
        case .aperture: s.aperture = v
        case .focal: s.focal = v
        case .focus: break
        case .dispersion: s.dispersion = v
        case .lateral: s.lateral = v
        case .edge: s.edge = v
        case .swirl: s.swirl = v
        case .oval: s.squeeze = v
        case .hollow: s.hollow = v
        case .highlights: s.highlights = v
        case .glow: s.glow = v
        case .falloff: s.falloff = v
        }
    }
}
