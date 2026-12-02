import SwiftUI

/// A lens ring seen edge-on: the scale turns under a fixed index line.
struct RingDial: View {
    let param: Param
    @Binding var value: Double
    @State private var start: Double?

    var body: some View {
        VStack(spacing: 2) {
            Text(param.readout(value))
                .font(.readout)
                .foregroundStyle(.engraving)
                .contentTransition(.numericText(value: value))
            RingScale(param: param, value: value)
                .frame(height: 58)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 1)
                    .onChanged { g in
                        let s = start ?? param.position(value)
                        start = s
                        var v = param.value(s - g.translation.width / param.ringLength)
                        // Soft click into engraved stops.
                        if let m = param.marks.min(by: { abs(param.position($0) - param.position(v)) < abs(param.position($1) - param.position(v)) }),
                           abs(param.position(m) - param.position(v)) * param.ringLength < 4 { v = m }
                        value = v
                    }
                    .onEnded { _ in start = nil })
        }
        .sensoryFeedback(.selection, trigger: param.marks.firstIndex(of: value) ?? -1)
        .accessibilityElement()
        .accessibilityLabel(param.name)
        .accessibilityValue(param.readout(value))
        .accessibilityAdjustableAction { d in
            let step = 0.04
            value = param.value(param.position(value) + (d == .increment ? step : -step))
        }
    }
}

@Animatable
private struct RingScale: View {
    @AnimatableIgnored let param: Param
    var value: Double

    var body: some View {
        Canvas { ctx, size in
            let mid = size.width / 2, L = param.ringLength, t0 = param.position(value)
            func fade(_ x: Double) -> Double { let d = abs(x - mid) / mid; return max(0, 1 - d * d * d) }
            // Minor ticks, evenly spaced along the ring.
            let n = Int(L / 7)
            for i in 0...n {
                let x = mid + (Double(i) / Double(n) - t0) * L
                guard x > 0, x < size.width else { continue }
                var p = Path(); p.move(to: .init(x: x, y: 14)); p.addLine(to: .init(x: x, y: 22))
                ctx.stroke(p, with: .color(.white.opacity(0.28 * fade(x))), lineWidth: 1)
            }
            for m in param.marks {
                let x = mid + (param.position(m) - t0) * L
                guard x > -20, x < size.width + 20 else { continue }
                var p = Path(); p.move(to: .init(x: x, y: 10)); p.addLine(to: .init(x: x, y: 26))
                ctx.stroke(p, with: .color(.white.opacity(0.9 * fade(x))), lineWidth: 1.5)
                ctx.draw(Text(param.label(m)).font(.engraved).foregroundStyle(.white.opacity(0.85 * fade(x))), at: .init(x: x, y: 42))
            }
            var idx = Path(); idx.move(to: .init(x: mid, y: 2)); idx.addLine(to: .init(x: mid, y: 30))
            ctx.stroke(idx, with: .color(.engraving), style: .init(lineWidth: 2.5, lineCap: .round))
        }
    }
}
