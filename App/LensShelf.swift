import SwiftUI

/// The lens cabinet: a strip you flick along, or a grid when there is room.
struct LensShelf: View {
    let selected: String
    let grid: Bool
    let choose: (LensPreset) -> Void

    var body: some View {
        if grid {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 92), spacing: 8)], spacing: 8) { cards }
                        .padding(.horizontal, 14).padding(.vertical, 8)
                }
                .scrollBounceBehavior(.basedOnSize)
                .onAppear { proxy.scrollTo(selected, anchor: .center) }
            }
        } else {
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) { cards }.padding(.horizontal, 14)
                }
                // Nothing is drawn where it can't be touched (the Duo's camera side).
                .mask { LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.05),
                                               .init(color: .black, location: 0.95), .init(color: .clear, location: 1)], startPoint: .leading, endPoint: .trailing) }
                .onAppear { proxy.scrollTo(selected, anchor: .center) }
                .onChange(of: selected) { _, id in withAnimation(.snappy) { proxy.scrollTo(id, anchor: .center) } }
            }
        }
    }

    private var cards: some View {
        ForEach(LensPreset.all) { p in
            LensCard(preset: p, selected: selected == p.id) { choose(p) }
                .frame(width: grid ? nil : 96)
                .id(p.id)
        }
    }
}

private struct LensCard: View {
    let preset: LensPreset
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 2) {
                Image(preset.id)
                    .resizable().scaledToFit()
                    .frame(height: 92)
                    .padding(.top, 2).padding(.bottom, -6)
                Text(preset.name)
                    .font(.caption.weight(.semibold)).foregroundStyle(.white)
                    .lineLimit(1).minimumScaleFactor(0.8)
                Text("\(preset.settings.focal.formatted(.number.precision(.fractionLength(0))))mm")
                    .font(.engraved).foregroundStyle(.white.opacity(0.7))
                Text("f/\(preset.settings.aperture.formatted(.number.precision(.fractionLength(0...2))))")
                    .font(.engraved).foregroundStyle(selected ? AnyShapeStyle(.engraving) : AnyShapeStyle(.white.opacity(0.7)))
            }
            .padding(.horizontal, 4).padding(.bottom, 8)
            .frame(maxWidth: .infinity)
            .background(selected ? AnyShapeStyle(Color(white: 0.19)) : AnyShapeStyle(.clear), in: .rect(cornerRadius: 12))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .sensoryFeedback(.selection, trigger: selected) { _, now in now }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(preset.name), \(Int(preset.settings.focal)) millimetres, f \(preset.settings.aperture.formatted())")
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }
}

/// Splits on the fold when there is one; otherwise by the window's own shape.
struct Split {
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
    var layout: AnyLayout { sideBySide ? AnyLayout(HStackLayout(spacing: gap)) : AnyLayout(VStackLayout(spacing: gap)) }
}

extension GeometryProxy {
    var split: Split { Split(size: size, fold: reservedRegions(kind: .division).first(where: \.isActive)?.frame) }
}
